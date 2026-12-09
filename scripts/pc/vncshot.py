#!/usr/bin/env python3
"""VMware Workstation の仮想マシンの VNC (RemoteDisplay.vnc) から画面を 1 枚取り込んで PNG にする (試験用)。

  vncshot.py <port> <out.png> [host|-] [操作...]
    操作: wake (マウスを動かして Shift を押す。消えた画面を点ける) / click X Y / rclick X Y (右クリック) / move X Y (動かすだけ) /
          drag X1 Y1 X2 Y2 / wheel X Y N (N 段。正で下へ) / key shift|enter|esc|space|home|1 文字 /
          keyrep 名前 回数 間隔秒 (同じキーを繰り返す。GRUB の hotkey を押すとき) / type 文字列 /
          sleep 秒。操作のあと 2 秒待ってから取り込む
  仮想マシンの .vmx に RemoteDisplay.vnc.enabled = "TRUE" と RemoteDisplay.vnc.port = "5911" を足しておく (パスワードなし)。

RFB 3.8・認証なし・Raw のみの最小の実装。仮想マシンの画面そのもの (VMware が表示している内容) が取れる。入力は VMware が
PS/2 のキーボードとマウスとして渡す (VMware Tools の無いゲストでは、マウスの位置は相対の動きになる)。Windows の Python で動かす。
"""
import socket
import struct
import sys
import zlib


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        d = s.recv(n - len(buf))
        if not d:
            raise EOFError(f"closed after {len(buf)}/{n} bytes")
        buf += d
    return buf


