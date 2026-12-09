#!/system/bin/sh
# ColorOS x86 PC (2026-11-29): 設定の「デバイス情報」の「プロセッサー」に、PC の CPU の名前と CPU の数を出す
# (coloros_x86_pc.rc の post-fs-data から、起動のたびに実行する)。
#
# ColorOS の設定 (OplusDeviceInfoUtils.getCpuInfo) は、プロセッサーの名前を ro.product.cpuinfo で受け取り、
# /my_stock/etc/extension/config_processor_com.android.settings.xml (model_name → 表示する名前) で引く。
# 見つからないと、Qualcomm・MediaTek 以外では CPU の数だけを出すが、その文字は 1・2・4・8 個のものしか無く、
# ほかの数 (6・12・16 など) はすべて「シングルコア」になっていた (getNumCores)。
# そこで ro.product.cpuinfo を coloros_x86_cpu にし、元の一覧にその行 (名前は /proc/cpuinfo の model name と
# CPU の数) を足したものを /dev に作って、元のファイルに重ねる (bind mount。読み取り専用の my_stock は変えない)。
SRC=/my_stock/etc/extension/config_processor_com.android.settings.xml
OUT=/dev/cx_processor.xml
KEY=coloros_x86_cpu
[ -f "$SRC" ] || exit 0

model=$(grep -m1 '^model name' /proc/cpuinfo | sed 's/^[^:]*:[[:space:]]*//; s/[[:space:]][[:space:]]*/ /g; s/[[:space:]]*$//')
[ -n "$model" ] || model="x86-64"
n=$(grep -c '^processor' /proc/cpuinfo)
# XML の特別な文字を逃がす
m=$(echo "$model" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')
line="    <processor model_name=\"$KEY\" name_cn=\"$m ($n 核)\" name_en=\"$m ($n CPUs)\"/>"

# (先頭の説明のコメントの中にも同じ閉じタグの例があるので、行の頭にあるものだけ)
awk -v line="$line" '/^[[:space:]]*<\/settings_device_processor_config>/ { print line } { print }' "$SRC" > "$OUT" || exit 0
grep -q "model_name=\"$KEY\"" "$OUT" || { rm -f "$OUT"; exit 0; }
chmod 0644 "$OUT"
chcon u:object_r:system_file:s0 "$OUT" 2>/dev/null
setprop ro.product.cpuinfo "$KEY"
mount -o bind "$OUT" "$SRC" && log -t coloros_x86 "processor shown in Settings: $model ($n CPUs)"
exit 0
