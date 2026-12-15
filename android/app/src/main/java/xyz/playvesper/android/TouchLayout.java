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
 * {"version":1,"controls":[{id, kind, x, y, size, opacity, toggle, key, label}]}, x and y the control's centre as a
 * fraction of the screen. No file (or one that doesn't read) means the default layout, worked out for the screen
 * as the controls always were. The Controls editor (ControlsEditor) writes it; the game (Controls) reads it again
 * whenever it changes. The format is in the shared notes as touch-layout.md.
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

    static final float ACTION = 64, SMALL = 32, KEY = 48, STICK = 124;
    static final Map<String, Kind> KINDS = new LinkedHashMap<>();

    private static void kind(String id, String name, String glyph, float base, int key, int mouse, boolean canToggle, boolean toggle, boolean single) {
        KINDS.put(id, new Kind(id, name, glyph, base, key, mouse, canToggle, toggle, single));
    }

    static {
        kind("joystick", "Joystick", "stick", STICK, -1, -1, false, false, true);
        kind("jump", "Jump", "jump", ACTION, GameInput.K_SPACE, -1, false, false, false);
        kind("sneak", "Sneak", "sneak", ACTION, GameInput.K_SHIFT, -1, true, true, false);
        kind("sprint", "Sprint", "sprint", ACTION, GameInput.K_CTRL, -1, true, false, false);
        kind("attack", "Attack", "attack", ACTION, -1, GameInput.LEFT, false, false, false);
        kind("use", "Use", "use", ACTION, -1, GameInput.RIGHT, false, false, false);
        kind("inventory", "Inventory", "more", SMALL, GameInput.K_E, -1, false, false, false);
        kind("drop", "Drop", "drop", SMALL, GameInput.K_Q, -1, false, false, false);
        kind("chat", "Chat", "chat", SMALL, GameInput.K_T, -1, false, false, false);
        kind("pause", "Pause", "menu", SMALL, GameInput.K_ESCAPE, -1, false, false, false);
        kind("perspective", "Perspective (F5)", "view", SMALL, GameInput.K_F5, -1, false, false, false);
        kind("swap", "Swap hands", "swap", SMALL, Keys.index("F"), -1, false, false, false);
        kind("playerlist", "Player list", "players", SMALL, GameInput.K_TAB, -1, false, false, false);
        kind("hotbar", "Hotbar", "hotbar", 0, -1, -1, false, false, true);
        kind("key", "Custom key", "key", KEY, -1, -1, true, false, false);
    }

    static Kind kind(String id) {
        return KINDS.get(id);
    }

    // ---------- keys for custom buttons (the same names on iOS) ----------

    /** Key names, their GameInput key (Horizon's KEYS order) and GLFW code (the Java engine). */
    static final class Keys {
        static final List<String> NAMES = new ArrayList<>();
        private static final Map<String, int[]> BY_NAME = new LinkedHashMap<>();

        private static void k(String name, int index, int glfw) {
            NAMES.add(name);
            BY_NAME.put(name, new int[]{index, glfw});
        }

        static {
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
                k(String.valueOf(c), index, c);
            }
            k("0", 45, 48);
            for (int i = 1; i <= 9; i++) k(String.valueOf(i), GameInput.K_1 + i - 1, 48 + i);
            int[] fIndex = {46, 47, 23, 48, 21, 49, 50, 51, 52, 53, 54, 55};
            for (int i = 1; i <= 12; i++) k("F" + i, fIndex[i - 1], 289 + i);
            k("SPACE", GameInput.K_SPACE, 32);
            k("SHIFT", GameInput.K_SHIFT, 340);
            k("CTRL", GameInput.K_CTRL, 341);
            k("ALT", 60, 342);
            k("ESCAPE", GameInput.K_ESCAPE, 256);
            k("ENTER", GameInput.K_ENTER, 257);
            k("TAB", GameInput.K_TAB, 258);
            k("BACKSPACE", GameInput.K_BACKSPACE, 259);
            k("UP", 56, 265);
            k("DOWN", 57, 264);
            k("LEFT", 58, 263);
            k("RIGHT", 59, 262);
            k("SLASH", GameInput.K_SLASH, 47);
            k("MINUS", 61, 45);
            k("EQUAL", 62, 61);
            k("COMMA", 63, 44);
            k("PERIOD", 64, 46);
            k("SEMICOLON", 65, 59);
            k("LBRACKET", 66, 91);
            k("RBRACKET", 67, 93);
            k("GRAVE", 68, 96);
            k("APOSTROPHE", 69, 39);
            k("BACKSLASH", 70, 92);
        }

        /** A key's GameInput index, or -1. */
        static int index(String name) {
            int[] k = name == null ? null : BY_NAME.get(name.toUpperCase(java.util.Locale.ROOT));
            return k == null ? -1 : k[0];
        }

        /** GLFW's code for each GameInput key, by index (JavaInput). */
        static int[] glfwByIndex() {
            int[] out = new int[71];
            for (int[] k : BY_NAME.values()) out[k[0]] = k[1];
            return out;
        }

        /** Short text for a key on a button. */
        static String shortName(String name) {
            switch (name) {
                case "SPACE": return "SPC";
                case "SHIFT": return "SHF";
                case "ESCAPE": return "ESC";
                case "ENTER": return "ENT";
                case "BACKSPACE": return "BKS";
                case "PERIOD": return ".";
                case "COMMA": return ",";
                case "MINUS": return "-";
                case "EQUAL": return "=";
                case "SEMICOLON": return ";";
                case "LBRACKET": return "[";
                case "RBRACKET": return "]";
                case "GRAVE": return "`";
                case "APOSTROPHE": return "'";
                case "BACKSLASH": return "\\";
                case "SLASH": return "/";
                case "UP": return "↑";
                case "DOWN": return "↓";
                case "LEFT": return "←";
                case "RIGHT": return "→";
                default: return name.length() > 3 ? name.substring(0, 3) : name;
            }
        }
    }

    // ---------- the layout ----------

    static final class Item {
        String id, kind, key = "", label = "";
        float x, y, size = 1, opacity = 1;
        boolean toggle;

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
            i.toggle = toggle;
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
            JSONObject o = new JSONObject(new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8));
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
                it.size = clamp((float) j.optDouble("size", 1), 0.4f, 3);
                it.opacity = clamp((float) j.optDouble("opacity", 1), 0.1f, 1);
                it.toggle = k.canToggle && j.optBoolean("toggle", k.toggleByDefault);
                it.key = j.optString("key", "");
                it.label = j.optString("label", "");
                if ("key".equals(it.kind) && Keys.index(it.key) < 0) continue;
                out.add(it);
            }
            return out;
        } catch (Exception e) {
            return null;
        }
    }

    static void write(File f, List<Item> items) throws Exception {
        JSONArray a = new JSONArray();
        for (Item it : items) {
            JSONObject j = new JSONObject().put("id", it.id).put("kind", it.kind)
                    .put("x", round(it.x)).put("y", round(it.y)).put("size", round(it.size)).put("opacity", round(it.opacity))
                    .put("toggle", it.toggle);
            if ("key".equals(it.kind)) j.put("key", it.key).put("label", it.label);
            a.put(j);
        }
        String text = new JSONObject().put("version", 1).put("controls", a).toString(1);
        File part = new File(f.getPath() + ".part");
        Files.write(part.toPath(), text.getBytes(StandardCharsets.UTF_8));
        if (!part.renameTo(f)) throw new Exception("Couldn't save the controls.");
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

        /** A control's side (or the joystick's base) in pixels. */
        float side(Item it) {
            Kind k = kind(it.kind);
            return k.base * u * it.size;
        }

        /** Where a control is drawn, kept on the screen. */
        RectF frame(Item it) {
            float s = side(it), cx = clamp(it.x * w, s / 2, w - s / 2), cy = clamp(it.y * h, s / 2, h - s / 2);
            return new RectF(cx - s / 2, cy - s / 2, cx + s / 2, cy + s / 2);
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
