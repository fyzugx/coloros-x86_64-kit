# ColorOS x86 PC: cxmouse が作る「絶対位置のマウス」(名前 ColorOS x86 Pointer) の設定 (scripts/pc/cxmouse.c。2026-11-28)。
# ポインター型にすると、道具がマウス (BTN_TOOL_MOUSE) の位置は、カーソル位置付きのマウスとして扱われる
# (Android がカーソルをその位置に置き、加速はかけない)。
touch.deviceType = pointer
# 座標は映っている画面の向きのまま届く。この PC 版 (横長の画面を回転 90 度で使う) では、Android の入力の向きも
# 映っている画面と同じなので、回さない
touch.orientationAware = 0
# 外付けではなく内蔵の入力として扱う (消えた画面は cxdisplay が点ける)
device.internal = 1
