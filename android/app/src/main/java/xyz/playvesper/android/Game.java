package xyz.playvesper.android;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Process;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;

/**
 * Java Edition on Horizon, the launcher's side (the same as Vesper for iOS's VesperHorizon.m and
 * VesperHorizonProfiles.m): the game's folders, profiles, settings for this device, logs, and Play, which starts
 * GameActivity in the game's own process.
 *
 * Everything is in the app's folder on shared storage, Android/data/xyz.playvesper.android/files/Horizon, which
 * a computer sees over USB: resources (prepared on this phone or a computer), game (the Default profile: worlds, options.txt,
 * packs), profiles/<id> (the others), logs.
 */
final class Game {
    static final String DEFAULT = "default";
    private static final String GAME_PROCESS = ":game";

    /** The Minecraft version of the Horizon in this app (android/horizon/build.sh checks it against Horizon's own). */
    static final String MINECRAFT = "26.4.1";

    private Game() {}

    static File horizonDir(Context c) {
        File base = c.getExternalFilesDir(null);
        if (base == null) base = c.getFilesDir();
        File dir = new File(base, "Horizon");
        for (String sub : new String[]{"resources", "game", "logs"}) new File(dir, sub).mkdirs();
        File readme = new File(dir, "README.txt");
        if (!readme.exists()) {
            write(readme, "Horizon (Minecraft: Java Edition in Rust) for Vesper\n\n"
                    + "resources: Java Edition's prepared resources. Make them in Vesper: Java > Set up on this phone, or "
                    + "Java > Get from computer, with Vesper on your computer showing Settings > Phone > Send to phone. Or copy the contents of "
                    + "%APPDATA%\\Vesper\\rust\\prepared\\<build> (the folder with horizon-resources.json) here over USB.\n"
                    + "game: your worlds (saves), options.txt and packs. profiles: the other profiles' games.\n"
                    + "logs: Horizon's logs; send vesper-horizon.log and latest.log with a bug report.\n");
        }
        return dir;
    }

    /** The resources, when they are for the Minecraft version this app plays: the game stops at once on others. */
    static File resourcesDir(Context c) {
        File own = new File(horizonDir(c), "resources");
        String version = resourcesVersion(c);
        return version != null && (version.isEmpty() || version.equals(MINECRAFT)) ? own : null;
    }

    /** The Minecraft version the resources were made from: null when there are none, "" when they don't say. */
    private static String resourcesVersion(Context c) {
        File info = new File(horizonDir(c), "resources/horizon-resources.json");
        if (!info.isFile()) return null;
        try {
            return new JSONObject(read(info)).optString("minecraft", "");
        } catch (Exception e) {
            return "";
        }
    }

    static boolean running(Context c) {
        ActivityManager am = (ActivityManager) c.getSystemService(Context.ACTIVITY_SERVICE);
        List<ActivityManager.RunningAppProcessInfo> list = am == null ? null : am.getRunningAppProcesses();
        if (list == null) return false;
        String name = c.getPackageName() + GAME_PROCESS;
        for (ActivityManager.RunningAppProcessInfo p : list) if (name.equals(p.processName)) return true;
        return false;
    }

    static double memoryGB(Context c) {
        ActivityManager am = (ActivityManager) c.getSystemService(Context.ACTIVITY_SERVICE);
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        am.getMemoryInfo(m);
        return m.totalMem / 1073741824.0;
    }

    // ---------- profiles ----------

    private static File statePath(Context c) {
        return new File(c.getFilesDir(), "profiles.json");
    }

    static File dirOf(Context c, String id) {
        File h = horizonDir(c);
        return DEFAULT.equals(id) ? new File(h, "game") : new File(new File(h, "profiles"), id);
    }

    private static boolean safeId(String s) {
        return s != null && s.matches("[a-z0-9-]{1,40}");
    }

