#!/usr/bin/env python3
"""電池の HAL (仮想端末の com.google.cf.health) を、ノートパソコンの本物の電池を使うように直す (2026-11-28)。

仮想端末の電池の HAL (android.hardware.health-service.cuttlefish) は、AOSP の共通部分 (libhealth_aidl の Health。
/sys/class/power_supply の電池と AC アダプターを読む) を使ったうえで、仮想端末用の上書き (UpdateHealthInfo と
いくつかの getter) で、いつも「電池あり・充電中・85%・AC アダプターにつながっている」にしてしまう。
PC では:
  - 本物の電池がある (共通部分が batteryPresent を立てた) ときは、上書きをせずに本物の値を使う
    (UpdateHealthInfo の入口に「batteryPresent なら何もせずに戻る」を足す。関数の前の詰め物 (int3) 10 バイトに置き、
    関数表 (vtable) のその場所を指すように変える)
  - 電池の無いデスクトップでは、これまでどおり仮想の電池にするが、85% の充電中ではなく 100% の満充電にする
    (AC アダプターにつながっているまま。充電中の 85% だと ColorOS が「充電制限を 80% に設定」を出したりする)
  - 残量・充電の状態を個別に聞く getter (BatteryManager.getIntProperty が使う) は、仮想端末の固定値のまま (残量 85 -> 100・
    充電中 -> 満充電に変える)。最初の版 (2026-11-28) は共通部分 (本物の値。電池が無ければ「対応していない」) に戻したが、
    電池の無い PC では ColorOS の電池の部品がそれを残量ほぼ 0 と見て、起動の数分後に「超省エネモード」(使えるアプリが
    電話・メッセージ・時計だけ) に入ってしまった。ノートパソコンでも、Android の電池の表示と電池の残量の警告は上の
    本物の値 (HealthInfo) で動く

  patch_health.py <in.apex> <out.apex> <work> <avbtool> <payload_key.pem> <cert.x509.pem> <key.pk8> <signapk.jar> <lib64>
中身 (ext4 の APEX) のバイト列を、決まった並びが 1 か所だけ見つかったときに同じ長さで置き換える
(ビルドの違う HAL では見つからないので止まる)。APEX の署名し直しは patch_minigbm.py と同じ。
"""
import importlib.util
import os
import struct
import sys

Q = lambda *v: struct.pack("<%dQ" % len(v), *v)  # noqa: E731
I = lambda *v: struct.pack("<%dI" % len(v), *v)  # noqa: E731

# 仮想端末の HAL (Android 16 の com.google.cf.health) のアドレス (ファイル上の位置と同じ)
#   0x3a570 UpdateHealthInfo (仮想端末の固定値を書く。関数の前 0x3a566.. は int3 の詰め物)
#   0x3a660 getCapacity・0x3a690 getChargeStatus (仮想端末の固定値を返す getter)
FUNC_HEAD = bytes.fromhex("0f280579e0fcff0f280d12e1fcff")  # movaps 2 つ (固定値の読み込み)
PATCHES = [
    ("UpdateHealthInfo: return early when a real battery is present",
     b"\xcc" * 10 + FUNC_HEAD,
     bytes.fromhex("807e1400"      # cmpb $0x0, 0x14(%rsi)   ; health_info->batteryPresent
                   "7404"          # je   0x3a570            ; 電池が無ければ、これまでどおり仮想の値を書く
                   "c3")           # ret                     ; 電池があれば本物の値のまま
     + b"\xcc" * 3 + FUNC_HEAD),
    ("vtable: UpdateHealthInfo -> the check above",
     Q(0x43510, 0x3a570), Q(0x43510, 0x3a566)),
    # 個別の getter の固定値: getCapacity (0x3a660。movl $85,(%rdx)) と getChargeStatus (0x3a690。movl $2 (CHARGING),(%rdx))
    ("getter getCapacity: 85 -> 100",
     bytes.fromhex("4889fbc70255000000"), bytes.fromhex("4889fbc70264000000")),
    ("getter getChargeStatus: CHARGING -> FULL",
     bytes.fromhex("4889fbc70202000000"), bytes.fromhex("4889fbc70205000000")),
    # 電池の無い PC の仮想の電池: (最大の充電電流, 電圧, 状態 CHARGING=2 -> FULL=5, 健康 GOOD=2)・(残量 85 -> 100, ...)
    ("no battery: status CHARGING -> FULL",
     I(500000, 5000000, 2, 2), I(500000, 5000000, 5, 2)),
    ("no battery: level 85 -> 100",
     I(85, 3600, 250, 400000), I(100, 3600, 250, 400000)),
]


def patch(data, what):
    out = bytearray(data)
    for desc, old, new in PATCHES:
        assert len(old) == len(new)
        hits, i = [], out.find(old)
        while i >= 0:
            hits.append(i)
            i = out.find(old, i + 1)
        if len(hits) != 1:
            if out.count(new) == 1:
                print(f"  {what}: already: {desc}")
                continue
            sys.exit(f"{what}: {desc}: pattern found {len(hits)} times (expected 1)")
        out[hits[0]:hits[0] + len(old)] = new
        print(f"  {what}: {desc}")
    return bytes(out)


def main():
    if len(sys.argv) != 10:
        sys.exit(__doc__)
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("patch_minigbm", os.path.join(here, "patch_minigbm.py"))
    pm = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pm)
    pm.patch_apex(*sys.argv[1:10], patcher=patch)


if __name__ == "__main__":
    main()
