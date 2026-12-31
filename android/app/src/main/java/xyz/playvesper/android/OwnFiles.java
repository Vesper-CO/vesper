package xyz.playvesper.android;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Enumeration;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * The player's own packs and mods: what a file is, by what is in it, and whether the engine picked can use it. The same
 * rules as Vesper for iOS (VesperHorizonMods.m), and the Java engine's mods (.jar) as well.
 */
final class OwnFiles {
    /** What a file is: its kind (mod, resourcepack, shader, hmod), title, and for a .hmod its id in the game's settings. */
    static final class Info {
        final String kind, title, version, id;

        Info(String kind, String title, String version, String id) {
            this.kind = kind;
            this.title = title;
            this.version = version;
            this.id = id;
        }
    }

    private OwnFiles() {}

    /** Reads `f`, called `name`; fails with what to tell the player if this engine can't use it. */
    static Info inspect(File f, String name, boolean rust) {
        int dot = name.lastIndexOf('.');
        String ext = dot < 0 ? "" : name.substring(dot + 1).toLowerCase(Locale.ROOT), title = dot > 0 ? name.substring(0, dot) : name;
        switch (ext) {
            case "mcpack":
            case "mcaddon":
            case "mcworld":
            case "mctemplate":
                throw new Game.Fail(name + " is for Bedrock. Switch to Bedrock at the top, then add it there.");
            case "mrpack":
                throw new Game.Fail(name + " is a mod pack. Get mod packs in Discover, with the Java engine.");
            case "hshader":
                if (!rust) throw new Game.Fail(name + " is a shader pack for the Rust engine.");
                return new Info("shader", title, "", null);
            case "jar":
                if (rust) throw new Game.Fail(name + " is a Java mod (Fabric, Quilt). Switch to the Java engine to use it.");
                break;
            case "hmod":
                if (!rust) throw new Game.Fail(name + " is a mod for the Rust engine. Switch to it to use this one.");
                break;
            case "zip":
                break;
            default:
                throw new Game.Fail(name + (rust ? " isn't a resource pack (.zip), a shader pack (.zip) or a mod (.hmod)."
                        : " isn't a mod (.jar), a resource pack (.zip) or a shader pack (.zip)."));
        }
        try (ZipFile zip = new ZipFile(f)) {
            if (ext.equals("jar")) {
                if (zip.getEntry("fabric.mod.json") != null || zip.getEntry("quilt.mod.json") != null) return new Info("mod", title, "", null);
                boolean forge = zip.getEntry("META-INF/mods.toml") != null || zip.getEntry("META-INF/neoforge.mods.toml") != null;
                throw new Game.Fail(name + (forge ? " is for Forge or NeoForge, which Vesper for Android doesn't run yet." : " isn't a Fabric or Quilt mod."));
            }
            if (ext.equals("hmod")) return mod(zip, name);
            boolean pack = false, shaders = false, nested = false, bedrock = false;
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                String n = entries.nextElement().getName();
                if (n.equals("pack.mcmeta")) pack = true;
                else if (n.startsWith("shaders/")) shaders = true;
                else if (n.equals("manifest.json")) bedrock = true;
                else if (n.matches("[^/]+/(pack\\.mcmeta|shaders/.*)")) nested = true;
            }
            if (pack) return new Info("resourcepack", title, "", null);
            if (shaders) return new Info("shader", title, "", null);
            if (bedrock) throw new Game.Fail(name + " is a Bedrock pack. Switch to Bedrock at the top, then add it there.");
            if (nested) throw new Game.Fail(name + " has the pack inside another folder. Unzip it, open the folder with pack.mcmeta or shaders in it, and zip what's inside.");
            throw new Game.Fail(name + " has no pack.mcmeta or shaders folder in it, so it isn't a pack for Java Edition.");
        } catch (IOException e) {
            throw new Game.Fail(name + " can't be opened. It may not have downloaded completely.");
        }
    }

    private static Info mod(ZipFile zip, String name) throws IOException {
        ZipEntry e = zip.getEntry("horizon-mod.toml");
        if (e == null || e.getSize() > 1 << 20) throw new Game.Fail(name + " isn't a mod the game can read.");
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (InputStream in = zip.getInputStream(e)) {
            byte[] b = new byte[8192];
            int n;
            while ((n = in.read(b)) > 0 && out.size() <= 1 << 20) out.write(b, 0, n);
        }
        String text = new String(out.toByteArray(), StandardCharsets.UTF_8);
        // The keys above the first [table].
        Matcher table = Pattern.compile("(?m)^\\s*\\[").matcher(text);
        String top = table.find() ? text.substring(0, table.start()) : text, id = key(top, "id");
        if (!id.matches("[a-z][a-z0-9_-]{0,63}")) throw new Game.Fail(name + " isn't a mod the game can read.");
        if (zip.getEntry("mod.wasm") == null && Pattern.compile("(?m)^\\s*\\[native\\]").matcher(text).find()) {
            throw new Game.Fail(name + " is a native mod, which has to be built into the game. It can't be added on a phone.");
        }
        return new Info("hmod", key(top, "name").isEmpty() ? id : key(top, "name"), key(top, "version"), id);
    }

    private static String key(String top, String key) {
        Matcher m = Pattern.compile("(?m)^\\s*" + key + "\\s*=\\s*[\"']([^\"'\\n]*)[\"']").matcher(top);
        return m.find() ? m.group(1) : "";
    }
}