    /** {current, profiles: [{id, name}]}, always with Default first and a current one that exists. */
    private static JSONObject readState(Context c) {
        JSONObject d;
        try {
            d = new JSONObject(read(statePath(c)));
        } catch (Exception e) {
            d = new JSONObject();
        }
        JSONArray list = new JSONArray();
        try {
            list.put(new JSONObject().put("id", DEFAULT).put("name", "Default"));
            JSONArray raw = d.optJSONArray("profiles");
            for (int i = 0; raw != null && i < raw.length(); i++) {
                JSONObject p = raw.optJSONObject(i);
                if (p == null) continue;
                String id = p.optString("id"), name = p.optString("name");
                if (DEFAULT.equals(id)) {
                    list.put(0, new JSONObject().put("id", DEFAULT).put("name", name.isEmpty() ? "Default" : name));
                } else if (safeId(id) && !name.isEmpty()) {
                    JSONObject kept = new JSONObject().put("id", id).put("name", name);
                    // A mod pack's profile (JavaPacks): its Minecraft version and loader, and where it came from.
                    for (String k : new String[]{"version", "loader"}) if (p.has(k)) kept.put(k, p.optString(k));
                    if (p.optJSONObject("pack") != null) kept.put("pack", p.optJSONObject("pack"));
                    list.put(kept);
                }
            }
            String current = d.optString("current", DEFAULT);
            boolean found = false;
            for (int i = 0; i < list.length(); i++) if (list.getJSONObject(i).getString("id").equals(current)) found = true;
            return new JSONObject().put("current", found ? current : DEFAULT).put("profiles", list);
        } catch (JSONException e) {
            throw new IllegalStateException(e);
        }
    }

    private static void writeState(Context c, JSONObject state) {
        if (!write(statePath(c), state.toString())) throw new Fail("Couldn't save the profiles.");
    }

    static String profileId(Context c) {
        return readState(c).optString("current", DEFAULT);
    }

    static File gameDir(Context c) {
        File dir = dirOf(c, profileId(c));
        dir.mkdirs();
        return dir;
    }

    private static int countDirs(File dir) {
        File[] files = dir.listFiles();
        int n = 0;
        if (files != null) for (File f : files) if (f.isDirectory() && !f.getName().startsWith(".")) n++;
        return n;
    }

    private static int modsOn(File dir) {
        int n = 0;
        for (String line : read(new File(dir, "horizon-mods.txt")).split("\n")) {
            String t = line.trim();
            if (t.startsWith("mod.") && t.endsWith(":true")) n++;
        }
        // The Java engine's mods (JavaMods, JavaPacks): the jars switched on.
        String[] jars = new File(dir, "mods").list((d, name) -> name.endsWith(".jar"));
        return n + (jars == null ? 0 : jars.length);
    }

    static JSONObject profiles(Context c) throws JSONException {
        JSONObject state = readState(c);
        JSONArray out = new JSONArray();
        JSONArray list = state.getJSONArray("profiles");
        for (int i = 0; i < list.length(); i++) {
            JSONObject p = list.getJSONObject(i);
            File dir = dirOf(c, p.getString("id"));
            JSONObject o = new JSONObject().put("id", p.getString("id")).put("name", p.getString("name"))
                    .put("worlds", countDirs(new File(dir, "saves"))).put("mods", modsOn(dir));
            for (String k : new String[]{"version", "loader", "pack"}) if (p.has(k)) o.put(k, p.get(k));
            out.put(o);
        }
        return new JSONObject().put("current", state.getString("current")).put("profiles", out);
    }

    private static void notBusy(Context c) {
        if (running(c)) throw new Fail("The game is running. Change profiles once it has stopped.");
    }

    private static String cleanName(String name) {
        String n = (name == null ? "" : name).replaceAll("\\p{Cntrl}", "").trim();
        return n.length() > 32 ? n.substring(0, 32) : n;
    }

    static JSONObject createProfile(Context c, String name) throws JSONException {
        notBusy(c);
        String n = cleanName(name);
        if (n.isEmpty()) throw new Fail("Give the profile a name.");
        JSONObject state = readState(c);
        JSONArray list = state.getJSONArray("profiles");
        if (list.length() >= 20) throw new Fail("That's the most profiles Vesper keeps (20).");
        for (int i = 0; i < list.length(); i++) {
            if (list.getJSONObject(i).getString("name").equalsIgnoreCase(n)) throw new Fail("A profile has that name already.");
        }
        String id = null;
        for (int i = 0; i < 8 && id == null; i++) {
            String candidate = UUID.randomUUID().toString().substring(0, 8);
            if (!dirOf(c, candidate).exists()) id = candidate;
        }
        if (id == null) throw new Fail("Couldn't make the profile's folder.");
        File dir = dirOf(c, id);
        if (!dir.mkdirs()) throw new Fail("Couldn't make the profile's folder.");
        // Controls, video settings and keys carry over; worlds, mods and packs don't.
        File options = new File(dirOf(c, state.getString("current")), "options.txt");
        if (options.isFile()) {
            try {
                Files.copy(options.toPath(), new File(dir, "options.txt").toPath());
            } catch (IOException ignored) {
            }
        }
        list.put(new JSONObject().put("id", id).put("name", n));
        state.put("current", id);
        writeState(c, state);
        return profiles(c);
    }

