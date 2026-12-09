#!/usr/bin/env python3
"""QEMU の試験用の仮想 PC を外から操作する (83_test_pc_vm.sh と一緒に使う)。

  qmp.py shot <out.png>          画面の写真 (PNG)
  qmp.py key <key> [<key>...]    キーを押す (QEMU の qcode。例: ret, esc, down, 1, shift-y, ctrl-alt-delete)
  qmp.py type <文字列>           英数字の文字列を打つ (\\n は Enter)
  qmp.py mouse <dx> <dy>         マウスを動かす (相対)
  qmp.py click [left|right|middle]
  qmp.py wheel <n>               ホイール (正で下)
  qmp.py serial <コマンド>       シリアルポートの Android のシェルでコマンドを実行して、出力を表示する
  qmp.py hmp <コマンド>          QEMU のモニターのコマンド
"""
import json
import os
import socket
import struct
import sys
import time
import zlib

VM = os.environ.get("CX_VM", "/root/coloros/pc/vm")


class QMP:
    def __init__(self, path=os.path.join(VM, "qmp.sock")):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(path)
        self.f = self.s.makefile("rwb")
        self._read()
        self.cmd("qmp_capabilities")

    def _read(self):
        while True:
            line = self.f.readline()
            if not line:
                raise EOFError("QMP closed")
            msg = json.loads(line)
            if "event" not in msg:
                return msg

    def cmd(self, name, **args):
        req = {"execute": name}
        if args:
            req["arguments"] = args
        self.f.write((json.dumps(req) + "\n").encode())
        self.f.flush()
        r = self._read()
        if "error" in r:
            raise RuntimeError(r["error"])
        return r.get("return")


def ppm_to_png(ppm, png):
    data = open(ppm, "rb").read()
    fields, pos = [], 0
    while len(fields) < 4:              # P6 <幅> <高さ> <最大値>
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        end = pos
        while not data[end:end + 1].isspace():
            end += 1
        fields.append(data[pos:end])
        pos = end
    pos += 1
    w, h = int(fields[1]), int(fields[2])
    raw = b"".join(b"\0" + data[pos + y * w * 3:pos + (y + 1) * w * 3] for y in range(h))

    def chunk(t, d):
        c = t + d
        return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)
    open(png, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                          + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))
    return w, h


CHARS = {" ": "spc", "\n": "ret", "-": "minus", "=": "equal", ".": "dot", ",": "comma", "/": "slash",
         ";": "semicolon", "'": "apostrophe", "`": "grave_accent", "[": "bracket_left", "]": "bracket_right", "\\": "backslash"}
SHIFTED = {"_": "minus", "+": "equal", ":": "semicolon", '"': "apostrophe", "?": "slash", "!": "1", "@": "2",
           "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", ">": "dot", "<": "comma",
           "|": "backslash", "~": "grave_accent", "{": "bracket_left", "}": "bracket_right"}


def keys_for(spec):
    return [{"type": "qcode", "data": k} for k in spec.split("-")] if spec != "minus" else [{"type": "qcode", "data": "minus"}]


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    op, args = sys.argv[1], sys.argv[2:]
    if op == "serial":
        return serial(" ".join(args))
    q = QMP()
    if op == "shot":
        ppm = args[0] + ".ppm"
        q.cmd("screendump", filename=ppm)
        w, h = ppm_to_png(ppm, args[0])
        os.remove(ppm)
        print(f"{args[0]} {w}x{h}")
    elif op == "key":
        for k in args:
            q.cmd("send-key", keys=keys_for(k))
            time.sleep(0.15)
    elif op == "type":
        text = " ".join(args).replace("\\n", "\n")
        for c in text:
            if c in SHIFTED:
                ks = [{"type": "qcode", "data": "shift"}, {"type": "qcode", "data": SHIFTED[c]}]
            elif c.isupper():
                ks = [{"type": "qcode", "data": "shift"}, {"type": "qcode", "data": c.lower()}]
            else:
                ks = [{"type": "qcode", "data": CHARS.get(c, c)}]
            q.cmd("send-key", keys=ks)
            time.sleep(0.08)
    elif op == "mouse":
        q.cmd("input-send-event", events=[{"type": "rel", "data": {"axis": "x", "value": int(args[0])}},
                                          {"type": "rel", "data": {"axis": "y", "value": int(args[1])}}])
    elif op == "click":
        b = args[0] if args else "left"
        for down in (True, False):
            q.cmd("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": b}}])
            time.sleep(0.08)
    elif op == "wheel":
        n = int(args[0])
        b = "wheel-down" if n > 0 else "wheel-up"
        for _ in range(abs(n)):
            for down in (True, False):
                q.cmd("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": b}}])
            time.sleep(0.05)
    elif op == "hmp":
        print(q.cmd("human-monitor-command", **{"command-line": " ".join(args)}))
    else:
        print(__doc__)
        return 2
    return 0


def serial(command, timeout=float(os.environ.get("CX_TIMEOUT", "20"))):
    """シリアルのシェルにコマンドを送り、終わりの印が出るまでの出力を返す"""
    s = socket.socket(socket.AF_UNIX)
    s.connect(os.path.join(VM, "serial.sock"))
    s.settimeout(0.5)
    mark = f"__CX_DONE_{int(time.time() * 1000)}__"
    s.sendall(f"\n{command}; echo {mark}\n".encode())
    buf, end = b"", time.time() + timeout
    while time.time() < end:
        try:
            d = s.recv(65536)
            if not d:
                break
            buf += d
            text = buf.decode("utf-8", "replace")
            if text.count(mark) >= 2:     # 打ったコマンドのこだまと、実際の出力
                break
        except socket.timeout:
            pass
    text = buf.decode("utf-8", "replace").replace("\r", "")
    parts = text.split(mark)
    out = parts[1] if len(parts) >= 3 else text
    print(out.strip("\n"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
