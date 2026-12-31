package xyz.playvesper.android;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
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
import android.view.InputDevice;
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
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * Vesper's touch controls, the same as Vesper for iOS (VesperHorizonControls.m), for Horizon and the Java engine.
 * Where the controls are and which there are is the player's layout (TouchLayout, made in ControlsEditor); by
 * default a joystick bottom left (pushed past its edge: sprint), jump and sneak bottom right, view, chat and pause
 * at the top, the inventory beside the hotbar. Tap the world to use or hit, hold it to break, drag to look; tap a
 * hotbar slot to pick it, hold it to drop. In menus a finger points and clicks, a second finger scrolls, and the
 * top corners have Back, Edit controls and (for the Java engine's menus) the keyboard.
 *
 * It lives in a window of its own over the game's (NativeActivity hands its own window's input to the game), and
 * sends keys and the mouse through Horizon's JNI calls, as a keyboard and mouse would.
 */
final class Controls extends View {
    // Sizes at the default control size (1.0), in dp; the Controls size setting scales them (and each control's
    // own size in the layout).
    private static final float KNOB = 54f / 124, TOP = 32, LOOK_SCALE = 2.2f, TAP_MOVE = 12;
    private static final long HOLD = 320, TAP = 280, DROP_HOLD = 450, DROP_REPEAT = 220;

    private enum Role { NONE, STICK, LOOK, BUTTON, POINT, SCROLL, HOTBAR }

    /** A control on the screen: one of the layout's, or one of the menus' own (Back, Edit, Keyboard). */
    private static final class Button {
        final String name, action, symbol;
        final boolean menu, toggle;
        TouchLayout.Item item; // null for the menus' own
        boolean on, lit, hidden;
        final RectF frame = new RectF();

        Button(String name, String symbol, String action, boolean menu, boolean toggle) {
            this.name = name;
            this.symbol = symbol;
            this.action = action;
            this.menu = menu;
            this.toggle = toggle;
        }

        static Button of(TouchLayout.Item it) {
            Button b = new Button(it.id, TouchLayout.kind(it.kind).glyph, it.press(), false, it.toggle);
            b.item = it;
            return b;
        }

        boolean isKind(String kind) {
            return item != null && kind.equals(item.kind);
        }

        /** Whether it still does what this item says: the same control, pressing the same thing the same way. */
        boolean does(TouchLayout.Item it) {
            return name.equals(it.id) && isKind(it.kind) && action.equals(it.press()) && toggle == it.toggle;
        }

        /** Presses a key, a hotbar slot, or (with `mouse`) a mouse button; not Escape. */
        boolean presses(boolean mouse) {
            return action.startsWith("key:") && !action.equals("key:" + GameInput.K_ESCAPE) || action.startsWith("slot:")
                    || mouse && action.startsWith("mouse:");
        }
    }