def png(path, w, h, rgb_rows):
    def chunk(t, d):
        c = t + d
        return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)
    raw = b"".join(b"\0" + r for r in rgb_rows)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                          + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def main():
    port, out = int(sys.argv[1]), sys.argv[2]
    host = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] != "-" else "127.0.0.1"
    s = socket.create_connection((host, port), timeout=20)
    ver = recv_exact(s, 12)
    s.sendall(b"RFB 003.008\n")
    n = recv_exact(s, 1)[0]
    if n == 0:
        ln = struct.unpack(">I", recv_exact(s, 4))[0]
        sys.exit("server refused: " + recv_exact(s, ln).decode(errors="replace"))
    types = recv_exact(s, n)
    if 1 not in types:
        sys.exit(f"no 'None' security (server offers {list(types)}; set a VNC password-less VM)")
    s.sendall(b"\x01")
    if struct.unpack(">I", recv_exact(s, 4))[0] != 0:
        sys.exit("security handshake failed")
    s.sendall(b"\x01")                                   # ClientInit: shared
    w, h = struct.unpack(">HH", recv_exact(s, 4))
    recv_exact(s, 16)                                    # server pixel format
    nl = struct.unpack(">I", recv_exact(s, 4))[0]
    name = recv_exact(s, nl).decode(errors="replace")
    # 入力を送る (wake: マウスを動かしてから Shift を押して放す。画面を点けるため)。
    # click X Y: その位置を左クリック。drag X1 Y1 X2 Y2: 左ボタンでドラッグ。key 名前: キーを押して放す
    import time
    acts = sys.argv[4:]
    i = 0
    def ptr(x, y, b):
        s.sendall(struct.pack(">BBHH", 5, b, x, y))
    def key(sym):
        s.sendall(struct.pack(">BBxxI", 4, 1, sym)); time.sleep(0.05)
        s.sendall(struct.pack(">BBxxI", 4, 0, sym))
    KEYS = {"shift": 0xffe1, "enter": 0xff0d, "esc": 0xff1b, "space": 0x20, "home": 0xff50}
    while i < len(acts):
        a = acts[i]
        if a == "wake":
            ptr(w // 2, h // 2, 0); time.sleep(0.2); ptr(w // 2 + 40, h // 2 + 30, 0); time.sleep(0.2); key(0xffe1); i += 1
        elif a == "click":
            x, y = int(acts[i + 1]), int(acts[i + 2]); ptr(x, y, 0); time.sleep(0.1); ptr(x, y, 1); time.sleep(0.1); ptr(x, y, 0); i += 3
        elif a == "drag":
            x1, y1, x2, y2 = map(int, acts[i + 1:i + 5]); ptr(x1, y1, 0); ptr(x1, y1, 1)
            for k in range(1, 11):
                ptr(x1 + (x2 - x1) * k // 10, y1 + (y2 - y1) * k // 10, 1); time.sleep(0.03)
            ptr(x2, y2, 0); i += 5
        elif a == "rclick":
            x, y = int(acts[i + 1]), int(acts[i + 2]); ptr(x, y, 0); time.sleep(0.1); ptr(x, y, 4); time.sleep(0.1); ptr(x, y, 0); i += 3
        elif a == "move":
            ptr(int(acts[i + 1]), int(acts[i + 2]), 0); i += 3
        elif a == "wheel":
            x, y, n = int(acts[i + 1]), int(acts[i + 2]), int(acts[i + 3]); ptr(x, y, 0)
            for _ in range(abs(n)):
                b = 16 if n > 0 else 8                   # ボタン 5 = 下へ、4 = 上へ
                ptr(x, y, b); time.sleep(0.05); ptr(x, y, 0); time.sleep(0.1)
            i += 4
        elif a == "key":
            k = acts[i + 1]; key(KEYS[k] if k in KEYS else ord(k)); i += 2
        elif a == "type":                                  # 文字列を打つ (大文字は Shift を押しながら)
            for ch in acts[i + 1]:
                if ch.isupper():
                    s.sendall(struct.pack(">BBxxI", 4, 1, 0xffe1)); key(ord(ch)); s.sendall(struct.pack(">BBxxI", 4, 0, 0xffe1))
                else:
                    key(ord(ch))
                time.sleep(0.08)
            i += 2
        elif a == "keyrep":
            k, n, dt = acts[i + 1], int(acts[i + 2]), float(acts[i + 3])
            for _ in range(n):
                key(KEYS[k] if k in KEYS else ord(k)); time.sleep(dt)
            i += 4
        elif a == "sleep":
            time.sleep(float(acts[i + 1])); i += 2
        else:
            sys.exit(f"unknown action {a}")
    if acts:
        time.sleep(2)
    # 32 bpp, little endian, 0x00RRGGBB
    s.sendall(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
    s.sendall(struct.pack(">BxHi", 2, 1, 0))            # SetEncodings: Raw
    s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))  # full update
    fb = bytearray(w * h * 4)
    got = 0
    while got < w * h:
        t = recv_exact(s, 1)[0]
        if t == 0:
            recv_exact(s, 1)
            nrect = struct.unpack(">H", recv_exact(s, 2))[0]
            for _ in range(nrect):
                x, y, rw, rh, enc = struct.unpack(">HHHHi", recv_exact(s, 12))
                if enc != 0:
                    sys.exit(f"unexpected encoding {enc}")
                data = recv_exact(s, rw * rh * 4)
                for r in range(rh):
                    o = ((y + r) * w + x) * 4
                    fb[o:o + rw * 4] = data[r * rw * 4:(r + 1) * rw * 4]
                got += rw * rh
        elif t == 1:                                     # colour map: pad, first colour, number of colours
            hdr = recv_exact(s, 5)
            recv_exact(s, struct.unpack(">H", hdr[3:5])[0] * 6)
        elif t == 2:                                     # bell
            pass
        elif t == 3:                                     # cut text
            recv_exact(s, 3)
            recv_exact(s, struct.unpack(">I", recv_exact(s, 4))[0])
        else:
            sys.exit(f"unexpected message {t}")
    rows = []
    for r in range(h):
        row = fb[r * w * 4:(r + 1) * w * 4]
        rgb = bytearray(w * 3)
        rgb[0::3] = row[2::4]
        rgb[1::3] = row[1::4]
        rgb[2::3] = row[0::4]
        rows.append(bytes(rgb))
    png(out, w, h, rows)
    print(f"{out} {w}x{h} ({name.strip()}, {ver.decode().strip()})")


if __name__ == "__main__":
    main()
