#!/usr/bin/env python3
"""試験用の仮想 PC で、Android のマウスカーソルを画面の決まった位置へ動かしてクリックする (83_test_pc_vm.sh と一緒に使う)。
本物の PC と同じく相対移動の USB マウスなので、画面写真の差分でカーソルの位置を見つけながら近づける。

  cursor.py click <x> <y> [left|right]   (x, y) へ動かしてクリック
  cursor.py move <x> <y>                 (x, y) へ動かす
  cursor.py where                        いまのカーソルの位置
"""
import os
import struct
import sys
import time
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import qmp  # noqa: E402

Q = qmp.QMP()
TMP = "/tmp/cx_cursor_%d.ppm"


def shot(i):
    path = TMP % i
    Q.cmd("screendump", filename=path)
    data = open(path, "rb").read()
    # P6\n<w> <h>\n255\n
    parts = data.split(b"\n", 3)
    w, h = map(int, parts[1].split())
    return w, h, parts[3]


def rel(dx, dy):
    Q.cmd("input-send-event", events=[{"type": "rel", "data": {"axis": "x", "value": dx}},
                                      {"type": "rel", "data": {"axis": "y", "value": dy}}])


def locate():
    """カーソルを少し動かす前後の写真を比べて、変わった場所の中心をカーソルの位置とする"""
    w, h, a = shot(0)
    rel(0, 0)
    for d in ((12, 0), (-12, 0)):
        rel(*d)
        time.sleep(0.25)
        _, _, b = shot(1)
        xs, ys = [], []
        step = 3
        for y in range(0, h, 2):
            row = y * w * 3
            ra, rb = a[row:row + w * 3], b[row:row + w * 3]
            if ra == rb:
                continue
            for x in range(0, w, step):
                i = x * 3
                if ra[i:i + 3] != rb[i:i + 3]:
                    xs.append(x)
                    ys.append(y)
        if xs:
            # 変化した範囲には元の位置と新しい位置の両方が入る。新しい位置 (動かした向きの側) を取る
            x0, x1, y0 = min(xs), max(xs), min(ys)
            pos = (x1 - 10 if d[0] > 0 else x0 + 2, y0 + 2)
            return pos
        a = b
    return None


def goto(tx, ty):
    for _ in range(12):
        p = locate()
        if p is None:
            print("cursor not found")
            return None
        dx, dy = tx - p[0], ty - p[1]
        if abs(dx) <= 4 and abs(dy) <= 4:
            return p
        # ゆっくり動かす (加速が小さい速さ)。行き過ぎないように半分ずつ
        sx, sy = dx / 2, dy / 2
        n = max(1, int(max(abs(sx), abs(sy)) / 6))
        for _ in range(n):
            rel(int(round(sx / n)), int(round(sy / n)))
            time.sleep(0.03)
        time.sleep(0.2)
    return locate()


def click(button="left"):
    for down in (True, False):
        Q.cmd("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": button}}])
        time.sleep(0.08)


if __name__ == "__main__":
    op = sys.argv[1] if len(sys.argv) > 1 else "where"
    if op == "where":
        print(locate())
    elif op in ("move", "click"):
        p = goto(int(sys.argv[2]), int(sys.argv[3]))
        print("cursor at", p)
        if op == "click":
            click(sys.argv[4] if len(sys.argv) > 4 else "left")
