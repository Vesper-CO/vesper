package net.kdt.pojavlaunch;

/** The game's log: libpojavexec sends the JVM's stdout and stderr to the file begin() names (Amethyst-Android). */
public class Logger {
    public static native void appendToLog(String text);

    public static native void begin(String logFilePath);

    public interface eventLogListener {
        void onEventLogged(String text);
    }

    public static native void setLogListener(eventLogListener logListener);
}
