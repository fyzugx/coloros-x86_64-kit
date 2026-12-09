#!/usr/bin/env python3
"""ColorOS の起動アニメーション (my_product/media/bootanimation/bootanimation.zip) を AOSP の bootanimation が
読める形にする。

  - desc.txt の先頭行: OPPO 独自の "g 幅 高さ x y fps" -> AOSP の "幅 高さ fps"
  - 画像: 画面の幅 (既定 720) に合わせて縮小 (AOSP は拡大縮小せず中央に描くので、1440 幅のままだと左右が切れる)
  - zip は無圧縮 (STORED) で書く (bootanimation の決まり)
  - 回す角度 (反時計回り、90 の倍数) を指定すると、画像を回して幅と高さを入れ替える。横長の画面をタブレットとして
    使うとき (縦長のパネルを 270 度回して取り付けたことにする。coloros_x86_formfactor.rc) は、起動アニメーションの間は
    回転 0 のままなので、映像が反時計回りに 90 度倒れる。あらかじめ時計回りに 90 度 (= 反時計回りに 270 度) 回しておくと
    正しい向きで出る

使い方 (WSL 内): python3 -I convert_bootanim.py <入力 zip> <出力 zip> [画面の幅] [回す角度]
"""
import io
import sys
import zipfile

from PIL import Image

src, dst = sys.argv[1], sys.argv[2]
screen_w = int(sys.argv[3]) if len(sys.argv) > 3 else 720
rotate = int(sys.argv[4]) % 360 if len(sys.argv) > 4 else 0
if rotate % 90:
    sys.exit("回す角度は 90 の倍数")
ROT = {90: Image.Transpose.ROTATE_90, 180: Image.Transpose.ROTATE_180, 270: Image.Transpose.ROTATE_270}
zin = zipfile.ZipFile(src)
desc = zin.read("desc.txt").decode("utf-8", "replace").splitlines()
out_lines, w, h, fps, scale = [], 0, 0, 30, 1.0
for line in desc:
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    f = s.split()
    if not w:
        if f[0] == "g":  # g W H X Y FPS
            w, h, fps = int(f[1]), int(f[2]), int(f[5])
        else:            # W H FPS [...]
            w, h, fps = int(f[0]), int(f[1]), int(f[2])
        scale = min(1.0, screen_w / w)
        ow, oh = int(w * scale), int(h * scale)
        if rotate in (90, 270):
            ow, oh = oh, ow
        out_lines.append(f"{ow} {oh} {fps}")
        continue
    out_lines.append(s)
print(f"desc: {w}x{h}@{fps} -> {out_lines[0]} (scale {scale:.3f}, rotate {rotate}), parts: {len(out_lines) - 1}")

zout = zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_STORED)
# 日時は元の desc.txt のものにする (作り直しても同じ zip になるように。指定しないと今の日時が入る)
zi = zipfile.ZipInfo("desc.txt", date_time=zin.getinfo("desc.txt").date_time)
zi.compress_type = zipfile.ZIP_STORED
zout.writestr(zi, "\n".join(out_lines) + "\n")
n = 0
for info in zin.infolist():
    if info.filename == "desc.txt":
        continue
    data = zin.read(info.filename)
    if info.filename.lower().endswith(".png") and (scale < 1.0 or rotate):
        im = Image.open(io.BytesIO(data))
        if scale < 1.0:
            im = im.resize((max(1, int(im.width * scale)), max(1, int(im.height * scale))), Image.LANCZOS)
        if rotate:
            im = im.transpose(ROT[rotate])
        buf = io.BytesIO()
        im.save(buf, "PNG", optimize=False)
        data = buf.getvalue()
        n += 1
    zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
    zi.compress_type = zipfile.ZIP_STORED
    zout.writestr(zi, data)
zout.close()
print(f"wrote {dst} ({n} frames scaled)")
