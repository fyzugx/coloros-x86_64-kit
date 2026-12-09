package org.coloros_x86.display;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.widget.Toast;

/** キーボードやマウスのホイールで拡大/縮小したときに、cxdisplay から今の値を受け取って小さく表示する (文は Android の言語で) */
public class OsdReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        int scale = intent.getIntExtra("scale", -1);
        String text = scale > 0 ? context.getString(R.string.osd_scale, scale) : intent.getStringExtra("text");
        if (text != null && !text.isEmpty()) {
            Toast.makeText(context, text, Toast.LENGTH_SHORT).show();
        }
    }
}
