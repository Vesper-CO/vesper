package xyz.playvesper.android;

import android.app.Activity;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.InputType;
import android.util.SparseArray;
import android.view.DisplayCutout;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Vesper's touch controls for Horizon, the same layout as Vesper for iOS (VesperHorizonControls.m): a joystick
 * bottom left (pushed past its edge: sprint), jump and sneak bottom right, view, chat and pause at the top, the
 * inventory beside the hotbar. Tap the world to use or hit, hold it to break, drag to look; tap a hotbar slot to
 * pick it, hold it to drop. In menus a finger points and clicks, a second finger scrolls.
 *
 * It lives in a window of its own over the game's (NativeActivity hands its own window's input to the game), and
 * sends keys and the mouse through Horizon's JNI calls, as a keyboard and mouse would.
 */
final class Controls extends View {
    // Sizes at the default control size (1.0), in dp; the Controls size setting scales them.
    private static final float STICK_RADIUS = 62, KNOB = 54, ACTION = 64, TOP = 32, LOOK_SCALE = 2.2f, TAP_MOVE = 12;
    private static final long HOLD = 320, TAP = 280, DROP_HOLD = 450, DROP_REPEAT = 220;

    private enum Role { NONE, STICK, LOOK, BUTTON, POINT, SCROLL, HOTBAR }

    private static final class Button {
        final String name, action;
        String symbol;
        final boolean menu, toggle;
        boolean on, lit, hidden;
        final RectF frame = new RectF();

        Button(String name, String symbol, String action, boolean menu, boolean toggle) {
            this.name = name;
            this.symbol = symbol;
            this.action = action;
            this.menu = menu;
            this.toggle = toggle;
        }
    }

    private static final class Touch {
        Role role = Role.NONE;
        float startX, startY, lastX, lastY;
        long began;
        boolean holding, pressed, releaseOnPress;
        int slot = -1;
        Button button;
        Runnable holdTask;
    }

    private final Activity activity;
    private final WindowManager wm;
    private final WindowManager.LayoutParams lp;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final float dp, size;
    private final String optionsPath;
    private final SparseArray<Touch> touches = new SparseArray<>();
    private final List<Button> buttons = new ArrayList<>();
    private final Set<Integer> stickKeys = new HashSet<>();
    private final Paint pixels = new Paint();
    // What's been typed since the keyboard came up: drawn above it, since it covers the game's text box.
    private final StringBuilder typed = new StringBuilder();
    private final Paint stripPaint = new Paint(), typedPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Runnable overlayFocusOff = () -> input.overlayFocus(false);
    private final float[] stickCenter = new float[2], knobCenter = new float[2];
    private boolean captured, attached, textWanted, keyboardShown;
    private int guiScale;
    private long guiScaleRead;

    private final Runnable modeTick = new Runnable() {
        @Override
        public void run() {
            refreshMode();
            ui.postDelayed(this, 200);
        }
    };

    /** The game the controls drive: Horizon (GameActivity) or the Java engine (JavaGameActivity). */
    static GameInput input;

    static Controls attach(Activity activity, double size, String gameDir) {
        Controls c = new Controls(activity, size, gameDir);
        try {
            c.wm.addView(c, c.lp);
            c.attached = true;
            c.ui.post(c.modeTick);
        } catch (RuntimeException e) {
            System.err.println("Vesper: the touch controls couldn't be shown: " + e);
        }
        return c;
    }

    private Controls(Activity activity, double size, String gameDir) {
        super(activity);
        this.activity = activity;
        this.wm = activity.getWindowManager();
        this.dp = activity.getResources().getDisplayMetrics().density;
        this.size = (float) Math.max(0.6, Math.min(1.6, size)) * (isTablet(activity) ? 1.2f : 1f);
        this.optionsPath = gameDir == null ? null : new File(gameDir, "options.txt").getPath();
        pixels.setFilterBitmap(false);
        pixels.setAntiAlias(false);
        setFocusable(true);
        setFocusableInTouchMode(true);

        lp = new WindowManager.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.TYPE_APPLICATION_PANEL,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                        | WindowManager.LayoutParams.FLAG_SPLIT_TOUCH,
                PixelFormat.TRANSLUCENT);
        lp.token = activity.getWindow().getDecorView().getWindowToken();
        lp.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING;
        if (Build.VERSION.SDK_INT >= 28) {
            lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
        }