    static JSONObject selectProfile(Context c, String id) throws JSONException {
        notBusy(c);
        JSONObject state = readState(c);
        JSONArray list = state.getJSONArray("profiles");
        JSONObject found = null;
        for (int i = 0; i < list.length(); i++) if (list.getJSONObject(i).getString("id").equals(id)) found = list.getJSONObject(i);
        if (found == null) throw new Fail("That profile doesn't exist.");
        state.put("current", id);
        writeState(c, state);
        // A pack's profile brings its Minecraft version and loader along.
        if (found.has("version")) JavaEngine.setVersion(c, found.getString("version"));
        if (found.has("loader")) JavaEngine.setLoader(c, found.getString("loader"));
        return profiles(c);
    }

    /** A new profile for a mod pack (not selected yet): its id. */
    static String addProfile(Context c, String name, String version, String loader, JSONObject pack) throws JSONException {
        String n = cleanName(name);
        JSONObject state = readState(c);
        JSONArray list = state.getJSONArray("profiles");
        if (list.length() >= 20) throw new Fail("That's the most profiles Vesper keeps (20). Remove one to add the pack.");
        String id = null;
        for (int i = 0; i < 8 && id == null; i++) {
            String candidate = UUID.randomUUID().toString().substring(0, 8);
            if (!dirOf(c, candidate).exists()) id = candidate;
        }
        if (id == null) throw new Fail("Couldn't make the profile's folder.");
        File dir = dirOf(c, id);
        if (!dir.mkdirs()) throw new Fail("Couldn't make the profile's folder.");
        File options = new File(dirOf(c, state.getString("current")), "options.txt");
        if (options.isFile()) {
            try {
                Files.copy(options.toPath(), new File(dir, "options.txt").toPath());
            } catch (IOException ignored) {
            }
        }
        list.put(new JSONObject().put("id", id).put("name", n.isEmpty() ? "Mod pack" : n).put("version", version)
                .put("loader", loader).put("pack", pack));
        writeState(c, state);
        return id;
    }

    /** The version or loader picked while a pack's profile is on: it keeps them from now on. */
    static void rememberJava(Context c, String version, String loader) {
        try {
            JSONObject state = readState(c);
            JSONArray list = state.getJSONArray("profiles");
            for (int i = 0; i < list.length(); i++) {
                JSONObject p = list.getJSONObject(i);
                if (!p.getString("id").equals(state.getString("current")) || !p.has("version")) continue;
                if (version != null) p.put("version", version);
                if (loader != null) p.put("loader", loader);
                writeState(c, state);
            }
        } catch (JSONException ignored) {
        }
    }

    static JSONObject renameProfile(Context c, String id, String name) throws JSONException {
        String n = cleanName(name);
        if (n.isEmpty()) throw new Fail("Give the profile a name.");
        JSONObject state = readState(c);
        JSONArray list = state.getJSONArray("profiles");
        for (int i = 0; i < list.length(); i++) {
            JSONObject p = list.getJSONObject(i);
            if (!p.getString("id").equals(id) && p.getString("name").equalsIgnoreCase(n)) throw new Fail("A profile has that name already.");
        }
        for (int i = 0; i < list.length(); i++) if (list.getJSONObject(i).getString("id").equals(id)) list.getJSONObject(i).put("name", n);
        writeState(c, state);
        return profiles(c);
    }

