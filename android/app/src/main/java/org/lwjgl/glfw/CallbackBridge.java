package org.lwjgl.glfw;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.res.Resources;
import android.net.Uri;
import android.system.Os;
import android.util.DisplayMetrics;
import android.view.KeyEvent;
import android.view.MotionEvent;

import org.libsdl.app.SDL;
import org.libsdl.app.SDLActivity;
import org.libsdl.app.VesperText;
import org.libsdl.app.SDLSurface;

import dalvik.annotation.optimization.CriticalNative;

/**
 * Android's side of the game's GLFW (Amethyst-Android's CallbackBridge, LGPL-3.0; the names are fixed by
 * libpojavexec and Amethyst's GLFW for Android, which registers the natives below and calls the methods marked
 * "from the game"). Vesper's touch controls (JavaInput) send input through it.
 *
 * Versions from 26.3-snapshot-4 open their window with SDL3 instead of GLFW: then SDL3's own Android side
 * (org.libsdl.app, from Amethyst) runs in this process too, and input goes to SDL as Android's own key and mouse
 * events would.
 */
public final class CallbackBridge {
    public static final int CLIPBOARD_COPY = 2000, CLIPBOARD_PASTE = 2001, CLIPBOARD_OPEN = 2002;

    public static volatile int windowWidth, windowHeight, physicalWidth, physicalHeight;
    public static float mouseX, mouseY;
    private static volatile boolean grabbing;
    public static volatile Context context;
    public static volatile Runnable grabChanged;
    /** The game's window is SDL3's (enableSdl), not GLFW's. */
    public static volatile boolean sdlEnabled;
    // SDL wants text (a text field has the focus), and the mouse buttons SDL has been told are down.
    private static volatile boolean sdlText;
    private static int sdlButtons;

    private CallbackBridge() {}

    public static void sendCursorPos(float x, float y) {
        float dx = x - mouseX, dy = y - mouseY;
        mouseX = x;
        mouseY = y;
        if (!sdlEnabled) {
            nativeSendCursorPos(x, y);
        } else if (grabbing) {
            SDLActivity.onNativeMouse(0, MotionEvent.ACTION_MOVE, dx, dy, true);
        } else {
            SDLActivity.onNativeMouse(0, MotionEvent.ACTION_MOVE, x, y, false);
        }
    }

    public static void sendKey(int key, int mods, boolean down) {
        if (!sdlEnabled) {
            nativeSendKey(key, 0, down ? 1 : 0, mods);
            return;
        }
        int k = androidKey(key);
        if (k == 0) return;
        if (down) SDLActivity.onNativeKeyDown(k);
        else SDLActivity.onNativeKeyUp(k);
    }

    public static void sendChar(char c, int mods) {
        if (!sdlEnabled) {
            nativeSendCharMods(c, mods);
            nativeSendChar(c);
        } else if (sdlText) {
            VesperText.commit(String.valueOf(c));
        }
    }

    public static void sendMouseButton(int button, boolean down) {
        if (!sdlEnabled) {
            nativeSendMouseButton(button, down ? 1 : 0, 0);
            return;
        }
        int b = button == 0 ? MotionEvent.BUTTON_PRIMARY : button == 1 ? MotionEvent.BUTTON_SECONDARY : MotionEvent.BUTTON_TERTIARY;
        sdlButtons = down ? sdlButtons | b : sdlButtons & ~b;
        int action = down ? MotionEvent.ACTION_DOWN : MotionEvent.ACTION_UP;
        // While the mouse is the game's (looking around), a click doesn't move it.
        if (grabbing) SDLActivity.onNativeMouse(sdlButtons, action, 0, 0, true);
        else SDLActivity.onNativeMouse(sdlButtons, action, mouseX, mouseY, false);
    }

    public static void sendScroll(double x, double y) {
        if (!sdlEnabled) nativeSendScroll(x, y);
        else SDLActivity.onNativeMouse(0, MotionEvent.ACTION_SCROLL, (float) x, (float) y, false);
    }

    public static void sendUpdateWindowSize(int w, int h) {
        nativeSendScreenSize(w, h);
    }

    public static boolean isGrabbing() {
        return grabbing;
    }

    // ---------- SDL3 ----------

    /**
     * Loads SDL3 into Android's side of this process, from the folder the game's JVM loads it from (so both use the
     * one copy, and its JNI_OnLoad runs for Android's VM: libexithook keeps the game's from running it), and
     * connects it to org.libsdl.app. For versions whose window is SDL3's, before the game starts.
     */
    public static synchronized void enableSdl() {
        if (sdlEnabled) return;
        System.load(Os.getenv("POJAV_NATIVEDIR") + "/libSDL3.so");
        SDL.setupJNI();
        sdlEnabled = true;
    }

