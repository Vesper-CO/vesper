package xyz.playvesper.android;

import android.content.Context;
import android.hardware.input.InputManager;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.SparseArray;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;

import java.util.Arrays;
import java.util.Locale;

/**
 * Game controllers for Vesper Rust: Xbox, PlayStation, Switch Pro and other Android gamepads, read from Android's
 * key and motion events and handed to Horizon's own controller support (bindings, the menu cursor, the radial
 * menu, button glyphs; android/horizon/prepare.py, vesper-android-glue). Horizon's own reader (gilrs) has no Android
 * backend, so this is its pad on the phone. The same as Vesper for iOS (VesperGamepad.m).
 *
 * The game's window hands a controller's events on to the activity (winit, prepare.py: they reach the game as
 * unhandled), and GameActivity and the touch controls' window give them here, so B isn't Back and the sticks aren't
 * touches. While a controller is what was used last, the touch controls step aside (Controls); a touch on the
 * screen brings them back. Everything runs on the UI thread.
 */
final class Gamepad implements InputManager.InputDeviceListener {
    // Horizon's Button bits (horizon-client-input gamepad.rs), by position on the pad: South is Xbox A,
    // PlayStation Cross. The triggers go as their analog values, not as bits.
    static final int SOUTH = 1, EAST = 1 << 1, WEST = 1 << 2, NORTH = 1 << 3, LEFT_BUMPER = 1 << 4,
            RIGHT_BUMPER = 1 << 5, SELECT = 1 << 8, START = 1 << 9, LEFT_STICK = 1 << 10, RIGHT_STICK = 1 << 11,
            UP = 1 << 12, DOWN = 1 << 13, LEFT = 1 << 14, RIGHT = 1 << 15;

    /** Moved past a little rest, so a stick that doesn't quite centre doesn't keep the pad "in use". */
    private static final float REST = 0.25f;

    /** One controller's inputs. Sticks have right and up positive. */
    private static final class Pad {
        final int family;
        int keys, hat; // buttons from keys; the d-pad from the hat axes
        boolean l2, r2; // trigger keys, for a pad whose triggers have no axis
        float lx, ly, rx, ry, lt, rt;
        final boolean zStick; // the right stick is AXIS_Z/RZ (most pads) rather than AXIS_RX/RY

        Pad(InputDevice d) {
            family = family(d);
            zStick = d.getMotionRange(MotionEvent.AXIS_Z) != null || d.getMotionRange(MotionEvent.AXIS_RX) == null;
        }

        int buttons() {
            return keys | hat;
        }

        float left() {
            return Math.max(lt, l2 ? 1f : 0f);
        }

        float right() {
            return Math.max(rt, r2 ? 1f : 0f);
        }

        boolean active() {
            return buttons() != 0 || Math.abs(lx) > REST || Math.abs(ly) > REST || Math.abs(rx) > REST
                    || Math.abs(ry) > REST || left() > REST || right() > REST;
        }
    }

    private static Gamepad instance;
    /** Read by Controls in either engine's process; only Horizon's game activity starts the reader. */
    private static long padUsed, touched;

    private final InputManager inputs;
    private final SparseArray<Pad> pads = new SparseArray<>();
    /** The pad last used; only its input counts (as in Horizon's own reader). */
    private int active = -1;
    private final float[] sent = new float[6];
    private int sentButtons = -1;
    private Runnable onUse;

    private Gamepad(Context context) {
        inputs = (InputManager) context.getSystemService(Context.INPUT_SERVICE);
    }

    /** Starts reading controllers (again does nothing). {@code onUse} runs when a controller takes over from touch. */
    static void start(Context context, Runnable onUse) {
        if (instance != null) return;
        Gamepad g = new Gamepad(context.getApplicationContext());
        g.onUse = onUse;
        instance = g;
        if (g.inputs != null) g.inputs.registerInputDeviceListener(g, new Handler(Looper.getMainLooper()));
        // Those already connected when the game starts.
        for (int id : InputDevice.getDeviceIds()) g.onInputDeviceAdded(id);
    }

    static void stop() {
        Gamepad g = instance;
        if (g == null) return;
        instance = null;
        if (g.inputs != null) g.inputs.unregisterInputDeviceListener(g);
    }

    /** A controller was used more recently than the screen was touched. */
    static boolean inUse() {
        Gamepad g = instance;
        return g != null && g.pads.size() > 0 && padUsed > touched;
    }

    /** The screen was touched: the touch controls are back in use. */
    static void touched() {
        touched = SystemClock.uptimeMillis();
    }

