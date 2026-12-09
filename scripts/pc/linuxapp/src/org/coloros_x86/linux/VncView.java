package org.coloros_x86.linux;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Rect;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.PointerIcon;
import android.view.View;

/**
 * Linux の画面を映し、マウス・タッチ・キーボードを Linux に送る。画面は Rfb の配列から Bitmap に写して描く
 * (大きさが違うときは縦横の比を保って縮める)。Android のマウスの矢印は隠す (Linux の側が矢印を描く)
 */
final class VncView extends View {
    private final Paint paint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Rect dst = new Rect();
    private Bitmap bmp;
    private Rfb rfb;
    private int buttons;   // いま押しているマウスのボタン (RFB のビット)

    VncView(Context c) {
        super(c);
        setFocusable(true);
        setFocusableInTouchMode(true);
        setDefaultFocusHighlightEnabled(false);
        setBackgroundColor(0xff000000);
        setPointerIcon(PointerIcon.getSystemIcon(c, PointerIcon.TYPE_NULL));
    }

    void attach(Rfb r) {
        rfb = r;
    }

    /** 窓の大きさが変わったとき (少し待ってから。窓をドラッグで広げている間は何度も変わるので) */
    interface SizeListener {
        void onSize(int w, int h);
    }

    private SizeListener sizeListener;
    private final Runnable reportSize = () -> {
        if (sizeListener != null && getWidth() > 0 && getHeight() > 0) sizeListener.onSize(getWidth(), getHeight());
    };

    void setSizeListener(SizeListener l) {
        sizeListener = l;
    }

    @Override
    protected void onSizeChanged(int w, int h, int oldw, int oldh) {
        super.onSizeChanged(w, h, oldw, oldh);
        removeCallbacks(reportSize);
        postDelayed(reportSize, 300);
    }

