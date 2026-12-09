package org.coloros_x86.linux;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/** root の常駐プログラム cxlinux と話す (抽象名前空間の UNIX ソケット)。1 行送り、key=value の行を受け取る */
final class Daemon {
    private Daemon() {
    }

    /** どのディストリビューションか (cxlinux.sh start の distro_name= と distro_install=。2026-12-03 から選べる) */
    static volatile String distroName;
    static volatile String installCommand = "sudo apt install";

    /** 画面の題名に、分かっていればディストリビューションの名前を添える */
    static String title(String base) {
        String d = distroName;
        return d == null || d.isEmpty() ? base : base + " (" + d + ")";
    }

    static Map<String, String> send(String command) throws IOException {
        LocalSocket s = new LocalSocket();
        try {
            s.connect(new LocalSocketAddress("coloros_x86_linux", LocalSocketAddress.Namespace.ABSTRACT));
            s.setSoTimeout(120000);   // 初回は Linux の準備に時間がかかる
            OutputStream os = s.getOutputStream();
            os.write((command + "\n").getBytes(StandardCharsets.UTF_8));
            os.flush();
            s.shutdownOutput();
            BufferedReader r = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            Map<String, String> m = new LinkedHashMap<>();
            for (String line; (line = r.readLine()) != null; ) {
                int i = line.indexOf('=');
                if (i > 0) m.put(line.substring(0, i), line.substring(i + 1));
            }
            if (m.containsKey("distro_name")) distroName = m.get("distro_name");
            if (m.containsKey("distro_install")) installCommand = m.get("distro_install");
            return m;
        } finally {
            s.close();
        }
    }
}
