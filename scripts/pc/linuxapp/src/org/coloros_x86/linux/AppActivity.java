package org.coloros_x86.linux;

import android.app.ActivityManager;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.Bundle;
import android.view.View;

/**
 * Linux のアプリ 1 つを、ColorOS の窓 1 つとして映す (Chromebook の Linux のアプリと同じ考え方。2026-11-28)。
 * アプリごとに Linux の画面 (Xvnc) を 1 つ作り、その中ではアプリの窓をいっぱいに広げる (openbox)。
 * 窓は「最近のアプリ」にアプリの名前とアイコンで並び、フローティングウィンドウ・分割画面でも使える
 * (同じアプリは同じ窓に戻る: documentLaunchMode=intoExisting)。Linux の側でアプリを閉じると、この窓も閉じる。
 * 「最近のアプリ」から窓を消すと、Linux の側のアプリにも「閉じて」と頼む。「戻る」では窓を後ろに回すだけ
 */
public final class AppActivity extends VncActivity {
    private String id;
    private String name;
    private boolean serverClosed;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        Uri u = getIntent().getData();
        id = u != null ? u.getSchemeSpecificPart() : null;
        if (id == null || !id.matches("[A-Za-z0-9._-]{1,100}")) {
            finish();
            return;
        }
        AppList.App a = AppList.find(id);
        name = a != null ? a.name : id;
        setTitle(name);
        Bitmap icon = a != null ? AppList.icon(a) : null;
        // 「最近のアプリ」の名前とアイコン (Builder の setIcon は資源の番号だけなので、Bitmap を受ける古い形を使う)
        @SuppressWarnings("deprecation")
        ActivityManager.TaskDescription td = new ActivityManager.TaskDescription(name, icon);
        setTaskDescription(td);
        View body = buildBody();
        padForSystemBars(body);
        setContentView(body);
    }

    @Override
    protected String startingText() {
        return getString(R.string.starting_app, name);
    }

    @Override
    protected String startCommand(int w, int h) {
        return "app " + id + " " + w + " " + h + " 96";
    }

    @Override
    protected String socketPath() {
        return "/data/cxlinux/sock/app-" + id + ".sock";
    }

    /**
     * 「戻る」(戻るの操作・キー) では Linux のアプリを閉じず、窓を後ろに回すだけにする (うっかり戻る操作をしても、
     * Linux のアプリの保存していない内容を失わないように。もう一度開くと、そのまま続きから)
     */
    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        moveTaskToBack(true);
    }

    @Override
    protected void onServerClosed(String why) {
        // Linux の側でアプリが終わった (窓を閉じた) ので、この窓も閉じる
        serverClosed = true;
        finishAndRemoveTask();
    }

    @Override
    protected void onDestroy() {
        super.onDestroy();
        // 「最近のアプリ」から消されたなど、こちらから閉じたときは Linux の側のアプリにも「閉じて」と頼む (保存していない
        // 内容があってアプリが尋ねたときは、cxlinux がこの窓を開き直す)
        if (id != null && isFinishing() && !serverClosed) {
            final String i = id;
            new Thread(() -> {
                try {
                    Daemon.send("close " + i);
                } catch (Exception ignored) {
                }
            }, "cxlinux-close").start();
        }
    }
}
