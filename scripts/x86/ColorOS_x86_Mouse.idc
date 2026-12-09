# ColorOS on x86: coloros_x86_mouse が作る「絶対位置のマウス」(名前 ColorOS x86 Mouse) の設定。
# ポインター型にすると、道具がマウス (BTN_TOOL_MOUSE) の位置は、カーソル位置付きのマウスとして扱われる
# (Android がカーソルをその位置に置き、加速はかけない)。
touch.deviceType = pointer
# 座標はパネル本来の向きで届く (coloros_x86_mouse が直す) ので、画面の回転に合わせて回してもらう
touch.orientationAware = 1
# 外付けではなく内蔵の入力として扱う
device.internal = 1
