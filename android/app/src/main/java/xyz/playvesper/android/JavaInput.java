package xyz.playvesper.android;

import org.lwjgl.glfw.CallbackBridge;

/**
 * The touch controls driving the Java engine: keys and the mouse through CallbackBridge, to the game's GLFW
 * (libpojavexec) or, from 26.3-snapshot-4, its SDL3 window.
 */
final class JavaInput implements GameInput {
    // GLFW's key codes for GameInput's keys, in its order.
    private static final int[] GLFW = TouchLayout.Keys.glfwByIndex();
    private static final int MOD_SHIFT = 1, MOD_CONTROL = 2;

    /** Game pixels per pixel of the game's view (the game may draw at a lower resolution than the screen). */
    volatile float scale = 1;
    private int mods;
    // Chat (T or /) opened: the keyboard until the game takes the mouse back.
    private volatile boolean typing;
    private volatile long typingSince;

    @Override
    public void key(int key, boolean pressed) {
        if (key < 0 || key >= GLFW.length) return;
        int code = GLFW[key];
        int bit = key == K_SHIFT ? MOD_SHIFT : key == K_CTRL ? MOD_CONTROL : 0;
        if (bit != 0) mods = pressed ? mods | bit : mods & ~bit;
        CallbackBridge.sendKey(code, mods, pressed);
        if (CallbackBridge.sdlEnabled) return;
        if (pressed && (key == K_T || key == K_SLASH) && CallbackBridge.isGrabbing()) wantKeyboard(true);
        if (pressed && key == K_SLASH) CallbackBridge.sendChar('/', mods);
        if (pressed && (key == K_ESCAPE || key == K_ENTER)) typing = false;
    }

    @Override
    public void mouseButton(int button, boolean pressed) {
        CallbackBridge.sendMouseButton(button, pressed); // GLFW's numbers are the same
    }

    @Override
    public void look(double dx, double dy) {
        CallbackBridge.sendCursorPos(CallbackBridge.mouseX + (float) dx, CallbackBridge.mouseY + (float) dy);
    }

    @Override
    public void pointer(double x, double y) {
        CallbackBridge.sendCursorPos((float) x * scale, (float) y * scale);
    }

    @Override
    public void scroll(float lines) {
        CallbackBridge.sendScroll(0, lines);
    }

    @Override
    public void text(String text) {
        for (int i = 0; i < text.length(); i++) {
            char ch = text.charAt(i);
            if (ch == '\n') {
                key(K_ENTER, true);
                key(K_ENTER, false);
            } else {
                CallbackBridge.sendChar(ch, mods);
            }
        }
    }

    @Override
    public void overlayFocus(boolean focused) {
    }

    @Override
    public int target() {
        return 0;
    }

    @Override
    public boolean holdUses() {
        return false;
    }

    @Override
    public boolean captured() {
        boolean grabbed = CallbackBridge.isGrabbing();
        return grabbed;
    }

    @Override
    public boolean textFocused() {
        // SDL says when a text field has the focus (and when it's done).
        if (CallbackBridge.sdlEnabled) return CallbackBridge.sdlTextInput() && !CallbackBridge.isGrabbing();
        // Back in the game (a moment after chat opened, which the game takes a frame or two to show): done typing.
        if (CallbackBridge.isGrabbing()) {
            if (System.currentTimeMillis() - typingSince > 1000) typing = false;
            return false;
        }
        return typing;
    }

    @Override
    public boolean textArea(double[] out) {
        // Only SDL says where the box is, and only when the game sets it; in the screen's pixels here.
        int[] a = CallbackBridge.sdlTextArea;
        if (!CallbackBridge.sdlEnabled || a[2] <= 0 && a[3] <= 0 || scale <= 0) return false;
        for (int i = 0; i < 4; i++) out[i] = a[i] / scale;
        return true;
    }

    /** Whether the controls need a keyboard button: GLFW doesn't say when a text field has the focus, SDL does. */
    boolean keyboardButton() {
        return !CallbackBridge.sdlEnabled;
    }

    /** The keyboard for a text field in a menu (the game doesn't say when one has the focus). */
    void wantKeyboard(boolean on) {
        typing = on;
        typingSince = System.currentTimeMillis();
    }
}
