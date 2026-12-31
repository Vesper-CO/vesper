package xyz.playvesper.android;

import android.content.Context;
import android.graphics.Rect;
import android.graphics.RectF;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The touch controls' layout, the same file as Vesper for iOS: controls-layout.json in the app's files folder,
 * {"version":1,"screenGestures":true,"controls":[{id, kind, x, y, size, opacity, toggle, look, key, label}]}, x and y the control's centre as a
 * fraction of the screen; look (attack and use only, true when missing): sliding on the button turns the camera. No file (or one that doesn't read) means the default layout, worked out for the screen
 * as the controls always were. The Controls editor (ControlsEditor) writes it; the game (Controls) reads it again
 * whenever it changes. The format is in the shared notes as touch-layout.md. Later additions, all optional: w and h,
 * the button's width and height on top of size (1 when missing); action, what it presses instead of its kind's own
 * (a key's name, or mouse:0 left, mouse:1 right, mouse:2 middle), with a label then too; placed, for the hotbar only:
 * the game draws it at x, y and size (else where it always does).
 */
final class TouchLayout {
    static final String FILE = "controls-layout.json";

    private TouchLayout() {}

    // ---------- kinds ----------

    /** What a kind of control is: its name in the editor, glyph, size at 1.0 (dp), what it presses. */
    static final class Kind {
        final String id, name, glyph;
        final float base;
        final int key, mouse; // a GameInput key, or a mouse button (-1: neither)
        final boolean canToggle, toggleByDefault, single;

        Kind(String id, String name, String glyph, float base, int key, int mouse, boolean canToggle, boolean toggleByDefault, boolean single) {
            this.id = id;
            this.name = name;
            this.glyph = glyph;
            this.base = base;
            this.key = key;
            this.mouse = mouse;
            this.canToggle = canToggle;
            this.toggleByDefault = toggleByDefault;
            this.single = single;
        }
    }

    static final float ACTION = 64, SMALL = 32, KEY = 48, STICK = 124, SLOT = 56;
    /** How far a button's width and height go, on top of its size (as on iOS). */
    static final float MIN_STRETCH = 0.5f, MAX_STRETCH = 3;
    /** The mouse buttons a button can press: attack, use, pick block. */
    static final List<String> MOUSE = java.util.Arrays.asList("mouse:0", "mouse:1", "mouse:2");
    /** A custom button's label, at most (as on iOS). */
    static final int LABEL = 6;
    static final Map<String, Kind> KINDS = new LinkedHashMap<>();

    private static void kind(String id, String name, String glyph, float base, int key, int mouse, boolean canToggle, boolean toggle, boolean single) {
        KINDS.put(id, new Kind(id, name, glyph, base, key, mouse, canToggle, toggle, single));
    }

    static {
        kind("joystick", "Joystick", "stick", STICK, -1, -1, false, false, true);
        kind("jump", "Jump", "jump", ACTION, GameInput.K_SPACE, -1, false, false, false);
        kind("sneak", "Sneak", "sneak", ACTION, GameInput.K_SHIFT, -1, true, true, false);
        kind("sprint", "Sprint", "sprint", ACTION, GameInput.K_CTRL, -1, true, false, false);
        kind("attack", "Attack / break", "attack", ACTION, -1, GameInput.LEFT, true, false, false);
        kind("use", "Use / interact", "use", ACTION, -1, GameInput.RIGHT, true, false, false);
        kind("inventory", "Inventory", "more", SMALL, GameInput.K_E, -1, false, false, false);
        kind("drop", "Drop", "drop", KEY, GameInput.K_Q, -1, false, false, false);
        kind("chat", "Chat", "chat", SMALL, GameInput.K_T, -1, false, false, false);
        kind("pause", "Pause", "menu", SMALL, GameInput.K_ESCAPE, -1, false, false, false);
        kind("perspective", "Perspective (F5)", "view", SMALL, GameInput.K_F5, -1, false, false, false);
        kind("swap", "Swap hands", "swap", KEY, Keys.index("KeyF"), -1, false, false, false);
        kind("playerlist", "Player list", "players", SMALL, GameInput.K_TAB, -1, false, false, false);
        // Voice chat, while the server has it: the microphone on (tap again: off), and its menu (Controls).
        kind("talk", "Talk (voice chat)", "mic", KEY, -1, -1, false, false, false);
        kind("voice", "Voice chat menu", "voice", SMALL, -1, -1, false, false, false);
        kind("hotbar", "Hotbar", "hotbar", 0, -1, -1, false, false, true);
        kind("key", "Custom key", "key", KEY, -1, -1, true, false, false);
        // Selects a hotbar slot ("slot" in the file is 0 to 8; Item.slot is 1 to 9), drawn as that slot.
        kind("slot", "Hotbar slot", "slot", SLOT, -1, -1, false, false, false);
    }

    static Kind kind(String id) {
        return KINDS.get(id);
    }

    // ---------- keys for custom buttons (the same names on iOS) ----------

    /** Key names, their GameInput key (Horizon's KEYS order) and GLFW code (the Java engine). */
    static final class Keys {
        /** How many GameInput keys there are (Horizon's KEYS has as many). */
        static final int COUNT = 78;
        static final List<String> NAMES = new ArrayList<>();
        private static final Map<String, int[]> BY_NAME = new LinkedHashMap<>();

        private static void k(String name, int index, int glfw) {
            NAMES.add(name);
            BY_NAME.put(name, new int[]{index, glfw});
        }

        static {
            // W3C KeyboardEvent.code names, as iOS uses: the order is the editor's list.
            String later = "BFGHIJKLMNOPRUVXYZ";
            for (char c = 'A'; c <= 'Z'; c++) {
                int index;
                switch (c) {
                    case 'W': index = GameInput.K_W; break;
                    case 'A': index = GameInput.K_A; break;
                    case 'S': index = GameInput.K_S; break;
                    case 'D': index = GameInput.K_D; break;
                    case 'E': index = GameInput.K_E; break;
                    case 'Q': index = GameInput.K_Q; break;
                    case 'T': index = GameInput.K_T; break;
                    case 'C': index = GameInput.K_C; break;
                    default: index = 27 + later.indexOf(c);
                }
                k("Key" + c, index, c);
            }
            for (int i = 1; i <= 9; i++) k("Digit" + i, GameInput.K_1 + i - 1, 48 + i);
            k("Digit0", 45, 48);
            int[] fIndex = {46, 47, 23, 48, 21, 49, 50, 51, 52, 53, 54, 55};
            for (int i = 1; i <= 12; i++) k("F" + i, fIndex[i - 1], 289 + i);
            k("Space", GameInput.K_SPACE, 32);
            k("ShiftLeft", GameInput.K_SHIFT, 340);
            k("ControlLeft", GameInput.K_CTRL, 341);
            k("AltLeft", 60, 342);
            k("Tab", GameInput.K_TAB, 258);
            k("Escape", GameInput.K_ESCAPE, 256);
            k("Enter", GameInput.K_ENTER, 257);
            k("Backspace", GameInput.K_BACKSPACE, 259);
            k("ArrowUp", 56, 265);
            k("ArrowDown", 57, 264);
            k("ArrowLeft", 58, 263);
            k("ArrowRight", 59, 262);
            k("Minus", 61, 45);
            k("Equal", 62, 61);
            k("BracketLeft", 66, 91);
            k("BracketRight", 67, 93);
            k("Semicolon", 65, 59);
            k("Quote", 69, 39);
            k("Comma", 63, 44);
            k("Period", 64, 46);
            k("Slash", GameInput.K_SLASH, 47);
            k("Backslash", 70, 92);
            k("Backquote", 68, 96);
            k("Delete", 71, 261);
            k("Insert", 72, 260);
            k("Home", 73, 268);
            k("End", 74, 269);
            k("PageUp", 75, 266);
            k("PageDown", 76, 267);
            k("CapsLock", 77, 280);
        }

        /** A key's GameInput index, or -1. */
        static int index(String name) {
            int[] k = name == null ? null : BY_NAME.get(name);
            return k == null ? -1 : k[0];
        }

        /** GLFW's code for each GameInput key, by index (JavaInput). */
        static int[] glfwByIndex() {
            int[] out = new int[COUNT];
            for (int[] k : BY_NAME.values()) out[k[0]] = k[1];
            return out;
        }

        /** A key's name from its GameInput key, or null. */
        static String name(int index) {
            for (Map.Entry<String, int[]> e : BY_NAME.entrySet()) if (e.getValue()[0] == index) return e.getKey();
            return null;
        }

        /** A key's name for people, in the editor's key picker. */
        static String displayName(String name) {
            switch (name) {
                case "mouse:0": return "Left click (attack)";
                case "mouse:1": return "Right click (use)";
                case "mouse:2": return "Middle click (pick block)";
                default: break;
            }
            if (name.startsWith("Key") && name.length() == 4) return name.substring(3);
            if (name.startsWith("Digit")) return name.substring(5);
            switch (name) {
                case "ShiftLeft": return "Shift";
                case "ControlLeft": return "Ctrl";
                case "AltLeft": return "Alt";
                case "ArrowUp": return "Arrow up";
                case "ArrowDown": return "Arrow down";
                case "ArrowLeft": return "Arrow left";
                case "ArrowRight": return "Arrow right";
                case "PageUp": return "Page up";
                case "PageDown": return "Page down";
                case "CapsLock": return "Caps lock";
                case "Minus": case "Equal": case "BracketLeft": case "BracketRight": case "Semicolon": case "Quote":
                case "Comma": case "Period": case "Slash": case "Backslash": case "Backquote":
                    return shortName(name) + "  (" + name + ")";
                default: return name;
            }
        }

        /** Short text for a key on a button. */
        static String shortName(String name) {
            if (name == null) return "?";
            if (name.startsWith("Key") && name.length() == 4) return name.substring(3);
            if (name.startsWith("Digit")) return name.substring(5);
            if (name.matches("F\\d{1,2}")) return name;
            switch (name) {
                case "mouse:0": return "LMB";
                case "mouse:1": return "RMB";
                case "mouse:2": return "MMB";
                case "Space": return "SPC";
                case "ShiftLeft": return "SHF";
                case "ControlLeft": return "CTL";
                case "AltLeft": return "ALT";
                case "Tab": return "TAB";
                case "Escape": return "ESC";
                case "Enter": return "ENT";
                case "Backspace": return "BKS";
                case "ArrowUp": return "UP";
                case "ArrowDown": return "DN";
                case "ArrowLeft": return "LT";
                case "ArrowRight": return "RT";
                case "Minus": return "-";
                case "Equal": return "=";
                case "BracketLeft": return "[";
                case "BracketRight": return "]";
                case "Semicolon": return ";";
                case "Quote": return "'";
                case "Comma": return ",";
                case "Period": return ".";
                case "Slash": return "/";
                case "Backslash": return "\\";
                case "Backquote": return "`";
                case "Delete": return "DEL";
                case "Insert": return "INS";
                case "Home": return "HOM";
                case "End": return "END";
                case "PageUp": return "PGU";
                case "PageDown": return "PGD";
                case "CapsLock": return "CAP";
                default: return "?";
            }
        }
    }

    // ---------- the layout ----------

    static final class Item {
        String id, kind, key = "", label = "";
        float x, y, size = 1, opacity = 1;
        float w = 1, h = 1; // the button's width and height, on top of size
        String action = ""; // pressed instead of the kind's own: a key's name or "mouse:0" to "mouse:2" ("": its own)
        boolean toggle, look = true;
        boolean placed; // the hotbar: drawn at x, y and size, not where the game puts it
        int slot = 1; // "slot" kind: the hotbar slot, 1 to 9 (0 to 8 in the file)

        /** Whether what it presses can be chosen: everything that's a key or a mouse button. */
        boolean canAssign() {
            Kind k = kind(kind);
            return "key".equals(kind) || k != null && (k.key >= 0 || k.mouse >= 0);
        }

        /** Whether it presses something else than its kind does. */
        boolean assigned() {
            return !action.isEmpty() && canAssign();
        }

        /** Whether its width and height can differ (the joystick and the hotbar keep their shape). */
        boolean canStretch() {
            return !"joystick".equals(kind) && !"hotbar".equals(kind);
        }

        boolean canToggle() {
            return kind(kind).canToggle || assigned();
        }

        /** What it presses, for Controls.perform: "key:3", "mouse:0", "slot:2", "talk:0", or "none:0". */
        String press() {
            Kind k = kind(kind);
            if (assigned()) return action.startsWith("mouse:") ? action : "key:" + Keys.index(action);
            if ("key".equals(kind)) return "key:" + Keys.index(key);
            if ("slot".equals(kind)) return "slot:" + (slot - 1);
            if (k.mouse >= 0) return "mouse:" + k.mouse;
            if (k.key >= 0) return "key:" + k.key;
            return "talk".equals(kind) || "voice".equals(kind) ? kind + ":0" : "none:0";
        }

        /** Shown as text (a key, or a button that presses something else than its picture says). */
        boolean showsText() {
            return "key".equals(kind) || assigned();
        }

        String text() {
            if (label != null && !label.isEmpty()) return label;
            return assigned() ? Keys.shortName(action) : Keys.shortName(key);
        }

        /** Mouse buttons (attack, use): a finger sliding on one turns the camera, unless `look` is off. */
        boolean canLook() {
            return press().startsWith("mouse:");
        }

        Item copy() {
            Item i = new Item();
            i.id = id;
            i.kind = kind;
            i.key = key;
            i.label = label;
            i.x = x;
            i.y = y;
            i.size = size;
            i.opacity = opacity;
            i.w = w;
            i.h = h;
            i.action = action;
            i.placed = placed;
            i.toggle = toggle;
            i.look = look;
            i.slot = slot;
            return i;
        }
    }

    static File file(Context c) {
        return new File(c.getFilesDir(), FILE);
    }

    /** The saved layout, or null for the default one. */
    static List<Item> read(File f) {
        if (!f.isFile()) return null;
        try {
            return parse(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8));
        } catch (Exception e) {
            return null;
        }
    }

    /** A layout's controls from its JSON; null when it isn't one. Kinds from a newer Vesper are left out. */
    static List<Item> parse(String json) {
        try {
            JSONObject o = new JSONObject(json);
            JSONArray a = o.getJSONArray("controls");
            List<Item> out = new ArrayList<>();
            for (int i = 0; i < a.length(); i++) {
                JSONObject j = a.getJSONObject(i);
                Item it = new Item();
                it.kind = j.optString("kind");
                Kind k = kind(it.kind);
                if (k == null) continue; // a kind from a newer Vesper
                it.id = j.optString("id", it.kind + i);
                it.x = clamp((float) j.optDouble("x", 0.5), 0, 1);
                it.y = clamp((float) j.optDouble("y", 0.5), 0, 1);
                it.size = clamp((float) j.optDouble("size", 1), 0.4f, 2.5f);
                it.opacity = clamp((float) j.optDouble("opacity", 1), 0.1f, 1);
                it.key = j.optString("key", "");
                if (it.canStretch()) {
                    it.w = clamp((float) j.optDouble("w", 1), MIN_STRETCH, MAX_STRETCH);
                    it.h = clamp((float) j.optDouble("h", 1), MIN_STRETCH, MAX_STRETCH);
                }
                it.placed = "hotbar".equals(it.kind) && j.optBoolean("placed", false);
                String action = j.optString("action", "");
                if (it.canAssign() && (MOUSE.contains(action) || Keys.index(action) >= 0)) it.action = action;
                it.toggle = it.canToggle() && j.optBoolean("toggle", k.toggleByDefault);
                it.look = !it.canLook() || j.optBoolean("look", true);
                it.label = j.optString("label", "");
                if (it.label.length() > LABEL) it.label = it.label.substring(0, LABEL);
                if ("key".equals(it.kind) && Keys.index(it.key) < 0) continue;
                it.slot = 1 + Math.max(0, Math.min(8, j.optInt("slot", 0)));
                out.add(it);
            }
            return out;
        } catch (Exception e) {
            return null;
        }
    }

    /** Whether tapping and holding the screen uses and attacks ("screenGestures", on unless the file says not). */
    static boolean screenGestures(File f) {
        if (!f.isFile()) return true;
        try {
            return new JSONObject(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8)).optBoolean("screenGestures", true);
        } catch (Exception e) {
            return true;
        }
    }

    static void write(File f, List<Item> items, boolean screenGestures) throws Exception {
        String text = json(items, screenGestures);
        File part = new File(f.getPath() + ".part");
        Files.write(part.toPath(), text.getBytes(StandardCharsets.UTF_8));
        if (!part.renameTo(f)) throw new Exception("Couldn't save the controls.");
    }

    /** The layout file's JSON (the same on iOS). */
    static String json(List<Item> items, boolean screenGestures) throws Exception {
        JSONArray a = new JSONArray();
        for (Item it : items) {
            JSONObject j = new JSONObject().put("id", it.id).put("kind", it.kind)
                    .put("x", round(it.x)).put("y", round(it.y)).put("size", round(it.size)).put("opacity", round(it.opacity))
                    .put("toggle", it.toggle);
            if ("key".equals(it.kind)) j.put("key", it.key);
            if (it.showsText()) j.put("label", it.label);
            if (it.assigned()) j.put("action", it.action);
            if (it.w != 1) j.put("w", round(it.w));
            if (it.h != 1) j.put("h", round(it.h));
            if (it.placed) j.put("placed", true);
            if (it.canLook()) j.put("look", it.look);
            if ("slot".equals(it.kind)) j.put("slot", it.slot - 1);
            a.put(j);
        }
        return new JSONObject().put("version", 1).put("screenGestures", screenGestures).put("controls", a).toString(1);
    }

    // ---------- sharing: a layout as a short text code ----------

    static final String CODE_PREFIX = "VCL1:";

    /** "VCL1:" and the layout's JSON, zlib-deflated, in URL-safe base64 without padding (the same on iOS). */
    static String code(List<Item> items, boolean screenGestures) throws Exception {
        byte[] raw = new JSONObject(json(items, screenGestures)).toString().getBytes(StandardCharsets.UTF_8);
        java.util.zip.Deflater d = new java.util.zip.Deflater(java.util.zip.Deflater.BEST_COMPRESSION);
        d.setInput(raw);
        d.finish();
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        byte[] buf = new byte[4096];
        while (!d.finished()) out.write(buf, 0, d.deflate(buf));
        d.end();
        return CODE_PREFIX + android.util.Base64.encodeToString(out.toByteArray(), android.util.Base64.URL_SAFE | android.util.Base64.NO_WRAP | android.util.Base64.NO_PADDING);
    }

    /** A layout's JSON from a code or from the JSON itself (pasted, or a shared file); null when it's neither. */
    static String fromShared(String text) {
        if (text == null) return null;
        String s = text.trim();
        int at = s.indexOf(CODE_PREFIX);
        if (at >= 0 && !s.startsWith("{")) {
            // base64url, also taking + and /; skip =, spaces and newlines; stop at anything else
            StringBuilder body = new StringBuilder();
            for (int i = at + CODE_PREFIX.length(); i < s.length(); i++) {
                char c = s.charAt(i);
                if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') body.append(c);
                else if (c == '+') body.append('-');
                else if (c == '/') body.append('_');
                else if (c != '=' && !Character.isWhitespace(c)) break;
            }
            // Words after the code ("VCL1:… enjoy!") get read too. They only add bytes after the zlib stream,
            // which inflating ignores, but a length of 4n+1 isn't base64 at all.
            if (body.length() % 4 == 1) body.setLength(body.length() - 1);
            try {
                byte[] packed = android.util.Base64.decode(body.toString(), android.util.Base64.URL_SAFE | android.util.Base64.NO_WRAP | android.util.Base64.NO_PADDING);
                java.util.zip.Inflater in = new java.util.zip.Inflater();
                in.setInput(packed);
                java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
                byte[] buf = new byte[4096];
                while (!in.finished()) {
                    int n = in.inflate(buf);
                    if (n == 0 && (in.needsInput() || in.needsDictionary())) break;
                    out.write(buf, 0, n);
                    if (out.size() > 1 << 20) return null;
                }
                in.end();
                s = new String(out.toByteArray(), StandardCharsets.UTF_8);
            } catch (Exception e) {
                return null;
            }
        }
        return parse(s) == null ? null : s;
    }

    static boolean screenGesturesOf(String json) {
        try {
            return new JSONObject(json).optBoolean("screenGestures", true);
        } catch (Exception e) {
            return true;
        }
    }

    private static double round(float v) {
        return Math.round(v * 10000) / 10000.0;
    }

    static float clamp(float v, float lo, float hi) {
        return Math.max(lo, Math.min(hi, v));
    }

    // ---------- the screen ----------

    /** What a layout is placed on: the screen's size, density, the controls' size setting, cut-outs, the hotbar. */
    static final class Screen {
        final float w, h, dp, u;
        final Rect safe;
        final RectF hotbar;

        Screen(float w, float h, float dp, float u, Rect safe, RectF hotbar) {
            this.w = w;
            this.h = h;
            this.dp = dp;
            this.u = u;
            this.safe = safe;
            this.hotbar = hotbar;
        }

        float left() { return Math.max(safe.left, 16 * dp) + 10 * dp; }
        float right() { return w - Math.max(safe.right, 16 * dp) - 10 * dp; }
        float top() { return Math.max(safe.top, 8 * dp) + 8 * dp; }
        float bottom() { return h - Math.max(safe.bottom, 12 * dp) - 10 * dp; }

        /** A control's side at width and height 1 (or the joystick's base) in pixels. */
        float side(Item it) {
            Kind k = kind(it.kind);
            return k.base * u * it.size;
        }

        /** Where a control is drawn, kept on the screen. */
        RectF frame(Item it) {
            if ("hotbar".equals(it.kind)) return hotbarFrame(it);
            float s = side(it);
            return around(it, s * it.w, s * it.h);
        }

        /** The hotbar: where the game puts it, or where the player did, no wider than the screen. */
        private RectF hotbarFrame(Item it) {
            if (!it.placed) return new RectF(hotbar);
            float bw = Math.min(w, hotbar.width() * it.size);
            return around(it, bw, bw * 22 / 182);
        }

        private RectF around(Item it, float fw, float fh) {
            float cx = Math.max(fw / 2, Math.min(w - fw / 2, it.x * w)), cy = Math.max(fh / 2, Math.min(h - fh / 2, it.y * h));
            return new RectF(cx - fw / 2, cy - fh / 2, cx + fw / 2, cy + fh / 2);
        }
    }

    /**
     * The default layout, as the controls were before they could be moved: the joystick bottom left, jump above
     * sneak bottom right, view, chat and pause in the middle at the top, the inventory beside the hotbar.
     */
    static List<Item> defaults(Screen s) {
        List<Item> out = new ArrayList<>();
        float u = s.u, r = STICK / 2 * u;
        out.add(at(s, "joystick", s.left() + r + 8 * u, s.bottom() - r - 8 * u, 1));
        float a = ACTION * u;
        out.add(at(s, "jump", s.right() - a / 2, s.bottom() - 1.5f * a - 10 * u, 1));
        out.add(at(s, "sneak", s.right() - a / 2, s.bottom() - a / 2, 1));
        float t = SMALL * u, gap = 4 * u, x = s.w / 2 - (3 * t + 2 * gap) / 2 + t / 2;
        String[] row = {"perspective", "chat", "pause"};
        for (int i = 0; i < row.length; i++) out.add(at(s, row[i], x + i * (t + gap), s.top() + t / 2, 1));
        float slot = s.hotbar.height(), g = slot / 11;
        out.add(at(s, "inventory", s.hotbar.right + g + slot / 2, s.hotbar.top + slot / 2, slot / t));
        out.add(at(s, "hotbar", s.hotbar.centerX(), s.hotbar.centerY(), 1));
        return out;
    }

    static Item at(Screen s, String kind, float cx, float cy, float size) {
        Item it = new Item();
        it.id = kind;
        it.kind = kind;
        it.x = cx / s.w;
        it.y = cy / s.h;
        it.size = size;
        it.toggle = kind(kind).toggleByDefault;
        return it;
    }

    // ---------- the game's hotbar ----------

    /** The GUI scale in the game's options.txt (0: automatic). */
    static int guiScale(String optionsPath) {
        if (optionsPath == null) return 0;
        try {
            String text = new String(Files.readAllBytes(new File(optionsPath).toPath()), StandardCharsets.UTF_8);
            for (String line : text.split("\n")) {
                if (line.startsWith("guiScale:")) return Math.max(0, Integer.parseInt(line.substring(9).trim()));
            }
        } catch (Exception ignored) {
        }
        return 0;
    }

    /**
     * Where the game draws its hotbar. Minecraft's GUI scale is the largest whole number (up to the setting) that
     * keeps the screen at least 320 x 240 GUI pixels, and the hotbar is 182 x 22 of them, centred at the bottom.
     */
    static RectF hotbar(float w, float h, int want) {
        int i = 1;
        while (i != want && w / (i + 1) >= 320 && h / (i + 1) >= 240) i++;
        float left = (float) Math.floor(w / 2 - 91 * i);
        return new RectF(left, h - 22 * i, left + 182 * i, h);
    }

    static String newId(List<Item> items, String kind) {
        for (int n = 1; ; n++) {
            String id = kind + (n == 1 ? "" : "-" + n);
            boolean taken = false;
            for (Item it : items) taken |= id.equals(it.id);
            if (!taken) return id;
        }
    }

}
