package xyz.playvesper.android;

import android.content.Context;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.List;
import java.util.Locale;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Bedrock packs in Vesper's library (the app's files/bedrock): what each file is, from its manifests, as Vesper
 * for iOS's VesperPacks.m reads them (more simply: no nested archives, no icons).
 */
final class Packs {
    private Packs() {}

    static File dir(Context c) {
        File d = new File(c.getFilesDir(), "bedrock");
        d.mkdirs();
        return d;
    }

    /** A file of the library by its name, never outside it. */
    static File file(Context c, String name) {
        if (name == null || name.isEmpty() || name.contains("/") || name.contains("\\") || name.startsWith(".")) {
            throw new Game.Fail("That file isn't in Vesper's library.");
        }
        File f = new File(dir(c), name);
        if (!f.isFile()) throw new Game.Fail("That file isn't in Vesper's library any more.");
        return f;
    }

    static String safeName(String name) {
        String n = name == null ? "" : name.replaceAll("[\\\\/:*?\"<>|\\p{Cntrl}]", "_").trim();
        while (n.startsWith(".")) n = n.substring(1);
        if (n.length() > 120) n = n.substring(n.length() - 120);
        return n.isEmpty() ? "download.zip" : n;
    }

    static File unique(File dir, String name) {
        File f = new File(dir, name);
        int dot = name.lastIndexOf('.');
        String base = dot > 0 ? name.substring(0, dot) : name, ext = dot > 0 ? name.substring(dot) : "";
        for (int i = 2; f.exists(); i++) f = new File(dir, base + " (" + i + ")" + ext);
        return f;
    }

    static JSONArray library(Context c) throws JSONException {
        File[] files = dir(c).listFiles();
        JSONArray out = new JSONArray();
        if (files == null) return out;
        Arrays.sort(files, (a, b) -> Long.compare(b.lastModified(), a.lastModified()));
        for (File f : files) if (f.isFile() && !f.getName().startsWith(".")) out.put(inspect(f));
        return out;
    }

    private static String kindOf(JSONObject manifest) {
        JSONArray modules = manifest.optJSONArray("modules");
        for (int i = 0; modules != null && i < modules.length(); i++) {
            String t = modules.optJSONObject(i) == null ? "" : modules.optJSONObject(i).optString("type");
            switch (t) {
                case "resources": return "Resource pack";
                case "data": case "script": case "client_data": return "Behavior pack";
                case "skin_pack": return "Skin pack";
                case "world_template": return "World template";
                default: break;
            }
        }
        return "Pack";
    }

    private static String version(JSONArray v) {
        if (v == null) return "";
        List<String> parts = new ArrayList<>();
        for (int i = 0; i < v.length(); i++) parts.add(String.valueOf(v.opt(i)));
        return String.join(".", parts);
    }

    /** Bedrock's manifests allow comments and trailing commas. */
    private static JSONObject lenient(String text) throws JSONException {
        String s = text.replaceAll("(?m)^\\s*//.*$", "").replaceAll("/\\*[\\s\\S]*?\\*/", "")
                .replaceAll(",\\s*([}\\]])", "$1");
        if (s.startsWith("﻿")) s = s.substring(1);
        return new JSONObject(s);
    }

    /** The library card for a file: title, kind, size, the packs inside, warnings. */
    static JSONObject inspect(File f) throws JSONException {
        JSONObject info = new JSONObject().put("file", f.getName()).put("size", f.length())
                .put("title", stripExt(f.getName())).put("ext", "unknown").put("kind", "Unknown file")
                .put("description", "").put("warnings", new JSONArray()).put("packs", new JSONArray())
                .put("vibrant", false).put("scripts", false).put("shader_bin", false);
        List<JSONObject> packs = new ArrayList<>();
        boolean world = false, template = false, materials = false, scripts = false, vibrant = false;
        try (ZipFile zip = new ZipFile(f)) {
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry e = entries.nextElement();
                String name = e.getName().toLowerCase(Locale.ROOT);
                if (name.endsWith("level.dat")) world = true;
                if (name.endsWith(".material.bin")) materials = true;
                if (name.contains("/pbr/") || name.endsWith("_mers.png") || name.endsWith("_mer.png")) vibrant = true;
                if (!name.endsWith("manifest.json") || e.getSize() > 1 << 20) continue;
                try (InputStream in = zip.getInputStream(e)) {
                    JSONObject m = lenient(new String(ShareClient.readAll(in), StandardCharsets.UTF_8));
                    JSONObject header = m.optJSONObject("header");
                    if (header == null) continue;
                    String kind = kindOf(m);
                    if ("World template".equals(kind)) template = true;
                    JSONArray modules = m.optJSONArray("modules");
                    for (int i = 0; modules != null && i < modules.length(); i++) {
                        JSONObject mod = modules.optJSONObject(i);
                        if (mod != null && "script".equals(mod.optString("type"))) scripts = true;
                    }
                    JSONArray caps = m.optJSONArray("capabilities");
                    if (caps != null && caps.toString().contains("pbr")) vibrant = true;
                    packs.add(new JSONObject().put("name", header.optString("name", "Pack")).put("kind", kind)
                            .put("version", version(header.optJSONArray("version")))
                            .put("description", header.optString("description", "")));
                } catch (JSONException | IOException ignored) {
                }
            }
        } catch (IOException notAZip) {
            return info;
        }
        JSONArray list = new JSONArray(packs);
        info.put("packs", list).put("scripts", scripts).put("shader_bin", materials).put("vibrant", vibrant);
        JSONArray warnings = new JSONArray();
        if (materials) warnings.put("This pack has material.bin shaders (RenderDragon). Minecraft from Google Play ignores them.");
        if (vibrant) warnings.put("Vibrant Visuals: turn it on in Minecraft's Video settings, on a device that supports it.");
        info.put("warnings", warnings);
        if (template && world) {
            info.put("ext", "mctemplate").put("kind", "World template");
        } else if (world) {
            info.put("ext", "mcworld").put("kind", "World");
        } else if (packs.size() > 1) {
            info.put("ext", "mcaddon").put("kind", "Add-on");
        } else if (packs.size() == 1) {
            info.put("ext", "mcpack").put("kind", packs.get(0).getString("kind"));
        }
        if (!packs.isEmpty()) {
            JSONObject first = packs.get(0);
            info.put("title", clean(first.getString("name"))).put("description", clean(first.optString("description")));
            if (!first.optString("version").isEmpty()) info.put("version", first.getString("version"));
        }
        return info;
    }

    /** Minecraft text formatting (§a) and pack.name keys left as they are, but without the codes. */
    private static String clean(String s) {
        return s == null ? "" : s.replaceAll("§.", "").trim();
    }

    static String stripExt(String name) {
        int dot = name.lastIndexOf('.');
        return dot > 0 ? name.substring(0, dot) : name;
    }

    /** Gives the file the extension Minecraft opens it by (.mcpack, .mcaddon, .mcworld, .mctemplate). */
    static File properName(File f, JSONObject info) {
        String ext = info.optString("ext");
        if ("unknown".equals(ext) || f.getName().toLowerCase(Locale.ROOT).endsWith("." + ext)) return f;
        File to = unique(f.getParentFile(), stripExt(f.getName()) + "." + ext);
        return f.renameTo(to) ? to : f;
    }
}
