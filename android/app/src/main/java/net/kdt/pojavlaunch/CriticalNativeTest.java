package net.kdt.pojavlaunch;

import dalvik.annotation.optimization.CriticalNative;

/** libpojavexec checks with this whether @CriticalNative works, for its faster input calls (Amethyst-Android). */
public class CriticalNativeTest {
    @CriticalNative
    public static native void testCriticalNative(int arg0, int arg1);

    public static void invokeTest() {
        testCriticalNative(0, 0);
    }
}
