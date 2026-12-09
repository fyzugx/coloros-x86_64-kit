package org.coloros_x86.linux;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.IBinder;

/**
 * Linux の窓 (アプリの窓・デスクトップ) が開いている間だけ動く前面のサービス (通知「Linux のアプリが開いています」)。
 * 「最近のアプリ」で窓を消すと、Android はほかに「最近のアプリ」に窓の無いアプリのプロセスをすぐ止めるので、そのままでは
 * Linux の側のアプリに「閉じて」と頼む前に止められることがある。前面のサービスのあるプロセスは止めないので、頼める。
 * 数えるのも始める・止めるのも UI のスレッドだけ (Activity と Service の呼び出しはどちらも UI のスレッド)
 */
public final class LinuxService extends Service {
    private static final String CHANNEL = "linux";
    private static int windows;            // 開いている Linux の窓の数
    private static LinuxService running;

    /** Linux の窓を開いた (VncActivity の onCreate から。アプリが前にいるときなので、前面のサービスを始められる) */
    static void windowOpened(Context c) {
        windows++;
        if (windows == 1) {
            try {
                c.startForegroundService(new Intent(c, LinuxService.class));
            } catch (RuntimeException ignored) {
                // 始められなくても窓は使える (「最近のアプリ」で消したときに Linux の側に頼めないことがあるだけ)
            }
        }
    }

    /** Linux の窓を閉じた (VncActivity の onDestroy から、少し遅らせて) */
    static void windowClosed() {
        if (windows > 0) windows--;
        if (windows == 0 && running != null) running.stopSelf();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        running = this;
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CHANNEL, getString(R.string.notification_channel),
            NotificationManager.IMPORTANCE_MIN));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class),
            PendingIntent.FLAG_IMMUTABLE);
        int icon = getResources().getIdentifier("ic_stat_linux", "drawable", getPackageName());
        Notification n = new Notification.Builder(this, CHANNEL)
            .setSmallIcon(icon != 0 ? icon : getApplicationInfo().icon)
            .setContentTitle(getString(R.string.notification_title))
            .setContentText(getString(R.string.notification_text))
            .setContentIntent(open)
            .setOngoing(true)
            .build();
        // startForegroundService のあとは、止める前に必ず startForeground を呼ぶ (呼ばずに止めると Android がアプリを落とす)
        startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        if (windows == 0) stopSelf();
        return START_NOT_STICKY;
    }

    @Override
    public void onDestroy() {
        if (running == this) running = null;
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent i) {
        return null;
    }
}
