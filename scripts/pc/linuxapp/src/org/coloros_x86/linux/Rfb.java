package org.coloros_x86.linux;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.Handler;
import android.os.HandlerThread;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.zip.DataFormatException;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

/**
 * VNC (RFB 3.8) の受け手。Linux の中の Xvnc に UNIX ソケットでつなぎ、画面 (32 ビット・Raw と CopyRect) を受け取り、
 * マウスとキーを送る。認証は「なし」だけ (ソケットはこのアプリの uid だけが開ける。cx-session がそうする)。
 * 画面は int の配列 (ARGB) に持ち、変わった範囲を Listener に知らせる。送るのは別のスレッド (rfb-send) から。
 * 2026-11-28: 窓の大きさの追従 (ExtendedDesktopSize。Android の窓の大きさを変えると Linux の画面も変える) と、
 * クリップボード (TigerVNC の Extended Clipboard。UTF-8 なので日本語も通る) を足した
 */
final class Rfb implements Runnable {
    interface Listener {
        /** 画面の大きさが決まった・変わった (受け取りのスレッドから) */
        void onResize(int w, int h);

        /** 1 回の画面の更新が終わった。[x0,y0)-[x1,y1) が変わった範囲 (受け取りのスレッドから) */
        void onUpdate(int x0, int y0, int x1, int y1);

        /** つながりが切れた (受け取りのスレッドから) */
        void onClosed(String why);

        /** Linux の側でコピーされた文字 (受け取りのスレッドから) */
        void onClipboard(String text);
    }

    // 符号化と、それに準じる「対応しています」の印 (pseudo-encoding)
    private static final int ENC_RAW = 0, ENC_COPYRECT = 1, ENC_DESKTOP_SIZE = -223, ENC_EXT_DESKTOP_SIZE = -308;
    private static final int ENC_EXT_CLIPBOARD = 0xc0a1e5ce;
    // Extended Clipboard の印 (下位 16 ビットが形式、上位が動作)
    private static final int CLIP_TEXT = 1, CLIP_CAPS = 1 << 24, CLIP_REQUEST = 1 << 25, CLIP_PEEK = 1 << 26,
        CLIP_NOTIFY = 1 << 27, CLIP_PROVIDE = 1 << 28;

    private final String path;
    private final Listener listener;
    private LocalSocket sock;
    private DataInputStream in;
    private OutputStream out;
    private HandlerThread sendThread;
    private Handler send;
    private volatile boolean closed;

    /** 画面 (ARGB)。大きさが変わると作り直す。読むときは this で同期する */
    int[] fb = new int[0];
    int fbW, fbH;

    // 窓の大きさの追従: サーバーが ExtendedDesktopSize を使えるか・その画面の番号と印
    private volatile boolean extDesktopSize;
    private int screenId, screenFlags;
    private int wantW, wantH;   // 使えるようになる前に頼まれた大きさ
    // クリップボード: サーバーが Extended Clipboard を使えるか・こちらが持っている文字
    private volatile boolean extClipboard;
    private volatile String clipText;

    Rfb(String path, Listener listener) {
        this.path = path;
        this.listener = listener;
    }

    void start() {
        sendThread = new HandlerThread("rfb-send");
        sendThread.start();
        send = new Handler(sendThread.getLooper());
        new Thread(this, "rfb-recv").start();
    }

    void close() {
        closed = true;
        try {
            if (sock != null) sock.close();
        } catch (IOException ignored) {
        }
        if (sendThread != null) sendThread.quitSafely();
    }

    // ------------------------------------------------------------------ 送る
    private void post(byte[] msg) {
        Handler h = send;
        if (h == null || closed) return;
        h.post(() -> {
            try {
                OutputStream o = out;
                if (o == null) return;
                o.write(msg);
                o.flush();
            } catch (IOException ignored) {
                // 受け取りのスレッドが切断に気づいて知らせる
            }
        });
    }

    private int lastButtons;

    /** マウス: buttons はビット 0 = 左・1 = 中・2 = 右・3/4 = ホイールの上/下・5/6 = 左/右 */
    void pointer(int buttons, int x, int y) {
        x = Math.max(0, Math.min(x, Math.max(fbW - 1, 0)));
        y = Math.max(0, Math.min(y, Math.max(fbH - 1, 0)));
        if (buttons != lastButtons) {   // ボタンの変化だけを記録する (調べるとき用。logcat -s cxlinux-app)
            android.util.Log.v("cxlinux-app", "buttons " + lastButtons + " -> " + buttons + " at " + x + "," + y);
            lastButtons = buttons;
        }
        post(new byte[] {5, (byte) buttons, (byte) (x >> 8), (byte) x, (byte) (y >> 8), (byte) y});
    }

