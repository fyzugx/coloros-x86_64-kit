package org.coloros_x86.linux;

import android.graphics.Color;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Linux のデスクトップ (XFCE) 全体を映す画面 (アプリの一覧の「デスクトップ」から開く)。上の細い帯の
 * 「デスクトップを閉じる」でデスクトップだけを止める (アプリごとの窓で開いている Linux のアプリはそのまま)
 */
public final class LinuxActivity extends VncActivity {
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.BLACK);

        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setBackgroundColor(0xff263238);
        int pad = dp(8);
        bar.setPadding(pad * 2, 0, pad, 0);
        TextView title = new TextView(this);
        title.setText(Daemon.title(getString(R.string.desktop_title)));
        title.setTextColor(Color.WHITE);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        bar.addView(title, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        Button close = new Button(this);
        close.setText(R.string.desktop_close);
        close.setAllCaps(false);
        close.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        close.setFocusable(false);
        close.setOnClickListener(v -> closeDesktop());
        bar.addView(close, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)));
        root.addView(bar, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(44)));
        root.addView(buildBody(), new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        padForSystemBars(root);
        setContentView(root);
    }

    @Override
    protected void onResume() {
        WindowInsetsController c = getWindow().getInsetsController();
        if (c != null) {
            c.hide(WindowInsets.Type.systemBars());
            c.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        }
        super.onResume();
    }

    @Override
    protected String startCommand(int w, int h) {
        return "desktop " + w + " " + h + " 96";
    }

    @Override
    protected String socketPath() {
        return "/data/cxlinux/sock/vnc.sock";
    }

    @Override
    protected void onServerClosed(String why) {
        status.setVisibility(View.VISIBLE);
        status.setText(getString(R.string.desktop_lost, why));
    }

    private void closeDesktop() {
        if (rfb != null) {
            rfb.close();
            rfb = null;
        }
        status.setVisibility(View.VISIBLE);
        status.setText(R.string.desktop_closing);
        new Thread(() -> {
            try {
                Daemon.send("close desktop");
            } catch (Exception ignored) {
            }
            ui.post(this::finishAndRemoveTask);
        }, "cxlinux-close").start();
    }
}
