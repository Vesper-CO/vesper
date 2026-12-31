package xyz.playvesper.android;

import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.provider.OpenableColumns;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The launcher page's native side: the page (assets/vesper-ui, from Vesper for iOS) posts {id, cmd, args} through
 * android.js; each command runs here on a worker thread and is answered with window.__vesperReply(id, ok, value).
 * Events go to the page with window.__vesperEmit(name, payload). The same commands as Vesper for iOS's
 * VesperHomeViewController.m, as far as Android has them.
 */
final class Launcher {
    private static final Object LATER = new Object();
    private static final String RELEASES = "https://api.github.com/repos/Vesper-CO/vesper/releases/latest";

    private final MainActivity activity;
    private final Context app;
    private final ExecutorService pool = Executors.newCachedThreadPool();
    private final ShareClient share;
    private int pendingPick = -1;
    private boolean pickForJava; // the picker's files are the game's packs and mods, not Bedrock's

    Launcher(MainActivity activity) {
        this.activity = activity;
        this.app = activity.getApplicationContext();
        this.share = new ShareClient(app);
        Prepare.listener = prepareListener;
        Updater.listener = updateListener;
    }

    private final Updater.Listener updateListener = this::updateChanged;

    /** The update's progress, and the screen stays on while it runs: a sleeping phone can cut the download. */
    private void updateChanged(JSONObject s) {
        String stage = s.optString("stage");
        activity.keepAwake(stage.equals("downloading") || stage.equals("checking") || stage.equals("installing"));
        emit("update-progress", s);
    }

    private final Prepare.Listener prepareListener = this::prepareChanged;
    private long prepareShown;

    /** Set up on this phone's progress, to the page at most five times a second (and always its end). */
    private void prepareChanged(JSONObject s) {
        long now = System.currentTimeMillis();
        boolean end = !s.optBoolean("running");
        if (!end && now - prepareShown < 200) return;
        prepareShown = now;
        emit("prepare-progress", s);
    }

    void post(String json) {
        pool.execute(() -> handle(json));
    }

    void close() {
        if (Prepare.listener == prepareListener) Prepare.listener = null;
        if (Updater.listener == updateListener) Updater.listener = null;
        share.stopBrowse();
        pool.shutdownNow();
    }

    private void handle(String json) {
        int id = -1;
        try {
            JSONObject m = new JSONObject(json);
            id = m.getInt("id");
            JSONObject args = m.optJSONObject("args");
            Object v = run(m.getString("cmd"), args == null ? new JSONObject() : args, id);
            if (v != LATER) reply(id, true, v);
        } catch (Game.Fail e) {
            reply(id, false, e.getMessage());
        } catch (Exception e) {
            reply(id, false, e.getMessage() != null ? e.getMessage() : e.toString());
        }
    }

    private static String js(Object v) {
        if (v == null || v == JSONObject.NULL) return "null";
        if (v instanceof JSONObject || v instanceof JSONArray || v instanceof Number || v instanceof Boolean) return v.toString();
        return JSONObject.quote(String.valueOf(v));
    }

    void reply(int id, boolean ok, Object value) {
        activity.runJs("window.__vesperReply && window.__vesperReply(" + id + "," + ok + "," + js(value) + ")");
    }

    void emit(String event, Object payload) {
        activity.runJs("window.__vesperEmit && window.__vesperEmit(" + JSONObject.quote(event) + "," + js(payload) + ")");
    }

    /**
     * The launcher is back in front. If the game it started has ended, tell the page how (the page's own
     * visibility events don't fire while the game covers it). The game's process can take a moment to go.
     */
    /** The Java engine for the page: which engine plays, the picked version and whether it's downloaded. */
    private JSONObject javaStatus() throws JSONException {
        String v = JavaEngine.version(app);
        // installed: Play can start it (the game, and the mod loader picked); gameInstalled: the game alone.
        return new JSONObject().put("available", JavaEngine.available(app)).put("engine", JavaEngine.engine(app))
                .put("version", v == null ? JSONObject.NULL : v).put("installed", v != null && JavaEngine.ready(app))
                .put("gameInstalled", v != null && JavaEngine.installed(app, v)).put("loader", JavaEngine.loader(app));
    }

