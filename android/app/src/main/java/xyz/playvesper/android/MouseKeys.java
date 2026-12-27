package xyz.playvesper.android;

import android.util.SparseIntArray;
import android.view.InputDevice;
import android.view.KeyEvent;

/**
 * A real keyboard's keys for the game, in either engine: GameActivity, JavaGameActivity and the touch controls' window
 * (whichever has the focus) hand their key events here. While a text box has the focus the letters are left to
 * Controls, which types them; the rest (arrows, Escape, Control with a letter) are still keys. The mouse is in Controls.
 */
final class MouseKeys {
    private static final SparseIntArray KEYS = new SparseIntArray();
    private static final boolean[] held = new boolean[TouchLayout.Keys.COUNT];

    private MouseKeys() {}

    private static void put(int code, String name) {
        KEYS.put(code, TouchLayout.Keys.index(name));
    }

    static {
        for (int i = 0; i < 26; i++) put(KeyEvent.KEYCODE_A + i, "Key" + (char) ('A' + i));
        for (int i = 0; i < 10; i++) {
            put(KeyEvent.KEYCODE_0 + i, "Digit" + i);
            put(KeyEvent.KEYCODE_NUMPAD_0 + i, "Digit" + i);
        }
        for (int i = 0; i < 12; i++) put(KeyEvent.KEYCODE_F1 + i, "F" + (i + 1));
        put(KeyEvent.KEYCODE_SPACE, "Space");
        put(KeyEvent.KEYCODE_SHIFT_LEFT, "ShiftLeft");
        put(KeyEvent.KEYCODE_SHIFT_RIGHT, "ShiftLeft");
        put(KeyEvent.KEYCODE_CTRL_LEFT, "ControlLeft");
        put(KeyEvent.KEYCODE_CTRL_RIGHT, "ControlLeft");
        put(KeyEvent.KEYCODE_ALT_LEFT, "AltLeft");
        put(KeyEvent.KEYCODE_ALT_RIGHT, "AltLeft");
        put(KeyEvent.KEYCODE_TAB, "Tab");
        put(KeyEvent.KEYCODE_ESCAPE, "Escape");
        put(KeyEvent.KEYCODE_ENTER, "Enter");
        put(KeyEvent.KEYCODE_NUMPAD_ENTER, "Enter");
        put(KeyEvent.KEYCODE_DEL, "Backspace");
        put(KeyEvent.KEYCODE_FORWARD_DEL, "Delete");
        put(KeyEvent.KEYCODE_DPAD_UP, "ArrowUp");
        put(KeyEvent.KEYCODE_DPAD_DOWN, "ArrowDown");
        put(KeyEvent.KEYCODE_DPAD_LEFT, "ArrowLeft");
        put(KeyEvent.KEYCODE_DPAD_RIGHT, "ArrowRight");
        put(KeyEvent.KEYCODE_MINUS, "Minus");
        put(KeyEvent.KEYCODE_NUMPAD_SUBTRACT, "Minus");
        put(KeyEvent.KEYCODE_EQUALS, "Equal");
        put(KeyEvent.KEYCODE_LEFT_BRACKET, "BracketLeft");
        put(KeyEvent.KEYCODE_RIGHT_BRACKET, "BracketRight");
        put(KeyEvent.KEYCODE_SEMICOLON, "Semicolon");
        put(KeyEvent.KEYCODE_APOSTROPHE, "Quote");
        put(KeyEvent.KEYCODE_COMMA, "Comma");
        put(KeyEvent.KEYCODE_PERIOD, "Period");
        put(KeyEvent.KEYCODE_NUMPAD_DOT, "Period");
        put(KeyEvent.KEYCODE_SLASH, "Slash");
        put(KeyEvent.KEYCODE_NUMPAD_DIVIDE, "Slash");
        put(KeyEvent.KEYCODE_BACKSLASH, "Backslash");
        put(KeyEvent.KEYCODE_GRAVE, "Backquote");
        put(KeyEvent.KEYCODE_INSERT, "Insert");
        put(KeyEvent.KEYCODE_MOVE_HOME, "Home");
        put(KeyEvent.KEYCODE_MOVE_END, "End");
        put(KeyEvent.KEYCODE_PAGE_UP, "PageUp");
        put(KeyEvent.KEYCODE_PAGE_DOWN, "PageDown");
        put(KeyEvent.KEYCODE_CAPS_LOCK, "CapsLock");
    }

    /** A key event: true when it was the game's. */
    static boolean key(KeyEvent e) {
        GameInput input = Controls.input;
        if (input == null) return false;
        // A mouse's side button, which Android calls Back: not Escape.
        if (e.getKeyCode() == KeyEvent.KEYCODE_BACK && e.isFromSource(InputDevice.SOURCE_MOUSE)) return true;
        int key = KEYS.get(e.getKeyCode(), -1);
        if (key < 0) return false;
        if (e.getAction() == KeyEvent.ACTION_UP) {
            // Only what the game was told is down, whatever has the focus by now.
            if (!held[key]) return false;
            held[key] = false;
            input.key(key, false);
            return true;
        }
        if (e.getAction() != KeyEvent.ACTION_DOWN) return false;
        boolean typing = input.textFocused();
        if (held[key]) {
            // Still held: again in a text box (the caret, a list), nothing while playing. The key that opened the
            // text box types nothing in it.
            if (typing && !types(e)) {
                input.key(key, false);
                input.key(key, true);
            }
            return true;
        }
        if (typing && types(e) && !e.isCtrlPressed()) return false;
        // The Java engine's older versions don't say when a text box has the focus: a menu gets the character too,
        // as a keyboard on a computer sends both.
        boolean both = !typing && !input.captured() && input instanceof JavaInput && ((JavaInput) input).keyboardButton();
        int ch = both && !e.isCtrlPressed() && !e.isAltPressed() ? e.getUnicodeChar() : 0;
        if (ch > 32 && key == GameInput.K_SLASH) {
            if (ch != '/') { // JavaInput types the slash itself
                input.text(new String(Character.toChars(ch)));
                return true;
            }
            ch = 0;
        }
        held[key] = true;
        input.key(key, true);
        if (ch >= 32) input.text(new String(Character.toChars(ch)));
        return true;
    }

    /** Whether Controls types this key into a text box (its onKeyDown). */
    private static boolean types(KeyEvent e) {
        switch (e.getKeyCode()) {
            case KeyEvent.KEYCODE_DEL:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER:
            case KeyEvent.KEYCODE_TAB:
            case KeyEvent.KEYCODE_ESCAPE:
                return true;
            default:
                return e.getUnicodeChar() > 0;
        }
    }

    /** Lets go of everything (the game went to the background with a key down). */
    static void rest() {
        GameInput input = Controls.input;
        for (int i = 0; i < held.length; i++) {
            if (!held[i]) continue;
            held[i] = false;
            if (input != null) input.key(i, false);
        }
    }
}