    /** 画面の大きさが決まった (受け取りのスレッドから) */
    void resizeFb(int w, int h) {
        synchronized (this) {
            bmp = w > 0 && h > 0 ? Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888) : null;
        }
        postInvalidate();
    }

    /** 変わった範囲を Bitmap に写す (受け取りのスレッドから) */
    void update(int x0, int y0, int x1, int y1) {
        Rfb r = rfb;
        if (r == null) return;
        synchronized (this) {
            Bitmap b = bmp;
            if (b == null) return;
            synchronized (r) {
                if (r.fbW != b.getWidth() || r.fbH != b.getHeight()) return;
                b.setPixels(r.fb, y0 * r.fbW + x0, r.fbW, x0, y0, x1 - x0, y1 - y0);
            }
        }
        postInvalidate();
    }

    @Override
    protected void onDraw(Canvas c) {
        synchronized (this) {
            if (bmp == null) return;
            layoutDst();
            c.drawBitmap(bmp, null, dst, paint);
        }
    }

    private void layoutDst() {
        int vw = getWidth(), vh = getHeight(), bw = bmp.getWidth(), bh = bmp.getHeight();
        if (bw <= vw && bh <= vh) {   // そのままの大きさで真ん中に
            int l = (vw - bw) / 2, t = (vh - bh) / 2;
            dst.set(l, t, l + bw, t + bh);
        } else {
            float s = Math.min(vw / (float) bw, vh / (float) bh);
            int w = Math.round(bw * s), h = Math.round(bh * s);
            int l = (vw - w) / 2, t = (vh - h) / 2;
            dst.set(l, t, l + w, t + h);
        }
    }

    // ------------------------------------------------------------------ マウス・タッチ
    private int fbX(float x) {
        Rfb r = rfb;
        if (r == null || dst.width() == 0) return 0;
        return (int) ((x - dst.left) * r.fbW / dst.width());
    }

    private int fbY(float y) {
        Rfb r = rfb;
        if (r == null || dst.height() == 0) return 0;
        return (int) ((y - dst.top) * r.fbH / dst.height());
    }

    private static int rfbButtons(MotionEvent e) {
        int s = e.getButtonState(), b = 0;
        if ((s & MotionEvent.BUTTON_PRIMARY) != 0) b |= 1;
        if ((s & MotionEvent.BUTTON_TERTIARY) != 0) b |= 2;
        if ((s & MotionEvent.BUTTON_SECONDARY) != 0) b |= 4;
        return b;
    }

    private long lastUpTime = -1;
    private boolean ignoring;

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        Rfb r = rfb;
        if (r == null) return true;
        // 画面の下端の近く (ColorOS の「上へ払う」操作の場所) では、同じタップが 2 回届く (ColorOS の入力の仕組みが受け取った
        // タップを送り直す。2 回目は押し始めの時刻が 1 ミリ秒前にずれている)。そのままだと Linux のドックのアプリが 2 つずつ開いた。
        // 本物の新しいタップは、前に指を離した時刻より後に始まるので、それ以前に始まった操作は無視する
        int act = e.getActionMasked();
        if (act == MotionEvent.ACTION_DOWN) ignoring = e.getEventTime() <= lastUpTime;
        if (act == MotionEvent.ACTION_UP || act == MotionEvent.ACTION_CANCEL) {
            if (ignoring) {
                ignoring = false;
                return true;
            }
            lastUpTime = e.getEventTime();
        }
        if (ignoring) return true;
        requestFocus();
        boolean mouse = e.isFromSource(InputDevice.SOURCE_MOUSE);
        int x = fbX(e.getX()), y = fbY(e.getY());
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_MOVE:
            case MotionEvent.ACTION_BUTTON_PRESS:
            case MotionEvent.ACTION_BUTTON_RELEASE:
                buttons = mouse ? rfbButtons(e) : 1;
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                buttons = mouse ? rfbButtons(e) : 0;
                break;
            default:
                return true;
        }
        r.pointer(buttons, x, y);
        return true;
    }

    @Override
    public boolean onGenericMotionEvent(MotionEvent e) {
        Rfb r = rfb;
        if (r == null || !e.isFromSource(InputDevice.SOURCE_CLASS_POINTER)) return super.onGenericMotionEvent(e);
        int x = fbX(e.getX()), y = fbY(e.getY());
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_HOVER_MOVE:
            case MotionEvent.ACTION_HOVER_ENTER:
                buttons = rfbButtons(e);
                r.pointer(buttons, x, y);
                return true;
            case MotionEvent.ACTION_BUTTON_PRESS:
            case MotionEvent.ACTION_BUTTON_RELEASE:
                buttons = rfbButtons(e);
                r.pointer(buttons, x, y);
                return true;
            case MotionEvent.ACTION_SCROLL: {
                float v = e.getAxisValue(MotionEvent.AXIS_VSCROLL), h = e.getAxisValue(MotionEvent.AXIS_HSCROLL);
                int bit = v > 0 ? 8 : v < 0 ? 16 : h < 0 ? 32 : h > 0 ? 64 : 0;
                if (bit != 0) {
                    int steps = Math.max(1, Math.round(Math.abs(v != 0 ? v : h)));
                    for (int i = 0; i < steps; i++) {
                        r.pointer(buttons | bit, x, y);
                        r.pointer(buttons, x, y);
                    }
                }
                return true;
            }
            default:
                return super.onGenericMotionEvent(e);
        }
    }

    // ------------------------------------------------------------------ キーボード
    @Override
    public boolean onKeyDown(int code, KeyEvent e) {
        return sendKey(code, e, true) || super.onKeyDown(code, e);
    }

    @Override
    public boolean onKeyUp(int code, KeyEvent e) {
        return sendKey(code, e, false) || super.onKeyUp(code, e);
    }

    private boolean sendKey(int code, KeyEvent e, boolean down) {
        Rfb r = rfb;
        if (r == null) return false;
        // 音量・電源などは Android に任せる
        if (code == KeyEvent.KEYCODE_VOLUME_UP || code == KeyEvent.KEYCODE_VOLUME_DOWN || code == KeyEvent.KEYCODE_VOLUME_MUTE
            || code == KeyEvent.KEYCODE_POWER || code == KeyEvent.KEYCODE_SLEEP || code == KeyEvent.KEYCODE_WAKEUP) {
            return false;
        }
        int sym = Keys.keysym(code, e);
        if (sym == 0) return false;
        r.key(sym, down);
        return true;
    }
}