    /** キー (X の keysym) */
    void key(int keysym, boolean down) {
        post(new byte[] {4, (byte) (down ? 1 : 0), 0, 0,
            (byte) (keysym >>> 24), (byte) (keysym >>> 16), (byte) (keysym >>> 8), (byte) keysym});
    }

    /** Linux の画面の大きさを変えてもらう (Android の窓の大きさが変わったとき)。サーバーが対応していなければ覚えておく */
    void setDesktopSize(int w, int h) {
        w &= ~1;
        h &= ~1;
        if (w < 320 || h < 200) return;
        synchronized (this) {
            wantW = w;
            wantH = h;
            if (!extDesktopSize || (w == fbW && h == fbH)) return;
        }
        ByteBuffer b = ByteBuffer.allocate(24);
        b.put((byte) 251).put((byte) 0).putShort((short) w).putShort((short) h).put((byte) 1).put((byte) 0);
        b.putInt(screenId).putShort((short) 0).putShort((short) 0).putShort((short) w).putShort((short) h).putInt(screenFlags);
        post(b.array());
    }

    /** Android の側でコピーされた文字を Linux に知らせる (Linux で貼り付けると、こちらに取りに来る) */
    void clipboardChanged(String text) {
        if (text == null || text.equals(clipText)) return;
        clipText = text;
        if (extClipboard) post(clipMessage(CLIP_NOTIFY | CLIP_TEXT, null));
    }

    private static byte[] clipMessage(int flags, byte[] payload) {
        int n = 4 + (payload == null ? 0 : payload.length);
        ByteBuffer b = ByteBuffer.allocate(8 + n);
        b.put((byte) 6).put((byte) 0).put((byte) 0).put((byte) 0).putInt(-n).putInt(flags);
        if (payload != null) b.put(payload);
        return b.array();
    }

    private void clipProvide() {
        String t = clipText;
        if (t == null) t = "";
        byte[] s = t.replace("\r\n", "\n").replace("\n", "\r\n").getBytes(StandardCharsets.UTF_8);
        ByteBuffer raw = ByteBuffer.allocate(4 + s.length + 1);
        raw.putInt(s.length + 1).put(s).put((byte) 0);
        Deflater d = new Deflater();
        d.setInput(raw.array());
        d.finish();
        ByteArrayOutputStream z = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        while (!d.finished()) {
            int k = d.deflate(buf);
            z.write(buf, 0, k);
        }
        d.end();
        post(clipMessage(CLIP_PROVIDE | CLIP_TEXT, z.toByteArray()));
    }

    private void requestUpdate(boolean incremental) throws IOException {
        int w = fbW, h = fbH;
        out.write(new byte[] {3, (byte) (incremental ? 1 : 0), 0, 0, 0, 0,
            (byte) (w >> 8), (byte) w, (byte) (h >> 8), (byte) h});
    }

