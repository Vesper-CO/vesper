package xyz.playvesper.android;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.os.Build;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import org.tukaani.xz.XZInputStream;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Set up on this phone: Java Edition's resources made here, with no computer. The same steps as desktop Vesper's
 * rust.rs ensure_prepared: the signed-in owner's Minecraft (version JSON, client, server, libraries, assets) comes
 * from Mojang, then horizon-prepare (built for Android, in the APK's assets with Horizon's exporter sources) runs
 * it with the Java 25 runtime bundled beside it, and the result goes to Horizon/resources.
 *
 * Nothing of Minecraft is in the APK: every game file is downloaded from Mojang for this phone. Android doesn't let
 * an app start programs from its own folder, so horizon-prepare and Java run through Android's loader
 * (/system/bin/linker64), which may load them from there. PrepareService keeps it going with Vesper in the
 * background.
 */
final class Prepare {
    private static final String PACKAGES = "https://piston-meta.mojang.com/v1/packages/";
    static final String OBJECTS = "https://resources.download.minecraft.net/";
    private static final String LINKER = "/system/bin/linker64";
    // Mojang's asset server answers many small requests at once; the time goes to round trips, not bandwidth.
    static final int DOWNLOADS = 16;

    interface Listener {
        void changed(JSONObject state);
    }

    // The page (Launcher) and the notification (PrepareService).
    static volatile Listener listener, notification;
    private static final Object LOCK = new Object();
    private static boolean busy;
    private static volatile boolean cancelled;
    private static volatile Process child;
    // {running, stage, label, fraction, detail, error, done}: what the page and the notification show.
    private static JSONObject state = new JSONObject();

    private Prepare() {}

    // ---------- state ----------

    static JSONObject state() {
        synchronized (LOCK) {
            try {
                return new JSONObject(state.toString()).put("running", busy).put("kind", kind);
            } catch (JSONException e) {
                return new JSONObject();
            }
        }
    }

    static void set(String label, double fraction, String detail) {
        JSONObject s;
        synchronized (LOCK) {
            try {
                state = new JSONObject().put("label", label).put("fraction", fraction).put("detail", detail == null ? "" : detail);
            } catch (JSONException ignored) {
            }
            s = state();
        }
        tell(s);
    }

    private static void finish(String error) {
        JSONObject s;
        synchronized (LOCK) {
            busy = false;
            child = null;
            try {
                state = error == null ? new JSONObject().put("done", true) : new JSONObject().put("error", error);
            } catch (JSONException ignored) {
            }
            s = state();
        }
        tell(s);
    }

    private static void tell(JSONObject s) {
        for (Listener l : new Listener[]{listener, notification}) if (l != null) l.changed(s);
    }

    /** Takes the one preparation slot; false when one is running. */
    static boolean claim() {
        synchronized (LOCK) {
            if (busy) return false;
            busy = true;
            cancelled = false;
            kind = "setup";
            state = new JSONObject();
            return true;
        }
    }

    static void cancel() {
        cancelled = true;
        Process p = child;
        if (p != null) p.destroy();
    }

    static void checkCancelled() {
        if (cancelled) throw new Game.Fail("Cancelled.");
    }

    // ---------- what this APK has ----------

    /** The ABI whose horizon-prepare this APK carries for this phone, or null (none: Set up on this phone is off). */
    static String abi(Context c) {
        try {
            for (String abi : Build.SUPPORTED_64_BIT_ABIS) {
                String[] files = c.getAssets().list("prepare/" + abi);
                if (files != null && Arrays.asList(files).contains("tools.tar.xz")) return abi;
            }
        } catch (IOException ignored) {
        }
        return null;
    }

    static boolean available(Context c) {
        return abi(c) != null;
    }

    private static File base(Context c) {
        return new File(c.getFilesDir(), "prepare");
    }

    private static File tools(Context c) {
        return new File(base(c), "tools");
    }

    /** The Mojang files, in a launcher's game folder layout (versions, libraries, assets). */
    private static File minecraft(Context c) {
        return new File(base(c), "minecraft");
    }

    // ---------- the steps ----------

    /** Work other than Horizon's preparation that runs the same way (the Java engine installing a version). */
    interface Task {
        File run(Context c) throws Exception;
    }

    private static volatile Task other;
    // What the slot is doing: "setup" (Horizon's resources) or "java" (a version for the Java engine).
    private static volatile String kind = "setup";

