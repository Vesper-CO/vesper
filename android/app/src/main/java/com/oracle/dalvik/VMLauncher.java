package com.oracle.dalvik;

/** Starts the bundled Java in this process (Amethyst-Android's jre_launcher.c, libpojavexec). */
public final class VMLauncher {
    private VMLauncher() {
    }

    public static native int launchJVM(String[] args);
}
