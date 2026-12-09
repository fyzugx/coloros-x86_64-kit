#!/usr/bin/env python3
"""Android の画面のメモリを確保する部品 (minigbm) に、実機の GPU のドライバー名を教える (81_build_pc_images.sh が使う)。

minigbm は、名前を知っている DRM ドライバーにしかメモリを確保しない。仮想端末 (Cuttlefish) の minigbm は
virtio_gpu と「ふつうのメモリを渡すだけ」(dumb) のドライバー (udl・vkms・nouveau など) しか知らないので、
使われない dumb のドライバー名を、同じ長さに収まる実機の GPU の名前に書き換える:
    synaptics -> i915 (Intel)   sun4i-drm -> amdgpu (AMD)   komeda -> xe (Intel の新しい GPU)
    marvell -> vmwgfx (VMware・VirtualBox の仮想 GPU。dumb buffer はカーネルが RGBA の面にする。2026-11-28)
GPU の上では、メモリは線形 (タイル状に並べない) の dumb buffer として確保され、Mesa の Vulkan ドライバーが描き、
画面の合成 (drm_hwcomposer) がそのまま画面に出す。nouveau (NVIDIA) は元から dumb の一覧にある。

VMware (vmwgfx) では dumb buffer の大きさを切り上げない (2026-11-28、CODE_PATCHES):
    minigbm は dumb buffer の幅と高さを 64 画素の倍数に切り上げて確保する (80x80 のアイコンなら 128x128)。vmwgfx は
    dumb buffer を「その大きさの面」としてホストの GPU に渡すので、Mesa の svga がそのバッファーを読むと、切り上げた
    面全体を 0〜1 の座標で読むことになり、画像が縮んで左上に寄る (アイコンが 6 割ほどに縮む・通知のアイコンが崩れる)。
    minigbm には「32 ビットの幅で、切り上げずに作る」道 (BO_QUIRK_DUMB32BPP。virtio-gpu の 2D 用) があるので、
    バックエンドの名前が vmwgfx のときだけその道に入るようにする: 使われない「Mock Backend」の初期化関数の場所に
    小さな関数を置き (バックエンドの名前の先頭 4 文字が "vmwg" なら quirks = 1)、dumb buffer を作る 2 か所の入口を
    そこへ向ける。ほかの GPU (amdgpu・i915 など) は今までどおり切り上げる (Mesa の Vulkan ドライバーが行の揃えを要る)。
    バイト列は Android 16 Cuttlefish の libminigbm_gralloc.so (vendor と gralloc の APEX の中で同じもの) のもの

  patch_minigbm.py lib <libminigbm_gralloc.so>
      vendor の lib64 にあるもの (各プロセスの mapper が使う) をその場で書き換える
  patch_minigbm.py apex <in.apex> <out.apex> <work> <avbtool> <payload_key.pem> <cert.x509.pem> <key.pk8> <signapk.jar> <lib64>
      APEX (確保のサービスが使う) の中身を書き換え、ハッシュツリー (AVB) と APEX の署名を作り直す。
      中身のファイルシステム (ext4) はライブラリを圧縮せずに持ち、ext4 はファイルの中身の検査値を持たないので、
      同じ長さのバイトの置き換えで済む (見つかる数が 1 つでなければ止まる)
"""
import os
import re
import subprocess
import sys
import zipfile

RENAMES = [(b"synaptics", b"i915"), (b"sun4i-drm", b"amdgpu"), (b"komeda", b"xe"), (b"marvell", b"vmwgfx")]

# drv_create の最初の命令 (目印。下の小さな関数の直後にある)
_DRV_CREATE = "554889e54157415653504189febf01000000be88000000"
CODE_PATCHES = [
    (
        # 0x8030: Mock Backend の初期化 (xor eax,eax; ret) と隙間・0x8040 の drv_preload (ret) とその後の隙間。
        # 0x8040 の ret は残し、前後の 31 バイトに次を置く:
        #   mov (%rdi),%rax / mov 0x8(%rax),%rax / mov (%rax),%rax   bo->drv->backend->name
        #   xor %r9d,%r9d / jmp +2 (drv_preload を飛び越す)
        #   cmpl $"vmwg",(%rax) / sete %r9b                          vmwgfx なら quirks = BO_QUIRK_DUMB32BPP (1)
        #   jmp drv_dumb_bo_create_ex@plt (0x12e60)
        "dumb buffer: no 64-pixel rounding on vmwgfx (helper at Mock Backend init)",
        "31c0c3" + "cc" * 13 + "c3" + "cc" * 15 + _DRV_CREATE,
        "488b07" "488b4008" "488b00" "4531c9" "eb02" "cc" "c3" "8138766d7767" "410f94c1" "e910ae0000" + _DRV_CREATE,
    ),
    (
        # 0xa0f0 drv_dumb_bo_create: xor %r9d,%r9d; jmp drv_dumb_bo_create_ex@plt -> jmp 0x8030
        "dumb buffer: drv_dumb_bo_create -> helper",
        "e854910000" "cccccccc" "4531c9e9688d0000",
        "e854910000" "cccccccc" "e93bdfffff" "cccccc",
    ),
    (
        # 0xaad6 (dumb の bo_create_with_modifiers の最後): 同じく 0x8030 へ
        "dumb buffer: bo_create_with_modifiers -> helper",
        "b8eaffffffc3" "4531c9e982830000" "cccc",
        "b8eaffffffc3" "e955d5ffff" "cccccc" "cccc",
    ),
]


