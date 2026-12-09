package org.coloros_x86.display;

import android.app.Activity;
import android.content.res.Configuration;
import android.graphics.Typeface;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsetsController;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * 画面の大きさ (英語名 Display size): どの解像度の画面でも、拡大/縮小 (文字やボタンの大きさ) と描画の解像度を自由に変える。
 * 実際に変えて覚えておくのは root の常駐プログラム cxdisplay (Daemon)。拡大/縮小で密度が変わると、
 * この画面も作り直されて (onResume で) 新しい値を読み直す。
 * 文は res/values (英語) と res/values-ja (日本語)。Android の言語で選ばれる (2026-12-03)
 */
public class MainActivity extends Activity {
    private static final int STEP = 5;   // 拡大/縮小のつまみの刻み (%)

    private TextView scaleValue, resValue, resDetail, resPending, info, error;
    private Button reboot;
    private SeekBar scaleBar, resBar;
    private View[] controls = new View[0];
    private int scaleMin = 50, scaleMax = 200, scale = 100, screenW, screenH;
    private final List<String> resOptions = new ArrayList<>();
    private String resSetting = "auto";
    private boolean gpu;

    private int dp(float v) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()));
    }

    private TextView text(float sp, boolean bold) {
        TextView t = new TextView(this);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        if (bold) {
            t.setTypeface(Typeface.DEFAULT_BOLD);
        }
        return t;
    }

    private TextView note(String s) {
        TextView t = text(14, false);
        t.setText(s);
        t.setAlpha(0.75f);
        t.setPadding(0, dp(4), 0, dp(8));
        return t;
    }

    private Button button(String label, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(label);
        b.setAllCaps(false);
        b.setOnClickListener(l);
        return b;
    }

    private static LinearLayout.LayoutParams wrap() {
        return new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    }

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        // 広い画面では読みやすい幅 (760dp) にして真ん中に置く
        int side = Math.max(dp(24), (getResources().getDisplayMetrics().widthPixels - dp(760)) / 2);
        root.setPadding(side, dp(16), side, dp(32));

        TextView h1 = text(18, true);
        h1.setText(R.string.scale_title);
        root.addView(h1);
        scaleValue = text(36, true);
        root.addView(scaleValue);
        root.addView(note(getString(R.string.scale_note)));
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        Button minus = button("−", v -> sendScale(scale - STEP));
        Button plus = button(getString(R.string.scale_plus), v -> sendScale(scale + STEP));
        scaleBar = new SeekBar(this);
        row.addView(minus, wrap());
        row.addView(scaleBar, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        row.addView(plus, wrap());
        root.addView(row);
        Button scaleReset = button(getString(R.string.scale_reset), v -> send("scale 100"));
        root.addView(scaleReset, wrap());
        root.addView(note(getString(R.string.scale_keys)));

        View line = new View(this);
        line.setBackgroundColor(0x40808080);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        lp.setMargins(0, dp(20), 0, dp(20));
        root.addView(line, lp);

        TextView h2 = text(18, true);
        h2.setText(R.string.res_title);
        root.addView(h2);
        resValue = text(30, true);
        root.addView(resValue);
        resDetail = note("");
        root.addView(resDetail);
        resBar = new SeekBar(this);
        root.addView(resBar);
        Button resAuto = button(getString(R.string.res_auto_button), v -> send("res auto"));
        root.addView(resAuto, wrap());
        resPending = text(15, true);
        resPending.setTextColor(0xFF2F6FED);
        resPending.setPadding(0, dp(8), 0, dp(4));
        root.addView(resPending);
        reboot = button(getString(R.string.reboot_now), v -> send("reboot"));
        root.addView(reboot, wrap());
        root.addView(note(getString(R.string.res_note)));
        info = note("");
        root.addView(info);
        error = text(14, false);
        error.setTextColor(0xFFE53935);
        root.addView(error);

        scaleBar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar s, int p, boolean fromUser) {
                if (fromUser) {
                    scaleValue.setText((scaleMin + p * STEP) + "%");
                }
            }

            @Override
            public void onStartTrackingTouch(SeekBar s) {
            }

            @Override
            public void onStopTrackingTouch(SeekBar s) {
                sendScale(scaleMin + s.getProgress() * STEP);
            }
        });
        resBar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar s, int p, boolean fromUser) {
                if (fromUser && p < resOptions.size()) {
                    showRes(resOptions.get(p), false);
                }
            }

            @Override
            public void onStartTrackingTouch(SeekBar s) {
            }

            @Override
            public void onStopTrackingTouch(SeekBar s) {
                if (s.getProgress() < resOptions.size()) {
                    send("res " + resOptions.get(s.getProgress()));
                }
            }
        });
        controls = new View[]{minus, plus, scaleBar, scaleReset, resBar, resAuto, reboot};
        resPending.setVisibility(View.GONE);
        reboot.setVisibility(View.GONE);

        ScrollView sv = new ScrollView(this);
        sv.addView(root);
        setContentView(sv);
        // 明るい背景のときはステータスバーの文字を暗くする
        boolean night = (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        WindowInsetsController wic = getWindow().getInsetsController();
        if (wic != null && !night) {
            wic.setSystemBarsAppearance(WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS);
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        send("status");
    }

    private void sendScale(int v) {
        send("scale " + Math.max(scaleMin, Math.min(scaleMax, v)));
    }

    private void setBusy(boolean busy) {
        for (View v : controls) {
            v.setEnabled(!busy);
        }
    }

    private void send(String command) {
        setBusy(true);
        new Thread(() -> {
            Map<String, String> reply = null;
            String failure = null;
            try {
                reply = Daemon.send(command);
            } catch (Exception e) {
                failure = getString(R.string.error_service, e.getMessage());
            }
            final Map<String, String> r = reply;
            final String f = failure;
            runOnUiThread(() -> {
                setBusy(false);
                if (r != null) {
                    update(r);
                } else {
                    error.setText(f);
                }
            });
        }).start();
    }

    private static int num(String s, int def) {
        try {
            return Integer.parseInt(s.trim());
        } catch (Exception e) {
            return def;
        }
    }

    private static int[] wh(String s) {
        if (s == null) {
            return null;
        }
        int i = s.indexOf('x');
        if (i <= 0) {
            return null;
        }
        try {
            return new int[]{Integer.parseInt(s.substring(0, i)), Integer.parseInt(s.substring(i + 1))};
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private void update(Map<String, String> m) {
        scaleMin = num(m.get("scale_min"), 50);
        scaleMax = Math.max(scaleMin, num(m.get("scale_max"), 200));
        scale = num(m.get("scale"), 100);
        scaleBar.setMax((scaleMax - scaleMin) / STEP);
        scaleBar.setProgress(Math.round((Math.min(Math.max(scale, scaleMin), scaleMax) - scaleMin) / (float) STEP));
        scaleValue.setText(scale + "%");

        int[] sc = wh(m.get("screen"));
        if (sc != null) {
            screenW = sc[0];
            screenH = sc[1];
        }
        gpu = "gpu".equals(m.get("rendering"));
        resSetting = m.containsKey("res") ? m.get("res") : "auto";
        String now = m.containsKey("drawn") ? m.get("drawn") : "";
        // つまみと大きな表示は、次の起動からの描画の解像度 (変えたあと、再起動するまでは今と違う)
        String drawn = m.containsKey("next") ? m.get("next") : now;
        resOptions.clear();
        String opts = m.get("res_options");
        if (opts != null) {
            for (String o : opts.split(",")) {
                if (wh(o) != null) {
                    resOptions.add(o);
                }
            }
        }
        int[] d = wh(drawn);
        if (d != null && !resOptions.contains(drawn)) {   // つまみに無い大きさ (adb で決めたものなど) も並べる
            int at = 0;
            while (at < resOptions.size() && wh(resOptions.get(at))[0] < d[0]) {
                at++;
            }
            resOptions.add(at, drawn);
        }
        resBar.setMax(Math.max(0, resOptions.size() - 1));
        resBar.setProgress(Math.max(0, resOptions.indexOf(drawn)));
        showRes(drawn, true);
        int[] n = wh(now);
        boolean pending = n != null && d != null && (n[0] != d[0] || n[1] != d[1]);
        resPending.setText(pending ? getString(R.string.res_pending, d[0], d[1], n[0], n[1]) : "");
        resPending.setVisibility(pending ? View.VISIBLE : View.GONE);
        reboot.setVisibility(pending ? View.VISIBLE : View.GONE);

        info.setText(getString(R.string.info, screenW, screenH, getString(gpu ? R.string.drawn_gpu : R.string.drawn_cpu),
                m.get("density"), m.get("base")));
        error.setText(m.containsKey("error") ? getString(R.string.error_failed, m.get("error")) : "");
    }

    /** 描画の解像度の表示。current: 今の値 (つまみを動かしている途中なら false) */
    private void showRes(String size, boolean current) {
        int[] d = wh(size);
        if (d == null) {
            resValue.setText("");
            resDetail.setText("");
            return;
        }
        resValue.setText(d[0] + " × " + d[1]);
        String how;
        if (d[0] == screenW && d[1] == screenH) {
            how = getString(R.string.res_same);
        } else {
            int pct = screenW > 0 ? Math.round(d[0] * 100f / screenW) : 100;
            how = getString(pct < 100 ? R.string.res_up : R.string.res_down, pct);
        }
        if (current && "auto".equals(resSetting)) {
            how = getString(R.string.res_auto, how);
            if (!gpu && (d[0] != screenW || d[1] != screenH)) {
                how = getString(R.string.res_auto_cpu, how);
            }
        }
        resDetail.setText(how);
    }
}
