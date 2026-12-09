#!/usr/bin/env python3
"""ColorOS の Java フレームワークを AOSP x86_64 のネイティブ部分の上で動かすための突き合わせ。

  A. AOSP x86_64 の jar にある native メソッドのうち、ColorOS の同じクラスに無いもの
     (AOSP のネイティブライブラリが登録に失敗する = zygote / system_server が abort する候補)
  B. ColorOS の jar にある native メソッドのうち、AOSP x86_64 に無いもの
     (OPPO 独自 = x86_64 には実装が無いので、空実装 (0 / null を返す) を登録する)
  C. ColorOS の Java が名前で読み込む OPPO 独自ライブラリ (System.loadLibrary の候補)

結果: /root/coloros/x86build/native_diff.json (71_gen_jni_stub.py が読む)
使い方 (WSL 内): python3 -I /root/coloros/native_diff.py   (先に 00_mount_images.sh でイメージをマウントしておく)
"""
import glob
import json
import os
import struct
import zipfile
from collections import defaultdict

M = "/root/coloros/mnt"
OUT = "/root/coloros/x86build"
ACC_NATIVE = 0x100

AOSP_JARS = sorted(glob.glob(f"{M}/x86_system/system/framework/*.jar")
                   + glob.glob(f"{M}/x86_system_ext/framework/*.jar")
                   + glob.glob(f"{M}/x86_product/framework/*.jar"))
COLOR_JARS = sorted(glob.glob(f"{M}/system/system/framework/*.jar")
                    + glob.glob(f"{M}/system_ext/framework/*.jar")
                    + glob.glob(f"{M}/product/framework/*.jar")
                    + glob.glob(f"{M}/my_*/framework/*.jar"))
COLOR_APKS = [p for p in (f"{M}/system_ext/priv-app/SystemUI/SystemUI.apk",
                          f"{M}/system_ext/priv-app/OplusLauncher/OplusLauncher.apk",
                          f"{M}/system_ext/app/SystemUIPlugin/SystemUIPlugin.apk") if os.path.exists(p)]


def uleb(b, i):
    r = s = 0
    while True:
        x = b[i]
        i += 1
        r |= (x & 0x7F) << s
        if x < 0x80:
            return r, i
        s += 7


def parse_dex(d):
    """DEX のクラスごとのメソッド {クラス: {(名前, 型): native か}} と文字列定数の集合を返す。"""
    if d[:4] != b"dex\n":
        return {}, set()
    u32 = lambda o: struct.unpack_from("<I", d, o)[0]
    u16 = lambda o: struct.unpack_from("<H", d, o)[0]
    str_n, str_o = u32(0x38), u32(0x3C)
    typ_o, pro_o, met_o = u32(0x44), u32(0x4C), u32(0x5C)
    cls_n, cls_o = u32(0x60), u32(0x64)
    cache = {}

    def string(i):
        if i not in cache:
            _, p = uleb(d, u32(str_o + 4 * i))
            cache[i] = d[p:d.index(b"\0", p)].decode("utf-8", "replace")
        return cache[i]

    def typ(i):
        return string(u32(typ_o + 4 * i))

    def proto(i):
        b = pro_o + 12 * i
        poff = u32(b + 8)
        params = "".join(typ(u16(poff + 4 + 2 * k)) for k in range(u32(poff))) if poff else ""
        return f"({params}){typ(u32(b + 4))}"

    classes = {}
    for c in range(cls_n):
        b = cls_o + 32 * c
        cname = typ(u32(b))
        data = u32(b + 24)
        meths = {}
        if data:
            p = data
            sf, p = uleb(d, p)
            inf, p = uleb(d, p)
            dm, p = uleb(d, p)
            vm, p = uleb(d, p)
            for _ in range(sf + inf):
                _, p = uleb(d, p)
                _, p = uleb(d, p)
            for count in (dm, vm):
                idx = 0
                for _ in range(count):
                    diff, p = uleb(d, p)
                    flags, p = uleb(d, p)
                    _, p = uleb(d, p)
                    idx += diff
                    mb = met_o + 8 * idx
                    meths[(string(u32(mb + 4)), proto(u16(mb + 2)))] = bool(flags & ACC_NATIVE)
        classes.setdefault(cname, {}).update(meths)
    strings = set()
    for i in range(str_n):
        _, p = uleb(d, u32(str_o + 4 * i))
        e = d.index(b"\0", p)
        if 2 <= e - p <= 80:
            strings.add(d[p:e].decode("utf-8", "replace"))
    return classes, strings


