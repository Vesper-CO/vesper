package xyz.playvesper.android;

import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.net.Uri;
import android.os.Build;
import android.system.Os;
import android.util.DisplayMetrics;

import net.kdt.pojavlaunch.Logger;
import net.kdt.pojavlaunch.utils.JREUtils;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TimeZone;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * The real Java Edition engine: Mojang's own game, run by the Java 25 for Android that Set up on this phone already
 * bundles (AngelAuraMC's OpenJDK), with Amethyst-Android's launch core (libpojavexec: the JVM launcher, an EGL
 * context on the game's surface, GLFW for Android) and its Android builds of LWJGL. OpenGL comes from MobileGlues
 * (OpenGL on the phone's OpenGL ES). Java > Engine picks it or Horizon (the Rust engine); Horizon has its one pinned
 * version, this one any version {@link #supported} allows.
 *
 * Every game file comes from Mojang on the phone, into the launcher layout under Android/data/.../files/minecraft
 * (versions, libraries, assets), with Set up on this phone's downloader (Prepare). The game runs in the game process
 * (JavaGameActivity), with its worlds and options in the current profile's folder.
 */
final class JavaEngine {
    private static final String MANIFEST = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json";

    private JavaEngine() {}

    // ---------- which versions ----------

    /**
     * The versions this build runs: the one rule the picker and installs use, in one place so it can widen. Java 25
     * is the only Java bundled, so: from 1.18's snapshots (21w37a, the first to need Java 17) to the newest. Older
     * versions need Java 8 and LWJGL 2. Up to 26.3-snapshot-3 the game's window is GLFW's (Amethyst's GLFW for
     * Android); from 26.3-snapshot-4 it is SDL3's ({@link #usesSdl}, SDL3's own Android side).
     */
    static boolean supported(String type, String releaseTime) {
        if (!"release".equals(type) && !"snapshot".equals(type)) return false;
        return releaseTime != null && releaseTime.compareTo(OLDEST) >= 0;
    }

    // 21w37a, 1.18's first snapshot.
    private static final String OLDEST = "2021-09-15";

    /** Whether a version opens its window with SDL3 (lwjgl-sdl, from 26.3-snapshot-4) rather than GLFW. */
    static boolean usesSdl(JSONObject v) throws JSONException {
        JSONArray libraries = v.optJSONArray("libraries");
        for (int i = 0; libraries != null && i < libraries.length(); i++) {
            if (libraries.getJSONObject(i).optString("name").startsWith("org.lwjgl:lwjgl-sdl:")) return true;
        }
        return false;
    }

    static boolean usesSdl(Context c, String id) {
        try {
            return usesSdl(new JSONObject(Game.read(versionJson(c, id))));
        } catch (JSONException e) {
            return false;
        }
    }

    // ---------- settings ----------

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("java-engine", Context.MODE_PRIVATE);
    }

    /** "rust" (Horizon) or "java". */
    static String engine(Context c) {
        return prefs(c).getString("engine", "rust");
    }

    static void setEngine(Context c, String engine) {
        if (!"rust".equals(engine) && !"java".equals(engine)) throw new Game.Fail("No engine called " + engine + ".");
        prefs(c).edit().putString("engine", engine).apply();
    }

    /** The version Play starts (null: none picked yet). */
    static String version(Context c) {
        return prefs(c).getString("version", null);
    }

    static void setVersion(Context c, String id) {
        prefs(c).edit().putString("version", id).apply();
    }

    /** The mod loader: "vanilla" (none), "fabric" or "quilt". */
    static String loader(Context c) {
        return prefs(c).getString("loader", "vanilla");
    }

    static void setLoader(Context c, String loader) {
        if (!"vanilla".equals(loader) && !"fabric".equals(loader) && !"quilt".equals(loader)) throw new Game.Fail("No mod loader called " + loader + ".");
        prefs(c).edit().putString("loader", loader).apply();
    }

    /** Whether Play can start the version picked with the loader picked (both downloaded). */
    static boolean ready(Context c) {
        String v = version(c);
        return installed(c, v) && ("vanilla".equals(loader(c)) || loaderProfile(c, v, loader(c)) != null);
    }

    // ---------- folders ----------

    /** Mojang's files in a launcher's layout: versions, libraries, assets; kept for every version downloaded. */
    static File minecraft(Context c) {
        File base = c.getExternalFilesDir(null);
        if (base == null) base = c.getFilesDir();
        return new File(base, "minecraft");
    }

    /** Java, the native libraries and LWJGL's jars, unpacked from the APK (app-private: Android loads code only there). */
    private static File runtime(Context c) {
        return new File(c.getFilesDir(), "java");
    }

    static File versionJson(Context c, String id) {
        return new File(new File(new File(minecraft(c), "versions"), id), id + ".json");
    }

    static boolean installed(Context c, String id) {
        return id != null && new File(new File(new File(minecraft(c), "versions"), id), ".complete").isFile();
    }

    /** The ABI of this process's libraries (an arm64 build runs as arm64 on an x86_64 emulator, too). */
    static String abi(Context c) {
        String dir = new File(c.getApplicationInfo().nativeLibraryDir).getName();
        if (dir.equals("arm64")) return "arm64-v8a";
        return dir;
    }

    static boolean available(Context c) {
        try {
            String[] files = c.getAssets().list("java/" + abi(c));
            return files != null && files.length > 0 && Prepare.abi(c) != null;
        } catch (IOException e) {
            return false;
        }
    }

    // ---------- the version list ----------

    /** Mojang's versions this build runs, newest first: [{id, type, releaseTime, installed}], plus the latest ids. */
    static JSONObject versions(Context c) throws Exception {
        File cache = new File(minecraft(c), "version_manifest_v2.json");
        String text = null;
        try {
            Prepare.Job j = new Prepare.Job(MANIFEST, new File(cache.getPath() + ".new"), null, -1);
            Prepare.fetch(j, null);
            if (!j.path.renameTo(cache)) throw new IOException("Couldn't save the version list.");
        } catch (Exception e) {
            if (!cache.isFile()) throw new Game.Fail("Couldn't get Minecraft's versions from Mojang: " + e.getMessage());
        }
        text = Game.read(cache);
        JSONObject manifest = new JSONObject(text);
        JSONArray out = new JSONArray();
        JSONArray all = manifest.getJSONArray("versions");
        for (int i = 0; i < all.length(); i++) {
            JSONObject v = all.getJSONObject(i);
            if (!supported(v.optString("type"), v.optString("releaseTime"))) continue;
            String id = v.getString("id");
            out.put(new JSONObject().put("id", id).put("type", v.optString("type"))
                    .put("releaseTime", v.optString("releaseTime")).put("installed", installed(c, id)));
        }
        return new JSONObject().put("versions", out).put("latest", manifest.optJSONObject("latest"))
                .put("selected", version(c));
    }

    private static JSONObject manifestEntry(Context c, String id) throws Exception {
        File cache = new File(minecraft(c), "version_manifest_v2.json");
        if (!cache.isFile()) versions(c);
        JSONArray all = new JSONObject(Game.read(cache)).getJSONArray("versions");
        for (int i = 0; i < all.length(); i++) {
            JSONObject v = all.getJSONObject(i);
            if (id.equals(v.optString("id"))) {
                if (!supported(v.optString("type"), v.optString("releaseTime"))) {
                    throw new Game.Fail(id + " isn't one Vesper for Android can run.");
                }
                return v;
            }
        }
        throw new Game.Fail("Mojang lists no version " + id + ".");
    }

    // ---------- installing a version ----------

    /** Downloads `id` from Mojang (PrepareService runs this through Prepare.claim(Task)). */
    static File install(Context c, String id) throws Exception {
        Prepare.set("Downloading Minecraft " + id, 0, "From Mojang");
        JSONObject entry = manifestEntry(c, id);
        File mc = minecraft(c);
        File vjson = versionJson(c, id);
        Prepare.fetch(new Prepare.Job(entry.getString("url"), vjson, entry.optString("sha1", null), -1), null);
        JSONObject v = new JSONObject(Game.read(vjson));

        List<Prepare.Job> jobs = new ArrayList<>();
        JSONObject client = v.getJSONObject("downloads").getJSONObject("client");
        jobs.add(new Prepare.Job(client.getString("url"), new File(vjson.getParentFile(), id + ".jar"),
                client.optString("sha1", null), client.optLong("size", -1)));
        File libs = new File(mc, "libraries");
        for (JSONObject art : libraries(v)) {
            jobs.add(new Prepare.Job(art.getString("url"), new File(libs, art.getString("path")),
                    art.optString("sha1", null), art.optLong("size", -1)));
        }
        JSONObject ai = v.getJSONObject("assetIndex");
        File assets = new File(mc, "assets");
        File index = new File(new File(assets, "indexes"), ai.getString("id") + ".json");
        Prepare.fetch(new Prepare.Job(ai.getString("url"), index, ai.optString("sha1", null), ai.optLong("size", -1)), null);
        JSONObject objects = new JSONObject(Game.read(index)).getJSONObject("objects");
        Map<String, Long> unique = new LinkedHashMap<>();
        for (Iterator<String> it = objects.keys(); it.hasNext(); ) {
            JSONObject o = objects.getJSONObject(it.next());
            unique.put(o.getString("hash"), o.optLong("size", -1));
        }
        for (Map.Entry<String, Long> o : unique.entrySet()) {
            String h = o.getKey(), pre = h.substring(0, 2);
            jobs.add(new Prepare.Job(Prepare.OBJECTS + pre + "/" + h, new File(new File(new File(assets, "objects"), pre), h), h, o.getValue()));
        }
        ExecutorService pool = Executors.newFixedThreadPool(Prepare.DOWNLOADS);
        try {
            new Prepare.Batch(pool, jobs).await("Downloading Minecraft " + id);
        } finally {
            pool.shutdownNow();
        }
        Prepare.set("Getting Java ready", 1, null);
        unpackRuntime(c);
        if (!Game.write(new File(vjson.getParentFile(), ".complete"), id)) throw new Game.Fail("Couldn't save Minecraft " + id + ".");
        setVersion(c, id);
        String loader = loader(c);
        if (!"vanilla".equals(loader) && loaderProfile(c, id, loader) == null) installLoader(c, id, loader);
        return vjson.getParentFile();
    }

    // ---------- mod loaders (Fabric, Quilt) ----------

    /** A downloaded loader profile for a version (its id, e.g. fabric-loader-0.16.9-1.21.4), or null. */
    static String loaderProfile(Context c, String version, String loader) {
        if (version == null) return null;
        File[] dirs = new File(minecraft(c), "versions").listFiles();
        for (File d : dirs == null ? new File[0] : dirs) {
            if (!d.getName().startsWith(loader + "-loader-") || !new File(d, ".complete").isFile()) continue;
            try {
                JSONObject v = new JSONObject(Game.read(new File(d, d.getName() + ".json")));
                if (version.equals(v.optString("inheritsFrom"))) return d.getName();
            } catch (JSONException ignored) {
            }
        }
        return null;
    }

    /**
     * Downloads the newest stable Fabric or Quilt loader for a version: its launcher profile from the loader's own
     * server, saved as a version that inherits from Mojang's, with its libraries (from their Maven repositories) in
     * Mojang's library layout.
     */
    static String installLoader(Context c, String version, String loader) throws Exception {
        String meta = "quilt".equals(loader) ? "https://meta.quiltmc.org/v3/versions/loader/" : "https://meta.fabricmc.net/v2/versions/loader/";
        Prepare.set("Getting " + JavaMods.name(loader) + " for " + version, 0, "From " + Uri.parse(meta).getHost());
        Object list;
        try {
            list = JavaMods.json(meta + Uri.encode(version));
        } catch (Game.Fail e) {
            throw new Game.Fail(JavaMods.name(loader) + " doesn't run Minecraft " + version + " yet.");
        }
        String lv = null;
        JSONArray all = list instanceof JSONArray ? (JSONArray) list : new JSONArray();
        for (int i = 0; i < all.length() && lv == null; i++) {
            JSONObject l = all.getJSONObject(i).optJSONObject("loader");
            if (l == null) continue;
            String v = l.optString("version");
            boolean stable = l.has("stable") ? l.optBoolean("stable") : !v.contains("beta") && !v.contains("pre");
            if (stable) lv = v;
        }
        if (lv == null && all.length() > 0 && all.getJSONObject(0).optJSONObject("loader") != null) lv = all.getJSONObject(0).getJSONObject("loader").optString("version");
        if (lv == null) throw new Game.Fail(JavaMods.name(loader) + " doesn't run Minecraft " + version + " yet.");
        JSONObject profile = (JSONObject) JavaMods.json(meta + Uri.encode(version) + "/" + Uri.encode(lv) + "/profile/json");
        String id = profile.getString("id");
        if (id.contains("/") || id.contains("..")) throw new Game.Fail("That loader has an odd name.");
        // Its libraries in Mojang's form (downloads.artifact), so the launch and deleting treat them as the game's.
        JSONArray libs = profile.optJSONArray("libraries"), out = new JSONArray();
        List<Prepare.Job> jobs = new ArrayList<>();
        File root = new File(minecraft(c), "libraries");
        for (int i = 0; libs != null && i < libs.length(); i++) {
            JSONObject lib = libs.getJSONObject(i);
            String path = mavenPath(lib.getString("name"));
            String repo = lib.optString("url", "https://maven.fabricmc.net/");
            if (!repo.endsWith("/")) repo += "/";
            String sha1 = lib.optString("sha1", "");
            JSONObject art = new JSONObject().put("path", path).put("url", repo + path).put("size", lib.optLong("size", -1));
            if (!sha1.isEmpty()) art.put("sha1", sha1);
            out.put(new JSONObject().put("name", lib.getString("name")).put("downloads", new JSONObject().put("artifact", art)));
            jobs.add(new Prepare.Job(repo + path, new File(root, path), sha1.isEmpty() ? null : sha1, lib.optLong("size", -1)));
        }
        ExecutorService pool = Executors.newFixedThreadPool(4);
        try {
            new Prepare.Batch(pool, jobs).await("Getting " + JavaMods.name(loader));
        } finally {
            pool.shutdownNow();
        }
        profile.put("libraries", out);
        File dir = new File(new File(minecraft(c), "versions"), id);
        if (!Game.write(new File(dir, id + ".json"), profile.toString()) || !Game.write(new File(dir, ".complete"), id)) {
            throw new Game.Fail("Couldn't save " + JavaMods.name(loader) + ".");
        }
        return id;
    }

    /** group:artifact:version[:classifier] as a Maven path. */
    static String mavenPath(String name) {
        String[] p = name.split(":");
        if (p.length < 3) throw new Game.Fail("A library has an odd name: " + name);
        String file = p[1] + "-" + p[2] + (p.length > 3 ? "-" + p[3] : "") + ".jar";
        return p[0].replace('.', '/') + "/" + p[1] + "/" + p[2] + "/" + file;
    }

    // ---------- deleting a version ----------

    /**
     * Deletes a downloaded version, then the libraries and assets no other downloaded version uses (they are shared,
     * so most of a version's few hundred MB goes only with the last version that needs it). Worlds and options are the
     * profile's and stay.
     */
    static void delete(Context c, String id) throws Exception {
        if (id == null || id.isEmpty() || id.contains("/") || id.contains("..")) throw new Game.Fail("No version called " + id + ".");
        File dir = new File(new File(minecraft(c), "versions"), id);
        if (!dir.isDirectory()) throw new Game.Fail("Minecraft " + id + " isn't downloaded.");
        Game.deleteTree(dir);
        // Its mod loaders go with it.
        File[] dirs = new File(minecraft(c), "versions").listFiles();
        for (File d : dirs == null ? new File[0] : dirs) {
            try {
                if (id.equals(new JSONObject(Game.read(new File(d, d.getName() + ".json"))).optString("inheritsFrom"))) Game.deleteTree(d);
            } catch (JSONException ignored) {
            }
        }
        if (id.equals(version(c))) prefs(c).edit().remove("version").apply();
        prune(c);
    }

    /** Deletes what no downloaded version needs: libraries, asset indexes and asset objects. */
    static void prune(Context c) throws Exception {
        File mc = minecraft(c);
        java.util.Set<String> libs = new java.util.HashSet<>(), objects = new java.util.HashSet<>(), indexes = new java.util.HashSet<>();
        File[] versions = new File(mc, "versions").listFiles();
        for (File d : versions == null ? new File[0] : versions) {
            File json = new File(d, d.getName() + ".json");
            if (!json.isFile()) continue;
            JSONObject v;
            try {
                v = new JSONObject(Game.read(json));
            } catch (JSONException e) {
                continue;
            }
            for (String path : libraryPaths(v)) libs.add(path);
            JSONObject ai = v.optJSONObject("assetIndex");
            if (ai == null) continue;
            String index = ai.optString("id");
            indexes.add(index + ".json");
            File f = new File(new File(new File(mc, "assets"), "indexes"), index + ".json");
            try {
                JSONObject o = new JSONObject(Game.read(f)).getJSONObject("objects");
                for (Iterator<String> it = o.keys(); it.hasNext(); ) objects.add(o.getJSONObject(it.next()).optString("hash"));
            } catch (JSONException e) {
                // An index that doesn't read: keep every object rather than guess.
                return;
            }
        }
        File libraries = new File(mc, "libraries");
        pruneTree(libraries, libraries, libs);
        File[] idx = new File(new File(mc, "assets"), "indexes").listFiles();
        for (File f : idx == null ? new File[0] : idx) if (!indexes.contains(f.getName())) Game.deleteTree(f);
        File[] buckets = new File(new File(mc, "assets"), "objects").listFiles();
        for (File b : buckets == null ? new File[0] : buckets) {
            File[] files = b.listFiles();
            for (File f : files == null ? new File[0] : files) if (!objects.contains(f.getName())) Game.deleteTree(f);
            String[] left = b.list();
            if (left == null || left.length == 0) Game.deleteTree(b);
        }
    }

    private static void pruneTree(File root, File dir, java.util.Set<String> keep) {
        File[] files = dir.listFiles();
        for (File f : files == null ? new File[0] : files) {
            if (f.isDirectory()) {
                pruneTree(root, f, keep);
                String[] left = f.list();
                if (left == null || left.length == 0) Game.deleteTree(f);
            } else if (!keep.contains(root.toURI().relativize(f.toURI()).getPath())) {
                Game.deleteTree(f);
            }
        }
    }

    /** The paths under libraries/ that a version's JSON names. */
    static List<String> libraryPaths(JSONObject v) throws JSONException {
        List<String> out = new ArrayList<>();
        for (JSONObject art : libraries(v)) out.add(art.getString("path"));
        return out;
    }

    /**
     * The libraries a Linux launcher puts on the classpath, without LWJGL (Amethyst's LWJGL for Android replaces it)
     * and without native-library jars (desktop Linux builds, of no use on Android): their downloads' artifacts.
     */
    private static List<JSONObject> libraries(JSONObject v) throws JSONException {
        List<JSONObject> out = new ArrayList<>();
        JSONArray libraries = v.optJSONArray("libraries");
        for (int i = 0; libraries != null && i < libraries.length(); i++) {
            JSONObject lib = libraries.getJSONObject(i);
            String name = lib.optString("name");
            if (name.startsWith("org.lwjgl")) continue;
            if (name.split(":").length > 3 && name.split(":")[3].startsWith("natives-")) continue;
            if (!Prepare.forLinux(lib)) continue;
            JSONObject downloads = lib.optJSONObject("downloads");
            JSONObject art = downloads == null ? null : downloads.optJSONObject("artifact");
            if (art == null || art.optString("url").isEmpty() || art.optString("path").isEmpty()) continue;
            out.add(art);
        }
        return out;
    }

    /** The LWJGL the game asks for, as one of Amethyst's two builds: 3.4.1 for 3.4 and later, else 3.3.3. */
    private static String lwjgl(JSONObject v) throws JSONException {
        JSONArray libraries = v.optJSONArray("libraries");
        for (int i = 0; libraries != null && i < libraries.length(); i++) {
            String[] parts = libraries.getJSONObject(i).optString("name").split(":");
            if (parts.length >= 3 && parts[0].equals("org.lwjgl") && parts[1].equals("lwjgl")) {
                String[] n = parts[2].split("\\.");
                int major = Integer.parseInt(n[0]), minor = n.length > 1 ? Integer.parseInt(n[1].replaceAll("\\D.*", "")) : 0;
                return major > 3 || (major == 3 && minor >= 4) ? "3.4.1" : "3.3.3";
            }
        }
        return "3.3.3";
    }

    // ---------- the runtime ----------

    /**
     * Java (tools.tar.xz's jre/), the engine's native libraries (this APK's own: libpojavexec and its company; and
     * assets/java/ABI: LWJGL, OpenAL, MobileGlues, SDL3) and LWJGL's jars, once per install of Vesper.
     * Android loads code only from the app's own folder, and libpojavexec has to be the same file for Android's side
     * and the game's JVM, so even this APK's libraries are copied there.
     */
    static File unpackRuntime(Context c) throws Exception {
        File dir = runtime(c);
        PackageInfo info = c.getPackageManager().getPackageInfo(c.getPackageName(), 0);
        String abi = abi(c);
        String stamp = abi + " " + info.lastUpdateTime;
        File stampFile = new File(dir, ".unpacked");
        if (stamp.equals(Game.read(stampFile).trim())) return dir;
        Game.deleteTree(dir);
        dir.mkdirs();
        String tools = Prepare.abi(c);
        if (tools == null || !tools.equals(abi)) throw new Game.Fail("This build of Vesper has no Java for this phone.");
        Prepare.untar(c, "prepare/" + abi + "/tools.tar.xz", new File(dir, "jre"), "jre/");
        File natives = new File(dir, "natives");
        natives.mkdirs();
        try (ZipFile apk = new ZipFile(c.getApplicationInfo().sourceDir)) {
            for (java.util.Enumeration<? extends ZipEntry> e = apk.entries(); e.hasMoreElements(); ) {
                ZipEntry z = e.nextElement();
                String name = z.getName();
                if (!name.startsWith("lib/" + abiDir(abi) + "/") || !name.endsWith(".so") || name.contains("vesper_horizon")) continue;
                try (InputStream in = apk.getInputStream(z)) {
                    save(in, new File(natives, name.substring(name.lastIndexOf('/') + 1)));
                }
            }
        }
        copyAssets(c, "java/" + abi, natives);
        copyAssets(c, "java/lwjgl3", new File(dir, "lwjgl3"));
        if (!new File(dir, "jre/lib/libjvm.so").isFile() && !new File(dir, "jre/lib/server/libjvm.so").isFile()) {
            throw new Game.Fail("Couldn't unpack Java.");
        }
        if (!Game.write(stampFile, stamp)) throw new Game.Fail("Couldn't unpack Java.");
        return dir;
    }

    private static String abiDir(String abi) {
        return abi;
    }

    private static void copyAssets(Context c, String path, File dest) throws IOException {
        String[] names = c.getAssets().list(path);
        if (names == null || names.length == 0) {
            try (InputStream in = c.getAssets().open(path)) {
                save(in, dest);
            }
            return;
        }
        for (String name : names) copyAssets(c, path + "/" + name, new File(dest, name));
    }

    private static void save(InputStream in, File f) throws IOException {
        f.getParentFile().mkdirs();
        try (OutputStream out = new FileOutputStream(f)) {
            byte[] b = new byte[65536];
            int n;
            while ((n = in.read(b)) > 0) out.write(b, 0, n);
        }
    }

    // ---------- starting the game (in the game's process) ----------

    /** What the game needs from the launcher. */
    static final class Launch {
        String version, gameDir, name = "Player", uuid, token, userType = "legacy", xuid = "0";
        int width, height;
    }

    /**
     * Sets up this process for the game's JVM and starts it on this thread; returns its exit code (often never: the
     * game ending ends the process). The surface must already be handed to libpojavexec (JREUtils.setupBridgeWindow).
     */
    static int run(Activity a, Launch l) throws Exception {
        Context c = a.getApplicationContext();
        File rt = unpackRuntime(c);
        File jre = new File(rt, "jre"), natives = new File(rt, "natives");
        File mc = minecraft(c);
        JSONObject v = new JSONObject(Game.read(versionJson(c, l.version)));
        // A mod loader: its profile on top of the game's (its libraries first, its main class, its arguments).
        JSONObject mod = null;
        String loader = loader(c);
        if (!"vanilla".equals(loader)) {
            String pid = loaderProfile(c, l.version, loader);
            if (pid == null) throw new Game.Fail(JavaMods.name(loader) + " isn't downloaded for Minecraft " + l.version + ". Download it first.");
            mod = new JSONObject(Game.read(versionJson(c, pid)));
        }
        String lwjgl = lwjgl(v);
        File lwjglNatives = new File(natives, "lwjgl-" + lwjgl);
        File gameDir = new File(l.gameDir);
        gameDir.mkdirs();
        File tmp = new File(c.getCacheDir(), "java");
        tmp.mkdirs();

        File jvmDir = new File(jre, "lib/server");
        String ld = jvmDir + ":" + new File(jre, "lib/jli") + ":" + new File(jre, "lib") + ":/system/lib64:/vendor/lib64:/vendor/lib64/hw:"
                + natives + ":" + lwjglNatives;
        Map<String, String> env = new LinkedHashMap<>();
        env.put("POJAV_NATIVEDIR", natives.getPath());
        env.put("JAVA_HOME", jre.getPath());
        env.put("HOME", gameDir.getPath());
        env.put("TMPDIR", tmp.getPath());
        env.put("LD_LIBRARY_PATH", ld);
        env.put("PATH", jre + "/bin:" + Os.getenv("PATH"));
        env.put("FORCE_VSYNC", "false");
        // OpenGL from MobileGlues, on the phone's OpenGL ES 3.
        env.put("AMETHYST_RENDERER", "opengles_mobileglues");
        env.put("POJAVEXEC_EGL", "libmobileglues.so");
        env.put("LIBGL_ES", "3");
        File mg = new File(c.getFilesDir(), "MobileGlues");
        mg.mkdirs();
        env.put("MG_DIR_PATH", mg.getPath());
        env.put("MESA_GLSL_CACHE_DIR", tmp.getPath());
        env.put("LIBGL_MIPMAP", "3");
        env.put("LIBGL_NOERROR", "1");
        env.put("LIBGL_NOINTOVLHACK", "1");
        env.put("LIBGL_NORMALIZE", "1");
        env.put("AWTSTUB_WIDTH", String.valueOf(l.width));
        env.put("AWTSTUB_HEIGHT", String.valueOf(l.height));
        // SDL3's window (26.3-snapshot-4 and later): OpenGL and EGL from MobileGlues too, without an sRGB framebuffer
        // (MobileGlues doesn't pass that on to EGL; Amethyst's SDL hook sets the same).
        File mobileGlues = new File(natives, "libmobileglues.so");
        env.put("SDL_OPENGL_LIBRARY", mobileGlues.getPath());
        env.put("SDL_EGL_LIBRARY", mobileGlues.getPath());
        env.put("SDL_OPENGL_FORCE_SRGB_FRAMEBUFFER", "0");
        // SDL sets the screen's orientation from the window's size, and the first window is a small hidden one.
        env.put("SDL_ORIENTATIONS", "LandscapeLeft LandscapeRight");
        env.put("SDL_VULKAN_LIBRARY", "libvesper_vulkan.so");
        for (Map.Entry<String, String> e : env.entrySet()) Os.setenv(e.getKey(), e.getValue(), true);
        JREUtils.setLdLibraryPath(jvmDir + ":" + ld);

        File logs = new File(Game.horizonDir(c), "logs");
        logs.mkdirs();
        // libpojavexec sends the JVM's output there; it opens the file without creating it.
        File log = new File(logs, "java-latest.log");
        Game.write(log, "");
        Logger.begin(log.getPath());

        // Java's own libraries first (the same order as Amethyst's JREUtils.initJavaRuntime), then the renderer.
        JREUtils.dlopen(new File(jre, "lib/libjli.so").getPath());
        JREUtils.dlopen(new File(jvmDir, "libjvm.so").getPath());
        for (String lib : new String[]{"libverify.so", "libjava.so", "libnet.so", "libnio.so", "libawt.so", "libawt_headless.so",
                "libfreetype.so", "libfontmanager.so"}) {
            File f = new File(jre, "lib/" + lib);
            if (f.isFile()) JREUtils.dlopen(f.getPath());
        }
        File[] rest = new File(jre, "lib").listFiles();
        if (rest != null) for (File f : rest) if (f.getName().endsWith(".so") && !f.getName().equals("libjsig.so")) JREUtils.dlopen(f.getPath());
        JREUtils.dlopen(new File(natives, "libopenal.so").getPath());
        String renderer = mobileGlues.getPath();
        if (!JREUtils.dlopen(renderer)) throw new Game.Fail("Couldn't load the renderer (MobileGlues).");

        List<String> args = new ArrayList<>();
        args.add("java");
        args.add("-Xms" + heapMB(c) + "M");
        args.add("-Xmx" + heapMB(c) + "M");
        args.add("-Djava.home=" + jre);
        args.add("-Djava.io.tmpdir=" + tmp);
        args.add("-Duser.home=" + gameDir);
        args.add("-Duser.language=" + Locale.getDefault().getLanguage());
        args.add("-Duser.timezone=" + TimeZone.getDefault().getID());
        args.add("-Dos.name=Linux");
        args.add("-Dos.version=Android-" + Build.VERSION.RELEASE);
        args.add("-Dorg.lwjgl.opengl.libname=" + renderer);
        args.add("-Dorg.lwjgl.freetype.libname=" + new File(lwjglNatives, "libfreetype.so"));
        // Vesper's stand-in for the phone's Vulkan (java/vesper_vulkan.c): 26.3 and later draw upright in landscape.
        args.add("-Dorg.lwjgl.vulkan.libname=libvesper_vulkan.so");
        args.add("-Dorg.lwjgl.spvc.libname=" + new File(natives, "libspirv-cross-c-shared.so"));
        args.add("-Dorg.lwjgl.system.allocator=system");
        args.add("-Dorg.lwjgl.librarypath=" + lwjglNatives);
        args.add("-Djava.library.path=" + lwjglNatives + ":" + natives);
        args.add("-Djna.boot.library.path=" + natives);
        args.add("-Dglfwstub.windowWidth=" + l.width);
        args.add("-Dglfwstub.windowHeight=" + l.height);
        args.add("-Dglfwstub.initEgl=false");
        args.add("-Dlog4j2.formatMsgNoLookups=true");
        args.add("-Dfml.earlyprogresswindow=false");
        // Sodium refuses to start unless LWJGL is exactly the version Minecraft ships (3.4.3 for 26.3); the Android
        // build of LWJGL is 3.4.1. This turns off only that version check (Sodium's BugChecks.ISSUE_2561).
        args.add("-Dsodium.checks.issue2561=false");
        args.add("-Djdk.lang.Process.launchMechanism=FORK");
        args.add("-XX:ActiveProcessorCount=" + Runtime.getRuntime().availableProcessors());
        args.add("-Dminecraft.launcher.brand=Vesper");
        args.add("-Dminecraft.launcher.version=" + BuildConfig.VERSION_NAME);
        if (mod != null) args.addAll(loaderJvmArgs(mod));
        // The game's own log4j setup: plain text (Mojang's launcher config writes XML, for launchers to read).
        args.add("-cp");
        args.add(classpath(c, v, mod, lwjgl, rt));
        args.add(mod != null ? mod.getString("mainClass") : v.getString("mainClass"));
        args.addAll(gameArgs(c, v, l));
        if (mod != null) args.addAll(loaderGameArgs(mod));

        File launchLog = new File(logs, "java-launch.log");
        Game.write(launchLog, String.join("\n", args).replace(l.token == null ? "\u0000" : l.token, "<token>") + "\n");

        JREUtils.setupExitMethod(c);
        JREUtils.initializeHooks();
        JREUtils.chdir(gameDir.getPath());
        return com.oracle.dalvik.VMLauncher.launchJVM(args.toArray(new String[0]));
    }

    /** Half the phone's memory, from 1 to 4 GB: the game's heap. */
    static int heapMB(Context c) {
        double gb = Game.memoryGB(c);
        int mb = (int) (gb * 1024 / 2);
        return Math.max(1024, Math.min(4096, mb - mb % 256));
    }

    /** Amethyst's order: LWJGL's core, its merged modules (GLFW for Android), the other modules, the game's libraries, the client. */
    private static String classpath(Context c, JSONObject v, JSONObject mod, String lwjgl, File rt) throws JSONException {
        List<String> cp = new ArrayList<>();
        File dir = new File(new File(rt, "lwjgl3"), lwjgl);
        cp.add(new File(dir, "lwjgl.jar").getPath());
        cp.add(new File(dir, "lwjgl-" + lwjgl + "-merged-modules.jar").getPath());
        String[] names = dir.list();
        if (names != null) {
            java.util.Arrays.sort(names);
            for (String n : names) {
                if (!n.endsWith(".jar") || n.equals("lwjgl.jar") || n.startsWith("lwjgl-" + lwjgl + "-merged") || n.endsWith("lwjglx.jar")) continue;
                cp.add(new File(dir, n).getPath());
            }
        }
        File libs = new File(minecraft(c), "libraries");
        // A loader's libraries first; where it has its own of one the game has (ASM, say), only the loader's.
        java.util.Set<String> taken = new java.util.HashSet<>();
        if (mod != null) {
            JSONArray ml = mod.optJSONArray("libraries");
            for (int i = 0; ml != null && i < ml.length(); i++) {
                String[] n = ml.getJSONObject(i).optString("name").split(":");
                if (n.length >= 2) taken.add(n[0] + ":" + n[1]);
            }
            for (JSONObject art : libraries(mod)) cp.add(new File(libs, art.getString("path")).getPath());
        }
        JSONArray gl = v.optJSONArray("libraries");
        java.util.Map<String, String> owner = new java.util.HashMap<>();
        for (int i = 0; gl != null && i < gl.length(); i++) {
            JSONObject a = gl.getJSONObject(i).optJSONObject("downloads");
            JSONObject art = a == null ? null : a.optJSONObject("artifact");
            String[] n = gl.getJSONObject(i).optString("name").split(":");
            if (art != null && n.length >= 2) owner.put(art.optString("path"), n[0] + ":" + n[1]);
        }
        for (JSONObject art : libraries(v)) {
            String ga = owner.get(art.getString("path"));
            if (ga != null && taken.contains(ga)) continue;
            cp.add(new File(libs, art.getString("path")).getPath());
        }
        String id = v.getString("id");
        cp.add(new File(new File(new File(minecraft(c), "versions"), id), id + ".jar").getPath());
        return String.join(":", cp);
    }

    /** The version JSON's game arguments with the launcher's values (rules with features left out), or the old string. */
    private static List<String> gameArgs(Context c, JSONObject v, Launch l) throws JSONException {
        Map<String, String> vars = new LinkedHashMap<>();
        vars.put("auth_player_name", l.name);
        vars.put("version_name", l.version);
        vars.put("game_directory", l.gameDir);
        vars.put("assets_root", new File(minecraft(c), "assets").getPath());
        vars.put("game_assets", new File(minecraft(c), "assets").getPath());
        vars.put("assets_index_name", v.getJSONObject("assetIndex").getString("id"));
        vars.put("auth_uuid", l.uuid == null ? offlineUuid(l.name) : l.uuid);
        vars.put("auth_access_token", l.token == null ? "0" : l.token);
        vars.put("auth_session", l.token == null ? "0" : l.token);
        vars.put("auth_xuid", l.xuid);
        vars.put("clientid", "0");
        vars.put("user_type", l.userType);
        vars.put("user_properties", "{}");
        vars.put("version_type", v.optString("type", "release"));
        List<String> out = new ArrayList<>();
        JSONObject arguments = v.optJSONObject("arguments");
        if (arguments != null && arguments.optJSONArray("game") != null) {
            JSONArray game = arguments.getJSONArray("game");
            for (int i = 0; i < game.length(); i++) {
                Object o = game.get(i);
                if (o instanceof String) out.add(fill((String) o, vars));
            }
        } else {
            for (String s : v.optString("minecraftArguments").split(" ")) if (!s.isEmpty()) out.add(fill(s, vars));
        }
        out.add("--width");
        out.add(String.valueOf(l.width));
        out.add("--height");
        out.add(String.valueOf(l.height));
        return out;
    }

    /** A loader profile's JVM arguments that are plain -D settings (Fabric's -DFabricMcEmu, say). */
    private static List<String> loaderJvmArgs(JSONObject mod) throws JSONException {
        List<String> out = new ArrayList<>();
        JSONObject a = mod.optJSONObject("arguments");
        JSONArray jvm = a == null ? null : a.optJSONArray("jvm");
        for (int i = 0; jvm != null && i < jvm.length(); i++) {
            Object o = jvm.get(i);
            if (o instanceof String && ((String) o).startsWith("-D") && !((String) o).contains("${")) out.add((String) o);
        }
        return out;
    }

    private static List<String> loaderGameArgs(JSONObject mod) throws JSONException {
        List<String> out = new ArrayList<>();
        JSONObject a = mod.optJSONObject("arguments");
        JSONArray game = a == null ? null : a.optJSONArray("game");
        for (int i = 0; game != null && i < game.length(); i++) {
            Object o = game.get(i);
            if (o instanceof String && !((String) o).contains("${")) out.add((String) o);
        }
        return out;
    }

    private static String fill(String s, Map<String, String> vars) {
        for (Map.Entry<String, String> e : vars.entrySet()) s = s.replace("${" + e.getKey() + "}", e.getValue());
        return s;
    }

    /** The game's own offline UUID for a name (UUID v3 of "OfflinePlayer:" + name). */
    static String offlineUuid(String name) {
        return java.util.UUID.nameUUIDFromBytes(("OfflinePlayer:" + name).getBytes(java.nio.charset.StandardCharsets.UTF_8))
                .toString().replace("-", "");
    }

    /** The game's size in pixels for a surface of w x h: the full resolution, capped so the long side is 1920. */
    static int[] size(DisplayMetrics m, int w, int h) {
        double scale = Math.min(1.0, 1920.0 / Math.max(w, h));
        return new int[]{(int) (w * scale) & ~1, (int) (h * scale) & ~1};
    }
}
