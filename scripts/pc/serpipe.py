#!/usr/bin/env python3
"""VMware の仮想マシンのシリアル (名前付きパイプ) につないで、調査用の起動のシェルにコマンドを送り、出力を集める (試験用)。

  serpipe.py <pipe> <out.log> <待つ秒> [コマンド...]
    .vmx に serial0.fileType = "pipe"、serial0.fileName = "\\\\.\\pipe\\<名前>"、serial0.pipe.endPoint = "server" を入れておく。
    つないでからコマンドを 1 つずつ送り (間に 2 秒)、最後のコマンドのあと <待つ秒> だけ出力を集めて終わる。
    出力 (カーネルのログを含む) は <out.log> に足していく。Windows の Python で動かす。
"""
import sys
import threading
import time


def main():
    pipe, out, wait = sys.argv[1], sys.argv[2], float(sys.argv[3])
    if not pipe.startswith("\\\\"):
        pipe = "\\\\.\\pipe\\" + pipe.lstrip("\\.").replace("pipe\\", "")   # 名前だけでもよい (Git Bash は \\ を 1 つにする)
    cmds = sys.argv[4:]
    f = None
    for _ in range(60):
        try:
            f = open(pipe, "r+b", buffering=0)
            break
        except OSError:
            time.sleep(1)
    if f is None:
        sys.exit("cannot open " + pipe)
    log = open(out, "ab")
    stop = False

    def reader():
        while not stop:
            try:
                b = f.read(4096)
            except OSError:
                break
            if not b:
                time.sleep(0.05)
                continue
            log.write(b)
            log.flush()

    t = threading.Thread(target=reader, daemon=True)
    t.start()
    time.sleep(1)
    for c in cmds:
        f.write(c.encode() + b"\n")
        time.sleep(2)
    time.sleep(wait)
    stop = True
    log.close()
    print("done")


if __name__ == "__main__":
    main()
