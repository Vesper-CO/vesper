package xyz.playvesper.android;

/** What the touch controls (Controls) send to the game and ask it, for either engine. Called on the UI thread. */
interface GameInput {
    // The same order as Horizon's KEYS (vesper-horizon-android/lib.rs); the rest of them (27 to 77: the other
    // letters, 0, F keys, arrows, Alt and punctuation, for custom buttons) by name in TouchLayout.Keys.
    int K_W = 0, K_A = 1, K_S = 2, K_D = 3, K_SPACE = 4, K_SHIFT = 5, K_CTRL = 6, K_E = 7, K_Q = 8,
            K_ESCAPE = 9, K_1 = 10, K_ENTER = 19, K_T = 20, K_F5 = 21, K_SLASH = 22, K_F3 = 23, K_TAB = 24,
            K_BACKSPACE = 25, K_C = 26;
    int LEFT = 0, RIGHT = 1, MIDDLE = 2;

    void key(int key, boolean pressed);

    void mouseButton(int button, boolean pressed);

    void look(double dx, double dy);

    void pointer(double x, double y);

    void scroll(float lines);

    void text(String text);

    void overlayFocus(boolean focused);

    /** What the crosshair is on: 0 nothing (or not known), 1 a block, 2 an entity. */
    int target();

    /** Whether holding the screen uses the item in hand (false: it breaks, or not known). */
    boolean holdUses();

    boolean captured();

    /** Whether the game can draw its hotbar elsewhere (hotbarPlace): Horizon can, Mojang's game can't. */
    default boolean movesHotbar() { return false; }

    /** The hotbar's left, top and width as fractions of the screen; a width of 0: where the game puts it. */
    default void hotbarPlace(float left, float top, float width) {}

    /** Whether the game's Key Binds screen waits for a key (false: it doesn't, or not known). */
    default boolean keyWanted() { return false; }

    boolean textFocused();

    boolean textArea(double[] out);

    // ---------- voice chat (Horizon's; ios/horizon/vesper-voice, phone.rs) ----------

    /** The server has voice chat; the microphone is on; it wants the microphone; its menu has a text box focused. */
    int VOICE_HERE = 1, VOICE_TALK = 2, VOICE_MIC = 4, VOICE_TYPING = 8;

    default int voiceState() { return 0; }

    /** The microphone: 1 allowed, 2 not allowed, 0 not known. */
    default void voiceMic(int answer) {}

    default void voiceTalk(boolean on) {}

    default void voiceMenu() {}

    /** Horizon, through libvesper_horizon (loaded only when this is used). */
    final class Rust implements GameInput {
        public void key(int key, boolean pressed) { Horizon.key(key, pressed); }
        public void mouseButton(int button, boolean pressed) { Horizon.mouseButton(button, pressed); }
        public void look(double dx, double dy) { Horizon.look(dx, dy); }
        public void pointer(double x, double y) { Horizon.pointer(x, y); }
        public void scroll(float lines) { Horizon.scroll(lines); }
        public void text(String text) { Horizon.text(text); }
        public void overlayFocus(boolean focused) { Horizon.overlayFocus(focused); }
        public int target() { return Horizon.target(); }
        public boolean holdUses() { return Horizon.holdUses(); }
        public boolean captured() { return Horizon.captured(); }
        public boolean movesHotbar() { return true; }
        public void hotbarPlace(float left, float top, float width) { Horizon.hotbarPlace(left, top, width); }
        public boolean keyWanted() { return Horizon.keyWanted(); }
        public boolean textFocused() { return Horizon.textFocused(); }
        public boolean textArea(double[] out) { return Horizon.textArea(out); }
        public int voiceState() { return Horizon.voiceState(); }
        public void voiceMic(int answer) { Horizon.voiceMic(answer); }
        public void voiceTalk(boolean on) { Horizon.voiceTalk(on); }
        public void voiceMenu() { Horizon.voiceMenu(); }
    }
}