    /** The game's window size, for SDL (its window is the surface, at the game's resolution). */
    public static void sdlResize() {
        // Only with SDL on: touching SDLActivity makes its handler, which needs the main thread.
        if (!sdlEnabled) return;
        SDLSurface s = SDLActivity.getSDLSurface();
        if (s != null && windowWidth > 0) s.nativeResize(windowWidth, windowHeight);
    }

    /** Where the game's text box is (SDL_SetTextInputArea: x, y, w, h in the game's pixels; all 0 when it didn't say). */
    public static volatile int[] sdlTextArea = new int[4];

    /** SDL asking for text input (a text field took the focus) or done with it. */
    public static boolean onSdlTextInput(boolean on) {
        sdlText = on;
        return true;
    }

    public static boolean sdlTextInput() {
        return sdlText;
    }

    /** SDL's relative mouse mode: the game holding the mouse, as GLFW's grab. */
    public static void onSdlRelativeMouse(boolean on) {
        onGrabStateChanged(on);
    }

    public static DisplayMetrics displayMetrics() {
        Context c = context;
        return c != null ? c.getResources().getDisplayMetrics() : Resources.getSystem().getDisplayMetrics();
    }

    /** Android's key code for a GLFW one (the keys Vesper's controls send). */
    static int androidKey(int glfw) {
        if (glfw >= 65 && glfw <= 90) return KeyEvent.KEYCODE_A + (glfw - 65);
        if (glfw >= 48 && glfw <= 57) return KeyEvent.KEYCODE_0 + (glfw - 48);
        if (glfw >= 290 && glfw <= 301) return KeyEvent.KEYCODE_F1 + (glfw - 290);
        switch (glfw) {
            case 32: return KeyEvent.KEYCODE_SPACE;
            case 47: return KeyEvent.KEYCODE_SLASH;
            case 256: return KeyEvent.KEYCODE_ESCAPE;
            case 257: return KeyEvent.KEYCODE_ENTER;
            case 258: return KeyEvent.KEYCODE_TAB;
            case 259: return KeyEvent.KEYCODE_DEL;
            case 262: return KeyEvent.KEYCODE_DPAD_RIGHT;
            case 263: return KeyEvent.KEYCODE_DPAD_LEFT;
            case 264: return KeyEvent.KEYCODE_DPAD_DOWN;
            case 265: return KeyEvent.KEYCODE_DPAD_UP;
            case 340: return KeyEvent.KEYCODE_SHIFT_LEFT;
            case 341: return KeyEvent.KEYCODE_CTRL_LEFT;
            case 342: return KeyEvent.KEYCODE_ALT_LEFT;
            case 39: return KeyEvent.KEYCODE_APOSTROPHE;
            case 44: return KeyEvent.KEYCODE_COMMA;
            case 45: return KeyEvent.KEYCODE_MINUS;
            case 46: return KeyEvent.KEYCODE_PERIOD;
            case 59: return KeyEvent.KEYCODE_SEMICOLON;
            case 61: return KeyEvent.KEYCODE_EQUALS;
            case 91: return KeyEvent.KEYCODE_LEFT_BRACKET;
            case 92: return KeyEvent.KEYCODE_BACKSLASH;
            case 93: return KeyEvent.KEYCODE_RIGHT_BRACKET;
            case 96: return KeyEvent.KEYCODE_GRAVE;
            case 260: return KeyEvent.KEYCODE_INSERT;
            case 261: return KeyEvent.KEYCODE_FORWARD_DEL;
            case 266: return KeyEvent.KEYCODE_PAGE_UP;
            case 267: return KeyEvent.KEYCODE_PAGE_DOWN;
            case 268: return KeyEvent.KEYCODE_MOVE_HOME;
            case 269: return KeyEvent.KEYCODE_MOVE_END;
            case 280: return KeyEvent.KEYCODE_CAPS_LOCK;
            default: return 0;
        }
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

    /** From libexithook's SDL_InitSubSystem hook (type 0, action 0): SDL is starting in the game. */
    public static boolean notifyLauncher(int type, int... action) {
        if (type != 0 || action.length == 0 || action[0] != 0) return false;
        try {
            enableSdl();
            sdlResize();
            return true;
        } catch (Throwable e) {
            System.err.println("Vesper: SDL3 couldn't start on Android's side: " + e);
            return false;
        }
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
