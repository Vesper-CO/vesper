package dev.vesper.hud.overlay;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;

/** The baked font atlas (font.bin): glyph metrics, plus the texels that the GL surface uploads. */
final class Font {
    final int size, cellW, cellH, base, padX, cols, rows;
    final int[] adv = new int[96];
    final byte[] alpha; // cols*cellW by rows*cellH, one byte per texel
    final int texW, texH;
    /** Minecraft's blocky font: the GL surface samples it without smoothing so its pixels stay sharp. */
    final boolean pixel;

    /**
     * Minecraft's own font, read from the game the player is running (its ascii.png). Nothing of Mojang's is
     * shipped with Vesper. Returns null when the image cannot be found or read, so the caller can fall back.
     */
    static Font minecraft() {
        try {
            byte[] png = findAscii();
            if (png == null) { Log.info("Minecraft's font was not found, using Vesper's"); return null; }
            int[] img = Png.alpha(png);
            int w = Png.lastW, h = Png.lastH;
            if (img == null || w != h || w < 128 || w % 128 != 0) { Log.info("Minecraft's font image is " + w + "x" + h + ", using Vesper's"); return null; }
            return new Font(img, w);
        } catch (Throwable t) {
            Log.info("Could not read Minecraft's font (" + t + "), using Vesper's");
            return null;
        }
    }

    private static final String ASCII = "assets/minecraft/textures/font/ascii.png";

    private static byte[] findAscii() throws IOException {
        ClassLoader[] loaders = { Thread.currentThread().getContextClassLoader(), ClassLoader.getSystemClassLoader(), Font.class.getClassLoader() };
        for (ClassLoader l : loaders) {
            if (l == null) continue;
            InputStream in = l.getResourceAsStream(ASCII);
            if (in != null) return readAll(in);
        }
        // some loaders hide the game jar's resources: look through the class path ourselves
        for (String p : System.getProperty("java.class.path", "").split(java.io.File.pathSeparator)) {
            if (!p.endsWith(".jar")) continue;
            java.io.File f = new java.io.File(p);
            if (!f.isFile()) continue;
            java.util.zip.ZipFile z = null;
            try {
                z = new java.util.zip.ZipFile(f);
                java.util.zip.ZipEntry e = z.getEntry(ASCII);
                if (e != null) return readAll(z.getInputStream(e));
            } catch (IOException ignored) {
            } finally { if (z != null) try { z.close(); } catch (IOException ignored) { } }
        }
        return null;
    }

    private static byte[] readAll(InputStream in) throws IOException {
        try {
            java.io.ByteArrayOutputStream o = new java.io.ByteArrayOutputStream();
            byte[] b = new byte[8192];
            for (int n; (n = in.read(b)) > 0; ) o.write(b, 0, n);
            return o.toByteArray();
        } finally { in.close(); }
    }

    /** Builds the atlas from Minecraft's 16x16 grid of glyphs (8x8 units each, `w / 128` pixels per unit). */
    private Font(int[] img, int w) {
        int g = w / 16, s = w / 128, p = Math.max(1, s);
        cellW = cellH = g + 2 * p; padX = p; cols = 16; rows = 6; pixel = true;
        base = p + 7 * s;                 // letters sit on row 7 of 8
        size = Math.round(g * 1.25f);     // so its 7-unit capitals are as tall as Vesper's font's at the same size
        texW = cols * cellW; texH = rows * cellH;
        alpha = new byte[texW * texH];
        for (int i = 0; i < 95; i++) {
            int code = 32 + i, sx = (code % 16) * g, sy = (code / 16) * g;
            int dx = (i % cols) * cellW + p, dy = (i / cols) * cellH + p, last = -1;
            for (int y = 0; y < g; y++) for (int x = 0; x < g; x++) {
                int a = img[(sy + y) * w + sx + x];
                if (a != 0) { alpha[(dy + y) * texW + dx + x] = (byte) a; if (x > last) last = x; }
            }
            // Minecraft's spacing: the glyph's width in units plus one, and 4 units for a space
            adv[i] = code == 32 || last < 0 ? 4 * s : ((last / s) + 2) * s;
        }
        int wx = (95 % cols) * cellW, wy = (95 / cols) * cellH;
        for (int y = 0; y < cellH; y++) for (int x = 0; x < cellW; x++) alpha[(wy + y) * texW + wx + x] = (byte) 255;
        Log.info("using Minecraft's font (" + w + "x" + w + ")");
    }

    Font(InputStream in) throws IOException {
        pixel = false;
        DataInputStream d = new DataInputStream(in);
        if (d.readInt() != 0x56464e54) throw new IOException("not a font atlas");
        size = d.readUnsignedShort(); cellW = d.readUnsignedShort(); cellH = d.readUnsignedShort(); base = d.readUnsignedShort();
        padX = d.readUnsignedShort(); cols = d.readUnsignedShort(); rows = d.readUnsignedShort();
        for (int i = 0; i < 96; i++) adv[i] = d.readUnsignedByte();
        texW = cols * cellW; texH = rows * cellH;
        alpha = new byte[texW * texH];
        d.readFully(alpha);
    }

    /** Width of a string in pixels when the font is drawn at `fs` pixels tall. */
    float width(String s, float fs) {
        float k = fs / size, w = 0;
        for (int i = 0; i < s.length(); i++) w += adv[idx(s.charAt(i))] * k;
        return w;
    }

    static int idx(char c) { return c >= 32 && c <= 126 ? c - 32 : '?' - 32; }

    /** Draw text with its baseline at `baseY`. */
    void text(Hud.Sink s, String str, float x, float baseY, float fs, int argb) {
        float k = fs / size;
        for (int i = 0; i < str.length(); i++) {
            int g = idx(str.charAt(i));
            if (g != 0) { // the space has nothing to draw
                float cx = (g % cols) * cellW, cy = (g / cols) * cellH;
                s.quad(x - padX * k, baseY - base * k, x - padX * k + cellW * k, baseY - base * k + cellH * k,
                    cx / texW, cy / texH, (cx + cellW) / texW, (cy + cellH) / texH, argb);
            }
            x += adv[g] * k;
        }
    }

    /** A solid rectangle: sample the middle of the all-white cell. */
    void rect(Hud.Sink s, float x0, float y0, float x1, float y1, int argb) {
        if ((argb >>> 24) == 0 || x1 <= x0 || y1 <= y0) return;
        int g = 95;
        float u = ((g % cols) * cellW + cellW / 2f) / texW, v = ((g / cols) * cellH + cellH / 2f) / texH;
        s.quad(x0, y0, x1, y1, u, v, u, v, argb);
    }
}
