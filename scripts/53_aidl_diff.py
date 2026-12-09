#!/usr/bin/env python3
"""ColorOS と AOSP x86_64 の AIDL インターフェース (Java 側) を突き合わせる。

ColorOS の Java (system_server など) は、AOSP のネイティブのサービス (installd, vold, cameraserver ...) と
binder で話す。OPPO が AIDL を書き換えていると、
  - トランザクション番号 (TRANSACTION_xxx) がずれる  -> 別のメソッドが呼ばれる
  - 引数が増えている                                 -> "Parcel data not fully consumed" などで失敗する
ことになる。両方の framework jar の *$Stub (番号) と *$Stub$Proxy (引数) を比べて違いを出す。

結果: /root/coloros/x86build/aidl_diff.json と標準出力
使い方 (WSL 内): 先に 00_mount_images.sh でマウントしてから python3 -I 53_aidl_diff.py
  (72_build_colorosx86.sh が、aidl_diff.json が無いときに呼ぶ。2026-11-30 から AOSP x86_64 側はマウントしたイメージ
   mnt/x86_* を読む。それまでは手で展開した /root/coloros/x86)
"""
import glob
import json
import struct
import zipfile

M = "/root/coloros/mnt"
OUT = "/root/coloros/x86build/aidl_diff.json"


def uleb(b, i):
    r = s = 0
    while True:
        x = b[i]
        i += 1
        r |= (x & 0x7F) << s
        if x < 0x80:
            return r, i
        s += 7


def parse(d, want):
    """want(クラス名) が真のクラスについて {クラス: {"consts": {名前: 値}, "methods": {名前: [proto...]}}}"""
    u32 = lambda o: struct.unpack_from("<I", d, o)[0]
    u16 = lambda o: struct.unpack_from("<H", d, o)[0]
    so, to, po, fo, mo, cn, co = u32(0x3C), u32(0x44), u32(0x4C), u32(0x54), u32(0x5C), u32(0x60), u32(0x64)
    cache = {}

    def s(i):
        if i not in cache:
            _, p = uleb(d, u32(so + 4 * i))
            cache[i] = d[p:d.index(b"\0", p)].decode("utf-8", "replace")
        return cache[i]

    t = lambda i: s(u32(to + 4 * i))

    def proto(i):
        b = po + 12 * i
        poff = u32(b + 8)
        ps = [t(u16(poff + 4 + 2 * k)) for k in range(u32(poff))] if poff else []
        return "(" + "".join(ps) + ")" + t(u32(b + 4))

    out = {}
    for c in range(cn):
        b = co + 32 * c
        name = t(u32(b))
        if not want(name):
            continue
        info = {"consts": {}, "methods": {}}
        data, sv = u32(b + 24), u32(b + 28)
        if data:
            p = data
            nsf, p = uleb(d, p)
            nif, p = uleb(d, p)
            ndm, p = uleb(d, p)
            nvm, p = uleb(d, p)
            sfields, idx = [], 0
            for _ in range(nsf):
                diff, p = uleb(d, p)
                _, p = uleb(d, p)
                idx += diff
                sfields.append(s(u32(fo + 8 * idx + 4)))
            for _ in range(nif):
                _, p = uleb(d, p)
                _, p = uleb(d, p)
            for cnt in (ndm, nvm):
                idx = 0
                for _ in range(cnt):
                    diff, p = uleb(d, p)
                    _, p = uleb(d, p)
                    _, p = uleb(d, p)
                    idx += diff
                    mb = mo + 8 * idx
                    info["methods"].setdefault(s(u32(mb + 4)), []).append(proto(u16(mb + 2)))
            if sv:  # 静的フィールドの初期値 (encoded_array)
                n, q = uleb(d, sv)
                for k in range(n):
                    hdr = d[q]
                    q += 1
                    vt, va = hdr & 0x1F, hdr >> 5
                    if vt in (0x1E, 0x1F):  # null / boolean: 本体なし
                        val = None if vt == 0x1E else bool(va)
                    elif vt == 0x1C or vt == 0x1D:  # array / annotation: ここでは打ち切る
                        break
                    else:
                        raw = d[q:q + va + 1]
                        q += va + 1
                        val = int.from_bytes(raw, "little", signed=(vt in (0, 2, 4, 6)))
                        if vt == 0x04 and k < len(sfields):
                            pass
                    if k < len(sfields) and vt == 0x04:
                        info["consts"][sfields[k]] = val
        out[name] = info
    return out


def scan(jars):
    res = {}
    for j in jars:
        try:
            z = zipfile.ZipFile(j)
        except (zipfile.BadZipFile, OSError):
            continue
        for n in z.namelist():
            if n.startswith("classes") and n.endswith(".dex"):
                for k, v in parse(z.read(n), lambda c: c.endswith("$Stub;") or c.endswith("$Stub$Proxy;")).items():
                    res.setdefault(k, v)
    return res


aosp = scan(sorted(glob.glob(f"{M}/x86_system/system/framework/*.jar") + glob.glob(f"{M}/x86_system_ext/framework/*.jar")))
color = scan(sorted(glob.glob(f"{M}/system/system/framework/*.jar") + glob.glob(f"{M}/system_ext/framework/*.jar")))

report = {}
for stub in sorted(k for k in aosp if k.endswith("$Stub;") and k in color):
    iface = stub[1:-6].replace("/", ".")
    ca = {k[12:]: v for k, v in aosp[stub]["consts"].items() if k.startswith("TRANSACTION_")}
    cc = {k[12:]: v for k, v in color[stub]["consts"].items() if k.startswith("TRANSACTION_")}
    if not ca:
        continue
    moved = {m: (ca[m], cc.get(m)) for m in ca if cc.get(m) != ca[m]}
    added = sorted(m for m in cc if m not in ca)
    proxy = stub[:-1] + "$Proxy;"
    pa, pc = aosp.get(proxy, {}).get("methods", {}), color.get(proxy, {}).get("methods", {})
    params = {}
    for m in ca:
        if m in pa and m in pc and pa[m] != pc[m]:
            a, c = pa[m][0], pc[m][0]
            aa, cc2 = a[1:a.index(")")], c[1:c.index(")")]
            params[m] = {"aosp": a, "coloros": c, "appended": cc2.startswith(aa)}
    if moved or added or params:
        report[iface] = {"moved": moved, "added": added, "params": params,
                         "aosp_max": max(ca.values()), "coloros_max": max(cc.values()) if cc else 0,
                         "aosp_codes": ca, "coloros_codes": cc}

print(f"AIDL Stub (共通): {sum(1 for k in aosp if k.endswith('$Stub;') and k in color)}, 違いあり: {len(report)}")
for iface, r in report.items():
    print(f"\n{iface}: 番号ずれ {len(r['moved'])}, OPPO 追加 {len(r['added'])}, 引数違い {len(r['params'])} "
          f"(最大番号 AOSP {r['aosp_max']} / ColorOS {r['coloros_max']})")
    for m, (a, c) in list(r["moved"].items())[:6]:
        print(f"   ずれ  {m}: AOSP {a} -> ColorOS {c}")
    if r["added"]:
        print(f"   追加  {' '.join(r['added'][:10])}{' ...' if len(r['added']) > 10 else ''}")
    for m, p in list(r["params"].items())[:6]:
        print(f"   引数  {m}: {'末尾に追加' if p['appended'] else '途中が違う'}  {p['aosp']}  ->  {p['coloros']}")
json.dump(report, open(OUT, "w"), indent=1)
print(f"\n書き出し: {OUT}")