        // Top, in the middle: three small buttons. Bottom right: jump and sneak. The inventory is the "…"
        // beside the hotbar.
        buttons.add(new Button("View", "view", "key:" + GameInput.K_F5, false, false));
        buttons.add(new Button("Chat", "chat", "key:" + GameInput.K_T, false, false));
        buttons.add(new Button("Pause", "menu", "key:" + GameInput.K_ESCAPE, true, false));
        buttons.add(new Button("Jump", "jump", "key:" + GameInput.K_SPACE, false, false));
        buttons.add(new Button("Sneak", "sneak", "key:" + GameInput.K_SHIFT, false, true));
        buttons.add(new Button("Inventory", "more", "key:" + GameInput.K_E, false, false));
        // In menus, for a game that doesn't say when a text field has the focus (the Java engine).
        buttons.add(new Button("Keyboard", "chat", "keyboard:0", true, false));
    }

    private static boolean isTablet(Context c) {
        return c.getResources().getConfiguration().smallestScreenWidthDp >= 600;
    }

    void detach() {
        ui.removeCallbacksAndMessages(null);
        hideKeyboard();
        if (attached) {
            try {
                wm.removeViewImmediate(this);
            } catch (RuntimeException ignored) {
            }
            attached = false;
        }
    }

    private Button named(String name) {
        for (Button b : buttons) if (b.name.equals(name)) return b;
        return null;
    }

    // ---------- layout ----------

    private Rect safe() {
        Rect r = new Rect(0, 0, 0, 0);
        WindowInsets insets = getRootWindowInsets();
        if (insets != null && Build.VERSION.SDK_INT >= 28) {
            DisplayCutout cut = insets.getDisplayCutout();
            if (cut != null) r.set(cut.getSafeInsetLeft(), cut.getSafeInsetTop(), cut.getSafeInsetRight(), cut.getSafeInsetBottom());
        }
        return r;
    }

    private void layout() {
        float w = getWidth(), h = getHeight(), u = size * dp;
        Rect safe = safe();
        float left = Math.max(safe.left, 16 * dp) + 10 * dp, right = w - Math.max(safe.right, 16 * dp) - 10 * dp;
        float bottom = h - Math.max(safe.bottom, 12 * dp) - 10 * dp, top = Math.max(safe.top, 8 * dp) + 8 * dp;
        float r = STICK_RADIUS * u;
        stickCenter[0] = left + r + 8 * u;
        stickCenter[1] = bottom - r - 8 * u;
        if (stickTouch() == null) {
            knobCenter[0] = stickCenter[0];
            knobCenter[1] = stickCenter[1];
        }
        float a = ACTION * u;
        named("Sneak").frame.set(right - a, bottom - a, right, bottom);
        named("Jump").frame.set(right - a, bottom - 2 * a - 10 * u, right, bottom - a - 10 * u);
        float t = TOP * u, gap = 4 * u, x = w / 2 - (3 * t + 2 * gap) / 2;
        String[] row = {"View", "Chat", "Pause"};
        for (int i = 0; i < row.length; i++) named(row[i]).frame.set(x + i * (t + gap), top, x + i * (t + gap) + t, top + t);
        Button pause = named("Pause");
        if (!captured) pause.frame.set(left, top, left + t, top + t);
        named("Keyboard").frame.set(right - t, top, right, top + t);
        pause.symbol = captured ? "menu" : "back";
        RectF bar = hotbarRect();
        float slot = bar.height(), g = slot / 11;
        named("Inventory").frame.set(bar.right + g, bar.top, bar.right + g + slot, bar.top + slot);
    }

    @Override
    protected void onSizeChanged(int w, int h, int ow, int oh) {
        super.onSizeChanged(w, h, ow, oh);
        layout();
    }

    // ---------- hotbar ----------

    /** The GUI scale in the game's options (0: automatic), read again at most every 2 s. */
    private int guiScaleSetting() {
        long now = SystemClock.uptimeMillis();
        if (now - guiScaleRead < 2000 || optionsPath == null) return guiScale;
        guiScaleRead = now;
        guiScale = 0;
        try {
            String text = new String(Files.readAllBytes(new File(optionsPath).toPath()), StandardCharsets.UTF_8);
            for (String line : text.split("\n")) {
                if (line.startsWith("guiScale:")) {
                    guiScale = Math.max(0, Integer.parseInt(line.substring(9).trim()));
                    break;
                }
            }
        } catch (Exception ignored) {
        }
        return guiScale;
    }

    /**
     * Where the game draws its hotbar, in this view's pixels (the game's too: both fill the screen).
     * Minecraft's GUI scale is the largest whole number (up to the setting) that keeps the screen at least
     * 320 x 240 GUI pixels, and the hotbar is 182 x 22 of them, centred at the bottom.
     */
    private RectF hotbarRect() {
        float w = getWidth(), h = getHeight();
        int want = guiScaleSetting(), i = 1;
        while (i != want && w / (i + 1) >= 320 && h / (i + 1) >= 240) i++;
        float left = (float) Math.floor(w / 2 - 91 * i);
        return new RectF(left, h - 22 * i, left + 182 * i, h);
    }

    private int slotAt(float x, float y) {
        RectF r = hotbarRect();
        if (x < r.left || x >= r.right || y < r.top - 8 * dp) return -1;
        return Math.min(8, Math.max(0, (int) Math.floor((x - r.left) / (r.width() / 9))));
    }

    private void selectSlot(int slot) {
        if (slot < 0) return;
        input.key(GameInput.K_1 + slot, true);
        input.key(GameInput.K_1 + slot, false);
    }

    // ---------- mode ----------

    private void refreshMode() {
        boolean now = input.captured();
        boolean changed = now != captured;
        captured = now;
        for (Button b : buttons) b.hidden = !(captured || b.menu);
        named("Keyboard").hidden = captured || !(input instanceof JavaInput) || !((JavaInput) input).keyboardButton();
        if (changed) {
            releaseAll();
            layout();
        }
        if (captured) layout(); // the inventory follows the game's GUI scale
        boolean wants = input.textFocused();
        if (wants && !textWanted) showKeyboard();
        else if (!wants && textWanted) hideKeyboard();
        textWanted = wants;
        invalidate();
    }

    private void releaseAll() {
        for (int i = touches.size() - 1; i >= 0; i--) end(touches.keyAt(i), true);
        touches.clear();
        setStickKeys(new HashSet<>());
    }

    // ---------- input ----------

    private void perform(String action, boolean down) {
        String[] parts = action.split(":");
        int n = Integer.parseInt(parts[1]);
        switch (parts[0]) {
            case "key": input.key(n, down); break;
            case "mouse": input.mouseButton(n, down); break;
            case "scroll": if (down) input.scroll(n); break;
            case "keyboard":
                if (down && input instanceof JavaInput) {
                    ((JavaInput) input).wantKeyboard(true);
                    textWanted = true;
                    showKeyboard();
                }
                break;
            default: break;
        }
    }

    private final int[] here = new int[2], game = new int[2];

    /** The pointer at (x, y) of this view, in the game window's pixels. */
    private void pointAt(float x, float y) {
        getLocationOnScreen(here);
        activity.getWindow().getDecorView().getLocationOnScreen(game);
        input.pointer(x + here[0] - game[0], y + here[1] - game[1]);
    }

    private void after(long ms, Runnable r) {
        ui.postDelayed(r, ms);
    }

    /** The game takes the pointer's move and the click in the order of its frames: click a moment later. */
    private void pressSoon(Touch s) {
        after(35, () -> {
            if (s.role != Role.POINT) return; // became a scroll
            input.mouseButton(GameInput.LEFT, true);
            s.pressed = true;
            if (s.releaseOnPress) after(50, () -> input.mouseButton(GameInput.LEFT, false));
        });
    }

    /** Held still on a hotbar slot: drop one of what's in it, then one more every moment the finger stays. */
    private void dropAfterHold(Touch s) {
        if (s.holdTask != null) ui.removeCallbacks(s.holdTask);
        Runnable repeat = new Runnable() {
            @Override
            public void run() {
                if (s.role != Role.HOTBAR) return;
                input.key(GameInput.K_Q, true);
                input.key(GameInput.K_Q, false);
                s.holdTask = this;
                ui.postDelayed(this, DROP_REPEAT);
            }
        };
        s.holdTask = repeat;
        ui.postDelayed(repeat, DROP_HOLD);
    }

    private Touch stickTouch() {
        for (int i = 0; i < touches.size(); i++) if (touches.valueAt(i).role == Role.STICK) return touches.valueAt(i);
        return null;
    }

    private int countRole(Role role) {
        int n = 0;
        for (int i = 0; i < touches.size(); i++) if (touches.valueAt(i).role == role) n++;
        return n;
    }

    private void setStickKeys(Set<Integer> keys) {
        for (Integer k : new ArrayList<>(stickKeys)) {
            if (!keys.contains(k)) {
                input.key(k, false);
                stickKeys.remove(k);
            }
        }
        for (Integer k : keys) {
            if (!stickKeys.contains(k)) {
                input.key(k, true);
                stickKeys.add(k);
            }
        }
    }

    private void moveStick(float x, float y) {
        float radius = STICK_RADIUS * size * dp;
        float dx = x - stickCenter[0], dy = y - stickCenter[1];
        // The knob stays inside the square base.
        knobCenter[0] = stickCenter[0] + Math.max(-radius, Math.min(radius, dx));
        knobCenter[1] = stickCenter[1] + Math.max(-radius, Math.min(radius, dy));
        float nx = dx / radius, ny = dy / radius;
        Set<Integer> keys = new HashSet<>();
        if (ny < -0.35f) keys.add(GameInput.K_W);
        if (ny > 0.35f) keys.add(GameInput.K_S);
        if (nx < -0.35f) keys.add(GameInput.K_A);
        if (nx > 0.35f) keys.add(GameInput.K_D);
        if (ny < -0.35f && -dy > radius * 1.15f) keys.add(GameInput.K_CTRL); // pushed past the top edge: sprint
        setStickKeys(keys);
    }

    private void begin(int id, float x, float y) {
        Touch s = new Touch();
        s.startX = s.lastX = x;
        s.startY = s.lastY = y;
        s.began = SystemClock.uptimeMillis();
        touches.put(id, s);

        float pad = 6 * dp;
        for (Button b : buttons) {
            if (b.hidden || !(x >= b.frame.left - pad && x <= b.frame.right + pad && y >= b.frame.top - pad && y <= b.frame.bottom + pad)) continue;
            s.role = Role.BUTTON;
            s.button = b;
            if (b.toggle) {
                b.on = !b.on;
                perform(b.action, b.on);
            } else {
                perform(b.action, true);
            }
            b.lit = true;
            performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP);
            return;
        }

        int slot = captured ? slotAt(x, y) : -1;
        if (slot >= 0) {
            s.role = Role.HOTBAR;
            selectSlot(slot);
            s.slot = slot;
            dropAfterHold(s);
            return;
        }

        if (!captured) {
            if (countRole(Role.POINT) + countRole(Role.SCROLL) >= 1) {
                // A second finger in a menu: scroll; the first finger's click is let go.
                for (int i = 0; i < touches.size(); i++) {
                    Touch o = touches.valueAt(i);
                    if (o.role == Role.POINT) {
                        input.mouseButton(GameInput.LEFT, false);
                        o.role = Role.SCROLL;
                    }
                }
                s.role = Role.SCROLL;
            } else {
                s.role = Role.POINT;
                pointAt(x, y);
                pressSoon(s);
            }
            return;
        }

        float r = STICK_RADIUS * size * dp;
        if (Math.hypot(x - stickCenter[0], y - stickCenter[1]) < r * 1.6f && stickTouch() == null) {
            s.role = Role.STICK;
            moveStick(x, y);
            return;
        }

        s.role = Role.LOOK;
        s.holdTask = () -> {
            if (s.role != Role.LOOK || Math.hypot(s.lastX - s.startX, s.lastY - s.startY) > TAP_MOVE * dp) return;
            s.holding = true; // held still: break
            input.mouseButton(GameInput.LEFT, true);
        };
        ui.postDelayed(s.holdTask, HOLD);
    }

    private void move(int id, float x, float y) {
        Touch s = touches.get(id);
        if (s == null) return;
        float px = s.lastX, py = s.lastY;
        if (x == px && y == py) return;
        s.lastX = x;
        s.lastY = y;
        switch (s.role) {
            case STICK: moveStick(x, y); break;
            case LOOK: input.look((x - px) / dp * LOOK_SCALE, (y - py) / dp * LOOK_SCALE); break;
            case POINT: pointAt(x, y); break;
            case HOTBAR: {
                RectF bar = hotbarRect();
                int slot = Math.min(8, Math.max(0, (int) Math.floor((x - bar.left) / (bar.width() / 9))));
                if (slot != s.slot) {
                    selectSlot(slot);
                    s.slot = slot;
                    dropAfterHold(s); // the hold starts again on the new slot
                }
                break;
            }
            case SCROLL: {
                float dy = y - s.startY;
                if (Math.abs(dy) >= 24 * dp) {
                    input.scroll(dy > 0 ? 1 : -1);
                    s.startX = x;
                    s.startY = y;
                }
                break;
            }
            default: break;
        }
    }

    private void end(int id, boolean cancelled) {
        Touch s = touches.get(id);
        if (s == null) return;
        if (s.holdTask != null) ui.removeCallbacks(s.holdTask);
        Role role = s.role;
        s.role = Role.NONE; // stops any pending task of this touch
        switch (role) {
            case BUTTON:
                if (!s.button.toggle) perform(s.button.action, false);
                s.button.lit = false;
                break;
            case STICK:
                setStickKeys(new HashSet<>());
                knobCenter[0] = stickCenter[0];
                knobCenter[1] = stickCenter[1];
                break;
            case LOOK:
                if (s.holding) {
                    input.mouseButton(GameInput.LEFT, false);
                } else if (!cancelled && SystemClock.uptimeMillis() - s.began < TAP
                        && Math.hypot(s.lastX - s.startX, s.lastY - s.startY) <= TAP_MOVE * dp) {
                    // A quick tap, as on phone Minecraft: hit a mob, use or place on anything else.
                    int button = input.target() == 2 ? GameInput.LEFT : GameInput.RIGHT;
                    input.mouseButton(button, true);
                    after(50, () -> input.mouseButton(button, false));
                }
                break;
            case POINT:
                if (s.pressed) input.mouseButton(GameInput.LEFT, false);
                else {
                    // Still waiting for its press: click, then let go.
                    s.role = Role.POINT;
                    s.releaseOnPress = true;
                    after(200, () -> s.role = Role.NONE);
                }
                if (!cancelled) keyboardAgainAt(s.lastX, s.lastY);
                break;
            default:
                break;
        }
        touches.remove(id);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
        int action = e.getActionMasked();
        switch (action) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                int i = e.getActionIndex();
                begin(e.getPointerId(i), e.getX(i), e.getY(i));
                break;
            }
            case MotionEvent.ACTION_MOVE:
                for (int i = 0; i < e.getPointerCount(); i++) move(e.getPointerId(i), e.getX(i), e.getY(i));
                break;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP: {
                int i = e.getActionIndex();
                move(e.getPointerId(i), e.getX(i), e.getY(i));
                end(e.getPointerId(i), false);
                break;
            }
            case MotionEvent.ACTION_CANCEL:
                for (int i = touches.size() - 1; i >= 0; i--) end(touches.keyAt(i), true);
                break;
            default:
                break;
        }
        invalidate();
        return true;
    }

    // ---------- the keyboard ----------
    // While the game has a text box focused (chat, a world's name, a server's address), the controls' window
    // takes the focus and the keyboard types into the game. Return puts the keyboard away; a tap in the box
    // brings it back.

    private void setWindowFocusable(boolean focusable) {
        int flags = focusable ? lp.flags & ~WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                : lp.flags | WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE;
        if (flags == lp.flags || !attached) return;
        lp.flags = flags;
        wm.updateViewLayout(this, lp);
    }

    private void sendText(String text) {
        input.text(text);
        typed.append(text);
        invalidate();
    }

    private void backspace() {
        tapKey(GameInput.K_BACKSPACE);
        if (typed.length() > 0) typed.setLength(typed.length() - 1);
        invalidate();
    }

    private void showKeyboard() {
        ui.removeCallbacks(overlayFocusOff);
        input.overlayFocus(true);
        typed.setLength(0);
        setWindowFocusable(true);
        requestFocus();
        ui.postDelayed(() -> {
            InputMethodManager imm = (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);
            if (imm != null) imm.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT);
            keyboardShown = true;
        }, 60);
    }

    private void putKeyboardAway() {
        InputMethodManager imm = (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);
        if (imm != null) imm.hideSoftInputFromWindow(getWindowToken(), 0);
        keyboardShown = false;
        typed.setLength(0);
        invalidate();
    }

    private void hideKeyboard() {
        putKeyboardAway();
        setWindowFocusable(false);
        // Once the game window has its focus back.
        ui.postDelayed(overlayFocusOff, 500);
    }

    private void keyboardAgainAt(float x, float y) {
        if (keyboardShown || !input.textFocused()) return;
        double[] a = new double[4];
        if (!input.textArea(a)) return;
        getLocationOnScreen(here);
        activity.getWindow().getDecorView().getLocationOnScreen(game);
        float bx = (float) a[0] - here[0] + game[0], by = (float) a[1] - here[1] + game[1];
        float bw = (float) a[2], bh = (float) a[3];
        // A caret rather than a box: widen it around its middle.
        float minW = 120 * dp, minH = 20 * dp;
        if (bw < minW) { bx -= (minW - bw) / 2; bw = minW; }
        if (bh < minH) { by -= (minH - bh) / 2; bh = minH; }
        if (x >= bx - 16 * dp && x <= bx + bw + 16 * dp && y >= by - 14 * dp && y <= by + bh + 14 * dp) showKeyboard();
    }

    private void tapKey(int key) {
        input.key(key, true);
        input.key(key, false);
    }

    @Override
    public boolean onCheckIsTextEditor() {
        return true;
    }

    @Override
    public InputConnection onCreateInputConnection(EditorInfo out) {
        // A plain text field without suggestions: keyboards then send each character as it's typed.
        out.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
                | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        out.imeOptions = EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN;
        return new BaseInputConnection(this, false) {
            private String composing = "";

            private void type(CharSequence text) {
                StringBuilder chunk = new StringBuilder();
                for (int i = 0; i < text.length(); i++) {
                    char c = text.charAt(i);
                    if (c == '\n' || c == '\r') {
                        if (chunk.length() > 0) sendText(chunk.toString());
                        chunk.setLength(0);
                        enter();
                    } else {
                        chunk.append(c);
                    }
                }
                if (chunk.length() > 0) sendText(chunk.toString());
            }

            private void enter() {
                tapKey(GameInput.K_ENTER);
                putKeyboardAway();
            }

            @Override
            public boolean commitText(CharSequence text, int newCursorPosition) {
                // A word the keyboard was still composing is replaced by what it commits.
                for (int i = 0; i < composing.length(); i++) backspace();
                composing = "";
                type(text);
                return true;
            }

            @Override
            public boolean setComposingText(CharSequence text, int newCursorPosition) {
                // Typed into the game as it's composed: the difference from what was sent before.
                String now = text.toString(), was = composing;
                int same = 0;
                while (same < now.length() && same < was.length() && now.charAt(same) == was.charAt(same)) same++;
                for (int i = same; i < was.length(); i++) backspace();
                if (same < now.length()) type(now.substring(same));
                composing = now;
                return true;
            }

            @Override
            public boolean finishComposingText() {
                composing = "";
                return true;
            }

            @Override
            public boolean deleteSurroundingText(int before, int after) {
                for (int i = 0; i < before; i++) backspace();
                return true;
            }

            @Override
            public boolean sendKeyEvent(KeyEvent e) {
                if (e.getAction() != KeyEvent.ACTION_DOWN) return true;
                switch (e.getKeyCode()) {
                    case KeyEvent.KEYCODE_DEL: backspace(); break;
                    case KeyEvent.KEYCODE_ENTER:
                    case KeyEvent.KEYCODE_NUMPAD_ENTER: enter(); break;
                    case KeyEvent.KEYCODE_TAB: tapKey(GameInput.K_TAB); break;
                    case KeyEvent.KEYCODE_ESCAPE: tapKey(GameInput.K_ESCAPE); break;
                    default: {
                        int ch = e.getUnicodeChar();
                        if (ch > 0) sendText(new String(Character.toChars(ch)));
                    }
                }
                return true;
            }

            @Override
            public boolean performEditorAction(int actionCode) {
                enter();
                return true;
            }
        };
    }

    @Override
    public boolean onKeyDown(int keyCode, KeyEvent event) {
        if (keyCode == KeyEvent.KEYCODE_BACK) {
            // With the keyboard away and the game still wanting text, Back leaves the text box (Escape).
            tapKey(GameInput.K_ESCAPE);
            return true;
        }
        // A hardware keyboard (or adb) while a text box has focus: its keys come here, not to the input
        // connection.
        if (input.textFocused()) {
            switch (keyCode) {
                case KeyEvent.KEYCODE_DEL: backspace(); return true;
                case KeyEvent.KEYCODE_ENTER:
                case KeyEvent.KEYCODE_NUMPAD_ENTER:
                    tapKey(GameInput.K_ENTER);
                    putKeyboardAway();
                    return true;
                case KeyEvent.KEYCODE_TAB: tapKey(GameInput.K_TAB); return true;
                case KeyEvent.KEYCODE_ESCAPE: tapKey(GameInput.K_ESCAPE); return true;
                default: {
                    int ch = event.getUnicodeChar();
                    if (ch > 0) {
                        sendText(new String(Character.toChars(ch)));
                        return true;
                    }
                }
            }
        }
        return super.onKeyDown(keyCode, event);
    }

    // ---------- drawing: pixel art, like phone Minecraft's buttons ----------

    private static final Map<String, String[]> GLYPHS = new HashMap<>();

    static {
        GLYPHS.put("jump", new String[]{"....##....", "...####...", "..######..", ".########.", "....##....",
                "....##....", "....##....", "..........", "##########", "##########"});
        GLYPHS.put("sneak", new String[]{"##########", "##########", "..........", "....##....", "....##....",
                "....##....", ".########.", "..######..", "...####...", "....##...."});
        GLYPHS.put("view", new String[]{"..........", "...####...", "..#....#..", ".#..##..#.", "#..####..#",
                "#..####..#", ".#..##..#.", "..#....#..", "...####...", ".........."});
        GLYPHS.put("chat", new String[]{"##########", "#........#", "#.######.#", "#........#", "#.####...#",
                "#........#", "##########", "..###.....", "..##......", "..#......."});
        GLYPHS.put("menu", new String[]{"..........", "##########", "##########", "..........", "##########",
                "##########", "..........", "##########", "##########", ".........."});
        GLYPHS.put("back", new String[]{"......##..", ".....##...", "....##....", "...##.....", "..##......",
                "..##......", "...##.....", "....##....", ".....##...", "......##.."});
        GLYPHS.put("more", new String[]{"..........", "..........", "..........", "..........", "##..##..##",
                "##..##..##", "..........", "..........", "..........", ".........."});
    }

    private static int white(float w, float a) {
        int v = Math.round(w * 255);
        return Color.argb(Math.round(a * 255), v, v, v);
    }

    private final Map<String, Bitmap> art = new HashMap<>();

    /** A 16 x 16 pixel button: outline, bevel (reversed while pressed), translucent face, the glyph. */
    private Bitmap buttonArt(String glyph, boolean lit) {
        String key = glyph + "/" + lit;
        Bitmap done = art.get(key);
        if (done != null) return done;
        Bitmap b = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(b);
        Paint p = new Paint();
        java.util.function.BiConsumer<Integer, int[]> px = (color, r) -> {
            p.setColor(color);
            c.drawRect(r[0], r[1], r[0] + r[2], r[1] + r[3], p);
        };
        px.accept(white(lit ? 0.93f : 0.72f, lit ? 0.80f : 0.46f), new int[]{1, 1, 14, 14});
        int light = white(1, lit ? 0.25f : 0.55f), dark = white(0, lit ? 0.35f : 0.28f);
        px.accept(lit ? dark : light, new int[]{1, 1, 14, 1});
        px.accept(lit ? dark : light, new int[]{1, 2, 1, 13});
        px.accept(lit ? light : dark, new int[]{1, 14, 14, 1});
        px.accept(lit ? light : dark, new int[]{14, 1, 1, 13});
        int edge = white(0, 0.62f);
        px.accept(edge, new int[]{1, 0, 14, 1});
        px.accept(edge, new int[]{1, 15, 14, 1});
        px.accept(edge, new int[]{0, 1, 1, 14});
        px.accept(edge, new int[]{15, 1, 1, 14});
        String[] rows = GLYPHS.get(glyph);
        int ink = white(0.13f, 0.92f);
        for (int y = 0; rows != null && y < rows.length; y++) {
            for (int x = 0; x < rows[y].length(); x++) {
                if (rows[y].charAt(x) == '#') b.setPixel(3 + x, 3 + y + (lit ? 1 : 0), ink); // pressed: sinks a pixel
            }
        }
        art.put(key, b);
        return b;
    }

    /** The joystick in the same pixel art: the base 22 pixels across, the knob 10. */
    private Bitmap stickArt(boolean knob) {
        String key = knob ? "knob" : "base";
        Bitmap done = art.get(key);
        if (done != null) return done;
        // Squares with cut corners, like the buttons (and Vesper for iOS): the base 22 pixels across
        // (o outline, r light rim above and left, d shadow below and right, m see-through middle), the
        // knob 10 (h light edge, f face, s shadow), so their pixels are the same size.
        String[] rows = knob ? new String[]{
                ".oooooooo.", "ohhhhhhhso", "ohffffffso", "ohffffffso", "ohffffffso",
                "ohffffffso", "ohffffffso", "ohffffffso", "osssssssso", ".oooooooo.",
        } : new String[]{
                ".oooooooooooooooooooo.", "orrrrrrrrrrrrrrrrrrrro", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo",
                "ormmmmmmmmmmmmmmmmmmdo", "ormmmmmmmmmmmmmmmmmmdo", "ordddddddddddddddddddo",
                ".oooooooooooooooooooo.",
        };
        Map<Character, Integer> colors = new HashMap<>();
        colors.put('o', white(0, 0.62f));
        colors.put('r', white(0.85f, 0.42f));
        colors.put('d', white(0, 0.30f));
        colors.put('m', white(0.08f, 0.26f));
        colors.put('h', white(1, 0.62f));
        colors.put('f', white(0.75f, 0.66f));
        colors.put('s', white(0.25f, 0.6f));
        int n = rows.length;
        Bitmap b = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888);
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                Integer c = colors.get(rows[y].charAt(x));
                if (c != null) b.setPixel(x, y, c);
            }
        }
        art.put(key, b);
        return b;
    }

    private final RectF dst = new RectF();

    @Override
    protected void onDraw(Canvas canvas) {
        if (captured) {
            float r = STICK_RADIUS * size * dp, k = KNOB * size * dp / 2;
            dst.set(stickCenter[0] - r, stickCenter[1] - r, stickCenter[0] + r, stickCenter[1] + r);
            canvas.drawBitmap(stickArt(false), null, dst, pixels);
            dst.set(knobCenter[0] - k, knobCenter[1] - k, knobCenter[0] + k, knobCenter[1] + k);
            canvas.drawBitmap(stickArt(true), null, dst, pixels);
        }
        for (Button b : buttons) {
            if (b.hidden) continue;
            canvas.drawBitmap(buttonArt(b.symbol, b.lit || b.on), null, b.frame, pixels);
        }
        if (keyboardShown) drawTyped(canvas);
    }

    /** What's being typed, in a strip near the top: the keyboard covers the game's chat line and text boxes. */
    private void drawTyped(Canvas canvas) {
        typedPaint.setColor(0xFFFFFFFF);
        typedPaint.setTextSize(16 * dp);
        stripPaint.setColor(0xCC000000);
        String text = typed.length() == 0 ? "Type here" : typed + "_";
        if (typed.length() == 0) typedPaint.setColor(0xFFAAAAAA);
        float max = getWidth() - 48 * dp;
        // Too long for the strip: its end, which is where the typing is.
        while (text.length() > 1 && typedPaint.measureText(text) > max - 24 * dp) text = text.substring(1);
        float w = Math.min(max, typedPaint.measureText(text) + 24 * dp), h = 32 * dp;
        float left = (getWidth() - w) / 2, top = 58 * dp;
        canvas.drawRect(left, top, left + w, top + h, stripPaint);
        canvas.drawText(text, left + 12 * dp, top + h / 2 + 6 * dp, typedPaint);
    }
}
