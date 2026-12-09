package org.coloros_x86.linux;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.TextView;

import java.util.Map;

/**
 * Linux の画面 (Xvnc) を 1 つ映す画面の共通の部分。開くと root の常駐プログラム (cxlinux) に「この大きさで始めて」と頼み、
 * Linux の中の Xvnc に UNIX ソケットでつなぐ。窓の大きさが変わると Linux の画面の大きさも変え、Android と Linux の
 * クリップボード (文字) をつなぐ (Android でコピーした文字は、この画面を前に出したときに Linux へ渡す)。
 * 画面を離れても Linux の側は動いたまま (戻るとつなぎ直す)
 */
abstract class VncActivity extends Activity implements Rfb.Listener {
    protected final Handler ui = new Handler(Looper.getMainLooper());
    protected VncView view;
    protected TextView status;
    protected Rfb rfb;
    private boolean starting;
    private ClipboardManager clipboard;
    private String lastClip;   // Android と Linux のどちらかで最後にやり取りした文字 (行ったり来たりしないように)
    private final ClipboardManager.OnPrimaryClipChangedListener clipListener = this::clipToLinux;

    /** Linux の画面を始める指示 (例: "app <id> <幅> <高さ> 96") */
    protected abstract String startCommand(int w, int h);

    /** Android の側から見た Xvnc のソケット */
    protected abstract String socketPath();

    /** Linux の側で閉じられた・切れたとき (UI のスレッドから) */
    protected abstract void onServerClosed(String why);

    /** 始めている間の文 */
    protected String startingText() {
        return getString(R.string.starting_linux);
    }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        clipboard = getSystemService(ClipboardManager.class);
        LinuxService.windowOpened(this);
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        // 窓を閉じたときの Linux への頼み (AppActivity の onDestroy) が届くまで、前面のサービスを少し残す
        ui.postDelayed(LinuxService::windowClosed, 3000);
    }

    /** 画面の本体 (Linux の画面と、その上の状態の文) */
    protected View buildBody() {
        FrameLayout body = new FrameLayout(this);
        body.setBackgroundColor(Color.BLACK);
        view = new VncView(this);
        view.setSizeListener((w, h) -> {
            if (rfb != null) rfb.setDesktopSize(w, h);
        });
        body.addView(view, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        status = new TextView(this);
        status.setTextColor(0xffcfd8dc);
        status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        status.setGravity(Gravity.CENTER);
        status.setText(startingText());
        body.addView(status, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        return body;
    }

    @Override
    protected void onStart() {
        super.onStart();
        clipboard.addPrimaryClipChangedListener(clipListener);
    }

    @Override
    protected void onStop() {
        super.onStop();
        clipboard.removePrimaryClipChangedListener(clipListener);
    }

    @Override
    protected void onResume() {
        super.onResume();
        view.requestFocus();
        view.post(this::connect);   // 大きさが決まってから始める
    }

    @Override
    protected void onPause() {
        super.onPause();
        if (rfb != null) {
            rfb.close();
            rfb = null;
        }
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) clipToLinux();
    }

    protected int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    /**
     * 上のステータスバーと下のナビゲーションバーの分を空ける (Android 15 からは、アプリが画面の端まで描く決まり
     * (edge-to-edge) なので、空けないと Linux の画面の上と下が帯の下に隠れる)
     */
    static void padForSystemBars(View v) {
        v.setOnApplyWindowInsetsListener((view, insets) -> {
            android.graphics.Insets i = insets.getInsets(android.view.WindowInsets.Type.systemBars()
                | android.view.WindowInsets.Type.displayCutout());
            view.setPadding(i.left, i.top, i.right, i.bottom);
            return android.view.WindowInsets.CONSUMED;
        });
    }

    private void connect() {
        if (rfb != null || starting) return;
        int w = view.getWidth() & ~1, h = view.getHeight() & ~1;
        if (w <= 0 || h <= 0) {
            view.postDelayed(this::connect, 100);
            return;
        }
        starting = true;
        status.setVisibility(View.VISIBLE);
        status.setText(startingText());
        final String cmd = startCommand(w, h);
        new Thread(() -> {
            String err = null;
            try {
                Map<String, String> m = Daemon.send(cmd);
                if (m.containsKey("error")) err = m.get("error");
                else if (!"running".equals(m.get("state"))) err = getString(R.string.error_not_started, m);
            } catch (Exception e) {
                err = getString(R.string.error_service, e.getMessage());
            }
            final String error = err;
            ui.post(() -> {
                starting = false;
                if (isFinishing() || isDestroyed()) return;
                if (error != null) {
                    status.setText(error);
                    return;
                }
                rfb = new Rfb(socketPath(), this);
                view.attach(rfb);
                rfb.start();
                // 前に開いていたときと窓の大きさが違うかもしれないので、いまの大きさを頼んでおく (対応が分かったら送る)
                rfb.setDesktopSize(view.getWidth(), view.getHeight());
                clipToLinux();
            });
        }, "cxlinux-start").start();
    }

    /** Android のクリップボードの文字を Linux に知らせる (この画面が前にあるときだけ読める) */
    private void clipToLinux() {
        Rfb r = rfb;
        if (r == null || !hasWindowFocus()) return;
        try {
            ClipData c = clipboard.getPrimaryClip();
            if (c == null || c.getItemCount() == 0) return;
            CharSequence t = c.getItemAt(0).coerceToText(this);
            if (t == null) return;
            String s = t.toString();
            if (s.equals(lastClip)) return;
            lastClip = s;
            android.util.Log.v("cxlinux-app", "clipboard to Linux: " + s.length() + " chars");
            r.clipboardChanged(s);
        } catch (RuntimeException ignored) {
            // クリップボードを読めないとき (前にいないなど)
        }
    }

    // ------------------------------------------------------------------ Rfb.Listener (受け取りのスレッドから)
    @Override
    public void onResize(int w, int h) {
        view.resizeFb(w, h);
        ui.post(() -> status.setVisibility(View.GONE));
    }

    @Override
    public void onUpdate(int x0, int y0, int x1, int y1) {
        view.update(x0, y0, x1, y1);
    }

    @Override
    public void onClipboard(String text) {
        ui.post(() -> {
            if (text.equals(lastClip)) return;
            lastClip = text;
            android.util.Log.v("cxlinux-app", "clipboard from Linux: " + text.length() + " chars");
            clipboard.setPrimaryClip(ClipData.newPlainText("Linux", text));
        });
    }

    @Override
    public void onClosed(String why) {
        ui.post(() -> {
            rfb = null;
            onServerClosed(why);
        });
    }
}
