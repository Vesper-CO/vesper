package dev.vesper.hud.overlay;

import java.io.ByteArrayOutputStream;
import java.util.zip.Inflater;

/**
 * A small PNG reader for Minecraft's font image, so the overlay never touches AWT or ImageIO (which can hang a GLFW
 * game on macOS). Handles what font images use: non-interlaced, 8 bits per channel, or a palette of 1 to 8 bits.
 * Returns one alpha value (0..255) per pixel; images without alpha use their brightness.
 */
final class Png {
    static int lastW, lastH;

    static int[] alpha(byte[] b) throws Exception {
        if (b.length < 8 || (b[1] & 255) != 'P' || (b[2] & 255) != 'N' || (b[3] & 255) != 'G') return null;
        int w = 0, h = 0, depth = 0, type = 0, interlace = 0;
        byte[] plte = null, trns = null;
        ByteArrayOutputStream idat = new ByteArrayOutputStream();
        for (int i = 8; i + 8 <= b.length; ) {
            int len = i32(b, i);
            String t = new String(b, i + 4, 4, "US-ASCII");
            int d = i + 8;
            if (len < 0 || d + len > b.length) return null;
            if (t.equals("IHDR")) { w = i32(b, d); h = i32(b, d + 4); depth = b[d + 8] & 255; type = b[d + 9] & 255; interlace = b[d + 12] & 255; }
            else if (t.equals("PLTE")) { plte = new byte[len]; System.arraycopy(b, d, plte, 0, len); }
            else if (t.equals("tRNS")) { trns = new byte[len]; System.arraycopy(b, d, trns, 0, len); }
            else if (t.equals("IDAT")) idat.write(b, d, len);
            else if (t.equals("IEND")) break;
            i = d + len + 4;
        }
        if (w <= 0 || h <= 0 || w > 8192 || h > 8192 || interlace != 0) return null;
        int ch = type == 0 ? 1 : type == 2 ? 3 : type == 3 ? 1 : type == 4 ? 2 : type == 6 ? 4 : -1;
        if (ch < 0 || (type == 3 ? depth > 8 : depth != 8)) return null;
        int bitsPx = ch * depth, stride = (w * bitsPx + 7) / 8, bpp = Math.max(1, bitsPx / 8);
        byte[] raw = new byte[(stride + 1) * h];
        Inflater inf = new Inflater();
        inf.setInput(idat.toByteArray());
        int got = 0;
        while (got < raw.length && !inf.finished()) { int n = inf.inflate(raw, got, raw.length - got); if (n == 0 && (inf.needsInput() || inf.needsDictionary())) break; got += n; }
        inf.end();
        if (got < raw.length) return null;
        byte[] cur = new byte[stride], prev = new byte[stride];
        int[] out = new int[w * h];
        for (int y = 0; y < h; y++) {
            int f = raw[y * (stride + 1)] & 255, o = y * (stride + 1) + 1;
            for (int x = 0; x < stride; x++) {
                int a = x >= bpp ? cur[x - bpp] & 255 : 0, up = prev[x] & 255, c = x >= bpp ? prev[x - bpp] & 255 : 0, v = raw[o + x] & 255;
                if (f == 1) v += a; else if (f == 2) v += up; else if (f == 3) v += (a + up) >> 1;
                else if (f == 4) { int pp = a + up - c, pa = Math.abs(pp - a), pb = Math.abs(pp - up), pc = Math.abs(pp - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? up : c; }
                cur[x] = (byte) v;
            }
            for (int x = 0; x < w; x++) {
                int al;
                if (type == 6) al = cur[x * 4 + 3] & 255;
                else if (type == 4) al = cur[x * 2 + 1] & 255;
                else if (type == 3) {
                    int bit = x * depth, idx = ((cur[bit >> 3] & 255) >> (8 - depth - (bit & 7))) & ((1 << depth) - 1);
                    al = trns != null && idx < trns.length ? trns[idx] & 255 : plte != null && idx * 3 + 2 < plte.length ? lum(plte[idx * 3] & 255, plte[idx * 3 + 1] & 255, plte[idx * 3 + 2] & 255) : 0;
                } else if (type == 2) al = lum(cur[x * 3] & 255, cur[x * 3 + 1] & 255, cur[x * 3 + 2] & 255);
                else al = cur[x] & 255;
                out[y * w + x] = al;
            }
            byte[] t = prev; prev = cur; cur = t;
        }
        lastW = w; lastH = h;
        return out;
    }

    private static int lum(int r, int g, int b) { return (r * 3 + g * 6 + b) / 10; }

    private static int i32(byte[] b, int i) { return (b[i] & 255) << 24 | (b[i + 1] & 255) << 16 | (b[i + 2] & 255) << 8 | (b[i + 3] & 255); }
}
