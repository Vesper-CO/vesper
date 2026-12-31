package xyz.playvesper.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.DashPathEffect;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.text.Editable;
import android.text.InputFilter;
import android.text.InputType;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.DisplayCutout;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.AdapterView;
import android.widget.ArrayAdapter;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.Random;

/**
 * The touch controls editor, like desktop Vesper's in-game HUD editor: the controls over a dimmed game, to drag
 * about (snapping to the centre lines), tap to change (size, width and height, also by the handle at its corner,
 * opacity, toggle, the key or mouse button it presses, its label) or
 * remove (or drag onto the bin), Add for more, Reset to go back to the default layout. Done saves the layout
 * (TouchLayout), which a running game uses as soon as it's back. Opened from the launcher, or from the game's
 * menus (the Edit button), over the game.
 */
public final class ControlsEditor extends Activity {
    static final String EXTRA_SIZE = "size", EXTRA_OPTIONS = "options";
    private static final int ACCENT = 0xFF8B7CFF, PANEL = 0xE6141221, LINE = 0x33FFFFFF;

    private float dp;
    private double sizeSetting;
    private String optionsPath;
    private File file;
    private List<TouchLayout.Item> items;
    // The default layout, not moved since: saved as no file, so it keeps following the screen.
    private boolean pristine, dirty, screenGestures;
    private TouchLayout.Item selected;
    private EditorView stage;
    private LinearLayout toolbar, panel;
    private Switch gestures;
    private FrameLayout palette;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        dp = getResources().getDisplayMetrics().density;
        Intent in = getIntent();
        sizeSetting = in.getDoubleExtra(EXTRA_SIZE, Game.controlsSize(this));
        optionsPath = in.getStringExtra(EXTRA_OPTIONS);
        if (optionsPath == null) optionsPath = new File(Game.gameDir(this), "options.txt").getPath();
        file = TouchLayout.file(this);
        items = TouchLayout.read(file);
        pristine = items == null;
        screenGestures = TouchLayout.screenGestures(file);

        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (Build.VERSION.SDK_INT >= 28) {
            WindowManager.LayoutParams lp = getWindow().getAttributes();
            lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
            getWindow().setAttributes(lp);
        }
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);
        hideBars();

        FrameLayout root = new FrameLayout(this);
        stage = new EditorView(this);
        root.addView(stage, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        toolbar = new LinearLayout(this);
        toolbar.setOrientation(LinearLayout.HORIZONTAL);
        toolbar.setGravity(Gravity.CENTER);
        toolbar.addView(chip("Cancel", false, v -> cancel()));
        toolbar.addView(chip("Reset", false, v -> confirmReset()));
        toolbar.addView(chip("+ Add", false, v -> showPalette()));
        toolbar.addView(chip("Share", false, v -> share()));
        toolbar.addView(chip("Done", true, v -> done()));
        FrameLayout.LayoutParams tl = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL | Gravity.TOP);
        root.addView(toolbar, tl);

        // Under the toolbar: whether the screen itself attacks and uses, for people who'd rather use the buttons.
        gestures = new Switch(this);
        gestures.setText("Tap and hold the screen to attack and use");
        gestures.setTextColor(Color.WHITE);
        gestures.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        gestures.setChecked(screenGestures);
        gestures.setSwitchPadding(px(10));
        gestures.setPadding(px(14), px(4), px(10), px(4));
        gestures.setBackground(box(PANEL, px(12)));
        gestures.setThumbTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked}, {}}, new int[]{ACCENT, 0xFFCFCBE6}));
        gestures.setTrackTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked}, {}}, new int[]{0x998B7CFF, 0x55FFFFFF}));
        gestures.setOnCheckedChangeListener((b, on) -> {
            if (on == screenGestures) return;
            screenGestures = on;
            changed();
        });
        root.addView(gestures, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL | Gravity.TOP));

        panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        int p = px(14);
        panel.setPadding(p, px(10), p, px(10));
        panel.setBackground(box(PANEL, px(14)));
        panel.setVisibility(View.GONE);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(panel);
        scroll.setTag("panelScroll");
        root.addView(scroll, new FrameLayout.LayoutParams(px(250), ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_VERTICAL | Gravity.START));

        palette = new FrameLayout(this);
        palette.setBackgroundColor(0x99000000);
        palette.setVisibility(View.GONE);
        palette.setOnClickListener(v -> palette.setVisibility(View.GONE));
        root.addView(palette, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        setContentView(root);
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) hideBars();
    }

    @SuppressWarnings("deprecation")
    private void hideBars() {
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (palette.getVisibility() == View.VISIBLE) palette.setVisibility(View.GONE);
        else if (selected != null) select(null);
        else cancel();
    }

    // ---------- the layout ----------

    private TouchLayout.Screen screen() {
        Rect safe = new Rect();
        WindowInsets insets = stage.getRootWindowInsets();
        if (insets != null && Build.VERSION.SDK_INT >= 28) {
            DisplayCutout cut = insets.getDisplayCutout();
            if (cut != null) safe.set(cut.getSafeInsetLeft(), cut.getSafeInsetTop(), cut.getSafeInsetRight(), cut.getSafeInsetBottom());
        }
        float w = stage.getWidth(), h = stage.getHeight();
        boolean tablet = getResources().getConfiguration().smallestScreenWidthDp >= 600;
        float u = (float) Math.max(0.6, Math.min(1.6, sizeSetting)) * (tablet ? 1.2f : 1f) * dp;
        return new TouchLayout.Screen(w, h, dp, u, safe, TouchLayout.hotbar(w, h, TouchLayout.guiScale(optionsPath)));
    }

    private void changed() {
        dirty = true;
        pristine = false;
        stage.invalidate();
    }

    private void done() {
        try {
            if (pristine && screenGestures) {
                //noinspection ResultOfMethodCallIgnored
                file.delete();
            } else {
                TouchLayout.write(file, items, screenGestures);
            }
            finish();
        } catch (Exception e) {
            Toast.makeText(this, "Couldn't save the controls: " + e.getMessage(), Toast.LENGTH_LONG).show();
        }
    }

    private void cancel() {
        if (!dirty) {
            finish();
            return;
        }
        new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
                .setTitle("Leave without saving?")
                .setMessage("Your changes to the controls will be lost.")
                .setPositiveButton("Leave", (d, w) -> finish())
                .setNegativeButton("Keep editing", null)
                .show();
    }

    // ---------- sharing layouts: a code to paste, or a file ----------

    private static final int SAVE_FILE = 1, OPEN_FILE = 2;

    private void share() {
        String[] choices = {"Copy the layout code", "Send the layout code", "Save as a file", "Paste a layout code", "Open a layout file"};
        new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
                .setTitle("Share layouts")
                .setItems(choices, (d, which) -> {
                    try {
                        switch (which) {
                            case 0: {
                                android.content.ClipboardManager cb = (android.content.ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
                                cb.setPrimaryClip(android.content.ClipData.newPlainText("Vesper touch controls", code()));
                                Toast.makeText(this, "Copied. Paste it to a friend: they paste it here under Share › Paste a layout code.", Toast.LENGTH_LONG).show();
                                break;
                            }
                            case 1:
                                startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("text/plain")
                                        .putExtra(Intent.EXTRA_TEXT, "My Vesper touch controls. In Vesper, open Edit touch controls › Share › Paste a layout code:\n" + code()),
                                        "Send the layout"));
                                break;
                            case 2:
                                startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                                        .setType("application/json").putExtra(Intent.EXTRA_TITLE, "vesper-controls.json"), SAVE_FILE);
                                break;
                            case 3: {
                                android.content.ClipboardManager cb = (android.content.ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
                                android.content.ClipData clip = cb.getPrimaryClip();
                                CharSequence text = clip != null && clip.getItemCount() > 0 ? clip.getItemAt(0).coerceToText(this) : null;
                                importShared(text == null ? null : text.toString());
                                break;
                            }
                            default:
                                startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                                        .setType("*/*"), OPEN_FILE);
                                break;
                        }
                    } catch (Exception e) {
                        Toast.makeText(this, "Couldn't share the layout: " + e.getMessage(), Toast.LENGTH_LONG).show();
                    }
                })
                .show();
    }

    private String code() throws Exception {
        return TouchLayout.code(items != null ? items : TouchLayout.defaults(screen()), screenGestures);
    }

    @Override
    protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        hideBars();
        if (result != RESULT_OK || data == null || data.getData() == null) return;
        try {
            if (request == SAVE_FILE) {
                String json = TouchLayout.json(items != null ? items : TouchLayout.defaults(screen()), screenGestures);
                try (java.io.OutputStream out = getContentResolver().openOutputStream(data.getData(), "wt")) {
                    out.write(json.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                }
                Toast.makeText(this, "Saved. Open it in Vesper on another phone, iPhone included, under Share › Open a layout file.", Toast.LENGTH_LONG).show();
            } else if (request == OPEN_FILE) {
                try (java.io.InputStream in = getContentResolver().openInputStream(data.getData())) {
                    byte[] b = new byte[256 * 1024];
                    int n = 0, k;
                    while (n < b.length && (k = in.read(b, n, b.length - n)) > 0) n += k;
                    importShared(new String(b, 0, n, java.nio.charset.StandardCharsets.UTF_8));
                }
            }
        } catch (Exception e) {
            Toast.makeText(this, "Couldn't do that: " + e.getMessage(), Toast.LENGTH_LONG).show();
        }
    }

    /** Someone else's layout (a code or the file's JSON), in place of this one once you say so. */
    private void importShared(String text) {
        String json = TouchLayout.fromShared(text);
        List<TouchLayout.Item> got = json == null ? null : TouchLayout.parse(json);
        if (got == null || got.isEmpty()) {
            Toast.makeText(this, "That isn't a Vesper layout. Copy the whole code (it starts with " + TouchLayout.CODE_PREFIX + ") or pick a layout file.", Toast.LENGTH_LONG).show();
            return;
        }
        boolean gesturesThere = TouchLayout.screenGesturesOf(json);
        new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
                .setTitle("Use this layout?")
                .setMessage("It has " + got.size() + " controls and takes the place of yours. Done saves it; Cancel keeps yours.")
                .setPositiveButton("Use it", (d, w) -> {
                    items = got;
                    select(null);
                    gestures.setChecked(gesturesThere);
                    screenGestures = gesturesThere;
                    changed();
                })
                .setNegativeButton("Cancel", null)
                .show();
    }

    private void confirmReset() {
        new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
                .setTitle("Reset the controls?")
                .setMessage("Go back to the default layout: the joystick, jump, sneak, view, chat, pause, the inventory and the hotbar where they started.")
                .setPositiveButton("Reset", (d, w) -> {
                    items = TouchLayout.defaults(screen());
                    select(null);
                    gestures.setChecked(true);
                    changed();
                    pristine = true;
                })
                .setNegativeButton("Cancel", null)
                .show();
    }

    private TouchLayout.Item add(String kind) {
        TouchLayout.Screen s = screen();
        // Below the toolbar and the screen taps switch.
        TouchLayout.Item it = TouchLayout.at(s, kind, s.w / 2, s.h * 0.7f, 1);
        it.id = TouchLayout.newId(items, kind);
        // Not on top of one already in the middle.
        for (int n = 0; n < 8 && occupied(it); n++) it.x += 0.06f;
        if ("key".equals(kind)) {
            it.key = "KeyF";
            it.label = "";
        }
        if ("slot".equals(kind)) {
            // The first slot without a button yet.
            boolean[] used = new boolean[10];
            for (TouchLayout.Item o : items) if ("slot".equals(o.kind)) used[o.slot] = true;
            it.slot = 1;
            while (it.slot < 9 && used[it.slot]) it.slot++;
        }
        if ("hotbar".equals(kind)) {
            it.x = s.hotbar.centerX() / s.w;
            it.y = s.hotbar.centerY() / s.h;
        }
        items.add(it);
        changed();
        return it;
    }

    private boolean occupied(TouchLayout.Item it) {
        for (TouchLayout.Item o : items) if (Math.abs(o.x - it.x) < 0.03f && Math.abs(o.y - it.y) < 0.05f) return true;
        return false;
    }

    // ---------- chrome ----------

    private int px(float v) {
        return Math.round(v * dp);
    }

    private GradientDrawable box(int color, int radius) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(color);
        g.setCornerRadius(radius);
        g.setStroke(Math.max(1, px(1)), LINE);
        return g;
    }

    private TextView chip(String text, boolean primary, View.OnClickListener click) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setTextColor(primary ? 0xFF100C24 : Color.WHITE);
        t.setPadding(px(16), px(9), px(16), px(9));
        t.setBackground(box(primary ? ACCENT : PANEL, px(12)));
        t.setOnClickListener(click);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.setMargins(px(4), 0, px(4), 0);
        t.setLayoutParams(lp);
        return t;
    }

    private TextView label(String text, float sp, boolean bold, int color) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    /** The toolbar in the middle, a little above the crosshair (the corners and edges are the controls'). */
    private void placeToolbar() {
        FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) toolbar.getLayoutParams();
        lp.topMargin = Math.round(stage.getHeight() * 0.30f);
        toolbar.setLayoutParams(lp);
        FrameLayout.LayoutParams g = (FrameLayout.LayoutParams) gestures.getLayoutParams();
        g.topMargin = lp.topMargin + px(56);
        gestures.setLayoutParams(g);
    }

    private void chromeVisible(boolean on) {
        toolbar.setVisibility(on ? View.VISIBLE : View.INVISIBLE);
        gestures.setVisibility(on ? View.VISIBLE : View.INVISIBLE);
        ((View) panel.getParent()).setVisibility(on && selected != null ? View.VISIBLE : View.INVISIBLE);
    }

    private void select(TouchLayout.Item it) {
        selected = it;
        stage.invalidate();
        View scroll = (View) panel.getParent();
        if (it == null) {
            panel.setVisibility(View.GONE);
            scroll.setVisibility(View.GONE);
            return;
        }
        buildPanel(it);
        panel.setVisibility(View.VISIBLE);
        scroll.setVisibility(View.VISIBLE);
        // On the side away from the control.
        FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) scroll.getLayoutParams();
        lp.gravity = Gravity.CENTER_VERTICAL | (it.x > 0.5f ? Gravity.START : Gravity.END);
        int m = px(24);
        lp.setMargins(m, m, m, m);
        scroll.setLayoutParams(lp);
    }

    private interface Changed {
        void to(boolean on);
    }

    /** A switch in the selected control's panel. */
    private void option(String text, boolean on, Changed change) {
        Switch sw = new Switch(this);
        sw.setText(text);
        sw.setTextColor(Color.WHITE);
        sw.setChecked(on);
        sw.setThumbTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked}, {}}, new int[]{ACCENT, 0xFFCFCBE6}));
        sw.setTrackTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked}, {}}, new int[]{0x998B7CFF, 0x55FFFFFF}));
        sw.setPadding(0, px(6), 0, px(6));
        sw.setOnCheckedChangeListener((b, now) -> change.to(now));
        panel.addView(sw);
    }

    private void buildPanel(TouchLayout.Item it) {
        panel.removeAllViews();
        TouchLayout.Kind k = TouchLayout.kind(it.kind);
        panel.addView(label(k.name, 16, true, Color.WHITE));
        if ("hotbar".equals(it.kind)) {
            TextView t = label("Tap a slot to pick it, hold it to drop. Drag the bar to move it: hearts, food and experience go with it. The Java engine keeps it at the bottom.", 13, false, 0xFFBDB8D6);
            t.setPadding(0, px(6), 0, px(6));
            panel.addView(t);
            slider("Size", 40, 250, Math.round((it.placed ? it.size : 1) * 100), v -> {
                place(it);
                it.size = v / 100f;
                changed();
            });
            if (it.placed) {
                panel.addView(wide("Back to the game's place", v -> {
                    it.placed = false;
                    it.size = 1;
                    RectF bar = screen().hotbar;
                    it.x = bar.centerX() / stage.getWidth();
                    it.y = bar.centerY() / stage.getHeight();
                    changed();
                    select(it);
                }));
            }
        } else {
            slider("Size", 40, 250, Math.round(it.size * 100), v -> { it.size = v / 100f; changed(); });
            if (it.canStretch()) {
                int min = Math.round(TouchLayout.MIN_STRETCH * 100), max = Math.round(TouchLayout.MAX_STRETCH * 100);
                slider("Width", min, max, Math.round(it.w * 100), v -> { it.w = v / 100f; changed(); });
                slider("Height", min, max, Math.round(it.h * 100), v -> { it.h = v / 100f; changed(); });
            }
            slider("Opacity", 10, 100, Math.round(it.opacity * 100), v -> { it.opacity = v / 100f; changed(); });
        }
        if (it.canAssign()) presses(it, k);
        if (it.canToggle()) {
            option("Toggle: tap on, tap off", it.toggle, on -> { it.toggle = on; changed(); });
        }
        if (it.canLook()) option("Sliding on it turns the camera", it.look, on -> { it.look = on; changed(); });
        if (it.showsText()) {
            panel.addView(label("Label (blank: the key's name)", 13, false, 0xFFBDB8D6));
            EditText text = new EditText(this);
            text.setSingleLine(true);
            text.setText(it.label);
            text.setTextColor(Color.WHITE);
            text.setHint(TouchLayout.Keys.shortName(it.assigned() ? it.action : it.key));
            text.setHintTextColor(0x66FFFFFF);
            text.setFilters(new InputFilter[]{new InputFilter.LengthFilter(TouchLayout.LABEL)});
            text.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
            text.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN);
            text.addTextChangedListener(new TextWatcher() {
                public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
                public void onTextChanged(CharSequence s, int a, int b, int c) {}
                public void afterTextChanged(Editable s) {
                    it.label = s.toString().trim();
                    changed();
                }
            });
            panel.addView(text);
        }
        if ("slot".equals(it.kind)) {
            panel.addView(label("Hotbar slot", 13, false, 0xFFBDB8D6));
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            for (int n = 1; n <= 9; n++) {
                final int slot = n;
                TextView c = chip(String.valueOf(n), n == it.slot, v -> {
                    it.slot = slot;
                    changed();
                    select(it); // redraws the panel with this slot picked
                });
                c.setPadding(px(7), px(5), px(7), px(5));
                row.addView(c);
            }
            HorizontalScrollView scroll = new HorizontalScrollView(this);
            scroll.addView(row);
            panel.addView(scroll);
        }
        TextView remove = wide("Remove", v -> {
            items.remove(it);
            select(null);
            changed();
        });
        remove.setTextColor(0xFFFF8A8A);
        panel.addView(remove);
    }

    /** A button across the panel. */
    private TextView wide(String text, View.OnClickListener click) {
        TextView t = chip(text, false, click);
        t.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = px(10);
        t.setLayoutParams(lp);
        return t;
    }

    /** What the button presses: its kind's own (a custom button has none), a mouse button or any key. */
    private void presses(TouchLayout.Item it, TouchLayout.Kind k) {
        panel.addView(label("Presses", 13, false, 0xFFBDB8D6));
        boolean custom = "key".equals(it.kind);
        List<String> names = new ArrayList<>(), shown = new ArrayList<>();
        if (!custom) {
            String own = k.mouse >= 0 ? TouchLayout.MOUSE.get(k.mouse) : TouchLayout.Keys.name(k.key);
            names.add("");
            shown.add("Its own: " + TouchLayout.Keys.displayName(own));
        }
        names.addAll(TouchLayout.MOUSE);
        names.addAll(TouchLayout.Keys.NAMES);
        for (String name : names) if (!name.isEmpty()) shown.add(TouchLayout.Keys.displayName(name));
        Spinner keys = new Spinner(this, Spinner.MODE_DIALOG);
        ArrayAdapter<String> adapter = new ArrayAdapter<>(this, android.R.layout.simple_spinner_item, shown);
        adapter.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
        keys.setAdapter(adapter);
        String now = custom && it.action.isEmpty() ? it.key : it.action;
        keys.setSelection(Math.max(0, names.indexOf(now)));
        keys.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener() {
            @Override
            public void onItemSelected(AdapterView<?> parent, View view, int position, long id) {
                String name = names.get(position);
                if (name.equals(now)) return;
                if (custom && !name.startsWith("mouse:")) {
                    it.key = name;
                    it.action = "";
                } else {
                    it.action = name;
                }
                if (!it.canToggle()) it.toggle = false;
                changed();
                if (selected == it) select(it); // the label and the switches follow
            }

            @Override
            public void onNothingSelected(AdapterView<?> parent) {}
        });
        panel.addView(keys);
    }

    /** The hotbar is the player's to place from here on, starting from where it is. */
    private void place(TouchLayout.Item it) {
        if (it.placed) return;
        RectF bar = screen().hotbar;
        it.placed = true;
        it.size = 1;
        it.x = bar.centerX() / stage.getWidth();
        it.y = bar.centerY() / stage.getHeight();
    }

    private interface IntSink {
        void set(int v);
    }

    private void slider(String name, int min, int max, int value, IntSink sink) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setPadding(0, px(8), 0, 0);
        TextView n = label(name, 13, false, 0xFFBDB8D6);
        TextView v = label(value + "%", 13, true, Color.WHITE);
        row.addView(n, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        row.addView(v);
        panel.addView(row);
        SeekBar bar = new SeekBar(this);
        bar.setProgressTintList(ColorStateList.valueOf(ACCENT));
        bar.setThumbTintList(ColorStateList.valueOf(ACCENT));
        bar.setMax(max - min);
        bar.setProgress(Math.max(0, Math.min(max, value) - min));
        bar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar s, int progress, boolean fromUser) {
                if (!fromUser) return;
                v.setText((progress + min) + "%");
                sink.set(progress + min);
            }

            @Override
            public void onStartTrackingTouch(SeekBar s) {}

            @Override
            public void onStopTrackingTouch(SeekBar s) {}
        });
        panel.addView(bar);
    }

    /** Add: every kind of control, but a second joystick or hotbar. */
    private void showPalette() {
        select(null);
        palette.removeAllViews();
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(px(16), px(12), px(16), px(14));
        box.setBackground(box(PANEL, px(16)));
        box.setClickable(true);
        box.addView(label("Add a control", 16, true, Color.WHITE));
        LinearLayout row = null;
        int n = 0;
        for (TouchLayout.Kind k : TouchLayout.KINDS.values()) {
            boolean have = false;
            for (TouchLayout.Item it : items) have |= it.kind.equals(k.id);
            if (k.single && have) continue;
            if (n % 5 == 0) {
                row = new LinearLayout(this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                box.addView(row);
            }
            n++;
            row.addView(tile(k));
        }
        ScrollView scroll = new ScrollView(this);
        scroll.addView(box);
        palette.addView(scroll, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER));
        palette.setVisibility(View.VISIBLE);
    }

    private View tile(TouchLayout.Kind k) {
        LinearLayout t = new LinearLayout(this);
        t.setOrientation(LinearLayout.VERTICAL);
        t.setGravity(Gravity.CENTER_HORIZONTAL);
        t.setPadding(px(6), px(8), px(6), px(6));
        ImageView icon = new ImageView(this);
        Bitmap art;
        if ("joystick".equals(k.id)) art = ControlArt.stick(false);
        else if ("hotbar".equals(k.id)) art = hotbarIcon();
        else if ("key".equals(k.id)) art = keyIcon();
        else if ("slot".equals(k.id)) art = slotIcon();
        else art = ControlArt.button(k.glyph, false);
        BitmapDrawable d = new BitmapDrawable(getResources(), art);
        d.setFilterBitmap(false);
        icon.setImageDrawable(d);
        icon.setScaleType(ImageView.ScaleType.FIT_CENTER);
        t.addView(icon, new LinearLayout.LayoutParams(px(44), px(44)));
        TextView name = label(k.name, 11, false, Color.WHITE);
        name.setGravity(Gravity.CENTER);
        name.setMaxLines(2);
        t.addView(name, new LinearLayout.LayoutParams(px(84), ViewGroup.LayoutParams.WRAP_CONTENT));
        t.setBackground(box(0x22FFFFFF, px(10)));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.setMargins(px(4), px(6), px(4), 0);
        t.setLayoutParams(lp);
        t.setOnClickListener(v -> {
            palette.setVisibility(View.GONE);
            select(add(k.id));
        });
        return t;
    }

    private Bitmap slotIcon() {
        Bitmap b = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888);
        Paint p = new Paint();
        p.setFilterBitmap(false);
        ControlArt.slot(new Canvas(b), new RectF(0, 0, 64, 64), 1, false, true, p);
        return b;
    }

    private Bitmap keyIcon() {
        Bitmap b = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888);
        Paint p = new Paint();
        p.setFilterBitmap(false);
        ControlArt.key(new Canvas(b), new RectF(0, 0, 64, 64), "K", false, p);
        return b;
    }

    private Bitmap hotbarIcon() {
        Bitmap b = Bitmap.createBitmap(40, 16, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(b);
        Paint p = new Paint();
        for (int i = 0; i < 5; i++) {
            p.setColor(0x88000000);
            c.drawRect(i * 8, 4, i * 8 + 8, 12, p);
            p.setColor(0xCCFFFFFF);
            p.setStyle(Paint.Style.STROKE);
            c.drawRect(i * 8 + 0.5f, 4.5f, i * 8 + 7.5f, 11.5f, p);
            p.setStyle(Paint.Style.FILL);
        }
        return b;
    }

    // ---------- the stage ----------

    private final class EditorView extends View {
        private final Paint pixels = new Paint(), line = new Paint(), fill = new Paint(), dash = new Paint();
        private Bitmap world;
        private TouchLayout.Item dragging;
        private float offX, offY, downX, downY;
        private boolean moved, snapX, snapY, overBin, resizing;
        private static final float HANDLE = 11; // the resize handle's half side, dp

        EditorView(Context c) {
            super(c);
            pixels.setFilterBitmap(false);
            pixels.setAntiAlias(false);
            line.setStrokeWidth(Math.max(1, dp));
            dash.setStyle(Paint.Style.STROKE);
            dash.setStrokeWidth(2 * dp);
            dash.setPathEffect(new DashPathEffect(new float[]{6 * dp, 4 * dp}, 0));
        }

        @Override
        protected void onSizeChanged(int w, int h, int ow, int oh) {
            super.onSizeChanged(w, h, ow, oh);
            world = makeWorld(w, h);
            if (items == null) items = TouchLayout.defaults(screen());
            placeToolbar();
        }

        /** A dimmed, blocky stand-in for the game behind the controls: sky, hills of grass, dirt. */
        private Bitmap makeWorld(int w, int h) {
            int bw = Math.max(1, w / Math.round(12 * dp)), bh = Math.max(1, h / Math.round(12 * dp));
            Bitmap b = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888);
            Random r = new Random(7);
            int[] ground = new int[bw];
            double phase = r.nextDouble() * 6;
            for (int x = 0; x < bw; x++) ground[x] = (int) Math.round(bh * 0.58 + Math.sin(x / 5.0 + phase) * 1.6 + Math.sin(x / 13.0) * 2.2);
            for (int y = 0; y < bh; y++) {
                for (int x = 0; x < bw; x++) {
                    int color;
                    if (y < ground[x]) {
                        float t = (float) y / bh;
                        color = Color.rgb((int) (110 + 60 * t), (int) (160 + 40 * t), 225);
                    } else if (y == ground[x]) {
                        color = r.nextInt(5) == 0 ? 0xFF4F8A2E : 0xFF5E9C35;
                    } else {
                        int v = r.nextInt(4);
                        color = y > ground[x] + 4 && v == 0 ? 0xFF6E6E6E : (v == 1 ? 0xFF7A5434 : 0xFF866040);
                    }
                    b.setPixel(x, y, color);
                }
            }
            return b;
        }

        /** The selected control's resize handle, at its corner nearest the middle of the screen. */
        private RectF handle(TouchLayout.Screen s) {
            RectF f = s.frame(selected);
            float r = HANDLE * dp;
            float cx = f.centerX() < s.w / 2 ? f.right + r : f.left - r, cy = f.centerY() < s.h / 2 ? f.bottom + r : f.top - r;
            cx = TouchLayout.clamp(cx, r, s.w - r);
            cy = TouchLayout.clamp(cy, r, s.h - r);
            return new RectF(cx - r, cy - r, cx + r, cy + r);
        }

        /** The handle dragged to (x, y): the control's sides follow it, its middle stays. */
        private void resize(TouchLayout.Item it, float x, float y, TouchLayout.Screen s) {
            float r = HANDLE * dp, cx = it.x * s.w, cy = it.y * s.h;
            float fw = 2 * Math.max(1, Math.abs(x - offX - cx) - r), fh = 2 * Math.max(1, Math.abs(y - offY - cy) - r);
            if (it.canStretch()) {
                float side = s.side(it);
                it.w = TouchLayout.clamp(Math.round(fw / side * 20) / 20f, TouchLayout.MIN_STRETCH, TouchLayout.MAX_STRETCH);
                it.h = TouchLayout.clamp(Math.round(fh / side * 20) / 20f, TouchLayout.MIN_STRETCH, TouchLayout.MAX_STRETCH);
            } else {
                float whole = "hotbar".equals(it.kind) ? s.hotbar.width() : s.side(it) / it.size;
                float to = "hotbar".equals(it.kind) ? fw : Math.max(fw, fh);
                it.size = TouchLayout.clamp(Math.round(to / whole * 20) / 20f, 0.4f, 2.5f);
            }
        }

        @Override
        protected void onDraw(Canvas canvas) {
            if (items == null) return;
            TouchLayout.Screen s = screen();
            float w = getWidth(), h = getHeight();
            canvas.drawBitmap(world, null, new RectF(0, 0, w, h), pixels);
            canvas.drawColor(0x8C000000);

            // A light grid, and the centre lines (bright while a control is snapped to one).
            float step = 32 * dp;
            line.setColor(0x12FFFFFF);
            for (float x = w / 2 % step; x < w; x += step) canvas.drawLine(x, 0, x, h, line);
            for (float y = h / 2 % step; y < h; y += step) canvas.drawLine(0, y, w, y, line);
            line.setColor(snapX && dragging != null ? ACCENT : 0x40FFFFFF);
            canvas.drawLine(w / 2, 0, w / 2, h, line);
            line.setColor(snapY && dragging != null ? ACCENT : 0x40FFFFFF);
            canvas.drawLine(0, h / 2, w, h / 2, line);

            // The game's hotbar, faint when it's not tappable (removed).
            boolean hotbar = false;
            for (TouchLayout.Item it : items) hotbar |= "hotbar".equals(it.kind);
            RectF bar = s.hotbar;
            for (TouchLayout.Item it : items) if ("hotbar".equals(it.kind)) bar = s.frame(it);
            float slot = bar.width() / 9;
            for (int i = 0; i < 9; i++) {
                fill.setColor(hotbar ? 0x66000000 : 0x22000000);
                canvas.drawRect(bar.left + i * slot, bar.top, bar.left + (i + 1) * slot, bar.bottom, fill);
                fill.setColor(hotbar ? 0x88FFFFFF : 0x30FFFFFF);
                fill.setStyle(Paint.Style.STROKE);
                fill.setStrokeWidth(Math.max(1, dp));
                canvas.drawRect(bar.left + i * slot + dp, bar.top + dp, bar.left + (i + 1) * slot - dp, bar.bottom - dp, fill);
                fill.setStyle(Paint.Style.FILL);
            }

            for (TouchLayout.Item it : items) {
                if ("hotbar".equals(it.kind)) continue;
                RectF f = s.frame(it);
                pixels.setAlpha(Math.round(it.opacity * 255));
                if ("joystick".equals(it.kind)) {
                    canvas.drawBitmap(ControlArt.stick(false), null, f, pixels);
                    float k = f.width() * 54f / 124 / 2;
                    canvas.drawBitmap(ControlArt.stick(true), null, new RectF(f.centerX() - k, f.centerY() - k, f.centerX() + k, f.centerY() + k), pixels);
                } else if (it.showsText()) {
                    ControlArt.key(canvas, f, it.text(), false, pixels);
                } else if ("slot".equals(it.kind)) {
                    ControlArt.slot(canvas, f, it.slot, it == dragging, false, pixels);
                } else {
                    ControlArt.button(canvas, f, TouchLayout.kind(it.kind).glyph, it == dragging, pixels);
                }
            }
            pixels.setAlpha(255);

            if (selected != null && items.contains(selected)) {
                RectF f = s.frame(selected);
                f.inset(-4 * dp, -4 * dp);
                dash.setColor(ACCENT);
                canvas.drawRect(f, dash);
                if (dragging == null || resizing) {
                    RectF grip = handle(s);
                    grip.inset(3 * dp, 3 * dp);
                    fill.setColor(ACCENT);
                    canvas.drawRect(grip, fill);
                    grip.inset(2 * dp, 2 * dp);
                    fill.setColor(Color.WHITE);
                    canvas.drawRect(grip, fill);
                }
            }

            // The bin, while dragging.
            if (dragging != null && moved && !resizing) {
                RectF bin = bin(s);
                fill.setColor(overBin ? 0xDDE5484D : 0xAA1A1726);
                canvas.drawRoundRect(bin, 14 * dp, 14 * dp, fill);
                fill.setColor(Color.WHITE);
                fill.setTextSize(13 * dp);
                fill.setTextAlign(Paint.Align.CENTER);
                fill.setTypeface(Typeface.DEFAULT_BOLD);
                canvas.drawText(overBin ? "Let go to remove" : "Drag here to remove", bin.centerX(), bin.centerY() + 5 * dp, fill);
            }
        }

        private RectF bin(TouchLayout.Screen s) {
            // Above the hotbar's usual place, or at the top while the hotbar itself is dragged from there.
            float bw = 180 * dp, bh = 40 * dp, cx = s.w / 2, bottom = s.hotbar.top - 14 * dp;
            if (dragging != null && "hotbar".equals(dragging.kind)) bottom = s.top() + bh;
            return new RectF(cx - bw / 2, bottom - bh, cx + bw / 2, bottom);
        }

        private TouchLayout.Item hit(float x, float y, TouchLayout.Screen s) {
            float pad = 6 * dp;
            for (int i = items.size() - 1; i >= 0; i--) {
                TouchLayout.Item it = items.get(i);
                if ("hotbar".equals(it.kind)) continue;
                RectF f = s.frame(it);
                f.inset(-pad, -pad);
                if (f.contains(x, y)) return it;
            }
            for (TouchLayout.Item it : items) if ("hotbar".equals(it.kind) && s.frame(it).contains(x, y)) return it;
            return null;
        }

        @Override
        public boolean onTouchEvent(MotionEvent e) {
            if (items == null) return true;
            TouchLayout.Screen s = screen();
            float x = e.getX(), y = e.getY();
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN: {
                    downX = x;
                    downY = y;
                    moved = false;
                    resizing = false;
                    if (selected != null && items.contains(selected)) {
                        RectF h = handle(s);
                        h.inset(-8 * dp, -8 * dp);
                        if (h.contains(x, y) && !s.frame(selected).contains(x, y)) { // on the control itself: dragged, also a small one
                            dragging = selected;
                            resizing = true;
                            if ("hotbar".equals(selected.kind)) place(selected);
                            RectF f = s.frame(selected);
                            selected.x = f.centerX() / s.w;
                            selected.y = f.centerY() / s.h;
                            // From the corner's own handle, wherever in it the finger is.
                            RectF at = handle(s);
                            offX = x - at.centerX();
                            offY = y - at.centerY();
                            break;
                        }
                    }
                    TouchLayout.Item it = hit(x, y, s);
                    if (it == null) {
                        select(null);
                        break;
                    }
                    if (it != selected) select(it);
                    performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                    dragging = it;
                    RectF f = s.frame(it);
                    offX = x - f.centerX();
                    offY = y - f.centerY();
                    break;
                }
                case MotionEvent.ACTION_MOVE: {
                    if (dragging == null) break;
                    if (!moved && Math.hypot(x - downX, y - downY) < 6 * dp) break;
                    if (!moved) chromeVisible(false);
                    moved = true;
                    if (resizing) {
                        resize(dragging, x, y, s);
                        changed();
                        break;
                    }
                    if ("hotbar".equals(dragging.kind)) place(dragging);
                    RectF now = s.frame(dragging);
                    float hw = now.width() / 2, hh = now.height() / 2, cx = x - offX, cy = y - offY, snap = 10 * dp;
                    snapX = Math.abs(cx - s.w / 2) < snap;
                    snapY = Math.abs(cy - s.h / 2) < snap;
                    if (snapX) cx = s.w / 2;
                    if (snapY) cy = s.h / 2;
                    cx = TouchLayout.clamp(cx, hw, s.w - hw);
                    cy = TouchLayout.clamp(cy, hh, s.h - hh);
                    dragging.x = cx / s.w;
                    dragging.y = cy / s.h;
                    boolean over = bin(s).contains(x, y);
                    if (over && !overBin) performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    overBin = over;
                    changed();
                    break;
                }
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL: {
                    if (dragging != null && moved && overBin && !resizing) {
                        items.remove(dragging);
                        selected = null;
                        changed();
                    }
                    boolean wasDrag = dragging != null && moved;
                    dragging = null;
                    resizing = false;
                    overBin = false;
                    snapX = snapY = false;
                    if (wasDrag) {
                        chromeVisible(true);
                        select(selected);
                    }
                    invalidate();
                    break;
                }
                default:
                    break;
            }
            return true;
        }
    }
}
