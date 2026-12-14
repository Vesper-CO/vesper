package org.lwjgl.glfw;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.util.DisplayMetrics;

import dalvik.annotation.optimization.CriticalNative;

/**
 * Android's side of the game's GLFW (Amethyst-Android's CallbackBridge, LGPL-3.0; the names are fixed by
 * libpojavexec and Amethyst's GLFW for Android, which registers the natives below and calls the methods marked
 * "from the game"). Vesper's touch controls (JavaInput) send input through it.
 */
public final class CallbackBridge {
    public static final int CLIPBOARD_COPY = 2000, CLIPBOARD_PASTE = 2001, CLIPBOARD_OPEN = 2002;

    public static volatile int windowWidth, windowHeight, physicalWidth, physicalHeight;
    public static float mouseX, mouseY;
    private static volatile boolean grabbing;
    public static volatile Context context;
    public static volatile Runnable grabChanged;

    private CallbackBridge() {}

    public static void sendCursorPos(float x, float y) {
        mouseX = x;
        mouseY = y;
        nativeSendCursorPos(x, y);
    }

    public static void sendKey(int key, int mods, boolean down) {
        nativeSendKey(key, 0, down ? 1 : 0, mods);
    }

    public static void sendChar(char c, int mods) {
        nativeSendCharMods(c, mods);
        nativeSendChar(c);
    }

    public static void sendMouseButton(int button, boolean down) {
        nativeSendMouseButton(button, down ? 1 : 0, 0);
    }

    public static void sendScroll(double x, double y) {
        nativeSendScroll(x, y);
    }

    public static void sendUpdateWindowSize(int w, int h) {
        nativeSendScreenSize(w, h);
    }

    public static boolean isGrabbing() {
        return grabbing;
    }

    // ---------- from the game ----------

    public static String accessAndroidClipboard(int type, String copy) {
        Context c = context;
        if (c == null) return null;
        ClipboardManager cb = (ClipboardManager) c.getSystemService(Context.CLIPBOARD_SERVICE);
        switch (type) {
            case CLIPBOARD_COPY:
                if (cb != null) cb.setPrimaryClip(ClipData.newPlainText("Copy", copy));
                return null;
            case CLIPBOARD_PASTE:
                if (cb != null && cb.hasPrimaryClip() && cb.getPrimaryClipDescription() != null
                        && cb.getPrimaryClipDescription().hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN)
                        && cb.getPrimaryClip() != null && cb.getPrimaryClip().getItemCount() > 0) {
                    CharSequence t = cb.getPrimaryClip().getItemAt(0).getText();
                    return t == null ? "" : t.toString();
                }
                return "";
            case CLIPBOARD_OPEN:
                try {
                    c.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(copy)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                } catch (RuntimeException ignored) {
                }
                return null;
            default:
                return null;
        }
    }

    public static boolean notifyLauncher(int type, int... action) {
        return false;
    }

    private static void onDirectInputEnable() {
    }

    private static void onGrabStateChanged(boolean grabbing) {
        CallbackBridge.grabbing = grabbing;
        Runnable r = grabChanged;
        if (r != null) r.run();
    }

    private static float getAndroidDPI() {
        DisplayMetrics m = new DisplayMetrics();
        m.setToDefaults();
        return m.density;
    }

    // ---------- registered by libpojavexec ----------

    @CriticalNative public static native void nativeSetUseInputStackQueue(boolean useInputStackQueue);
    @CriticalNative private static native boolean nativeSendChar(char codepoint);
    @CriticalNative private static native boolean nativeSendCharMods(char codepoint, int mods);
    @CriticalNative private static native void nativeSendKey(int key, int scancode, int action, int mods);
    @CriticalNative private static native void nativeSendCursorPos(float x, float y);
    @CriticalNative private static native void nativeSendMouseButton(int button, int action, int mods);
    @CriticalNative private static native void nativeSendScroll(double xoffset, double yoffset);
    @CriticalNative private static native void nativeSendScreenSize(int width, int height);
    public static native void nativeSetWindowAttrib(int attrib, int value);
    public static native String nativeClipboard(int action, byte[] copySrc);
    public static native boolean nativeSetInputReady(boolean ready);
    public static native void nativeSetGrabbing(boolean grabbing);
}