    private static final class Touch {
        Role role = Role.NONE;
        float startX, startY, lastX, lastY;
        long began;
        boolean holding, pressed, releaseOnPress;
        boolean momentary; // a toggle pressed like a plain button, for Key Binds
        int holdButton; // the mouse button a held look touch holds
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
    // The layout's controls, then the menus' own.
    private final List<Button> buttons = new ArrayList<>();
    private final List<Button> menuButtons = new ArrayList<>();
    // Talk and the voice chat's menu, at the top while the server has voice chat, unless the layout has its own.
    private final Button talk = new Button("Talk", "mic", "talk:0", false, false);
    private final Button voice = new Button("Voice", "voice", "voice:0", false, false);
    private int voiceState; // GameInput.VOICE_*
    private long talkTapped;
    private boolean micAsked, micAllowed;
    private final File layoutFile;
    private long layoutStamp = -1;
    private int ticks;
    private boolean defaultLayout;
    private Button stick; // the layout's joystick, if it has one
    private Button hotbar; // the layout's hotbar: a tap on it picks a slot
    // Tap the world to use, hold it to attack (off when someone plays with the Attack and Use buttons).
    private boolean screenGestures = true;
    private final Set<Integer> stickKeys = new HashSet<>();
    private final Paint pixels = new Paint();
    // What's been typed since the keyboard came up: drawn above it, since it covers the game's text box.
    private final StringBuilder typed = new StringBuilder();
    private final Paint stripPaint = new Paint(), typedPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Runnable overlayFocusOff = () -> input.overlayFocus(false);
    private final float[] stickCenter = new float[2], knobCenter = new float[2];
    private float stickRadius;
    private boolean captured, attached, textWanted, keyboardShown;
    // The game's Key Binds screen waits for a key: the buttons show over the menu, to press one.
    private boolean keyWanted;
    // A game controller (Gamepad) or a mouse was used last: the controls step aside until a touch.
    private boolean padInUse;
    // A real mouse was used last. Playing, this window has the focus and holds the pointer, so the mouse only moves
    // the view; in a menu it points. Its buttons the game has been told are down, as Android's bits.
    private boolean mouseInUse;
    private int mouseButtons;
    private float padX, padY;
    private int padFingers;
    private int guiScale;
    private long guiScaleRead;

