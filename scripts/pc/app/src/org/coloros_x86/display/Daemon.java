package org.coloros_x86.display;

import android.net.LocalSocket;
import android.net.LocalSocketAddress;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/** root の常駐プログラム cxdisplay と話す (抽象名前空間の UNIX ソケット)。1 行送り、key=value の行を受け取る */
final class Daemon {
    private Daemon() {
    }

    static Map<String, String> send(String command) throws IOException {
        LocalSocket s = new LocalSocket();
        try {
            s.connect(new LocalSocketAddress("coloros_x86_display", LocalSocketAddress.Namespace.ABSTRACT));
            s.setSoTimeout(30000);
            OutputStream os = s.getOutputStream();
            os.write((command + "\n").getBytes(StandardCharsets.UTF_8));
            os.flush();
            s.shutdownOutput();
            BufferedReader r = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            Map<String, String> m = new LinkedHashMap<>();
            for (String line; (line = r.readLine()) != null; ) {
                int i = line.indexOf('=');
                if (i > 0) {
                    m.put(line.substring(0, i), line.substring(i + 1));
                }
            }
            return m;
        } finally {
            s.close();
        }
    }
}
