package org.coloros_x86.linux;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;

import java.io.BufferedReader;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/**
 * Linux のアプリの一覧 (Linux の中の cx-apps が .desktop から作る /data/cxlinux/apps/apps.tsv と、アイコン <id>.png)。
 * 1 行 1 アプリ: id・名前・アイコンのファイル名・説明・起動のコマンド (タブ区切り。コマンドは Linux の側だけが使う)
 */
final class AppList {
    static final String DIR = "/data/cxlinux/apps";

    static final class App {
        String id, name, icon, comment;
    }

    private AppList() {
    }

    static List<App> load() {
        List<App> list = new ArrayList<>();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(new FileInputStream(DIR + "/apps.tsv"), StandardCharsets.UTF_8))) {
            for (String line; (line = r.readLine()) != null; ) {
                String[] f = line.split("\t", -1);
                if (f.length < 4 || f[0].isEmpty()) continue;
                App a = new App();
                a.id = f[0];
                a.name = f[1].isEmpty() ? f[0] : f[1];
                a.icon = f[2];
                a.comment = f[3];
                list.add(a);
            }
        } catch (IOException ignored) {
            // まだ一覧が無い (Linux を一度も始めていない)
        }
        return list;
    }

    static App find(String id) {
        for (App a : load()) if (a.id.equals(id)) return a;
        return null;
    }

    static Bitmap icon(App a) {
        if (a.icon == null || a.icon.isEmpty()) return null;
        return BitmapFactory.decodeFile(DIR + "/" + a.icon);
    }
}
