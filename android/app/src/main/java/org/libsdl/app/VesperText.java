package org.libsdl.app;

/** Vesper's own: text from Vesper's keyboard into SDL, as SDL's own text box would send it (SDLInputConnection is package-private). */
public final class VesperText {
    private VesperText() {}

    public static void commit(String text) {
        SDLInputConnection.nativeCommitText(text, 1);
    }
}
