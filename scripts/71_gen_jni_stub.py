#!/usr/bin/env python3
"""native_diff.json (52_native_diff.py の結果) から libcolorosx86.so 用の表とアセンブリを作る。

  cx_table.h    : OPPO 独自 native メソッドの表 (クラスごとにまとめる)
  cx_thunks.S   : メソッドごとの 16 バイトの入口 + Java_* の別名 (名前で探されたとき用)
  stub_libs.txt : 同じライブラリを置く OPPO 独自ライブラリ名 (System.loadLibrary の名前)

使い方 (WSL 内): python3 -I 71_gen_jni_stub.py /root/coloros/x86build/native_diff.json <出力ディレクトリ>
"""
import json
import os
import re
import sys

src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
data = json.load(open(src))

# 戻り値の型 -> 空実装の種類 (0: 0/false/null, 1..8: 空のプリミティブ配列 ZBCSIJFD, 9: 空の String[],
#   10: 0 でないダミーのハンドル, 11: 何もしない解放関数のアドレス)
RET = {f"[{c}": i + 1 for i, c in enumerate("ZBCSIJFD")}
RET["[Ljava/lang/String;"] = 9
# long を返す native のうち、ネイティブオブジェクトを作るもの (OPPO だけのクラスに限る) はダミーのハンドルを返す。
# 0 を返すと Java 側の NativeAllocationRegistry が "nativePtr is null" で例外を投げる。
# AOSP にもあるクラス (RenderEffect など) のハンドルは本物の libhwui などに渡るので、ダミーは使わない
CREATE = re.compile(r"(?i)^(native_?|n_?)?(create|new|init|setup|open|alloc|construct|make|scene_?init|register|listen"
                    r"|add_?sink|wrap|set_?handler|set_?observer|get_?native|get_?frame_?(en|de)cryptor|get_?track"
                    r"|get_?dtmf)")
FINALIZER = re.compile(r"(?i)(finali[sz]er|destructor|free_?func)")
aosp_classes = set(data.get("aosp_classes", []))


def ret_kind(cls, name, sig):
    r = sig[sig.index(")") + 1:]
    if r == "J":
        if FINALIZER.search(name):
            return 11
        if cls not in aosp_classes and CREATE.search(name):
            return 10
        return 0
    return RET.get(r, 0)

entries = sorted({(c, n, s) for c, n, s, _ in data["oppo_only"]})
classes = sorted({c for c, _, _ in entries})
cidx = {c: i for i, c in enumerate(classes)}
entries.sort(key=lambda e: (cidx[e[0]], e[1], e[2]))
# クラスが入っていた ColorOS の jar / apk ("/services.jar" など)。同じ名前のクラスをアプリが自分で持っていることがある
# (Play ストアの org.brotli.wrapper、Google Play 開発者サービスの ukey2、androidx.graphics.path)。
# libcolorosx86 は、ブート以外のクラスローダーではこの jar / apk から読み込まれたクラスにだけ空実装を登録する
sources = {}
for c, _, _, j in data["oppo_only"]:
    sources.setdefault(c, set()).add("/" + os.path.basename(j))