def scan(paths):
    """{クラス: {(名前, 型): native か}}, {クラス: 入っていた jar}, {jar: 文字列定数}"""
    allc, owner, strs = {}, {}, {}
    for path in paths:
        s = set()
        try:
            with zipfile.ZipFile(path) as z:
                for n in sorted(z.namelist()):
                    if n.startswith("classes") and n.endswith(".dex"):
                        c, st = parse_dex(z.read(n))
                        s |= st
                        for k, v in c.items():
                            if k not in allc:     # 先に見つかった定義を使う (クラスパスの順)
                                allc[k] = v
                                owner[k] = os.path.relpath(path, "/root/coloros")
        except (zipfile.BadZipFile, OSError) as e:
            print(f"  skip {path}: {e}")
        strs[path] = s
    return allc, owner, strs


print("== AOSP x86_64 jars:", len(AOSP_JARS), "/ ColorOS jars:", len(COLOR_JARS), "/ apks:", len(COLOR_APKS))
aosp, aosp_owner, _ = scan(AOSP_JARS)
color, color_owner, color_strs = scan(COLOR_JARS + COLOR_APKS)

# A. AOSP の native が ColorOS 側で欠けている
missing = []
for cls, meths in aosp.items():
    for (name, sig), nat in meths.items():
        if not nat:
            continue
        cm = color.get(cls)
        if cm is None:
            missing.append([cls, name, sig, "class_missing", aosp_owner[cls]])
        elif (name, sig) not in cm:
            missing.append([cls, name, sig, "method_missing", aosp_owner[cls]])
        elif not cm[(name, sig)]:
            missing.append([cls, name, sig, "not_native", aosp_owner[cls]])
print(f"\n== A. AOSP x86_64 の native で ColorOS に無いもの: {len(missing)}")
by_kind = defaultdict(int)
for m in missing:
    by_kind[m[3]] += 1
print("  ", dict(by_kind))
for m in sorted(missing)[:80]:
    print("   ", m[3], m[0] + "->" + m[1] + m[2], f"({m[4]})")

# B. ColorOS だけにある native
oppo = []
for cls, meths in color.items():
    for (name, sig), nat in meths.items():
        if nat and not aosp.get(cls, {}).get((name, sig)):
            oppo.append([cls, name, sig, color_owner[cls]])
oppo.sort()
print(f"\n== B. ColorOS だけにある native: {len(oppo)} (クラス {len({o[0] for o in oppo})})")
per_jar = defaultdict(int)
for o in oppo:
    per_jar[o[3]] += 1
for j, n in sorted(per_jar.items(), key=lambda x: -x[1]):
    print(f"   {n:5d}  {j}")
in_aosp_cls = sorted({o[0] for o in oppo if o[0] in aosp})
print(f"  うち AOSP にもあるクラスへの追加: {len(in_aosp_cls)} クラス:", " ".join(c[1:-1].split('/')[-1] for c in in_aosp_cls))

# C. Java から名前で読み込む OPPO 独自ライブラリ
def libnames(dirs):
    out = set()
    for d in dirs:
        for d2 in glob.glob(d):
            out |= {f[3:-3] for f in os.listdir(d2) if f.startswith("lib") and f.endswith(".so")}
    return out


color_libs = libnames([f"{M}/system/system/lib64", f"{M}/system_ext/lib64", f"{M}/product/lib64",
                       f"{M}/my_*/lib64", f"{M}/vendor/lib64", f"{M}/odm/lib64"])
aosp_libs = libnames([f"{M}/x86_system/system/lib64", f"{M}/x86_system_ext/lib64", f"{M}/x86_product/lib64",
                      f"{M}/x86_vendor/lib64"])
only = color_libs - aosp_libs
loads = {}
print("\n== C. ColorOS の Java が名前で参照する OPPO 独自ライブラリ")
for path, s in color_strs.items():
    hit = sorted({x for x in s if x in only} | {x[3:-3] for x in s if x.startswith("lib") and x.endswith(".so") and x[3:-3] in only})
    if hit:
        loads[os.path.relpath(path, "/root/coloros")] = hit
        print(f"   {os.path.relpath(path, M)}: {' '.join(hit)}")

# APK の中身 (dex が残っているか / ネイティブライブラリの ABI)
print("\n== APK の中身")
for apk in COLOR_APKS:
    with zipfile.ZipFile(apk) as z:
        names = z.namelist()
    dex = [n for n in names if n.startswith("classes") and n.endswith(".dex")]
    libs = sorted({n.split("/")[1] for n in names if n.startswith("lib/") and n.count("/") >= 2})
    d = os.path.dirname(apk)
    print(f"   {os.path.basename(apk)}: dex {len(dex)}, apk 内 lib ABI {libs}, 横の lib/: {sorted(os.listdir(d + '/lib')) if os.path.isdir(d + '/lib') else '-'}")

os.makedirs(OUT, exist_ok=True)
with open(f"{OUT}/native_diff.json", "w") as f:
    json.dump({"missing_in_coloros": missing, "oppo_only": oppo, "loadlibrary": loads,
               "aosp_classes": in_aosp_cls}, f, indent=0)
print(f"\n書き出し: {OUT}/native_diff.json")