    static JSONObject removeProfile(Context c, String id) throws JSONException {
        notBusy(c);
        if (DEFAULT.equals(id) || !safeId(id)) throw new Fail("The Default profile stays.");
        JSONObject state = readState(c);
        JSONArray list = state.getJSONArray("profiles"), kept = new JSONArray();
        for (int i = 0; i < list.length(); i++) if (!list.getJSONObject(i).getString("id").equals(id)) kept.put(list.getJSONObject(i));
        state.put("profiles", kept);
        if (id.equals(state.getString("current"))) state.put("current", DEFAULT);
        deleteTree(dirOf(c, id));
        writeState(c, state);
        return profiles(c);
    }

    // ---------- settings for this device ----------

    /** The game's options for this device, as options.txt values (Horizon's names and formats). */
    private static Map<String, String> tunedOptions(double gb) {
        Map<String, String> o = new LinkedHashMap<>();
        o.put("graphicsPreset", "\"custom\"");
        o.put("maxFps", "60");
        o.put("enableVsync", "true");
        o.put("menuBackgroundBlurriness", "2");
        String[][] tier;
        if (gb < 3.6) { // 3 GB and less
            tier = new String[][]{{"renderDistance", "6"}, {"simulationDistance", "5"}, {"renderClouds", "\"false\""},
                    {"particles", "2"}, {"entityShadows", "false"}, {"biomeBlendRadius", "0"}, {"mipmapLevels", "0"},
                    {"entityDistanceScaling", "0.75"}, {"ao", "false"}, {"cutoutLeaves", "false"}, {"weatherRadius", "3"},
                    {"cloudRange", "32"}, {"prioritizeChunkUpdates", "0"}, {"menuBackgroundBlurriness", "0"}};
        } else if (gb < 6.5) { // 4 to 6 GB
            tier = new String[][]{{"renderDistance", "8"}, {"simulationDistance", "6"}, {"renderClouds", "\"fast\""},
                    {"particles", "1"}, {"entityShadows", "false"}, {"biomeBlendRadius", "1"}, {"mipmapLevels", "2"},
                    {"entityDistanceScaling", "0.75"}, {"ao", "true"}, {"weatherRadius", "5"}, {"cloudRange", "32"}};
        } else { // 8 GB and more
            tier = new String[][]{{"renderDistance", "12"}, {"simulationDistance", "8"}, {"renderClouds", "\"fast\""},
                    {"particles", "0"}, {"entityShadows", "true"}, {"biomeBlendRadius", "2"}, {"mipmapLevels", "4"},
                    {"entityDistanceScaling", "1.0"}, {"ao", "true"}, {"weatherRadius", "10"}, {"cloudRange", "64"}};
        }
        for (String[] kv : tier) o.put(kv[0], kv[1]);
        return o;
    }

    /**
     * Writes the tuned options into gameDir/options.txt: a new file (stamped with the data version Horizon f1bb66f
     * writes, so it isn't "upgraded"), or, with force, over those keys of an existing one, keeping the rest.
     */
    private static void tuneOptions(Context c, File gameDir, boolean force) {
        File path = new File(gameDir, "options.txt");
        boolean exists = path.isFile();
        if (exists && !force) return;
        Map<String, String> want = tunedOptions(memoryGB(c));
        List<String> lines = new ArrayList<>();
        if (!exists) lines.add("version:5023");
        for (String line : read(path).split("\n")) {
            if (line.isEmpty()) continue;
            int colon = line.indexOf(':');
            String key = colon < 0 ? null : line.substring(0, colon);
            if (key != null && want.containsKey(key)) {
                lines.add(key + ":" + want.remove(key));
            } else {
                lines.add(line);
            }
        }
        for (Map.Entry<String, String> e : new TreeMap<>(want).entrySet()) lines.add(e.getKey() + ":" + e.getValue());
        gameDir.mkdirs();
        if (!write(path, String.join("\n", lines) + "\n")) throw new Fail("Couldn't write options.txt.");
    }

    static String tune(Context c) {
        if (running(c)) throw new Fail("The game is running. Change its settings in Options.");
        tuneOptions(c, gameDir(c), true);
        double gb = memoryGB(c);
        return gb < 3.6 ? "low" : gb < 6.5 ? "medium" : "high";
    }