    /** Like claim(), for `job`: PrepareService runs it in place of the preparation. */
    static boolean claim(Task job) {
        if (!claim()) return false;
        other = job;
        kind = "java";
        return true;
    }

    /** Runs the whole preparation on this thread (PrepareService's). claim() first. */
    static void run(Context c) {
        Task job = other;
        other = null;
        try {
            File out = job != null ? job.run(c) : prepare(c);
            finish(null);
            log(c, "Ready: " + out);
        } catch (Throwable e) {
            String m = e instanceof Game.Fail ? e.getMessage() : (e.getMessage() != null ? e.getMessage() : e.toString());
            log(c, "Failed: " + e);
            finish(cancelled ? "Cancelled." : m);
        }
    }

    private static File prepare(Context c) throws Exception {
        set("Getting ready", 0, null);
        String abi = abi(c);
        if (abi == null) throw new Game.Fail("This build of Vesper can't set up Java Edition on this phone. Get it from a computer instead.");
        if (Account.status(c).optBoolean("signedIn")) {
            // Refreshes the sign-in and confirms the account still owns the game.
            Account.session(c);
        } else if (!BuildConfig.DEBUG) {
            throw new Game.Fail("Sign in with Microsoft first: Vesper downloads Minecraft from Mojang for the account that owns it.");
        }
        long free = new File(c.getFilesDir().getPath()).getUsableSpace();
        if (free < 2L * 1024 * 1024 * 1024) {
            throw new Game.Fail("Setting up needs about 2 GB free on this phone (" + (free >> 20) + " MB free now).");
        }
        checkCancelled();

        // Java and horizon-prepare unpack while the game downloads.
        JSONObject lock;
        try (InputStream in = c.getAssets().open("prepare/research-lock.json")) {
            java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
            copy(in, out, null);
            lock = new JSONObject(out.toString("UTF-8")).getJSONObject("minecraft");
        }
        ExecutorService side = Executors.newSingleThreadExecutor();
        Future<File> unpacking = side.submit(() -> unpackTools(c, abi));
        side.shutdown();

        File mc = minecraft(c);
        File horizon = Game.horizonDir(c);
        File incoming = new File(horizon, "resources.incoming");
        File logs = new File(horizon, "logs");
        logs.mkdirs();
        ExecutorService pool = Executors.newFixedThreadPool(DOWNLOADS);
        try {
            Plan plan = plan(c, lock, mc);
            // What preparing reads first. The sounds (about 380 MB) download while it runs: it doesn't need them.
            new Batch(pool, plan.core).await("Downloading Minecraft from Mojang");
            Batch sounds = new Batch(pool, plan.sounds);
            File tools = result(unpacking, "Couldn't unpack Java");
            checkCancelled();

            Game.deleteTree(incoming);
            File tmp = new File(base(c), "tmp");
            Game.deleteTree(tmp);
            tmp.mkdirs();
            String root = new File(tools, "root").getPath();
            Game.write(new File(logs, "prepare.log"), "");
            set("Preparing Java Edition", 0, "The first time takes a while. Vesper can stay in the background.");
            run(c, tools, "Preparing Java Edition", "Preparing failed", "--prepare", "--root", root,
                    "--server-jar", plan.server.getPath(), "--minecraft-dir", mc.getPath(),
                    "--java-home", new File(tools, "jre").getPath(), "--output", incoming.getPath(), "--progress", "json");
            sounds.await("Downloading sounds from Mojang");
            // What --complete does: the sounds, then nothing may be missing.
            run(c, tools, "Copying sounds", "Copying the sounds failed", "sounds", "--root", root,
                    "--minecraft-dir", mc.getPath(), "--output", incoming.getPath(), "--progress", "json");
            run(c, tools, "Checking", "The resources aren't complete", "--check", "--root", root, "--output", incoming.getPath());
        } catch (Exception e) {
            Game.deleteTree(incoming);
            // A retry unpacks into the same folder: let this one finish first.
            try {
                unpacking.get();
            } catch (Exception ignored) {
            }
            throw e;
        } finally {
            pool.shutdownNow();
        }
        if (!new File(incoming, "horizon-resources.json").isFile()) throw new Game.Fail("Preparing finished without Horizon's resources.");

        // Swap only now, so a failed preparation leaves the old resources (if any) as they were.
        File dest = new File(horizon, "resources"), old = new File(horizon, "resources.old");
        Game.deleteTree(old);
        if (dest.exists() && !dest.renameTo(old)) throw new Game.Fail("Couldn't replace the old resources.");
        if (!incoming.renameTo(dest)) {
            old.renameTo(dest);
            throw new Game.Fail("Couldn't save the resources.");
        }
        Game.deleteTree(old);
        // The game has its own copies now (sounds included). The downloads, Java and the exporters' scratch files
        // (about 1 GB) only take room: a later preparation downloads and unpacks them again.
        Game.deleteTree(base(c));
        return dest;
    }