    private final Runnable modeTick = new Runnable() {
        @Override
        public void run() {
            // The editor saved a new layout: use it now.
            if (++ticks % 5 == 0 && stamp() != layoutStamp) loadLayout();
            refreshMode();
            updateSlide();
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

        // The menus' own, in the top corners: Back (Escape), Edit controls, and, for a game that doesn't say when
        // a text field has the focus (the Java engine), the keyboard.
        menuButtons.add(new Button("Back", "back", "key:" + GameInput.K_ESCAPE, true, false));
        menuButtons.add(new Button("Edit", "edit", "edit:0", true, false));
        menuButtons.add(new Button("Keyboard", "chat", "keyboard:0", true, false));
        // Move: the joystick (and Jump, Sneak, Sprint, custom keys) in a menu too, for screens you move around in
        // with the mouse free, like a replay mod's free camera. Taps elsewhere still click.
        menuButtons.add(new Button("Move", "move", "move:0", true, true));
        // Shift: held while on, so a tap on a slot moves the stack straight across (shift-click) and a tap on
        // a crafting result crafts all it can. Off again when the menu closes.
        menuButtons.add(new Button("Shift", "shift", "key:" + GameInput.K_SHIFT, true, true));
        layoutFile = TouchLayout.file(activity);
        loadLayout();
    }

    private long stamp() {
        return layoutFile.isFile() ? layoutFile.lastModified() ^ layoutFile.length() : 0;
    }

    /** The player's layout (or the default one, placed for this screen in layout()). */
    private void loadLayout() {
        layoutStamp = stamp();
        List<TouchLayout.Item> items = TouchLayout.read(layoutFile);
        screenGestures = TouchLayout.screenGestures(layoutFile);
        defaultLayout = items == null;
        if (defaultLayout) {
            if (getWidth() == 0) {
                setButtons(new ArrayList<>());
                return;
            }
            items = TouchLayout.defaults(screen());
        }
        setButtons(items);
        if (getWidth() > 0) layout();
    }

    private void setButtons(List<TouchLayout.Item> items) {
        // Same controls (the default layout placed again): keep what's held and toggled.
        boolean same = items.size() == buttons.size();
        for (int i = 0; same && i < items.size(); i++) same = buttons.get(i).does(items.get(i));
        if (same) {
            for (int i = 0; i < items.size(); i++) buttons.get(i).item = items.get(i);
            return;
        }
        releaseAll();
        for (Button b : buttons) if (b.on) perform(b.action, false);
        buttons.clear();
        stick = null;
        hotbar = null;
        for (TouchLayout.Item it : items) {
            Button b = Button.of(it);
            buttons.add(b);
            if (it.kind.equals("joystick")) stick = b;
            if (it.kind.equals("hotbar")) hotbar = b;
        }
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
        for (Button b : menuButtons) if (b.name.equals(name)) return b;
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

    private TouchLayout.Screen screen() {
        return new TouchLayout.Screen(getWidth(), getHeight(), dp, size * dp, safe(), hotbarRect());
    }

    private void layout() {
        if (getWidth() == 0) return;
        TouchLayout.Screen s = screen();
        // The default layout follows the screen (and the inventory the game's GUI scale).
        if (defaultLayout) setButtons(TouchLayout.defaults(s));
        for (Button b : buttons) b.frame.set(s.frame(b.item));
        placeHotbar(s);
        if (stick != null) {
            stickCenter[0] = stick.frame.centerX();
            stickCenter[1] = stick.frame.centerY();
            stickRadius = stick.frame.width() / 2;
            if (stickTouch() == null) {
                knobCenter[0] = stickCenter[0];
                knobCenter[1] = stickCenter[1];
            }
        }
        float t = TOP * s.u, left = s.left(), right = s.right(), top = s.top();
        named("Back").frame.set(left, top, left + t, top + t);
        named("Move").frame.set(left + t + 8 * s.u, top, left + 2 * t + 8 * s.u, top + t);
        named("Shift").frame.set(left + 2 * (t + 8 * s.u), top, left + 3 * t + 16 * s.u, top + t);
        Button keyboard = named("Keyboard");
        keyboard.frame.set(right - t, top, right, top + t);
        float editRight = keyboard.hidden ? right : right - t - 8 * s.u;
        named("Edit").frame.set(editRight - t, top, editRight, top + t);
        // Talk and Voice right of the default layout's top row, past any button that's there.
        float step = t + 4 * s.u, x = getWidth() / 2f + 1.5f * t + 12 * s.u;
        for (Button b : new Button[]{talk, voice}) {
            boolean taken = true;
            while (taken && x + t + step <= right) {
                taken = false;
                for (Button o : buttons) taken |= o.frame.intersects(x, top, x + t, top + t);
                if (taken) x += step;
            }
            b.frame.set(x, top, x + t, top + t);
            x += step;
        }
    }

    @Override
    protected void onSizeChanged(int w, int h, int ow, int oh) {
        super.onSizeChanged(w, h, ow, oh);
        if (defaultLayout && buttons.isEmpty()) loadLayout();
        layout();
    }

    // ---------- hotbar ----------

    /** The GUI scale in the game's options (0: automatic), read again at most every 2 s. */
    private int guiScaleSetting() {
        long now = SystemClock.uptimeMillis();
        if (now - guiScaleRead < 2000 || optionsPath == null) return guiScale;
        guiScaleRead = now;
        guiScale = TouchLayout.guiScale(optionsPath);
        return guiScale;
    }

    /**
     * Where the game draws its hotbar, in this view's pixels (the game's too: both fill the screen).
     * Minecraft's GUI scale is the largest whole number (up to the setting) that keeps the screen at least
     * 320 x 240 GUI pixels, and the hotbar is 182 x 22 of them, centred at the bottom.
     */
    private RectF hotbarRect() {
        return TouchLayout.hotbar(getWidth(), getHeight(), guiScaleSetting());
    }

    /** Has the game draw its hotbar where the layout puts it (Mojang's can't: there it stays where it is). */
    private void placeHotbar(TouchLayout.Screen s) {
        if (!input.movesHotbar()) {
            if (hotbar != null) hotbar.frame.set(s.hotbar);
            return;
        }
        if (hotbar == null || !hotbar.item.placed) input.hotbarPlace(0, 0, 0);
        else input.hotbarPlace(hotbar.frame.left / s.w, hotbar.frame.top / s.h, hotbar.frame.width() / s.w);
    }

    private int slotAt(float x, float y) {
        if (hotbar == null) return -1;
        RectF r = hotbar.frame;
        if (x < r.left || x >= r.right || y < r.top - 8 * dp || y > r.bottom + 8 * dp) return -1;
        return Math.min(8, Math.max(0, (int) Math.floor((x - r.left) / (r.width() / 9))));
    }

    // The hotbar slot last picked with the controls, outlined on its slot button (-1: none yet).
    private int selectedSlot = -1;

    private void selectSlot(int slot) {
        if (slot < 0) return;
        selectedSlot = slot;
        input.key(GameInput.K_1 + slot, true);
        input.key(GameInput.K_1 + slot, false);
    }

    // ---------- mode ----------

    private void refreshMode() {
        boolean now = input.captured();
        boolean pad = Gamepad.inUse() || mouseInUse;
        boolean wanted = !now && input.keyWanted();
        boolean changed = now != captured || pad != padInUse || wanted != keyWanted;
        captured = now;
        keyWanted = wanted;
        padInUse = pad;
        Button move = named("Move");
        if (captured) move.on = false; // playing has the joystick anyway; a later menu starts without it
        boolean moving = !captured && move.on;
        for (Button b : buttons) {
            b.hidden = b.isKind("joystick") || b.isKind("hotbar")
                    || !(captured || moving && b.presses(false) || keyWanted && b.presses(true));
        }
        for (Button b : menuButtons) b.hidden = captured || keyWanted && !b.name.equals("Back");
        refreshVoice();
        named("Keyboard").hidden = captured || keyWanted || !(input instanceof JavaInput) || !((JavaInput) input).keyboardButton();
        if (pad) {
            for (Button b : buttons) b.hidden = true;
            for (Button b : menuButtons) b.hidden = true;
            talk.hidden = voice.hidden = true;
        }
        if (changed) {
            releaseAll();
            pressMouse(0);
            Button shift = named("Shift");
            if (shift.on) { shift.on = false; perform(shift.action, false); }
            // A toggled Attack or Use goes up: a menu (or play again) starts with no mouse button held.
            for (Button b : buttons) {
                if (b.on && b.action != null && b.action.startsWith("mouse:")) { b.on = false; perform(b.action, false); }
            }
            layout();
        }
        layout(); // the inventory follows the game's GUI scale, Edit the keyboard button
        // With a controller in use the game's own pad keyboard types; a touch (in the box) brings the phone's back.
        boolean wants = input.textFocused() && !Gamepad.inUse();
        if (wants && !textWanted) showKeyboard();
        else if (!wants && textWanted) hideKeyboard();
        textWanted = wants;
        holdMouse();
        invalidate();
    }

    /** Talk and Voice show while the server has voice chat; Talk is lit while the microphone is on. */
    private void refreshVoice() {
        voiceState = input.voiceState();
        boolean here = (voiceState & GameInput.VOICE_HERE) != 0, on = (voiceState & GameInput.VOICE_TALK) != 0;
        // Just tapped: the voice chat may not have heard yet, so the light stays where the tap put it.
        if (SystemClock.uptimeMillis() - talkTapped > 400) lightTalk(on);
        talk.hidden = voice.hidden = !here || !captured;
        for (Button b : buttons) {
            if (b.isKind("talk")) talk.hidden = true;
            else if (b.isKind("voice")) voice.hidden = true;
            else continue;
            if (!here) b.hidden = true;
        }
        if ((voiceState & GameInput.VOICE_MIC) != 0 && !micAllowed) askMicrophone();
    }

    private void lightTalk(boolean on) {
        talk.on = on;
        for (Button b : buttons) if (b.isKind("talk")) b.on = on;
    }

    /** The voice chat wants the microphone: Android asks the player the first time (and again after a no, on a tap). */
    private void askMicrophone() {
        String mic = android.Manifest.permission.RECORD_AUDIO;
        if (activity.checkSelfPermission(mic) == android.content.pm.PackageManager.PERMISSION_GRANTED) {
            micAllowed = true;
            input.voiceMic(1);
        } else if (!micAsked) {
            micAsked = true;
            activity.requestPermissions(new String[]{mic}, MIC_REQUEST);
        }
    }

    static final int MIC_REQUEST = 41;

    /** The player's answer (GameActivity). */
    void micAnswered() {
        askMicrophone();
        if (!micAllowed) input.voiceMic(2);
    }

    /** A controller took over from touch (Gamepad, on the UI thread): hide now, not at the next tick. */
    void padTookOver() {
        if (attached) refreshMode();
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
            case "slot": if (down) selectSlot(n); break;
            case "edit":
                if (down) openEditor();
                break;
            case "talk":
                if (!down) break;
                boolean on = !talk.on;
                if (on && !micAllowed) {
                    micAsked = false;
                    input.voiceMic(0);
                }
                input.voiceTalk(on);
                talkTapped = SystemClock.uptimeMillis();
                lightTalk(on);
                break;
            case "voice":
                if (down) input.voiceMenu();
                break;
            case "move": // the Move toggle, on (down) or off
                if (!down) {
                    for (int i = 0; i < touches.size(); i++) if (touches.valueAt(i).role == Role.STICK) touches.valueAt(i).role = Role.NONE;
                    setStickKeys(new HashSet<>());
                    knobCenter[0] = stickCenter[0];
                    knobCenter[1] = stickCenter[1];
                }
                refreshMode();
                break;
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

    /** The controls editor, over the game; the layout it saves is used as soon as it's back. */
    private void openEditor() {
        ui.post(() -> {
            releaseAll();
            try {
                activity.startActivity(new android.content.Intent(activity, ControlsEditor.class)
                        .putExtra(ControlsEditor.EXTRA_SIZE, (double) size / (isTablet(activity) ? 1.2f : 1f))
                        .putExtra(ControlsEditor.EXTRA_OPTIONS, optionsPath));
            } catch (RuntimeException e) {
                System.err.println("Vesper: couldn't open the controls editor: " + e);
            }
        });
    }

    private final int[] here = new int[2], game = new int[2];

    /** The pointer at (x, y) of this view, in the game window's pixels. */
    private void pointAt(float x, float y) {
        getLocationOnScreen(here);
        activity.getWindow().getDecorView().getLocationOnScreen(game);
        input.pointer(x + here[0] - game[0], y + here[1] - game[1] + slid); // the game may be slid up
    }

    // ---------- sliding the game above the keyboard ----------
    // While typing, the game slides up so its text box (chat, a command, a sign) sits just above the keyboard,
    // as the iPhone app does. The box's place comes from the game when it says (SDL's text input area, Horizon);
    // otherwise it's taken to be at the bottom, where chat and commands are, and the strip shows the typing too.
    // Horizon draws straight into its window (NativeActivity), which can't be slid this way: there, the strip.

    private float slid; // how far the game is slid up, in pixels

    private boolean canSlide() {
        return !(activity instanceof android.app.NativeActivity);
    }

    private View gameView() {
        android.view.ViewGroup content = activity.findViewById(android.R.id.content);
        return content == null || content.getChildCount() == 0 ? null : content.getChildAt(0);
    }

    /** The keyboard's height over the bottom of the screen, in pixels (0 when it's down). */
    private int imeHeight() {
        WindowInsets w = getRootWindowInsets();
        if (Build.VERSION.SDK_INT >= 30 && w != null) return w.getInsets(WindowInsets.Type.ime()).bottom;
        Rect r = new Rect();
        getWindowVisibleDisplayFrame(r);
        return Math.max(0, getRootView().getHeight() - r.bottom);
    }

    private boolean boxKnown() {
        return input.textArea(new double[4]);
    }

    private void updateSlide() {
        View g = canSlide() ? gameView() : null;
        if (g == null) return;
        float target = 0;
        int ime = keyboardShown ? imeHeight() : 0;
        if (ime > 0) {
            double[] a = new double[4];
            float bottom = input.textArea(a) ? (float) (a[1] + a[3]) : g.getHeight();
            float keyboardTop = g.getHeight() - ime;
            target = Math.max(0, Math.min(ime, bottom + 6 * dp - keyboardTop));
        }
        if (target == slid) return;
        slid = target;
        g.animate().translationY(-target).setDuration(140).start();
        invalidate();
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
        float radius = stickRadius;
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

    /** A touch that takes the joystick: near it, while no other finger has it. */
    private boolean onStick(float x, float y) {
        return stick != null && Math.hypot(x - stickCenter[0], y - stickCenter[1]) < stickRadius * 1.6f && stickTouch() == null;
    }

    private void begin(int id, float x, float y) {
        Touch s = new Touch();
        s.startX = s.lastX = x;
        s.startY = s.lastY = y;
        s.began = SystemClock.uptimeMillis();
        touches.put(id, s);

        float pad = 6 * dp;
        List<Button> all = new ArrayList<>(menuButtons);
        for (int i = buttons.size() - 1; i >= 0; i--) all.add(buttons.get(i)); // the one drawn on top first
        all.add(talk);
        all.add(voice);
        for (Button b : all) {
            if (b.hidden || !(x >= b.frame.left - pad && x <= b.frame.right + pad && y >= b.frame.top - pad && y <= b.frame.bottom + pad)) continue;
            s.role = Role.BUTTON;
            s.button = b;
            s.momentary = keyWanted;
            if (b.toggle && !s.momentary) {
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
            if (named("Move").on && onStick(x, y)) {
                s.role = Role.STICK;
                moveStick(x, y);
                return;
            }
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

        if (onStick(x, y)) {
            s.role = Role.STICK;
            moveStick(x, y);
            return;
        }

        s.role = Role.LOOK;
        s.holdTask = () -> {
            if (!screenGestures || s.role != Role.LOOK || Math.hypot(s.lastX - s.startX, s.lastY - s.startY) > TAP_MOVE * dp) return;
            s.holding = true; // held still: eat, drink, block or draw a bow with such an item in hand, else break
            s.holdButton = input.holdUses() ? GameInput.RIGHT : GameInput.LEFT;
            input.mouseButton(s.holdButton, true);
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
            // Attack and Use turn the camera while held, as on phone Minecraft: aim with the shield up, or while
            // breaking, with the same thumb (the editor turns that off per button).
            case BUTTON:
                if (s.button.action.startsWith("mouse:") && (s.button.item == null || s.button.item.look)) input.look((x - px) / dp * LOOK_SCALE, (y - py) / dp * LOOK_SCALE);
                break;
            case POINT: pointAt(x, y); break;
            case HOTBAR: {
                RectF bar = hotbar == null ? hotbarRect() : hotbar.frame;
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
                if (!s.button.toggle || s.momentary) perform(s.button.action, false);
                s.button.lit = false;
                break;
            case STICK:
                setStickKeys(new HashSet<>());
                knobCenter[0] = stickCenter[0];
                knobCenter[1] = stickCenter[1];
                break;
            case LOOK:
                if (s.holding) {
                    input.mouseButton(s.holdButton, false);
                } else if (screenGestures && !cancelled && SystemClock.uptimeMillis() - s.began < TAP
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
        if (mouse(e)) return true;
        int action = e.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN) {
            // Back from a controller or a mouse: the controls show again before this touch is placed.
            Gamepad.touched();
            mouseInUse = false;
            if (padInUse) refreshMode();
        }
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

    // ---------- a real mouse ----------

    /** A mouse's event, or a touchpad's (which point as one): true when it was taken. */
    private boolean mouse(MotionEvent e) {
        if (!e.isFromSource(InputDevice.SOURCE_MOUSE) || e.getToolType(0) == MotionEvent.TOOL_TYPE_STYLUS) return false;
        int action = e.getActionMasked();
        if (touches.size() > 0 && !mouseInUse) return true; // nudged while a finger plays
        if (action == MotionEvent.ACTION_HOVER_EXIT) return true;
        if (!mouseInUse) {
            mouseInUse = true;
            refreshMode();
        }
        if (!captured) pointAt(e.getX(), e.getY());
        if (action == MotionEvent.ACTION_SCROLL) {
            input.scroll(e.getAxisValue(MotionEvent.AXIS_VSCROLL));
            return true;
        }
        int buttons = e.getButtonState();
        if (action == MotionEvent.ACTION_DOWN && buttons == 0) buttons = MotionEvent.BUTTON_PRIMARY; // a touchpad's tap
        if (action == MotionEvent.ACTION_MOVE && buttons == 0) buttons = mouseButtons;
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) buttons = 0;
        pressMouse(buttons);
        if (action == MotionEvent.ACTION_UP && !captured) keyboardAgainAt(e.getX(), e.getY());
        return true;
    }

    /** Tells the game which of the mouse's buttons went down or up. */
    private void pressMouse(int buttons) {
        int[] bits = {MotionEvent.BUTTON_PRIMARY, MotionEvent.BUTTON_SECONDARY, MotionEvent.BUTTON_TERTIARY};
        int was = mouseButtons;
        mouseButtons = buttons;
        for (int i = 0; i < bits.length; i++) {
            if (((was ^ buttons) & bits[i]) != 0) input.mouseButton(i, (buttons & bits[i]) != 0);
        }
    }

    /** The mouse while the pointer is held (playing): how far it moved, not where it is. */
    @Override
    public boolean onCapturedPointerEvent(MotionEvent e) {
        int action = e.getActionMasked();
        if (action == MotionEvent.ACTION_SCROLL) {
            input.scroll(e.getAxisValue(MotionEvent.AXIS_VSCROLL));
            return true;
        }
        if (e.isFromSource(InputDevice.SOURCE_TOUCHPAD)) {
            // A touchpad gives its fingers' places: one looks around, two scroll.
            int fingers = e.getPointerCount();
            float x = e.getX(), y = e.getY();
            if (action == MotionEvent.ACTION_MOVE && fingers == padFingers) {
                if (fingers == 1) {
                    input.look(x - padX, y - padY);
                } else if (Math.abs(y - padY) >= 60) {
                    input.scroll(y > padY ? 1 : -1);
                } else {
                    return true; // not far enough yet: measured from the same place
                }
            }
            padX = x;
            padY = y;
            padFingers = action == MotionEvent.ACTION_POINTER_UP || action == MotionEvent.ACTION_UP ? 0 : fingers;
        } else if (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_HOVER_MOVE) {
            float dx = e.getX(), dy = e.getY();
            for (int i = 0; i < e.getHistorySize(); i++) {
                dx += e.getHistoricalX(i);
                dy += e.getHistoricalY(i);
            }
            if (dx != 0 || dy != 0) input.look(dx, dy);
        }
        pressMouse(action == MotionEvent.ACTION_CANCEL ? 0 : e.getButtonState());
        return true;
    }

    /** Takes the focus while a mouse is used (Android lets only the focused window hold the pointer), and the pointer. */
    private void holdMouse() {
        boolean focusable = (lp.flags & WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) == 0;
        if (mouseInUse && !focusable) {
            ui.removeCallbacks(overlayFocusOff);
            input.overlayFocus(true);
            setWindowFocusable(true);
            requestFocus();
        } else if (!mouseInUse && focusable && !textWanted) {
            setWindowFocusable(false);
            ui.postDelayed(overlayFocusOff, 500);
        }
        boolean hold = mouseInUse && captured;
        if (hold && !hasPointerCapture() && hasWindowFocus()) requestPointerCapture();
        else if (!hold && hasPointerCapture()) releasePointerCapture();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (!hasFocus) {
            MouseKeys.rest();
            pressMouse(0);
            return;
        }
        hideBars();
        if (attached) holdMouse();
    }

    /** The system bars follow the focused window, which this is while a mouse is used. */
    @SuppressWarnings("deprecation")
    private void hideBars() {
        if (Build.VERSION.SDK_INT >= 30) {
            android.view.WindowInsetsController c = getWindowInsetsController();
            if (c != null) {
                c.setSystemBarsBehavior(android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                c.hide(WindowInsets.Type.statusBars() | WindowInsets.Type.navigationBars());
            }
        } else {
            setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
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
        if (mouseInUse) return; // the mouse keeps the focus here
        setWindowFocusable(false);
        // Once the game window has its focus back.
        ui.postDelayed(overlayFocusOff, 500);
    }

    private void keyboardAgainAt(float x, float y) {
        if (keyboardShown || !input.textFocused()) return;
        if ((voiceState & GameInput.VOICE_TYPING) != 0) { // its box's place isn't known
            showKeyboard();
            return;
        }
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

    // While the keyboard is up this window has the focus, and a controller's events come here: to Gamepad too.
    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        return Gamepad.key(event) || MouseKeys.key(event) || super.dispatchKeyEvent(event);
    }

    /** A real keyboard's key while a text box has the focus and the game's window still has the keys. */
    boolean typeKey(KeyEvent event) {
        return event.getAction() == KeyEvent.ACTION_DOWN && event.getKeyCode() != KeyEvent.KEYCODE_BACK
                && input.textFocused() && onKeyDown(event.getKeyCode(), event);
    }

    @Override
    public boolean dispatchGenericMotionEvent(MotionEvent event) {
        return Gamepad.motion(event) || mouse(event) || super.dispatchGenericMotionEvent(event);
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

    // ---------- drawing: pixel art (ControlArt), like phone Minecraft's buttons ----------

    private final RectF dst = new RectF();

    @Override
    protected void onDraw(Canvas canvas) {
        if (!padInUse && (captured || named("Move").on) && stick != null) {
            pixels.setAlpha(Math.round(stick.item.opacity * 255));
            float r = stickRadius, k = KNOB * stickRadius;
            dst.set(stickCenter[0] - r, stickCenter[1] - r, stickCenter[0] + r, stickCenter[1] + r);
            canvas.drawBitmap(ControlArt.stick(false), null, dst, pixels);
            dst.set(knobCenter[0] - k, knobCenter[1] - k, knobCenter[0] + k, knobCenter[1] + k);
            canvas.drawBitmap(ControlArt.stick(true), null, dst, pixels);
        }
        for (Button b : buttons) {
            if (b.hidden) continue;
            pixels.setAlpha(Math.round(b.item.opacity * 255));
            if (b.item.showsText()) ControlArt.key(canvas, b.frame, b.item.text(), b.lit || b.on, pixels);
            else if (b.isKind("slot")) ControlArt.slot(canvas, b.frame, b.item.slot, b.lit, selectedSlot == b.item.slot - 1, pixels);
            else ControlArt.button(canvas, b.frame, b.symbol, b.lit || b.on, pixels);
        }
        pixels.setAlpha(255);
        for (Button b : menuButtons) {
            if (!b.hidden) canvas.drawBitmap(ControlArt.button(b.symbol, b.lit || b.on), null, b.frame, pixels);
        }
        for (Button b : new Button[]{talk, voice}) {
            if (!b.hidden) canvas.drawBitmap(ControlArt.button(b.symbol, b.lit || b.on), null, b.frame, pixels);
        }
        // The strip, unless the game's own box is in sight above the keyboard (the voice chat's are at the top).
        if (keyboardShown && (voiceState & GameInput.VOICE_TYPING) == 0 && !(canSlide() && slid > 0 && boxKnown())) drawTyped(canvas);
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
