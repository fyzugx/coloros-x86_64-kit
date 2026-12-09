package org.coloros_x86.linux;

import android.util.SparseIntArray;
import android.view.KeyEvent;

/** Android のキー -> X の keysym (VNC で送る値)。文字のキーは、Shift などを効かせた文字 (Ctrl・Alt は抜く) をそのまま送る */
final class Keys {
    private Keys() {
    }

    private static final SparseIntArray MAP = new SparseIntArray();

    static {
        int[][] t = {
            {KeyEvent.KEYCODE_ENTER, 0xff0d}, {KeyEvent.KEYCODE_NUMPAD_ENTER, 0xff8d},
            {KeyEvent.KEYCODE_DEL, 0xff08}, {KeyEvent.KEYCODE_FORWARD_DEL, 0xffff},
            {KeyEvent.KEYCODE_TAB, 0xff09}, {KeyEvent.KEYCODE_ESCAPE, 0xff1b}, {KeyEvent.KEYCODE_SPACE, 0x0020},
            {KeyEvent.KEYCODE_DPAD_LEFT, 0xff51}, {KeyEvent.KEYCODE_DPAD_UP, 0xff52},
            {KeyEvent.KEYCODE_DPAD_RIGHT, 0xff53}, {KeyEvent.KEYCODE_DPAD_DOWN, 0xff54},
            {KeyEvent.KEYCODE_MOVE_HOME, 0xff50}, {KeyEvent.KEYCODE_MOVE_END, 0xff57},
            {KeyEvent.KEYCODE_PAGE_UP, 0xff55}, {KeyEvent.KEYCODE_PAGE_DOWN, 0xff56},
            {KeyEvent.KEYCODE_INSERT, 0xff63}, {KeyEvent.KEYCODE_SYSRQ, 0xff61}, {KeyEvent.KEYCODE_BREAK, 0xff13},
            {KeyEvent.KEYCODE_SCROLL_LOCK, 0xff14}, {KeyEvent.KEYCODE_NUM_LOCK, 0xff7f}, {KeyEvent.KEYCODE_CAPS_LOCK, 0xffe5},
            {KeyEvent.KEYCODE_MENU, 0xff67},
            {KeyEvent.KEYCODE_SHIFT_LEFT, 0xffe1}, {KeyEvent.KEYCODE_SHIFT_RIGHT, 0xffe2},
            {KeyEvent.KEYCODE_CTRL_LEFT, 0xffe3}, {KeyEvent.KEYCODE_CTRL_RIGHT, 0xffe4},
            {KeyEvent.KEYCODE_ALT_LEFT, 0xffe9}, {KeyEvent.KEYCODE_ALT_RIGHT, 0xffea},
            {KeyEvent.KEYCODE_META_LEFT, 0xffeb}, {KeyEvent.KEYCODE_META_RIGHT, 0xffec},
            // 日本語のキーボード (fcitx5 + Mozc の切り替えに使う)
            {KeyEvent.KEYCODE_ZENKAKU_HANKAKU, 0xff2a}, {KeyEvent.KEYCODE_EISU, 0xff30},
            {KeyEvent.KEYCODE_MUHENKAN, 0xff22}, {KeyEvent.KEYCODE_HENKAN, 0xff23},
            {KeyEvent.KEYCODE_KATAKANA_HIRAGANA, 0xff27}, {KeyEvent.KEYCODE_KANA, 0xff2d},
            // テンキー
            {KeyEvent.KEYCODE_NUMPAD_DIVIDE, 0xffaf}, {KeyEvent.KEYCODE_NUMPAD_MULTIPLY, 0xffaa},
            {KeyEvent.KEYCODE_NUMPAD_SUBTRACT, 0xffad}, {KeyEvent.KEYCODE_NUMPAD_ADD, 0xffab},
            {KeyEvent.KEYCODE_NUMPAD_DOT, 0xffae}, {KeyEvent.KEYCODE_NUMPAD_COMMA, 0xffac},
            {KeyEvent.KEYCODE_NUMPAD_EQUALS, 0xffbd},
        };
        for (int[] p : t) MAP.put(p[0], p[1]);
        for (int i = 0; i < 12; i++) MAP.put(KeyEvent.KEYCODE_F1 + i, 0xffbe + i);
        for (int i = 0; i < 10; i++) MAP.put(KeyEvent.KEYCODE_NUMPAD_0 + i, 0xffb0 + i);
    }

    static int keysym(int code, KeyEvent e) {
        int s = MAP.get(code, 0);
        if (s != 0) return s;
        int meta = e.getMetaState() & ~(KeyEvent.META_CTRL_MASK | KeyEvent.META_ALT_MASK | KeyEvent.META_META_MASK);
        int ch = e.getUnicodeChar(meta);
        if (ch == 0 || (ch & KeyCharacterMapCombining) != 0) return 0;
        // Latin-1 はそのまま、それ以外は Unicode の keysym (0x01000000 + コードポイント)
        return ch < 0x100 ? ch : 0x01000000 | ch;
    }

    private static final int KeyCharacterMapCombining = 0x80000000;
}