def cstr(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def jni_name(desc):
    """'Lcom/a/B$C;' -> 'com/a/B$C' (FindClass 用)"""
    return desc[1:-1] if desc.startswith("L") and desc.endswith(";") else desc


def mangle(s):
    """JNI の短い名前の符号化 (JNI 仕様 "Resolving Native Method Names")"""
    o = []
    for ch in s:
        if ch == "/":
            o.append("_")
        elif ch == "_":
            o.append("_1")
        elif ch == ";":
            o.append("_2")
        elif ch == "[":
            o.append("_3")
        elif ch.isascii() and ch.isalnum():
            o.append(ch)
        else:
            o.append("_0%04x" % ord(ch))
    return "".join(o)


first = []
for i, (c, _, _) in enumerate(entries):
    while len(first) <= cidx[c]:
        first.append(i)
while len(first) <= len(classes):
    first.append(len(entries))

with open(f"{out}/cx_table.h", "w") as f:
    f.write("/* 71_gen_jni_stub.py が生成 */\n")
    f.write(f"#define CX_NCLASSES {len(classes)}\n#define CX_NMETHODS {len(entries)}\n")
    f.write("struct cx_native { uint16_t cls; uint8_t ret; const char* name; const char* sig; };\n")
    f.write("static const char* const cx_classes[CX_NCLASSES] = {\n")
    f.write("".join(f"  {cstr(jni_name(c))},\n" for c in classes))
    f.write("};\n/* そのクラスが入っていた jar / apk (\"|\" 区切り) */\nstatic const char* const cx_class_src[CX_NCLASSES] = {\n")
    f.write("".join(f"  {cstr('|'.join(sorted(sources[c])))},\n" for c in classes))
    f.write("};\nstatic const uint16_t cx_first[CX_NCLASSES + 1] = {")
    f.write(", ".join(str(x) for x in first))
    f.write("};\nstatic const struct cx_native cx_natives[CX_NMETHODS] = {\n")
    for c, n, s in entries:
        f.write(f"  {{{cidx[c]}, {ret_kind(c, n, s)}, {cstr(n)}, {cstr(s)}}},\n")
    f.write("};\n")

seen = set()
with open(f"{out}/cx_thunks.S", "w") as f:
    f.write("/* 71_gen_jni_stub.py が生成 */\n\t.text\n\t.p2align 4\n")
    f.write("\t.globl cx_thunks\n\t.hidden cx_thunks\n\t.type cx_thunks,@function\ncx_thunks:\n")
    for i in range(len(entries)):
        f.write(f"\t.p2align 4\ncx_t{i}:\n\tmovl ${i}, %r11d\n\tjmp cx_stub_dispatch\n")
    f.write("\t.size cx_thunks, .-cx_thunks\n\n")
    f.write("""\t.p2align 4
\t.globl cx_stub_dispatch
\t.hidden cx_stub_dispatch
\t.type cx_stub_dispatch,@function
cx_stub_dispatch:
\tpushq %rbp
\tmovq %rsp, %rbp
\tandq $-16, %rsp
\tmovq %rdi, %rsi
\tmovl %r11d, %edi
\tcall cx_stub_hit
\tpxor %xmm0, %xmm0
\tleave
\tret
\t.size cx_stub_dispatch, .-cx_stub_dispatch

\t.p2align 4
\t.globl cx_zero
\t.hidden cx_zero
\t.type cx_zero,@function
cx_zero:
\txorl %eax, %eax
\tpxor %xmm0, %xmm0
\tret
\t.size cx_zero, .-cx_zero

""")
    for i, (c, n, s) in enumerate(entries):
        sym = "Java_" + mangle(jni_name(c)) + "_" + mangle(n)
        if sym in seen:
            continue
        seen.add(sym)
        f.write(f"\t.globl {sym}\n\t.type {sym},@function\n\t.set {sym}, cx_t{i}\n")
    f.write('\n\t.section .note.GNU-stack,"",@progbits\n')

# ---- AIDL の番号の読み替え表 (サーバーが AOSP のネイティブで、OPPO が番号をずらしたもの; 53_aidl_diff.py の結果)
REMAP = ["android.os.IInstalld", "android.os.IVold", "android.os.IUpdateEngine"]
aidl_path = os.path.join(os.path.dirname(src), "aidl_diff.json")
# 無いと読み替えの無い表ができ、ColorOS の Java から installd・vold などを呼ぶと別のメソッドになるので、止める
if not os.path.exists(aidl_path):
    sys.exit(f"{aidl_path} が無い (53_aidl_diff.py で作る)")
aidl = json.load(open(aidl_path))
with open(f"{out}/cx_table.h", "a") as f:
    f.write("\n/* AIDL: ColorOS の番号 -> AOSP の番号 (0 = OPPO だけのメソッド) */\n")
    f.write("struct cx_remap { const char* desc; int32_t n; const int32_t* map; const char* const* names; };\n")
    rows = []
    for k, iface in enumerate(r for r in REMAP if r in aidl):
        a, c = aidl[iface]["aosp_codes"], aidl[iface]["coloros_codes"]
        n = max(c.values())
        m, names = [0] * (n + 1), ['""'] * (n + 1)
        for meth, code in c.items():
            m[code] = a.get(meth, 0)
            names[code] = cstr(meth)
        f.write(f"static const int32_t cx_remap_map{k}[] = {{{', '.join(map(str, m))}}};\n")
        f.write(f"static const char* const cx_remap_names{k}[] = {{{', '.join(names)}}};\n")
        rows.append(f"  {{{cstr(iface)}, {n}, cx_remap_map{k}, cx_remap_names{k}}},\n")
    f.write(f"#define CX_NREMAPS {len(rows)}\nstatic const struct cx_remap cx_remaps[CX_NREMAPS + 1] = {{\n")
    f.write("".join(rows) + "  {0, 0, 0, 0}\n};\n")
print(f"AIDL remap: {[r for r in REMAP if r in aidl]}")

libs = sorted({n for names in data["loadlibrary"].values() for n in names} - {"colorosx86"})
with open(f"{out}/stub_libs.txt", "w") as f:
    f.write("\n".join(libs) + "\n")
print(f"classes {len(classes)}, methods {len(entries)}, Java_ symbols {len(seen)}, stub libs {len(libs)}")