    // ---------- graphics ----------

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("vesper", Context.MODE_PRIVATE);
    }

    /** auto (Vulkan, then OpenGL ES if Vulkan fails), vulkan or opengl. */
    static String graphics(Context c) {
        return prefs(c).getString("graphics", "auto");
    }

    static String setGraphics(Context c, String api) {
        if (!"vulkan".equals(api) && !"opengl".equals(api)) api = "auto";
        prefs(c).edit().putString("graphics", api).apply();
        return api;
    }

    // ---------- voice chat ----------
    // A mod inside the game (ios/horizon/vesper-voice), off until turned on: "mod.voicechat:true" in the profile's
    // horizon-mods.txt, which the game's own Mods screen writes too.

    static boolean voiceChat(Context c) {
        return modOn(c, "voicechat");
    }

    /** Whether the Rust game's mod `id` is on in this profile. */
    static boolean modOn(Context c, String id) {
        for (String line : read(new File(gameDir(c), "horizon-mods.txt")).split("\n")) {
            if (line.trim().equals("mod." + id + ":true")) return true;
        }
        return false;
    }

    static boolean setVoiceChat(Context c, boolean on) {
        if (running(c)) throw new Fail("The game is running. Turn voice chat on or off in its Mods screen.");
        return setModOn(c, "voicechat", on);
    }

    static boolean setModOn(Context c, String id, boolean on) {
        String key = "mod." + id + ":";
        File file = new File(gameDir(c), "horizon-mods.txt");
        StringBuilder out = new StringBuilder();
        for (String line : read(file).split("\n")) {
            if (!line.trim().isEmpty() && !line.trim().startsWith(key)) out.append(line).append('\n');
        }
        out.append(key).append(on).append('\n');
        if (!write(file, out.toString())) throw new Fail("Couldn't write horizon-mods.txt.");
        return on;
    }

    /** The network's name servers: Android has no file a program can read them from. */
    private static String nameServers(Context c) {
        List<String> out = new ArrayList<>();
        android.net.ConnectivityManager cm = (android.net.ConnectivityManager) c.getSystemService(Context.CONNECTIVITY_SERVICE);
        android.net.LinkProperties link = cm == null ? null : cm.getLinkProperties(cm.getActiveNetwork());
        if (link != null) {
            for (java.net.InetAddress a : link.getDnsServers()) if (!a.isLinkLocalAddress()) out.add(a.getHostAddress());
        }
        return String.join(",", out);
    }

    static double controlsSize(Context c) {
        float v = prefs(c).getFloat("controlsSize", 1f);
        return v >= 0.6f && v <= 1.6f ? v : 1.0;
    }

    static double setControlsSize(Context c, double size) {
        prefs(c).edit().putFloat("controlsSize", (float) Math.max(0.6, Math.min(1.6, size))).apply();
        return controlsSize(c);
    }

    // ---------- status, play, logs ----------

    static JSONObject status(Context c) throws JSONException {
        File dir = horizonDir(c);
        boolean ready = resourcesDir(c) != null;
        String old = ready ? null : resourcesVersion(c);
        return new JSONObject().put("available", true).put("ready", ready)
                .put("old", old == null ? "" : old).put("game", MINECRAFT)
                .put("folder", dir.getPath()).put("running", running(c)).put("ended", false).put("code", 0)
                .put("graphics", graphics(c)).put("voice", voiceChat(c));
    }

    /** Starts the game, or brings back the running one. */
    static JSONObject play(Context c, String sessionFile) throws JSONException {
        boolean java = "java".equals(JavaEngine.engine(c));
        if (running(c)) {
            c.startActivity(new Intent(c, java ? JavaGameActivity.class : GameActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
            return new JSONObject().put("resumed", true);
        }
        if (java) return playJava(c, sessionFile);
        File res = resourcesDir(c);
        if (res == null) throw new Fail("Set up Java Edition for Minecraft " + MINECRAFT + " first.");
        File gameDir = gameDir(c);
        // A profile's first start: settings that fit this device instead of the game's (desktop) ones.
        tuneOptions(c, gameDir, false);
        File dir = horizonDir(c), logs = new File(dir, "logs");
        List<String> argList = new ArrayList<>(Arrays.asList("--resources", res.getPath(), "--game-dir", gameDir.getPath(),
                "--home", logs.getPath()));
        // No --world: the game opens on its title screen, as on desktop Vesper. The signed-in account comes as a
        // one-time session file (Launcher.play); without one it plays offline.
        if (sessionFile != null) {
            argList.add("--session-file");
            argList.add(sessionFile);
        }
        String[] args = argList.toArray(new String[0]);
        List<String> env = new ArrayList<>();
        // The same as desktop Vesper: no "I'm playing" ping, no Horizon cosmetics, no Discord.
        env.add("HORIZON_TELEMETRY_URL=off");
        env.add("HORIZON_NO_HEARTBEAT=1");
        env.add("HORIZON_COSMETICS=0");
        env.add("HORIZON_NO_DISCORD=1");
        env.add("HORIZON_HOME=" + logs.getPath());
        // A library in an app has no home or temporary folder of its own (std's temp_dir is /data/local/tmp).
        env.add("HOME=" + c.getFilesDir().getPath());
        env.add("TMPDIR=" + c.getCacheDir().getPath());
        // Horizon tries Vulkan, then OpenGL ES (device.rs backend_order); a choice in Vesper names one.
        String api = graphics(c);
        if ("vulkan".equals(api)) env.add("WGPU_BACKEND=vulkan");
        else if ("opengl".equals(api)) env.add("WGPU_BACKEND=gl");
        // On 4 GB and less, the allocator hands freed memory back at once: Android ends apps by what they hold.
        if (memoryGB(c) < 4.5) env.add("MIMALLOC_PURGE_DELAY=0");
        // How the game ends: libvesper_horizon writes its exit code here (no file afterwards: it crashed).
        File exit = exitFile(c);
        exit.delete();
        env.add("VESPER_EXIT_FILE=" + exit.getPath());
        // Wasm mods' standard library, from the APK (horizon/build.sh); the game looks for it beside its program.
        File wasmStd = wasmStd(c);
        if (wasmStd != null) env.add("VESPER_WASM_STD=" + wasmStd.getPath());
        env.add("VESPER_DNS=" + nameServers(c)); // for the voice chat's server lookup
        launched = true;
        // One start per Play: the game activity takes this token, so Android starting it again (after the game
        // ended or crashed) goes back to the launcher instead of into a loop.
        String token = UUID.randomUUID().toString();
        if (!write(launchToken(c), token)) throw new Fail("Couldn't start the game: the app's storage isn't writable.");
        Intent intent = new Intent(c, GameActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(GameActivity.EXTRA_TOKEN, token)
                .putExtra(GameActivity.EXTRA_ARGS, args)
                .putExtra(GameActivity.EXTRA_ENV, env.toArray(new String[0]))
                .putExtra(GameActivity.EXTRA_LOG, new File(logs, "vesper-horizon.log").getPath())
                .putExtra(GameActivity.EXTRA_GAME_DIR, gameDir.getPath())
                .putExtra(GameActivity.EXTRA_CONTROLS, controlsSize(c));
        c.startActivity(intent);
        return new JSONObject().put("online", sessionFile != null).put("graphics", api);
    }

    /** The Java engine's Play: the picked version, installed, in the current profile's folder. */
    private static JSONObject playJava(Context c, String sessionFile) throws JSONException {
        String version = JavaEngine.version(c);
        if (version == null || !JavaEngine.ready(c)) throw new Fail("Pick a Minecraft version and download it (and its mod loader) first.");
        File gameDir = gameDir(c);
        tuneOptions(c, gameDir, false);
        File exit = exitFile(c);
        //noinspection ResultOfMethodCallIgnored
        exit.delete();
        launched = true;
        String token = UUID.randomUUID().toString();
        if (!write(launchToken(c), token)) throw new Fail("Couldn't start the game: the app's storage isn't writable.");
        Intent intent = new Intent(c, JavaGameActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(JavaGameActivity.EXTRA_TOKEN, token)
                .putExtra(JavaGameActivity.EXTRA_VERSION, version)
                .putExtra(JavaGameActivity.EXTRA_GAME_DIR, gameDir.getPath())
                .putExtra(JavaGameActivity.EXTRA_CONTROLS, controlsSize(c));
        if (sessionFile != null) intent.putExtra(JavaGameActivity.EXTRA_SESSION, sessionFile);
        c.startActivity(intent);
        return new JSONObject().put("online", sessionFile != null).put("engine", "java").put("version", version);
    }

    /** A game this process started that hasn't been seen to end yet. */
    static volatile boolean launched;

    /** Wasm mods' standard library, copied out of the APK once per app version; null when the APK has none. */
    private static File wasmStd(Context c) {
        File out = new File(c.getFilesDir(), "horizon-wasm-std.wasm");
        File stamp = new File(c.getFilesDir(), "horizon-wasm-std.version");
        String version = String.valueOf(BuildConfig.VERSION_CODE) + "-" + apkTime(c);
        if (out.isFile() && version.equals(read(stamp))) return out;
        try (java.io.InputStream in = c.getAssets().open("horizon/horizon-wasm-std.wasm")) {
            File part = new File(out.getPath() + ".part");
            java.nio.file.Files.copy(in, part.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            if (!part.renameTo(out)) return null;
            write(stamp, version);
            return out;
        } catch (java.io.IOException e) {
            return null; // a build without it: the game runs, wasm mods don't load
        }
    }

    private static long apkTime(Context c) {
        try {
            return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).lastUpdateTime;
        } catch (Exception e) {
            return 0;
        }
    }

    static File exitFile(Context c) {
        return new File(c.getFilesDir(), "game-exit");
    }

    /** The game's exit code, or null if it ended without one (a crash, or Android ending it). */
    static Integer exitCode(Context c) {
        File f = exitFile(c);
        if (!f.isFile()) return null;
        try {
            return Integer.parseInt(read(f).trim());
        } catch (NumberFormatException e) {
            return null;
        }
    }

    static File launchToken(Context c) {
        return new File(c.getFilesDir(), "game-launch");
    }

    /** Whether `token` is the one the last Play wrote; it can be taken once. */
    static boolean takeLaunch(Context c, String token) {
        File f = launchToken(c);
        String expected = read(f);
        boolean ok = token != null && expected != null && token.equals(expected.trim());
        if (ok) f.delete();
        return ok;
    }

    private static String tail(File f, int bytes) {
        if (!f.isFile()) return null;
        try (RandomAccessFile r = new RandomAccessFile(f, "r")) {
            long size = r.length();
            r.seek(Math.max(0, size - bytes));
            byte[] b = new byte[(int) Math.min(size, bytes)];
            r.readFully(b);
            String s = new String(b, StandardCharsets.UTF_8);
            return size > bytes ? "…" + s : s;
        } catch (IOException e) {
            return null;
        }
    }

    static String logTail(Context c) {
        File dir = horizonDir(c);
        StringBuilder out = new StringBuilder();
        boolean java = "java".equals(JavaEngine.engine(c));
        String[] logs = java ? new String[]{"logs/java-latest.log"}
                : new String[]{"logs/vesper-horizon.log", "logs/logs/latest.log", "game/logs/latest.log", "logs/latest.log"};
        for (String rel : logs) {
            String t = tail(new File(dir, rel), 6000);
            if (t != null && !t.isEmpty()) out.append("== ").append(rel).append('\n').append(t).append("\n\n");
        }
        return out.length() > 0 ? out.toString() : "No logs yet. Press Play first.";
    }

    // ---------- files ----------

    static String read(File f) {
        try {
            return new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8);
        } catch (IOException e) {
            return "";
        }
    }

    static boolean write(File f, String text) {
        try {
            File tmp = new File(f.getPath() + ".tmp");
            f.getParentFile().mkdirs();
            Files.write(tmp.toPath(), text.getBytes(StandardCharsets.UTF_8));
            Files.move(tmp.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            return true;
        } catch (IOException e) {
            return false;
        }
    }

    static void deleteTree(File f) {
        File[] kids = f.isDirectory() ? f.listFiles() : null;
        if (kids != null) for (File k : kids) deleteTree(k);
        f.delete();
    }

    static String sizeText(long bytes) {
        return String.format(Locale.ROOT, "%.1f MB", bytes / 1048576.0);
    }

    static int pid() {
        return Process.myPid();
    }

    /** A message for the player, shown as the command's error. */
    static final class Fail extends RuntimeException {
        Fail(String message) {
            super(message);
        }
    }
}