    /** Lets go of everything (the game went to the background mid-press). */
    static void rest() {
        Gamepad g = instance;
        if (g == null) return;
        for (int i = 0; i < g.pads.size(); i++) {
            Pad p = g.pads.valueAt(i);
            p.keys = p.hat = 0;
            p.l2 = p.r2 = false;
            p.lx = p.ly = p.rx = p.ry = p.lt = p.rt = 0;
        }
        g.send();
    }

    // ---------- which events are a controller's ----------

    private static boolean has(int sources, int source) {
        return (sources & source) == source;
    }

    /**
     * A controller's button, from a controller (keyboards keep their own keys, the arrows included). Back stays the
     * game's (winit makes it Escape), from a pad too: a device that isn't one could send it, and Back left to
     * Android would end the game.
     */
    static boolean isPadKey(KeyEvent e) {
        int s = e.getSource();
        if (!has(s, InputDevice.SOURCE_GAMEPAD) && !has(s, InputDevice.SOURCE_JOYSTICK)) return false;
        int k = e.getKeyCode();
        return KeyEvent.isGamepadButton(k) || (k >= KeyEvent.KEYCODE_DPAD_UP && k <= KeyEvent.KEYCODE_DPAD_CENTER);
    }

    private static boolean isPadDevice(InputDevice d) {
        if (d == null || d.isVirtual()) return false;
        int s = d.getSources();
        if (has(s, InputDevice.SOURCE_JOYSTICK)) return true;
        // Some phones' own keys say "gamepad": a controller has a face button.
        return has(s, InputDevice.SOURCE_GAMEPAD) && d.hasKeys(KeyEvent.KEYCODE_BUTTON_A)[0];
    }

    /** The button glyphs Horizon shows: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo. */
    static int family(InputDevice d) {
        switch (d.getVendorId()) {
            case 0x045e: return 1; // Microsoft
            case 0x054c: return 2; // Sony
            case 0x057e: return 3; // Nintendo
            default: break;
        }
        String name = d.getName() == null ? "" : d.getName().toLowerCase(Locale.ROOT);
        if (name.contains("xbox")) return 1;
        if (name.contains("dualsense") || name.contains("dualshock") || name.contains("playstation")
                || name.equals("wireless controller")) return 2;
        if (name.contains("pro controller") || name.contains("joy-con") || name.contains("nintendo")) return 3;
        return 0;
    }

    // ---------- events (GameActivity and Controls hand them over) ----------

    /** A controller's key: true when it was taken (the system then does nothing more with it). */
    static boolean key(KeyEvent e) {
        Gamepad g = instance;
        if (g == null || !isPadKey(e)) return false;
        Pad p = g.pad(e.getDeviceId());
        if (p == null) return true; // a pad Android hasn't listed: still not Back
        if (e.getRepeatCount() > 0) return true;
        int action = e.getAction();
        if (action != KeyEvent.ACTION_DOWN && action != KeyEvent.ACTION_UP) return true;
        boolean down = action == KeyEvent.ACTION_DOWN;
        int bit = 0;
        switch (e.getKeyCode()) {
            case KeyEvent.KEYCODE_BUTTON_A: bit = SOUTH; break;
            case KeyEvent.KEYCODE_BUTTON_B: bit = EAST; break;
            case KeyEvent.KEYCODE_BUTTON_X: bit = WEST; break;
            case KeyEvent.KEYCODE_BUTTON_Y: bit = NORTH; break;
            case KeyEvent.KEYCODE_BUTTON_L1: bit = LEFT_BUMPER; break;
            case KeyEvent.KEYCODE_BUTTON_R1: bit = RIGHT_BUMPER; break;
            case KeyEvent.KEYCODE_BUTTON_SELECT: bit = SELECT; break;
            case KeyEvent.KEYCODE_BUTTON_START: bit = START; break;
            case KeyEvent.KEYCODE_BUTTON_THUMBL: bit = LEFT_STICK; break;
            case KeyEvent.KEYCODE_BUTTON_THUMBR: bit = RIGHT_STICK; break;
            case KeyEvent.KEYCODE_DPAD_UP: bit = UP; break;
            case KeyEvent.KEYCODE_DPAD_DOWN: bit = DOWN; break;
            case KeyEvent.KEYCODE_DPAD_LEFT: bit = LEFT; break;
            case KeyEvent.KEYCODE_DPAD_RIGHT: bit = RIGHT; break;
            case KeyEvent.KEYCODE_BUTTON_L2: p.l2 = down; break;
            case KeyEvent.KEYCODE_BUTTON_R2: p.r2 = down; break;
            default: break; // the guide button and the rest: taken, so Android doesn't act on them
        }
        if (bit != 0) p.keys = down ? p.keys | bit : p.keys & ~bit;
        g.changed(e.getDeviceId(), p);
        return true;
    }

