package xyz.playvesper.android;

/**
 * libvesper_horizon.so (android/horizon/vesper-horizon-android): Horizon, Minecraft: Java Edition in Rust.
 * Only the game's process (GameActivity) loads it. The controls' calls are made on the UI thread; the
 * library queues them for the game's event loop.
 */
final class Horizon {
    static {
        System.loadLibrary("vesper_horizon");
    }

    private Horizon() {}

    // The same order as KEYS in vesper-horizon-android/lib.rs.
    static final int K_W = 0, K_A = 1, K_S = 2, K_D = 3, K_SPACE = 4, K_SHIFT = 5, K_CTRL = 6, K_E = 7, K_Q = 8,
            K_ESCAPE = 9, K_1 = 10, K_ENTER = 19, K_T = 20, K_F5 = 21, K_SLASH = 22, K_F3 = 23, K_TAB = 24,
            K_BACKSPACE = 25, K_C = 26;

    static final int LEFT = 0, RIGHT = 1;

    /** Before the game activity starts: arguments (no program name), NAME=value environment, the log file. */
    static native void prepare(String[] args, String[] env, String log);

    static native void key(int key, boolean pressed);

    static native void mouseButton(int button, boolean pressed);

    static native void look(double dx, double dy);

    static native void pointer(double x, double y);

    static native void scroll(float lines);

    static native void text(String text);

    /** The controls' window takes the focus for the keyboard (the game then keeps its own), or gives it back. */
    static native void overlayFocus(boolean focused);

    /** What the crosshair is on: 0 nothing, 1 a block, 2 an entity. */
    static native int target();

    static native boolean captured();

    static native boolean textFocused();

    static native boolean textArea(double[] out);
}
