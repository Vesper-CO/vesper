package net.kdt.pojavlaunch;

import android.content.Context;

/** libpojavexec calls this when the game's JVM exits (Amethyst-Android's name). Vesper's game ends with it. */
public class ExitActivity {
    public static volatile Listener listener;

    public interface Listener {
        void onExit(int code, boolean isSignal);
    }

    public static void showExitMessage(Context ctx, int code, boolean isSignal) {
        Listener l = listener;
        if (l != null) l.onExit(code, isSignal);
    }
}