def patch_code(out, what):
    """CODE_PATCHES を当てる (当て済みなら何もしない)。out は bytearray"""
    for desc, old, new in CODE_PATCHES:
        old, new = bytes.fromhex(old), bytes.fromhex(new)
        assert len(old) == len(new), desc
        if bytes(out).count(new) == 1:
            print(f"  {what}: {desc}: already patched")
            continue
        hits = [m.start() for m in re.finditer(re.escape(old), bytes(out))]
        if len(hits) != 1:
            sys.exit(f"{what}: {desc}: the original bytes were found {len(hits)} times (expected 1)")
        out[hits[0]:hits[0] + len(old)] = new
        print(f"  {what}: {desc}")


def patch_bytes(data, what):
    out = bytearray(data)
    for old, new in RENAMES:
        # 単独の文字列 (前後が NUL) だけを置き換える。backend_synaptics のようなシンボル名は触らない
        pat = b"\x00" + old + b"\x00"
        repl = b"\x00" + new + b"\x00" * (len(old) - len(new) + 1)
        if bytes(out).count(repl) == 1 and bytes(out).count(pat) == 0:
            print(f"  {what}: {old.decode()} -> {new.decode()}: already")
            continue
        hits = [m.start() for m in re.finditer(re.escape(pat), bytes(out))]
        if len(hits) != 1:
            sys.exit(f"{what}: '{old.decode()}' found {len(hits)} times (expected 1)")
        out[hits[0]:hits[0] + len(pat)] = repl
        print(f"  {what}: {old.decode()} -> {new.decode()}")
    patch_code(out, what)
    return bytes(out)


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def patch_lib(path):
    data = open(path, "rb").read()
    new = patch_bytes(data, os.path.basename(path))   # 当て済みの部分は飛ばす
    if new != data:
        open(path, "wb").write(new)


def patch_apex(src, dst, work, avbtool, key, cert, pk8, signapk, lib64, patcher=None):
    """patcher: 中身 (bytes) を受け取って書き換えたものを返す関数 (既定は GPU の名前の置き換え。patch_health.py も使う)"""
    patcher = patcher or patch_bytes
    os.makedirs(work, exist_ok=True)
    z = zipfile.ZipFile(src)
    payload = os.path.join(work, "apex_payload.img")
    open(payload, "wb").write(z.read("apex_payload.img"))
    size = os.path.getsize(payload)
    info = run(avbtool, "info_image", "--image", payload)
    salt = re.search(r"Salt:\s+([0-9a-f]+)", info).group(1)
    algo = re.search(r"Algorithm:\s+(\S+)", info).group(1)
    props = re.findall(r"Prop: (\S+) -> '([^']*)'", info)
    pname = re.search(r"Partition Name:[ \t]*(\S*)", info).group(1)  # 空のことがある (同じ行だけを見る)
    # ハッシュツリーを外して中身を書き換え、同じ設定で付け直す (鍵だけ自前の試験用の鍵)
    run(avbtool, "erase_footer", "--image", payload)
    open(payload, "r+b").write(patcher(open(payload, "rb").read(), "apex payload"))
    # avbtool は署名の置き場所を多めに見積もるので、元の大きさより 128 KiB 大きくする (zip の中なので問題ない)
    cmd = [avbtool, "add_hashtree_footer", "--image", payload, "--partition_size", str(size + 128 * 1024),
           "--partition_name", pname, "--hash_algorithm", "sha256", "--salt", salt,
           "--algorithm", algo, "--key", key, "--do_not_generate_fec"]
    for k, v in props:
        cmd += ["--prop", f"{k}:{v}"]
    run(*cmd)
    pubkey = os.path.join(work, "apex_pubkey")
    run(avbtool, "extract_public_key", "--key", key, "--output", pubkey)
    # 新しい zip (中身の書き換えで古い署名は無効になるので META-INF は捨て、署名し直す)
    unsigned = os.path.join(work, "unsigned.apex")
    with zipfile.ZipFile(unsigned, "w") as out:
        for item in z.infolist():
            if item.filename.startswith("META-INF/"):
                continue
            if item.filename == "apex_payload.img":
                out.write(payload, "apex_payload.img", compress_type=zipfile.ZIP_STORED)
            elif item.filename == "apex_pubkey":
                out.write(pubkey, "apex_pubkey", compress_type=zipfile.ZIP_STORED)
            else:
                out.writestr(item, z.read(item.filename), compress_type=item.compress_type)
    subprocess.run(["java", f"-Djava.library.path={lib64}", "-jar", signapk, "-a", "4096", "--align-file-size",
                    cert, pk8, unsigned, dst], check=True)
    print(f"  {os.path.basename(dst)}: payload re-signed ({algo}, salt kept), container re-signed")


if __name__ == "__main__":
    if sys.argv[1] == "lib":
        patch_lib(sys.argv[2])
    elif sys.argv[1] == "apex":
        patch_apex(*sys.argv[2:11])
    else:
        sys.exit(__doc__)