    // ------------------------------------------------------------------ 受け取る
    @Override
    public void run() {
        String why = "closed";
        try {
            sock = new LocalSocket();
            sock.connect(new LocalSocketAddress(path, LocalSocketAddress.Namespace.FILESYSTEM));
            in = new DataInputStream(new BufferedInputStream(sock.getInputStream(), 1 << 16));
            OutputStream o = new BufferedOutputStream(sock.getOutputStream(), 1 << 12);
            byte[] ver = new byte[12];
            in.readFully(ver);
            o.write("RFB 003.008\n".getBytes(StandardCharsets.US_ASCII));
            o.flush();
            int n = in.readUnsignedByte();
            if (n == 0) throw new IOException("server refused: " + readString());
            boolean none = false;
            for (int i = 0; i < n; i++) if (in.readUnsignedByte() == 1) none = true;
            if (!none) throw new IOException("the server needs a password");
            o.write(1);   // 認証なし
            o.flush();
            if (in.readInt() != 0) throw new IOException("security failed: " + readString());
            o.write(1);   // ClientInit: 画面を共有する
            o.flush();
            int w = in.readUnsignedShort(), h = in.readUnsignedShort();
            in.skipBytes(16);   // サーバーの画素の形式 (下で 32 ビットに決める)
            readString();       // デスクトップの名前
            resize(w, h);
            // 画素の形式: 32 ビット・深さ 24・リトルエンディアン・赤 16 / 緑 8 / 青 0 ビット目 (バイトは B, G, R, x)
            o.write(new byte[] {0, 0, 0, 0, 32, 24, 0, 1, 0, (byte) 255, 0, (byte) 255, 0, (byte) 255, 16, 8, 0, 0, 0, 0});
            int[] encs = {ENC_COPYRECT, ENC_RAW, ENC_DESKTOP_SIZE, ENC_EXT_DESKTOP_SIZE, ENC_EXT_CLIPBOARD};
            ByteBuffer se = ByteBuffer.allocate(4 + 4 * encs.length);
            se.put((byte) 2).put((byte) 0).putShort((short) encs.length);
            for (int e : encs) se.putInt(e);
            o.write(se.array());
            out = o;
            synchronized (this) {
                requestUpdate(false);
            }
            o.flush();
            byte[] buf = new byte[0];
            while (!closed) {
                int type = in.readUnsignedByte();
                if (type == 0) {
                    in.readUnsignedByte();
                    int rects = in.readUnsignedShort();
                    int x0 = Integer.MAX_VALUE, y0 = Integer.MAX_VALUE, x1 = 0, y1 = 0;
                    for (int i = 0; i < rects; i++) {
                        int x = in.readUnsignedShort(), y = in.readUnsignedShort();
                        int rw = in.readUnsignedShort(), rh = in.readUnsignedShort();
                        int enc = in.readInt();
                        if (enc == ENC_RAW) {
                            int len = rw * rh * 4;
                            if (buf.length < len) buf = new byte[len];
                            in.readFully(buf, 0, len);
                            raw(buf, x, y, rw, rh);
                        } else if (enc == ENC_COPYRECT) {
                            int sx = in.readUnsignedShort(), sy = in.readUnsignedShort();
                            copyRect(sx, sy, x, y, rw, rh);
                        } else if (enc == ENC_DESKTOP_SIZE || enc == ENC_EXT_DESKTOP_SIZE) {
                            if (enc == ENC_EXT_DESKTOP_SIZE) {
                                int screens = in.readUnsignedByte();
                                in.skipBytes(3);
                                for (int s = 0; s < screens; s++) {
                                    int id = in.readInt();
                                    in.skipBytes(8);   // x, y, 幅, 高さ
                                    int flags = in.readInt();
                                    if (s == 0) {
                                        screenId = id;
                                        screenFlags = flags;
                                    }
                                }
                                extDesktopSize = true;
                            }
                            if (rw != fbW || rh != fbH) resize(rw, rh);
                            x = 0;
                            y = 0;
                            rw = fbW;
                            rh = fbH;
                            // 使えるようになる前に頼まれていた大きさがあれば、いま頼む
                            int ww, wh;
                            synchronized (this) {
                                ww = wantW;
                                wh = wantH;
                            }
                            if (ww > 0 && (ww != fbW || wh != fbH)) setDesktopSize(ww, wh);
                        } else {
                            throw new IOException("unexpected encoding " + enc);
                        }
                        x0 = Math.min(x0, x);
                        y0 = Math.min(y0, y);
                        x1 = Math.max(x1, x + rw);
                        y1 = Math.max(y1, y + rh);
                    }
                    if (x1 > x0 && y1 > y0) listener.onUpdate(x0, y0, Math.min(x1, fbW), Math.min(y1, fbH));
                    final OutputStream os = o;
                    send.post(() -> {
                        try {
                            synchronized (Rfb.this) {
                                requestUpdate(true);
                            }
                            os.flush();
                        } catch (IOException ignored) {
                        }
                    });
                } else if (type == 1) {   // 色の表 (使わない)
                    in.skipBytes(3);
                    int count = in.readUnsignedShort();
                    in.skipBytes(count * 6);
                } else if (type == 2) {   // ベル
                    continue;
                } else if (type == 3) {   // クリップボード
                    in.skipBytes(3);
                    int len = in.readInt();
                    if (len >= 0) {   // 昔の形 (Latin-1)
                        byte[] t = new byte[len];
                        in.readFully(t);
                        if (!extClipboard) listener.onClipboard(new String(t, StandardCharsets.ISO_8859_1));
                    } else {
                        byte[] p = new byte[-len];
                        in.readFully(p);
                        serverClip(p);
                    }
                } else {
                    throw new IOException("unknown message " + type);
                }
            }
        } catch (IOException e) {
            why = e.getMessage() == null ? e.toString() : e.getMessage();
        }
        if (!closed) listener.onClosed(why);
    }