    void resumed() {
        Updater.resumed(activity);
        if (!Game.launched) {
            emit("horizon-paused", new JSONObject());
            return;
        }
        pool.execute(() -> {
            try {
                for (int i = 0; i < 40 && Game.running(app); i++) Thread.sleep(250);
                if (Game.running(app)) {
                    emit("horizon-paused", new JSONObject());
                    return;
                }
                Game.launched = false;
                Integer code = Game.exitCode(app);
                int c = code == null ? -1 : code;
                JSONObject ended = new JSONObject().put("code", c);
                if (c != 0) ended.put("log", Game.logTail(app));
                emit("horizon-ended", ended);
            } catch (InterruptedException | JSONException ignored) {
            }
        });
    }

    /**
     * Play: with the signed-in account when there is one (offline: true skips it), else offline. The session goes
     * to the game as a one-time file only this app can read; Horizon deletes it once read.
     */
    private JSONObject play(JSONObject a) throws Exception {
        if (Game.running(app) || (a != null && a.optBoolean("offline")) || !Account.status(app).optBoolean("signedIn")) {
            return Game.play(app, null);
        }
        JSONObject session = Account.session(app);
        File file = new File(app.getFilesDir(), "horizon-session.json");
        try (FileOutputStream out = new FileOutputStream(file)) {
            out.write(session.toString().getBytes(StandardCharsets.UTF_8));
        }
        try {
            android.system.Os.chmod(file.getPath(), 0600);
            return Game.play(app, file.getPath()).put("name", session.optString("name"));
        } catch (Exception e) {
            //noinspection ResultOfMethodCallIgnored
            file.delete();
            throw e;
        }
    }

