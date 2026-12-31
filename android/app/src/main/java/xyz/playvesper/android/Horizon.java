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
    /** Whether holding the screen uses the item in hand (eat, drink, block, draw a bow) rather than breaks. */
    static native boolean holdUses();

    static native boolean captured();

    /** Where the player put the hotbar: left, top and width, fractions of the screen (width 0: the game's place). */
    static native void hotbarPlace(float left, float top, float width);

    /** Whether Key Binds waits for a key. */
    static native boolean keyWanted();

    static native boolean textFocused();

    static native boolean textArea(double[] out);

    /** Voice chat's state (GameInput.VOICE_*). */
    static native int voiceState();

    /** The microphone: 1 allowed, 2 not allowed, 0 not known. */
    static native void voiceMic(int answer);

    static native void voiceTalk(boolean on);

    static native void voiceMenu();

    /**
     * A game controller's state (Gamepad): buttons as Horizon's Button bits, sticks with right and up positive
     * (-1 to 1), triggers 0 to 1. Horizon reads it as its hardware pad.
     */
    static native void pad(int buttons, float lx, float ly, float rx, float ry, float lt, float rt);

    /** A controller connected (family: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo) or disconnected. */
    static native void padConnected(boolean connected, int family);
}