    /** A controller's sticks, triggers and hat: true when it was taken. */
    static boolean motion(MotionEvent e) {
        Gamepad g = instance;
        if (g == null || !has(e.getSource(), InputDevice.SOURCE_JOYSTICK)) return false;
        if (e.getActionMasked() != MotionEvent.ACTION_MOVE) return true;
        Pad p = g.pad(e.getDeviceId());
        if (p == null) return true;
        InputDevice d = e.getDevice();
        p.lx = axis(e, d, MotionEvent.AXIS_X);
        p.ly = -axis(e, d, MotionEvent.AXIS_Y); // Android's Y is down positive, Horizon's up
        p.rx = axis(e, d, p.zStick ? MotionEvent.AXIS_Z : MotionEvent.AXIS_RX);
        p.ry = -axis(e, d, p.zStick ? MotionEvent.AXIS_RZ : MotionEvent.AXIS_RY);
        p.lt = Math.max(0, Math.max(e.getAxisValue(MotionEvent.AXIS_LTRIGGER), e.getAxisValue(MotionEvent.AXIS_BRAKE)));
        p.rt = Math.max(0, Math.max(e.getAxisValue(MotionEvent.AXIS_RTRIGGER), e.getAxisValue(MotionEvent.AXIS_GAS)));
        float hx = e.getAxisValue(MotionEvent.AXIS_HAT_X), hy = e.getAxisValue(MotionEvent.AXIS_HAT_Y);
        p.hat = (hx < -0.5f ? LEFT : 0) | (hx > 0.5f ? RIGHT : 0) | (hy < -0.5f ? UP : 0) | (hy > 0.5f ? DOWN : 0);
        g.changed(e.getDeviceId(), p);
        return true;
    }

    /** An axis, zero inside the device's own dead zone ("flat"), -1 to 1. */
    private static float axis(MotionEvent e, InputDevice d, int axis) {
        float v = e.getAxisValue(axis);
        InputDevice.MotionRange r = d == null ? null : d.getMotionRange(axis, e.getSource());
        float flat = r == null ? 0 : r.getFlat();
        if (Math.abs(v) <= flat) return 0;
        return Math.max(-1, Math.min(1, v));
    }

    private Pad pad(int id) {
        Pad p = pads.get(id);
        if (p == null) {
            onInputDeviceAdded(id);
            p = pads.get(id);
        }
        return p;
    }

    private void changed(int id, Pad p) {
        if (p.active()) {
            active = id;
            boolean was = inUse();
            padUsed = SystemClock.uptimeMillis();
            if (!was && onUse != null) onUse.run();
        }
        if (id == active) send();
    }

    /** The active pad's state to the game, when it differs from what was sent last. */
    private void send() {
        Pad p = active >= 0 ? pads.get(active) : null;
        int buttons = p == null ? 0 : p.buttons();
        float[] v = p == null ? new float[6] : new float[] {p.lx, p.ly, p.rx, p.ry, p.left(), p.right()};
        if (buttons == sentButtons && Arrays.equals(v, sent)) return;
        sentButtons = buttons;
        System.arraycopy(v, 0, sent, 0, 6);
        Horizon.pad(buttons, v[0], v[1], v[2], v[3], v[4], v[5]);
    }

    // ---------- comings and goings ----------

    @Override
    public void onInputDeviceAdded(int id) {
        if (pads.get(id) != null) return;
        InputDevice d = InputDevice.getDevice(id);
        if (!isPadDevice(d)) return;
        Pad p = new Pad(d);
        pads.put(id, p);
        Horizon.padConnected(true, p.family);
    }

    @Override
    public void onInputDeviceRemoved(int id) {
        if (pads.get(id) == null) return;
        pads.remove(id);
        Horizon.padConnected(false, 0);
        if (id == active) {
            active = -1;
            send(); // nothing held by a pad that's gone
        }
        // The touch controls come back once no controller is left.
        if (pads.size() == 0) padUsed = 0;
    }

    @Override
    public void onInputDeviceChanged(int id) {
        boolean pad = isPadDevice(InputDevice.getDevice(id));
        if (pad && pads.get(id) == null) onInputDeviceAdded(id);
        else if (!pad && pads.get(id) != null) onInputDeviceRemoved(id);
    }
}