    static <T> T result(Future<T> f, String what) throws Exception {
        try {
            return f.get();
        } catch (java.util.concurrent.ExecutionException e) {
            Throwable t = e.getCause();
            if (t instanceof Game.Fail) throw (Game.Fail) t;
            throw new Game.Fail(what + ": " + (t.getMessage() != null ? t.getMessage() : t));
        }
    }

    /**
     * Runs horizon-prepare through Android's loader with the bundled Java, showing its --progress json under `label`,
     * its output appended to Horizon/logs/prepare.log. Throws `failed: <its error>` unless it exits 0.
     */
    private static void run(Context c, File tools, String label, String failed, String... args) throws Exception {
        File jre = new File(tools, "jre"), root = new File(tools, "root"), tmp = new File(base(c), "tmp");
        File logs = new File(Game.horizonDir(c), "logs");
        List<String> cmd = new ArrayList<>(Arrays.asList(LINKER, new File(tools, "horizon-prepare").getPath()));
        cmd.addAll(Arrays.asList(args));
        ProcessBuilder pb = new ProcessBuilder(cmd).directory(root);
        Map<String, String> env = pb.environment();
        env.put("JAVA_HOME", jre.getPath());
        env.put("LD_LIBRARY_PATH", new File(jre, "lib").getPath());
        env.put("HOME", base(c).getPath());
        env.put("TMPDIR", tmp.getPath());
        // Android has no /tmp, and Java's home would be /. Phones are short on memory: no JVM takes more than 1 GB.
        env.put("VESPER_JAVA_OPTIONS", "-Djava.io.tmpdir=" + tmp.getPath() + " -Duser.home=" + base(c).getPath() + " -Xmx1g");
        long started = System.currentTimeMillis();
        Process p = pb.start();
        child = p;
        if (cancelled) p.destroy();
        StringBuilder err = new StringBuilder();
        Thread errors = new Thread(() -> {
            try (BufferedReader r = new BufferedReader(new InputStreamReader(p.getErrorStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = r.readLine()) != null) {
                    synchronized (err) {
                        err.append(line).append('\n');
                        if (err.length() > 16384) err.delete(0, err.length() - 8192);
                    }
                }
            } catch (IOException ignored) {
            }
        });
        errors.start();
        String error = null;
        StringBuilder plain = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8));
             OutputStream log = new FileOutputStream(new File(logs, "prepare.log"), true)) {
            String line;
            double fraction = 0;
            String message = null;
            while ((line = r.readLine()) != null) {
                log.write((line + "\n").getBytes(StandardCharsets.UTF_8));
                JSONObject j;
                try {
                    j = new JSONObject(line);
                } catch (JSONException e) {
                    if (plain.length() < 4000) plain.append(line).append("; ");
                    continue;
                }
                if (j.has("message")) message = j.optString("message");
                if (j.has("fraction")) fraction = Math.max(0, Math.min(1, j.optDouble("fraction")));
                if (j.has("error")) error = j.optString("error");
                set(label, fraction, message);
            }
        }
        int code = p.waitFor();
        errors.join(2000);
        child = null;
        checkCancelled();
        String tail;
        synchronized (err) {
            tail = err.toString();
        }
        if (!tail.isEmpty()) {
            try (OutputStream out = new FileOutputStream(new File(logs, "prepare-errors.log"), true)) {
                out.write(tail.getBytes(StandardCharsets.UTF_8));
            }
        }
        log(c, "horizon-prepare " + args[0] + " exited " + code + " after " + (System.currentTimeMillis() - started) / 1000 + " s");
        if (code == 0) return;
        if (error == null && plain.length() > 0) error = plain.toString().replaceAll("; $", "");
        if (error == null) {
            String[] lines = tail.trim().split("\n");
            error = lines.length == 0 || lines[lines.length - 1].isEmpty() ? "exit code " + code : lines[lines.length - 1];
        }
        throw new Game.Fail(failed + ": " + error);
    }

    /**
     * horizon-prepare, Java and Horizon's files (root: research-lock.json, the exporters' sources), unpacked from the
     * APK's prepare/ABI/tools.tar.xz (android/horizon/pack_tools.py) once per install of Vesper.
     */
    private static File unpackTools(Context c, String abi) throws Exception {
        File dir = tools(c);
        PackageInfo info = c.getPackageManager().getPackageInfo(c.getPackageName(), 0);
        String stamp = abi + " " + info.lastUpdateTime;
        File stampFile = new File(dir, ".unpacked");
        if (stamp.equals(Game.read(stampFile).trim())) return dir;
        Game.deleteTree(dir);
        dir.mkdirs();
        untar(c, "prepare/" + abi + "/tools.tar.xz", dir, "");
        if (!new File(dir, "horizon-prepare").isFile() || !new File(dir, "jre/bin/java").isFile()) throw new Game.Fail("Couldn't unpack Java.");
        if (!Game.write(stampFile, stamp)) throw new Game.Fail("Couldn't unpack Java.");
        return dir;
    }

    /** The entries of the APK's tar.xz `asset` under `only` (all with ""), into `dir` without that prefix. */
    static void untar(Context c, String asset, File dir, String only) throws Exception {
        String canonical = dir.getCanonicalPath() + File.separator;
        try (InputStream in = new XZInputStream(new java.io.BufferedInputStream(c.getAssets().open(asset), 1 << 16))) {
            byte[] header = new byte[512];
            byte[] b = new byte[1 << 16];
            while (readFully(in, header) && header[0] != 0) {
                String name = field(header, 0, 100);
                String prefix = field(header, 345, 155);
                if (!prefix.isEmpty()) name = prefix + "/" + name;
                long size = Long.parseLong(field(header, 124, 12).trim().isEmpty() ? "0" : field(header, 124, 12).trim(), 8);
                char type = (char) header[156];
                boolean wanted = name.startsWith(only) && name.length() > only.length();
                File f = new File(dir, wanted ? name.substring(only.length()) : "skipped");
                if (!f.getCanonicalPath().startsWith(canonical)) throw new IOException("Bad path in " + asset + ": " + name);
                if (!wanted) {
                    long left = size + (512 - size % 512) % 512;
                    while (left > 0) {
                        int n = in.read(b, 0, (int) Math.min(b.length, left));
                        if (n < 0) throw new IOException(asset + " ends early");
                        left -= n;
                    }
                    continue;
                }
                if (type == '5') {
                    f.mkdirs();
                } else if (type == '0' || type == 0) {
                    f.getParentFile().mkdirs();
                    try (OutputStream out = new FileOutputStream(f)) {
                        long left = size;
                        while (left > 0) {
                            int n = in.read(b, 0, (int) Math.min(b.length, left));
                            if (n < 0) throw new IOException(asset + " ends early");
                            out.write(b, 0, n);
                            left -= n;
                        }
                    }
                } else {
                    throw new IOException(asset + ": unexpected entry " + name);
                }
                int pad = (int) ((512 - size % 512) % 512);
                if (pad > 0 && !readFully(in, new byte[pad])) throw new IOException(asset + " ends early");
            }
        }
    }

    private static boolean readFully(InputStream in, byte[] b) throws IOException {
        int got = 0;
        while (got < b.length) {
            int n = in.read(b, got, b.length - got);
            if (n < 0) return false;
            got += n;
        }
        return true;
    }

    /** A NUL-terminated field of a tar header. */
    private static String field(byte[] h, int at, int len) {
        int end = at;
        while (end < at + len && h[end] != 0) end++;
        return new String(h, at, end - at, StandardCharsets.UTF_8);
    }

    // ---------- Mojang ----------

    static final class Job {
        final String url, sha1;
        final File path;
        final long size;

        Job(String url, File path, String sha1, long size) {
            this.url = url;
            this.path = path;
            this.sha1 = sha1;
            this.size = size;
        }
    }

    /** The downloads: what preparing reads (core) and the sounds, which it doesn't. */
    private static final class Plan {
        final List<Job> core = new ArrayList<>(), sounds = new ArrayList<>();
        File server;
    }

    /**
     * The pinned version from Mojang into `mc` (versions/V/V.json and V.jar, libraries, assets) and its server jar
     * beside them: fetches the version JSON and the asset index, and lists the rest. Files already there with the
     * right SHA-1 are kept.
     */
    private static Plan plan(Context c, JSONObject lock, File mc) throws Exception {
        String version = lock.getString("version");
        set("Downloading Minecraft from Mojang", 0, "Getting Minecraft " + version);
        // The version JSON research-lock.json pins, by its SHA-1: Mojang republishes a version's JSON now and then
        // (version_manifest_v2 lists the newest), and horizon-prepare takes only the ones Horizon knows.
        String pinned = lock.getString("manifest_sha1");
        File vdir = new File(new File(mc, "versions"), version);
        File vjson = new File(vdir, version + ".json");
        fetch(new Job(PACKAGES + pinned + "/" + version + ".json", vjson, pinned, -1), null);
        JSONObject v = new JSONObject(Game.read(vjson));

        Plan plan = new Plan();
        List<Job> jobs = plan.core;
        JSONObject downloads = v.getJSONObject("downloads");
        JSONObject client = downloads.getJSONObject("client");
        jobs.add(new Job(client.getString("url"), new File(vdir, version + ".jar"), client.optString("sha1", null), client.optLong("size", -1)));
        JSONObject s = downloads.optJSONObject("server");
        if (s == null) throw new Game.Fail("Mojang lists no server file for " + version + ".");
        plan.server = new File(new File(new File(base(c), "server"), version), "server.jar");
        jobs.add(new Job(s.getString("url"), plan.server, s.optString("sha1", null), s.optLong("size", -1)));

        File libs = new File(mc, "libraries");
        JSONArray libraries = v.optJSONArray("libraries");
        for (int i = 0; libraries != null && i < libraries.length(); i++) {
            JSONObject lib = libraries.getJSONObject(i);
            if (!forLinux(lib)) continue;
            JSONObject art = lib.optJSONObject("downloads") == null ? null : lib.getJSONObject("downloads").optJSONObject("artifact");
            if (art == null || art.optString("url").isEmpty() || art.optString("path").isEmpty()) continue;
            jobs.add(new Job(art.getString("url"), new File(libs, art.getString("path")), art.optString("sha1", null), art.optLong("size", -1)));
        }

        JSONObject ai = v.getJSONObject("assetIndex");
        File assets = new File(mc, "assets");
        File index = new File(new File(assets, "indexes"), ai.getString("id") + ".json");
        fetch(new Job(ai.getString("url"), index, ai.optString("sha1", null), ai.optLong("size", -1)), null);
        JSONObject objects = new JSONObject(Game.read(index)).getJSONObject("objects");
        // One download per object, even when several names share it; a sound only if every name is one
        // (horizon-prepare's is_sound: minecraft/sounds.json and minecraft/sounds/).
        Map<String, Long> sizes = new LinkedHashMap<>();
        Map<String, Boolean> sound = new LinkedHashMap<>();
        for (java.util.Iterator<String> it = objects.keys(); it.hasNext(); ) {
            String name = it.next();
            JSONObject o = objects.getJSONObject(name);
            String h = o.getString("hash");
            boolean isSound = name.equals("minecraft/sounds.json") || name.startsWith("minecraft/sounds/");
            sizes.put(h, o.optLong("size", -1));
            sound.put(h, sound.getOrDefault(h, true) && isSound);
        }
        for (Map.Entry<String, Long> o : sizes.entrySet()) {
            String h = o.getKey(), pre = h.substring(0, 2);
            Job j = new Job(OBJECTS + pre + "/" + h, new File(new File(new File(assets, "objects"), pre), h), h, o.getValue());
            (sound.get(h) ? plan.sounds : plan.core).add(j);
        }
        return plan;
    }

    /** Downloads started at once on the shared pool; await shows their progress under a label until they're done. */
    static final class Batch {
        private final List<Future<?>> futures = new ArrayList<>();
        private final AtomicLong done = new AtomicLong();
        private final long total;
        private final int count;
        private volatile String label;
        private long shown;

        Batch(ExecutorService pool, List<Job> jobs) {
            long t = 0;
            for (Job j : jobs) t += Math.max(0, j.size);
            total = t;
            count = jobs.size();
            for (Job j : jobs) futures.add(pool.submit(() -> {
                checkCancelled();
                fetch(j, this::add);
                return null;
            }));
        }

        private void add(long n) {
            long d = done.addAndGet(n);
            String l = label;
            if (l == null) return;
            long now = System.currentTimeMillis();
            synchronized (this) {
                if (now - shown < 250 && d < total) return;
                shown = now;
            }
            set(l, total > 0 ? Math.min(1, (double) d / total) : 1, (d >> 20) + " of " + (total >> 20) + " MB (" + count + " files)");
        }

        void await(String label) throws Exception {
            this.label = label;
            add(0);
            for (Future<?> f : futures) result(f, "Couldn't download Minecraft from Mojang");
        }
    }

    interface Progress {
        void add(long bytes);
    }

    /**
     * Whether a library is on a Linux launcher's classpath, whatever the processor: horizon-prepare picks the
     * natives it needs from what is there. A rule naming another system, or game features, doesn't apply.
     */
    static boolean forLinux(JSONObject lib) {
        JSONArray rules = lib.optJSONArray("rules");
        if (rules == null || rules.length() == 0) return true;
        boolean allowed = false;
        for (int i = 0; i < rules.length(); i++) {
            JSONObject r = rules.optJSONObject(i);
            if (r == null) continue;
            JSONObject os = r.optJSONObject("os");
            String name = os == null ? "linux" : os.optString("name", "linux");
            if (!name.equals("linux") && !name.equals("linux-arm64")) continue;
            Object features = r.opt("features");
            if (features instanceof JSONObject && ((JSONObject) features).length() > 0) continue;
            allowed = "allow".equals(r.optString("action"));
        }
        return allowed;
    }

    /** One file, kept if it is there with the right SHA-1, else downloaded to a .part and moved into place. */
    static void fetch(Job j, Progress progress) throws Exception {
        if (j.path.isFile() && (j.size < 0 || j.path.length() == j.size) && (j.sha1 == null || j.sha1.equalsIgnoreCase(sha1(j.path)))) {
            if (progress != null) progress.add(Math.max(0, j.size));
            return;
        }
        j.path.getParentFile().mkdirs();
        File part = new File(j.path.getPath() + ".part");
        IOException last = null;
        for (int attempt = 0; attempt < 4; attempt++) {
            checkCancelled();
            long got = 0;
            try {
                HttpURLConnection conn = (HttpURLConnection) new URL(j.url).openConnection();
                conn.setConnectTimeout(20000);
                conn.setReadTimeout(60000);
                conn.setRequestProperty("User-Agent", "Vesper-Android");
                int status = conn.getResponseCode();
                if (status != 200) throw new IOException(j.url + ": HTTP " + status);
                MessageDigest md = MessageDigest.getInstance("SHA-1");
                try (InputStream in = conn.getInputStream(); OutputStream out = new FileOutputStream(part)) {
                    byte[] b = new byte[65536];
                    int n;
                    while ((n = in.read(b)) > 0) {
                        if (cancelled) throw new Game.Fail("Cancelled.");
                        out.write(b, 0, n);
                        md.update(b, 0, n);
                        got += n;
                        if (progress != null) progress.add(n);
                    }
                }
                if (j.sha1 != null && !j.sha1.equalsIgnoreCase(hex(md.digest()))) throw new IOException(j.path.getName() + ": wrong checksum");
                if (!part.renameTo(j.path)) throw new IOException("Couldn't save " + j.path.getName());
                return;
            } catch (IOException e) {
                last = e;
                if (progress != null) progress.add(-got);
                //noinspection ResultOfMethodCallIgnored
                part.delete();
                Thread.sleep(1000L << attempt);
            }
        }
        throw last;
    }

    private static String sha1(File f) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-1");
        try (InputStream in = new java.io.FileInputStream(f)) {
            byte[] b = new byte[65536];
            int n;
            while ((n = in.read(b)) > 0) md.update(b, 0, n);
        }
        return hex(md.digest());
    }

    private static String hex(byte[] d) {
        StringBuilder sb = new StringBuilder();
        for (byte x : d) sb.append(String.format("%02x", x));
        return sb.toString();
    }

    private static void copy(InputStream in, OutputStream out, Progress progress) throws IOException {
        byte[] b = new byte[65536];
        int n;
        while ((n = in.read(b)) > 0) {
            out.write(b, 0, n);
            if (progress != null) progress.add(n);
        }
    }

    static void log(Context c, String line) {
        try (OutputStream out = new FileOutputStream(new File(new File(Game.horizonDir(c), "logs"), "prepare-vesper.log"), true)) {
            out.write((new java.util.Date() + " " + line + "\n").getBytes(StandardCharsets.UTF_8));
        } catch (IOException ignored) {
        }
    }
}
