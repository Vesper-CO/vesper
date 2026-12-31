package xyz.playvesper.android;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;

import java.util.HashMap;
import java.util.Map;

/**
 * The touch controls' pixel art, like phone Minecraft's buttons, drawn the same in the game (Controls) and in the
 * controls editor (ControlsEditor): 16 x 16 pixel buttons with a 10 x 10 glyph, the joystick's base and knob.
 */
final class ControlArt {
    private ControlArt() {}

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
        GLYPHS.put("sprint", new String[]{"..........", "#...#.....", "##..##....", ".##..##...", "..##..##..",
                "..##..##..", ".##..##...", "##..##....", "#...#.....", ".........."});
        GLYPHS.put("attack", new String[]{"........##", ".......###", "......###.", ".....###..", "#...###...",
                "##.###....", ".####.....", "..##......", ".####.....", "##..#....."});
        GLYPHS.put("use", new String[]{"....#.....", "..#.#.#...", "..#.#.#.#.", "..#.#.#.#.", "..#######.",
                "#.#######.", "##.######.", ".#######..", "..#####...", "..#####..."});
        GLYPHS.put("drop", new String[]{"...####...", "...#..#...", "...####...", "..........", "....##....",
                "....##....", "..######..", "...####...", "....##....", ".........."});
        GLYPHS.put("swap", new String[]{"..#.......", ".##.......", "#########.", ".##.......", "..#.......",
                ".......#..", ".......##.", ".#########", ".......##.", ".......#.."});
        GLYPHS.put("players", new String[]{"##.#######", "##.#######", "..........", "##.#######", "##.#######",
                "..........", "##.#######", "##.#######", "..........", ".........."});
        GLYPHS.put("edit", new String[]{"......##..", ".....#..#.", "....#..#..", "...#..#...", "..#..#....",
                ".#..#.....", "#..#......", "##.#......", "###.......", ".........."});
        GLYPHS.put("shift", new String[]{"....##....", "...#..#...", "..#....#..", ".#......#.", "###....###",
                "..#....#..", "..#....#..", "..#....#..", "..######..", ".........."});
        GLYPHS.put("move", new String[]{"....##....", "...####...", "....##....", ".#..##..#.", "##########",
                "##########", ".#..##..#.", "....##....", "...####...", "....##...."});
        GLYPHS.put("mic", new String[]{"...####...", "...####...", "...####...", "...####...", ".#.####.#.",
                ".#..##..#.", "..######..", "....##....", "....##....", "..######.."});
        GLYPHS.put("voice", new String[]{"....#.....", "...##..#..", ".####...#.", "#####.#..#", "#####..#.#",
                "#####..#.#", "#####.#..#", ".####...#.", "...##..#..", "....#....."});
        GLYPHS.put("plus", new String[]{"....##....", "....##....", "....##....", "....##....", "##########",
                "##########", "....##....", "....##....", "....##....", "....##...."});
    }

    static int white(float w, float a) {
        int v = Math.round(w * 255);
        return Color.argb(Math.round(a * 255), v, v, v);
    }

    private static final Map<String, Bitmap> ART = new HashMap<>();

    /** A 16 x 16 pixel button: outline, bevel (reversed while pressed), translucent face, the glyph ("" for none). */
    static Bitmap button(String glyph, boolean lit) {
        return button(glyph, lit, 16, 16);
    }

    /** A button in its frame. A wide or tall one has more pixels that way: its edges and glyph aren't stretched. */
    static void button(Canvas canvas, RectF frame, String glyph, boolean lit, Paint pixels) {
        float fw = Math.max(1, frame.width()), fh = Math.max(1, frame.height()), px = Math.min(fw, fh) / 16;
        canvas.drawBitmap(button(glyph, lit, Math.min(128, Math.round(fw / px)), Math.min(128, Math.round(fh / px))), null, frame, pixels);
    }

    private static synchronized Bitmap button(String glyph, boolean lit, int w, int h) {
        String key = glyph + "/" + lit + "/" + w + "x" + h;
        Bitmap done = ART.get(key);
        if (done != null) return done;
        if (ART.size() > 200) ART.clear(); // sizes tried out in the editor
        Bitmap b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(b);
        Paint p = new Paint();
        java.util.function.BiConsumer<Integer, int[]> px = (color, r) -> {
            p.setColor(color);
            c.drawRect(r[0], r[1], r[0] + r[2], r[1] + r[3], p);
        };
        px.accept(white(lit ? 0.93f : 0.72f, lit ? 0.80f : 0.46f), new int[]{1, 1, w - 2, h - 2});
        int light = white(1, lit ? 0.25f : 0.55f), dark = white(0, lit ? 0.35f : 0.28f);
        px.accept(lit ? dark : light, new int[]{1, 1, w - 2, 1});
        px.accept(lit ? dark : light, new int[]{1, 2, 1, h - 3});
        px.accept(lit ? light : dark, new int[]{1, h - 2, w - 2, 1});
        px.accept(lit ? light : dark, new int[]{w - 2, 1, 1, h - 3});
        int edge = white(0, 0.62f);
        px.accept(edge, new int[]{1, 0, w - 2, 1});
        px.accept(edge, new int[]{1, h - 1, w - 2, 1});
        px.accept(edge, new int[]{0, 1, 1, h - 2});
        px.accept(edge, new int[]{w - 1, 1, 1, h - 2});
        String[] rows = GLYPHS.get(glyph);
        int ink = white(0.13f, 0.92f);
        for (int y = 0; rows != null && y < rows.length; y++) {
            for (int x = 0; x < rows[y].length(); x++) {
                if (rows[y].charAt(x) == '#') b.setPixel((w - 10) / 2 + x, (h - 10) / 2 + y + (lit ? 1 : 0), ink); // pressed: sinks a pixel
            }
        }
        ART.put(key, b);
        return b;
    }

    /** The joystick in the same pixel art: the base 22 pixels across, the knob 10. */
    static synchronized Bitmap stick(boolean knob) {
        String key = knob ? "knob" : "base";
        Bitmap done = ART.get(key);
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
        ART.put(key, b);
        return b;
    }

    private static final Paint TEXT = new Paint(Paint.ANTI_ALIAS_FLAG);

    static {
        TEXT.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        TEXT.setTextAlign(Paint.Align.CENTER);
    }

    /** A custom key's button: a blank button with its label (or the key's name) on it. */
    static void key(Canvas canvas, RectF frame, String label, boolean lit, Paint pixels) {
        button(canvas, frame, "", lit, pixels);
        String text = label == null || label.isEmpty() ? "?" : label;
        float max = frame.width() * 0.74f, size = frame.height() * 0.42f;
        synchronized (TEXT) {
            TEXT.setTextSize(size);
            float w = TEXT.measureText(text);
            if (w > max) TEXT.setTextSize(size * max / w);
            TEXT.setColor(white(0.13f, 0.92f * pixels.getAlpha() / 255f));
            Paint.FontMetrics fm = TEXT.getFontMetrics();
            float y = frame.centerY() - (fm.ascent + fm.descent) / 2 + (lit ? frame.height() / 16 : 0);
            canvas.drawText(text, frame.centerX(), y, TEXT);
        }
    }

    /** A hotbar slot's button: its number, outlined when it's the selected slot. */
    static void slot(Canvas canvas, RectF frame, int slot, boolean lit, boolean selected, Paint pixels) {
        key(canvas, frame, String.valueOf(slot), lit, pixels);
        if (!selected) return;
        Paint line = new Paint();
        line.setStyle(Paint.Style.STROKE);
        float w = Math.max(2, Math.min(frame.width(), frame.height()) / 16);
        line.setStrokeWidth(w);
        line.setColor(white(1, pixels.getAlpha() / 255f));
        canvas.drawRect(frame.left + w / 2, frame.top + w / 2, frame.right - w / 2, frame.bottom - w / 2, line);
    }
}