    /** Extended Clipboard の受け取り */
    private void serverClip(byte[] p) {
        if (p.length < 4) return;
        ByteBuffer b = ByteBuffer.wrap(p);
        int flags = b.getInt();
        if ((flags & CLIP_CAPS) != 0) {
            // サーバーの対応: こちらの対応 (文字・頼む/のぞく/知らせる/渡す。自動で受け取る大きさ 10 MB) を返す
            extClipboard = true;
            ByteBuffer c = ByteBuffer.allocate(4);
            c.putInt(10 << 20);
            post(clipMessage(CLIP_CAPS | CLIP_REQUEST | CLIP_PEEK | CLIP_NOTIFY | CLIP_PROVIDE | CLIP_TEXT, c.array()));
            if (clipText != null) post(clipMessage(CLIP_NOTIFY | CLIP_TEXT, null));
            return;
        }
        if ((flags & CLIP_REQUEST) != 0 && (flags & CLIP_TEXT) != 0) {
            clipProvide();
        } else if ((flags & CLIP_PEEK) != 0) {
            post(clipMessage(CLIP_NOTIFY | (clipText != null ? CLIP_TEXT : 0), null));
        } else if ((flags & CLIP_NOTIFY) != 0 && (flags & CLIP_TEXT) != 0) {
            post(clipMessage(CLIP_REQUEST | CLIP_TEXT, null));
        } else if ((flags & CLIP_PROVIDE) != 0 && (flags & CLIP_TEXT) != 0) {
            try {
                Inflater inf = new Inflater();
                inf.setInput(p, 4, p.length - 4);
                ByteArrayOutputStream raw = new ByteArrayOutputStream();
                byte[] buf = new byte[8192];
                while (!inf.finished()) {
                    int k = inf.inflate(buf);
                    if (k == 0 && (inf.needsInput() || inf.needsDictionary())) break;
                    raw.write(buf, 0, k);
                }
                inf.end();
                ByteBuffer r = ByteBuffer.wrap(raw.toByteArray());
                if (r.remaining() < 4) return;
                int size = r.getInt();
                size = Math.min(size, r.remaining());
                byte[] t = new byte[size];
                r.get(t);
                int end = t.length;
                while (end > 0 && t[end - 1] == 0) end--;
                String text = new String(t, 0, end, StandardCharsets.UTF_8).replace("\r\n", "\n");
                clipText = text;
                listener.onClipboard(text);
            } catch (DataFormatException ignored) {
            }
        }
    }

    private String readString() throws IOException {
        int len = in.readInt();
        if (len < 0 || len > 1 << 20) throw new IOException("bad string length");
        byte[] b = new byte[len];
        in.readFully(b);
        return new String(b, StandardCharsets.UTF_8);
    }

    private void resize(int w, int h) {
        synchronized (this) {
            fb = new int[w * h];
            fbW = w;
            fbH = h;
        }
        listener.onResize(w, h);
    }

    private synchronized void raw(byte[] b, int x, int y, int w, int h) {
        if (x + w > fbW || y + h > fbH) return;
        int o = 0;
        for (int j = 0; j < h; j++) {
            int p = (y + j) * fbW + x;
            for (int i = 0; i < w; i++, o += 4) {
                fb[p + i] = 0xff000000 | (b[o + 2] & 0xff) << 16 | (b[o + 1] & 0xff) << 8 | (b[o] & 0xff);
            }
        }
    }

    private synchronized void copyRect(int sx, int sy, int x, int y, int w, int h) {
        if (sx + w > fbW || sy + h > fbH || x + w > fbW || y + h > fbH) return;
        if (sy < y) {   // 下へ動かすときは下の行から
            for (int j = h - 1; j >= 0; j--) System.arraycopy(fb, (sy + j) * fbW + sx, fb, (y + j) * fbW + x, w);
        } else {
            for (int j = 0; j < h; j++) System.arraycopy(fb, (sy + j) * fbW + sx, fb, (y + j) * fbW + x, w);
        }
    }
}