    /**
     * Microsoft's own verification page (as desktop Vesper opens it), in the player's browser, where they may already
     * be signed in. The code is copied for pasting. Not microsoft.com/link?otc=CODE: that pre-filled route refuses
     * third-party apps.
     */
    private void openMicrosoft(String code, String url) {
        if (code != null && !code.isEmpty()) {
            ClipboardManager cb = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cb != null) cb.setPrimaryClip(ClipData.newPlainText("Microsoft code", code));
        }
        Uri page = Uri.parse(url == null ? "" : url);
        String host = page.getHost() == null ? "" : page.getHost().toLowerCase(Locale.ROOT);
        boolean microsoft = "https".equals(page.getScheme()) && (host.equals("microsoft.com") || host.endsWith(".microsoft.com")
                || host.endsWith(".live.com") || host.endsWith(".microsoftonline.com"));
        if (!microsoft) page = Uri.parse("https://www.microsoft.com/link");
        try {
            activity.startActivity(new Intent(Intent.ACTION_VIEW, page).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (ActivityNotFoundException e) {
            throw new Game.Fail("No browser to open Microsoft's page. Go to microsoft.com/link and enter the code.");
        }
    }

    /** Signing in is done: Vesper in front again, where Android allows it (else the player comes back themselves). */
    private void backToVesper() {
        try {
            activity.startActivity(new Intent(app, MainActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        } catch (RuntimeException ignored) {
        }
    }

    private void toast(String text) {
        activity.runOnUiThread(() -> Toast.makeText(app, text, Toast.LENGTH_LONG).show());
    }

    private Object run(String cmd, JSONObject a, int id) throws Exception {
        switch (cmd) {
            // ---------- the app ----------
            case "app_info":
                return new JSONObject().put("version", BuildConfig.VERSION_NAME).put("platform", "android");
            case "app_update":
                return update();
            case "update_start":
                return Updater.start(activity, a);
            case "update_cancel":
                Updater.cancel();
                return null;
            case "app_exit":
                activity.runOnUiThread(activity::finishAndRemoveTask);
                return null;
            case "native_bar":
                return new JSONObject().put("native", false);
            case "set_tab":
            case "set_badge":
            case "haptic":
                return null;
            case "open_url":
                openUrl(a.optString("url"));
                return null;
            case "http_json":
                return httpJson(a.optString("url"), a.optBoolean("cf"));

            // ---------- Java Edition (Horizon) ----------
            case "horizon_status":
                // prepareOpen: a debug build may set up without an account (emulator tests).
                return Game.status(app).put("canPrepare", Prepare.available(app)).put("prepareOpen", BuildConfig.DEBUG)
                        .put("prepare", Prepare.state()).put("java", javaStatus());

            // ---------- Set up on this phone ----------
            case "prepare_start":
                if (!Prepare.available(app)) throw new Game.Fail("This build of Vesper can't set up Java Edition on this phone.");
                if (Game.running(app)) throw new Game.Fail("The game is running. Set up once it has stopped.");
                activity.askNotifications();
                if (!PrepareService.start(app)) throw new Game.Fail("Vesper is already setting up Java Edition.");
                return Prepare.state();
            case "prepare_cancel":
                Prepare.cancel();
                return null;
            // ---------- the Java engine ----------
            case "java_status":
                return javaStatus();
            case "java_versions":
                return JavaEngine.versions(app);
            case "java_engine":
                if (Game.running(app)) throw new Game.Fail("The game is running. Switch once it has stopped.");
                JavaEngine.setEngine(app, a.getString("engine"));
                return javaStatus();
            case "java_select": {
                String version = a.getString("id");
                JavaEngine.setVersion(app, version);
                Game.rememberJava(app, version, null);
                return javaStatus();
            }
            case "java_delete": {
                if (Game.running(app)) throw new Game.Fail("The game is running. Delete once it has stopped.");
                if (Prepare.state().optBoolean("running")) throw new Game.Fail("Vesper is downloading. Delete once it's done.");
                JavaEngine.delete(app, a.getString("id"));
                return JavaEngine.versions(app);
            }
            case "java_install": {
                String version = a.getString("id");
                if (!JavaEngine.available(app)) throw new Game.Fail("This build of Vesper can't run the Java engine on this phone.");
                if (Game.running(app)) throw new Game.Fail("The game is running. Download once it has stopped.");
                activity.askNotifications();
                // The game, or only the mod loader when the game is already here.
                Prepare.Task task = JavaEngine.installed(app, version)
                        ? c -> new File(JavaEngine.minecraft(c), JavaEngine.installLoader(c, version, JavaEngine.loader(c)))
                        : c -> JavaEngine.install(c, version);
                if (!PrepareService.start(app, task)) throw new Game.Fail("Vesper is already downloading.");
                return Prepare.state();
            }
            case "java_loader":
                if (Game.running(app)) throw new Game.Fail("The game is running. Change the mod loader once it has stopped.");
                JavaEngine.setLoader(app, a.getString("loader"));
                Game.rememberJava(app, null, a.getString("loader"));
                return javaStatus();

            // ---------- the Java engine's mod library (Modrinth, CurseForge) ----------
            case "jmods_search":
                return JavaMods.search(app, a.optString("source", "modrinth"), a.optString("kind", "mod"), a.optString("query"),
                        a.optString("sort", "relevance"), a.optInt("offset"), a.optBoolean("compatible", true));
            case "jmods_project":
                return JavaMods.project(app, a.optString("source"), a.getString("id"));
            case "jmods_install":
                return JavaMods.install(app, a.optString("source"), a.optString("kind", "mod"), a.getString("id"),
                        a.has("file") && !a.isNull("file") ? a.getString("file") : null, a.optString("title"), a.has("icon") ? a.optString("icon") : null);
            case "jmods_installed":
                return JavaMods.installed(app);
            case "jmods_import":
            case "import_pick":
                synchronized (this) {
                    if (pendingPick >= 0) reply(pendingPick, false, "cancelled");
                    pendingPick = id;
                    pickForJava = cmd.equals("jmods_import");
                }
                activity.runOnUiThread(() -> activity.pickFile(cmd.equals("jmods_import")));
                return LATER;
            case "jmods_toggle":
                return new JSONObject().put("enabled", JavaMods.toggle(app, a.getString("kind"), a.getString("filename")));
            case "jmods_remove":
                JavaMods.remove(app, a.getString("kind"), a.getString("filename"));
                return null;
            case "jmods_update_all":
                return JavaMods.updateAll(app);
            // ---------- mod packs (Modrinth .mrpack) for the Java engine ----------
            case "jpacks_search":
                return JavaPacks.search(app, a.optString("query"), a.optString("sort", "relevance"), a.optInt("offset"));
            case "jpacks_versions":
                return JavaPacks.versions(app, a.getString("id"));
            case "jpacks_install":
                activity.askNotifications();
                JavaPacks.start(app, a.getString("id"), a.optString("version", null), a.optString("title"), a.optString("icon"));
                return Prepare.state();
            case "horizon_play":
                return play(a);
            case "horizon_log":
                return new JSONObject().put("text", Game.logTail(app));
            case "horizon_tune":
                return new JSONObject().put("tier", Game.tune(app));
            case "horizon_reveal":
                revealFolder(Game.horizonDir(app));
                return null;
            case "controls_size":
                if (a.has("size")) return new JSONObject().put("size", Game.setControlsSize(app, a.getDouble("size")));
                return new JSONObject().put("size", Game.controlsSize(app));
            case "controls_edit":
                activity.runOnUiThread(() -> activity.startActivity(new android.content.Intent(activity, ControlsEditor.class)));
                return null;
            case "graphics_api":
                if (a.has("api")) return new JSONObject().put("api", Game.setGraphics(app, a.getString("api")));
                return new JSONObject().put("api", Game.graphics(app));
            case "voice_chat":
                return new JSONObject().put("on", Game.setVoiceChat(app, a.getBoolean("on")));
            case "profiles_list":
                return Game.profiles(app);
            case "profiles_create":
                return Game.createProfile(app, a.optString("name"));
            case "profiles_select":
                return Game.selectProfile(app, a.optString("id"));
            case "profiles_rename":
                return Game.renameProfile(app, a.optString("id"), a.optString("name"));
            case "profiles_remove":
                return Game.removeProfile(app, a.optString("id"));

            // ---------- Get from computer ----------
            case "share_browse":
                share.browse(list -> emit("share-found", list));
                return null;
            case "share_stop_browse":
                share.stopBrowse();
                return null;
            case "share_cancel":
                share.cancel();
                return null;
            case "share_receive": {
                long[] last = {0};
                return share.receive(a.optString("host"), a.optInt("port"), a.optString("code"), (got, total) -> {
                    try {
                        emit("share-progress", new JSONObject().put("got", got).put("total", total));
                    } catch (JSONException ignored) {
                    }
                    last[0] = got;
                });
            }

            // ---------- Microsoft account (Account.java) ----------
            case "account_status":
                return Account.status(app);
            case "account_login_start":
                return Account.loginStart();
            case "account_login_finish":
                return Account.loginFinish(app, a.optString("device_code"), a.optInt("interval", 5), a.optInt("expires_in", 900));
            case "account_login_cancel":
                Account.loginCancel();
                return null;
            case "account_open_link":
                openMicrosoft(a.optString("code"), a.optString("url"));
                return null;
            case "account_close_link":
                backToVesper();
                return null;
            case "account_sign_out":
                Account.signOut(app);
                return Account.status(app);

            // ---------- Horizon's mod library: not on Android yet ----------
            case "hzmods_installed":
                return new JSONArray();
            case "hzmods_search":
                return new JSONObject().put("hits", new JSONArray()).put("total", 0);
            case "hzmods_project":
            case "hzmods_install":
            case "hzmods_remove":
            case "hzmods_toggle":
            case "hzmods_update_all":
                throw new Game.Fail("Horizon's mod library isn't in Vesper for Android yet.");

            // ---------- Bedrock packs ----------
            case "library":
                return Packs.library(app);
            case "download":
                return download(a.optString("url"), a.optString("id"), a.optString("fileName"));
            case "delete_pack":
                if (!Packs.file(app, a.optString("file")).delete()) throw new Game.Fail("Couldn't delete it.");
                return new JSONObject();
            case "share_pack":
                return toMinecraft(Packs.file(app, a.optString("file")));
            case "open_in":
                return openIn(Packs.file(app, a.optString("file")));
            case "reveal":
                toast("Packs are kept inside Vesper. Tap Open in Minecraft to import one.");
                return null;
            default:
                throw new Game.Fail("Vesper for Android can't do that yet (" + cmd + ").");
        }
    }

    // ---------- helpers ----------

    private void openUrl(String url) {
        Uri u = Uri.parse(url == null ? "" : url.trim());
        String s = u.getScheme() == null ? "" : u.getScheme().toLowerCase(Locale.ROOT);
        if (!s.equals("https") && !s.equals("http")) throw new Game.Fail("That isn't a web link.");
        try {
            activity.startActivity(new Intent(Intent.ACTION_VIEW, u));
        } catch (ActivityNotFoundException e) {
            throw new Game.Fail("No browser to open it.");
        }
    }

    private void revealFolder(File dir) {
        // Android/data can't be opened in a file manager on recent Android; a computer sees it over USB.
        ClipboardManager cb = (ClipboardManager) app.getSystemService(Context.CLIPBOARD_SERVICE);
        if (cb != null) cb.setPrimaryClip(ClipData.newPlainText("Horizon folder", dir.getPath()));
        toast("The folder is " + dir.getPath().replaceFirst("^/storage/emulated/0/", "") + " (copied). Connect a computer over USB to see it.");
    }

    private static String readBody(HttpURLConnection c) throws IOException {
        InputStream in = c.getResponseCode() >= 400 ? c.getErrorStream() : c.getInputStream();
        if (in == null) return "";
        try (InputStream i = in) {
            return new String(ShareClient.readAll(i), StandardCharsets.UTF_8);
        }
    }

    /** JSON from CurseForge or Modrinth only; CurseForge's key is added here, never seen by the page. */
    private Object httpJson(String url, boolean cf) throws Exception {
        URL u = new URL(url);
        String host = u.getHost();
        if (!"https".equals(u.getProtocol()) || !(host.equals("api.curseforge.com") || host.equals("api.modrinth.com"))) {
            throw new Game.Fail("Vesper only asks CurseForge and Modrinth.");
        }
        HttpURLConnection c = (HttpURLConnection) u.openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(30000);
        c.setRequestProperty("Accept", "application/json");
        c.setRequestProperty("User-Agent", "Vesper-Android/" + BuildConfig.VERSION_NAME);
        if (host.equals("api.curseforge.com")) {
            if (BuildConfig.CF_KEY.isEmpty()) throw new Game.Fail("This build of Vesper has no CurseForge key.");
            c.setRequestProperty("x-api-key", BuildConfig.CF_KEY);
        }
        int status = c.getResponseCode();
        String body = readBody(c);
        if (status == 401 || status == 403) throw new Game.Fail("CurseForge turned Vesper's key down (" + status + ").");
        if (status < 200 || status >= 300) throw new Game.Fail("The server answered " + status + ".");
        String t = body.trim();
        return t.startsWith("[") ? new JSONArray(t) : new JSONObject(t);
    }

    private JSONObject update() throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(RELEASES).openConnection();
        c.setConnectTimeout(10000);
        c.setReadTimeout(15000);
        c.setRequestProperty("Accept", "application/vnd.github+json");
        if (c.getResponseCode() != 200) return new JSONObject().put("newer", false);
        JSONObject rel = new JSONObject(readBody(c));
        String latest = rel.optString("tag_name").replaceFirst("^v", ""), current = BuildConfig.VERSION_NAME;
        String apk = null, sha = "";
        long size = 0;
        JSONArray assets = rel.optJSONArray("assets");
        for (int i = 0; assets != null && i < assets.length(); i++) {
            JSONObject asset = assets.getJSONObject(i);
            if (!asset.optString("name").endsWith(".apk")) continue;
            apk = asset.optString("browser_download_url");
            size = asset.optLong("size");
            sha = asset.optString("digest").replaceFirst("^sha256:", "");
        }
        return new JSONObject().put("newer", apk != null && newer(latest, current)).put("latest", latest)
                .put("current", current).put("page", rel.optString("html_url")).put("apk", apk == null ? JSONObject.NULL : apk)
                .put("size", size).put("sha256", sha).put("metered", Updater.metered(app));
    }

    private static boolean newer(String a, String b) {
        String[] x = a.split("[.-]"), y = b.split("[.-]");
        for (int i = 0; i < Math.max(x.length, y.length); i++) {
            int p = i < x.length ? parse(x[i]) : 0, q = i < y.length ? parse(y[i]) : 0;
            if (p != q) return p > q;
        }
        return false;
    }

    private static int parse(String s) {
        try {
            return Integer.parseInt(s.replaceAll("\\D", ""));
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    private JSONObject download(String url, String callId, String fileName) throws Exception {
        URL u;
        try {
            u = new URL(url.trim());
        } catch (Exception e) {
            throw new Game.Fail("That isn't a valid link.");
        }
        if (!u.getProtocol().equals("https") && !u.getProtocol().equals("http")) throw new Game.Fail("Only http(s) links can be downloaded.");
        HttpURLConnection c = (HttpURLConnection) u.openConnection();
        c.setInstanceFollowRedirects(true);
        c.setConnectTimeout(15000);
        c.setReadTimeout(60000);
        c.setRequestProperty("User-Agent", "Vesper-Android/" + BuildConfig.VERSION_NAME);
        int status = c.getResponseCode();
        if (status < 200 || status >= 300) throw new Game.Fail("The server answered " + status + ".");
        String type = c.getContentType();
        if (type != null && type.startsWith("text/html")) {
            throw new Game.Fail("That link is a web page, not a file. Download the file in your browser, then import it here.");
        }
        String name = fileName;
        if (name == null || name.isEmpty()) {
            String path = c.getURL().getPath();
            name = path.substring(path.lastIndexOf('/') + 1);
        }
        File target = Packs.unique(Packs.dir(app), Packs.safeName(name));
        long total = c.getContentLengthLong(), got = 0, last = 0;
        File part = new File(target.getPath() + ".part");
        try (InputStream in = c.getInputStream(); OutputStream out = new FileOutputStream(part)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) {
                out.write(buf, 0, n);
                got += n;
                if (got - last > 256 * 1024 || got == total) {
                    last = got;
                    emit("progress", new JSONObject().put("id", callId).put("got", got).put("total", Math.max(total, 0)));
                }
            }
        } catch (IOException e) {
            part.delete();
            throw new Game.Fail("The download stopped: " + e.getMessage());
        }
        if (!part.renameTo(target)) throw new Game.Fail("Couldn't save the file.");
        return finish(target);
    }

    private JSONObject finish(File f) throws JSONException {
        JSONObject info = Packs.inspect(f);
        File named = Packs.properName(f, info);
        return named.equals(f) ? info : Packs.inspect(named);
    }

    private JSONObject toMinecraft(File f) throws JSONException {
        Intent view = new Intent(Intent.ACTION_VIEW).setDataAndType(PackProvider.uriFor(f), "application/octet-stream")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK)
                .setPackage("com.mojang.minecraftpe");
        try {
            activity.startActivity(view);
            return new JSONObject().put("completed", true).put("activity", "minecraft");
        } catch (ActivityNotFoundException e) {
            throw new Game.Fail("Minecraft isn't installed, or doesn't take this file. Try Open in… instead.");
        }
    }

    private JSONObject openIn(File f) throws JSONException {
        Intent view = new Intent(Intent.ACTION_VIEW).setDataAndType(PackProvider.uriFor(f), "application/octet-stream")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        activity.startActivity(Intent.createChooser(view, "Open with").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        return new JSONObject().put("shown", true);
    }

    /** The files the player picked (MainActivity.pickFile), copied into the library: Bedrock's (one), or the game's. */
    void picked(List<Uri> uris) {
        int id;
        boolean java;
        synchronized (this) {
            id = pendingPick;
            java = pickForJava;
            pendingPick = -1;
        }
        if (id < 0) return;
        if (uris.isEmpty()) {
            reply(id, false, "cancelled");
            return;
        }
        pool.execute(() -> {
            try {
                if (java) {
                    reply(id, true, addAll(uris));
                    return;
                }
                File target = Packs.unique(Packs.dir(app), nameOf(uris.get(0)));
                copy(uris.get(0), target);
                reply(id, true, finish(target));
            } catch (Exception e) {
                reply(id, false, e.getMessage() != null ? e.getMessage() : e.toString());
            }
        });
    }

    /** The player's own packs and mods into the profile (JavaMods.add): {added: [{title, kind}], errors: [text]}. */
    private JSONObject addAll(List<Uri> uris) throws JSONException {
        JSONArray added = new JSONArray(), errors = new JSONArray();
        for (Uri uri : uris) {
            // Beside the game's folder, so it can be moved there.
            File part = new File(Game.gameDir(app), ".import.part");
            try {
                copy(uri, part);
                added.put(JavaMods.add(app, part, nameOf(uri)));
            } catch (Exception e) {
                errors.put(e.getMessage() != null ? e.getMessage() : e.toString());
            } finally {
                Game.deleteTree(part);
            }
        }
        return new JSONObject().put("added", added).put("errors", errors);
    }

    private String nameOf(Uri uri) {
        String name = "import.zip";
        try (Cursor cur = app.getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cur != null && cur.moveToFirst() && cur.getString(0) != null) name = cur.getString(0);
        }
        return Packs.safeName(name);
    }

    private void copy(Uri uri, File target) throws IOException {
        try (InputStream in = app.getContentResolver().openInputStream(uri); OutputStream out = new FileOutputStream(target)) {
            if (in == null) throw new Game.Fail("Couldn't read that file.");
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        }
    }
}
