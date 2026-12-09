#!/usr/bin/env python3
"""一般の Linux ディストリビューション (Debian) のカーネル設定から、ドライバーの分だけを取り出して
Android の共通カーネル (gki_defconfig) に重ねる設定を作る (80_build_pc_kernel.sh が使う。2026-11-28)。

  distcfg.py <カーネルのソース> <gki の .config> <ディストリビューションの config> <出力>

ねらい: ふつうのノートパソコン・デスクトップの部品 (LAN・Wi-Fi・Bluetooth・音・タッチパッド・タッチ画面・
カメラ・センサー・ノートパソコンのホットキーや明るさ・電池・USB の機器・Hyper-V や VirtualBox の部品など) を、
一般の Linux と同じくらい広く入れる。
  - 対象はドライバーの Kconfig (drivers/・sound/・net/ の無線と Bluetooth など) で決まる項目だけ。カーネルの
    中心部分 (メモリ・スケジューラー・セキュリティ・ファイルシステム) は gki_defconfig のままにする
  - ディストリビューションで =m / =y の tristate はモジュール (=m) にする (カーネル本体は大きくしない)
  - bool (機能の切り替え・製造元ごとの一覧の表示) は、ドライバーの集まりのディレクトリでだけ =y を写す
  - gki で既に =y のもの、試験・デバッグ用のものは触らない
  - 画面のドライバー (drivers/gpu・drivers/video) は写さない: 読み込まれるとファームウェアの画面 (simpledrm) を
    取ってしまう。GPU は coloros_x86_gpu.sh が選んで読み込む
最後に coloros_pc.config を重ねるので、そちらに書いたものが優先される。
"""
import os
import re
import sys

INCLUDE = ("drivers/", "sound/", "net/bluetooth/", "net/wireless/", "net/mac80211/", "net/rfkill/", "net/nfc/")
EXCLUDE = (
    "drivers/gpu/", "drivers/video/", "drivers/android/", "drivers/accessibility/",
    "drivers/infiniband/", "drivers/isdn/", "drivers/staging/fbtft/",
    # AGP をモジュールにすると、DRM (画面の土台) まで「AGP || AGP=n」の決まりでモジュールに下がる
    "drivers/char/agp/",
    # Android の共通カーネルは、一部のファイルシステム用の関数 (override_creds・vfs_getattr など) をドライバーに使わせない
    # (名前空間 VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver)。それを使うもの: SCSI のターゲット (サーバー用)・
    # MTD/UBI (組み込み機器のフラッシュ)。nbd (ネットワークのブロックデバイス) は下の SKIP_SYMS
    "drivers/target/", "drivers/mtd/",
    # テレビのチューナー・リモコンの対応表 (数百個あり、PC の Android では使わない)
    "drivers/media/dvb-frontends/", "drivers/media/tuners/", "drivers/media/usb/dvb-usb/",
    "drivers/media/usb/dvb-usb-v2/", "drivers/media/rc/keymaps/",
)
# bool の =y を写してよいディレクトリ (ドライバーの集まり)。ここに無いもの (drivers/acpi・iommu・firmware・pci・
# tty・char・base など、動き方そのものを変えうる中心の部分) は tristate だけを写す
BOOL_OK = (
    "drivers/net/", "drivers/media/", "sound/", "drivers/input/", "drivers/hid/", "drivers/usb/",
    "drivers/bluetooth/", "net/bluetooth/", "net/wireless/", "net/mac80211/", "net/rfkill/", "net/nfc/",
    "drivers/nfc/", "drivers/platform/", "drivers/hwmon/", "drivers/power/", "drivers/leds/", "drivers/i2c/",
    "drivers/spi/", "drivers/gpio/", "drivers/pinctrl/", "drivers/mmc/", "drivers/scsi/", "drivers/ata/",
    "drivers/staging/", "drivers/misc/", "drivers/mfd/", "drivers/regulator/", "drivers/iio/", "drivers/rtc/",
    "drivers/ptp/", "drivers/phy/", "drivers/thunderbolt/", "drivers/hv/", "drivers/virt/", "drivers/memstick/",
    "drivers/ssb/", "drivers/bcma/", "drivers/soundwire/", "drivers/thermal/", "drivers/extcon/",
    "drivers/mailbox/", "drivers/dma/", "drivers/uio/", "drivers/w1/", "drivers/pps/", "drivers/firewire/",
    "drivers/hsi/", "drivers/counter/", "drivers/ntb/", "drivers/peci/", "drivers/greybus/",
)
SKIP_SYMS = {"BLK_DEV_NBD"}
SKIP = re.compile(r"DEBUG|TEST|KUNIT|SELFTEST|VERBOSE|FAULT_INJ|_TRACE$|TRACING")
SYM = re.compile(r"^\s*(?:menu)?config\s+(\w+)\s*$")
TYPE = re.compile(r"^\s+(bool|tristate|def_bool|def_tristate)\b")


def kconfig_types(src):
    types = {}
    for top in ("drivers", "sound", "net"):
        for root, _, files in os.walk(os.path.join(src, top)):
            for name in files:
                if not name.startswith("Kconfig"):
                    continue
                path = os.path.join(root, name)
                rel = os.path.relpath(root, src).replace(os.sep, "/") + "/"
                cur = None
                with open(path, encoding="utf-8", errors="replace") as f:
                    for line in f:
                        m = SYM.match(line)
                        if m:
                            cur = m.group(1)
                            continue
                        if cur:
                            t = TYPE.match(line)
                            if t:
                                kind = "tristate" if "tristate" in t.group(1) else "bool"
                                types.setdefault(cur, (kind, rel))
                                cur = None
                            elif not line.strip() or line.startswith(("if", "endif", "menu", "endmenu", "choice", "source", "comment")):
                                cur = None
    return types


def read_config(path):
    vals = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = re.match(r"^CONFIG_(\w+)=(.*)$", line.strip())
            if m:
                vals[m.group(1)] = m.group(2)
    return vals


def main():
    if len(sys.argv) != 5:
        print(__doc__)
        return 2
    src, gki_path, dist_path, out = sys.argv[1:]
    types = kconfig_types(src)
    gki = read_config(gki_path)
    dist = read_config(dist_path)
    lines, counts = [], {"m": 0, "y": 0}
    for sym in sorted(dist):
        v = dist[sym]
        if v not in ("y", "m") or sym not in types or SKIP.search(sym) or sym in SKIP_SYMS:
            continue
        kind, rel = types[sym]
        if not rel.startswith(INCLUDE) or rel.startswith(EXCLUDE):
            continue
        if gki.get(sym) == "y":
            continue
        if kind == "tristate":
            if gki.get(sym) == "m":
                continue
            lines.append(f"CONFIG_{sym}=m")
            counts["m"] += 1
        elif v == "y" and rel.startswith(BOOL_OK):
            lines.append(f"CONFIG_{sym}=y")
            counts["y"] += 1
    with open(out, "w", encoding="utf-8") as f:
        f.write("# distcfg.py が Debian の設定から作ったもの (手で直さない)\n")
        f.write("\n".join(lines) + "\n")
    print(f"  distcfg: {counts['m']} modules, {counts['y']} bool options (of {len(dist)} in the distribution config)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
