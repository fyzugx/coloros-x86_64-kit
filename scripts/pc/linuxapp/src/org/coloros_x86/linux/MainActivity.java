package org.coloros_x86.linux;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.ShortcutInfo;
import android.content.pm.ShortcutManager;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.drawable.Icon;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.GridView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * アプリ「Linux」の最初の画面: Linux のアプリの一覧 (Chromebook の「Linux アプリ」のフォルダーに当たる)。
 * 押すとそのアプリを ColorOS の窓で開く。長押しで「ホーム画面に追加」(ColorOS のホーム画面に、そのアプリのアイコンを
 * 置く)。開いたアプリは、アプリ「Linux」のアイコンの長押しにも出る (最近使ったもの)。
 * 一覧は Linux の中の .desktop から作る (apt でアプリを入れると増える)。
 * 文は res/values (英語) と res/values-ja (日本語)。Android の言語で選ばれる (2026-12-03)
 */
public final class MainActivity extends Activity {
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final List<AppList.App> apps = new ArrayList<>();
    private TextView status;
    private TextView title;
    private BaseAdapter adapter;
    private boolean loading;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(0xff1e272c);

        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setBackgroundColor(0xff263238);
        bar.setPadding(dp(16), dp(4), dp(8), dp(4));
        title = new TextView(this);
        title.setText(Daemon.title(getString(R.string.apps_title)));
        title.setTextColor(Color.WHITE);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
        bar.addView(title, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        bar.addView(button(getString(R.string.button_desktop), v -> startActivity(new Intent(this, LinuxActivity.class))));
        bar.addView(button(getString(R.string.button_stop), v -> stopLinux()));
        root.addView(bar, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(56)));

        status = new TextView(this);
        status.setTextColor(0xffcfd8dc);
        status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        status.setPadding(dp(16), dp(8), dp(16), dp(8));
        root.addView(status);

        GridView grid = new GridView(this);
        grid.setColumnWidth(dp(112));
        grid.setNumColumns(GridView.AUTO_FIT);
        grid.setStretchMode(GridView.STRETCH_SPACING);
        grid.setVerticalSpacing(dp(12));
        grid.setPadding(dp(12), dp(12), dp(12), dp(12));
        grid.setClipToPadding(false);
        adapter = new BaseAdapter() {
            @Override
            public int getCount() {
                return apps.size();
            }

            @Override
            public Object getItem(int i) {
                return apps.get(i);
            }

            @Override
            public long getItemId(int i) {
                return i;
            }

            @Override
            public View getView(int i, View convert, ViewGroup parent) {
                return itemView(apps.get(i));
            }
        };
        grid.setAdapter(adapter);
        grid.setOnItemClickListener((p, v, i, id) -> open(apps.get(i)));
        grid.setOnItemLongClickListener((p, v, i, id) -> {
            menu(v, apps.get(i));
            return true;
        });
        root.addView(grid, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        VncActivity.padForSystemBars(root);
        setContentView(root);
    }

    @Override
    protected void onResume() {
        super.onResume();
        refresh();
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    private Button button(String text, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        b.setOnClickListener(l);
        return b;
    }

    private View itemView(AppList.App a) {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setGravity(Gravity.CENTER_HORIZONTAL);
        l.setPadding(dp(4), dp(8), dp(4), dp(8));
        ImageView iv = new ImageView(this);
        Bitmap bm = AppList.icon(a);
        if (bm != null) iv.setImageBitmap(bm);
        else iv.setImageResource(getApplicationInfo().icon);
        l.addView(iv, new LinearLayout.LayoutParams(dp(56), dp(56)));
        TextView t = new TextView(this);
        t.setText(a.name);
        t.setTextColor(Color.WHITE);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        t.setGravity(Gravity.CENTER_HORIZONTAL);
        t.setMaxLines(2);
        t.setEllipsize(TextUtils.TruncateAt.END);
        t.setPadding(0, dp(6), 0, 0);
        l.addView(t, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return l;
    }

    /** Linux を始め (始まっていればそのまま)、アプリの一覧を読み直す */
    private void refresh() {
        if (loading) return;
        loading = true;
        if (apps.isEmpty()) status.setText(R.string.preparing);
        new Thread(() -> {
            String err = null;
            try {
                Map<String, String> m = Daemon.send("start");
                if (m.containsKey("error")) err = m.get("error");
            } catch (Exception e) {
                err = getString(R.string.error_service, e.getMessage());
            }
            List<AppList.App> list = AppList.load();
            final String error = err;
            ui.post(() -> {
                loading = false;
                apps.clear();
                apps.addAll(list);
                adapter.notifyDataSetChanged();
                title.setText(Daemon.title(getString(R.string.apps_title)));
                if (error != null) status.setText(error);
                else status.setText(getString(R.string.apps_hint, Daemon.installCommand, apps.size()));
            });
        }, "cxlinux-apps").start();
    }

    private Intent intent(AppList.App a) {
        Intent i = new Intent(this, AppActivity.class);
        i.setAction(Intent.ACTION_VIEW);
        i.setData(Uri.fromParts("linuxapp", a.id, null));
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT);
        return i;
    }

    private ShortcutInfo shortcut(AppList.App a) {
        Bitmap bm = AppList.icon(a);
        Icon icon = bm != null ? Icon.createWithBitmap(bm) : Icon.createWithResource(getPackageName(), getApplicationInfo().icon);
        return new ShortcutInfo.Builder(this, "linux-" + a.id)
            .setShortLabel(a.name)
            .setLongLabel(a.name)
            .setIcon(icon)
            .setIntent(intent(a))
            .build();
    }

    private void open(AppList.App a) {
        startActivity(intent(a));
        try {   // アプリ「Linux」のアイコンの長押しに、最近使ったものとして出す
            getSystemService(ShortcutManager.class).pushDynamicShortcut(shortcut(a));
        } catch (RuntimeException ignored) {
        }
    }

    private void menu(View anchor, AppList.App a) {
        PopupMenu m = new PopupMenu(this, anchor);
        m.getMenu().add(0, 1, 0, R.string.menu_open);
        m.getMenu().add(0, 2, 1, R.string.menu_pin);
        m.setOnMenuItemClickListener(it -> {
            if (it.getItemId() == 1) {
                open(a);
            } else {
                ShortcutManager sm = getSystemService(ShortcutManager.class);
                if (sm != null && sm.isRequestPinShortcutSupported()) sm.requestPinShortcut(shortcut(a), null);
                else status.setText(R.string.pin_unsupported);
            }
            return true;
        });
        m.show();
    }

    private void stopLinux() {
        status.setText(R.string.stopping);
        new Thread(() -> {
            try {
                Daemon.send("stop");
            } catch (Exception ignored) {
            }
            ui.post(() -> status.setText(R.string.stopped));
        }, "cxlinux-stop").start();
    }
}
