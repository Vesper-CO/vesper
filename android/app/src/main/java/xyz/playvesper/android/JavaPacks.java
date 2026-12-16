package xyz.playvesper.android;

import android.content.Context;
import android.net.Uri;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URL;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Mod packs for the Java engine, as desktop Vesper has them: Modrinth's .mrpack. Search lists only Fabric and Quilt
 * packs for a Minecraft release Vesper for Android runs; installing one makes a profile of its own (named after the
 * pack, remembering its Minecraft version and loader), downloads Minecraft and the loader if they aren't here yet,
 * then the pack's files and its overrides into that profile, and switches to it.
 */
final class JavaPacks {
    private static final String MODRINTH = "https://api.modrinth.com/v2";
    private static final int PAGE = 20;
    // The hosts the .mrpack format allows its files from.
    private static final Set<String> HOSTS = new HashSet<>(Arrays.asList("cdn.modrinth.com", "github.com",
            "raw.githubusercontent.com", "gitlab.com"));

    private JavaPacks() {}

    private static String q(String s) {
        return Uri.encode(s == null ? "" : s);
    }

    /** The Minecraft releases Vesper for Android runs, newest first (Mojang's list, downloaded if not here yet). */
    static List<String> releases(Context c) throws Exception {
        File cache = new File(JavaEngine.minecraft(c), "version_manifest_v2.json");
        if (!cache.isFile()) JavaEngine.versions(c);
        JSONArray all = new JSONObject(Game.read(cache)).getJSONArray("versions");
        List<String> out = new ArrayList<>();
        for (int i = 0; i < all.length(); i++) {
            JSONObject v = all.getJSONObject(i);
            if ("release".equals(v.optString("type")) && JavaEngine.supported("release", v.optString("releaseTime"))) out.add(v.getString("id"));
        }
        return out;
    }

    // ---------- searching ----------

    /** One page: {hits: [{id, title, author, summary, icon, downloads, categories, versions, url}], total}. */
    static JSONObject search(Context c, String query, String sort, int offset) throws Exception {
        List<String> releases = releases(c);
        JSONArray versions = new JSONArray();
        for (String r : releases) versions.put("versions:" + r);
        JSONArray facets = new JSONArray()
                .put(new JSONArray().put("project_type:modpack"))
                .put(new JSONArray().put("categories:fabric").put("categories:quilt"))
                .put(versions);
        String index = "downloads".equals(sort) ? "downloads" : "updated".equals(sort) ? "updated" : "newest".equals(sort) ? "newest" : "relevance";
        JSONObject r = (JSONObject) JavaMods.json(MODRINTH + "/search?query=" + q(query) + "&facets=" + q(facets.toString())
                + "&index=" + index + "&offset=" + offset + "&limit=" + PAGE);
        JSONArray data = r.optJSONArray("hits"), hits = new JSONArray();
        for (int i = 0; data != null && i < data.length(); i++) {
            JSONObject h = data.getJSONObject(i);
            // The newest release it's for that this phone runs, to show.
            JSONArray vs = h.optJSONArray("versions");
            String newest = null;
            for (String rel : releases) {
                if (newest != null) break;
                for (int k = 0; vs != null && k < vs.length(); k++) if (rel.equals(vs.optString(k))) { newest = rel; break; }
            }
            hits.put(new JSONObject().put("id", h.optString("project_id")).put("title", h.optString("title"))
                    .put("author", h.optString("author")).put("summary", h.optString("description"))
                    .put("icon", h.optString("icon_url")).put("downloads", h.optLong("downloads"))
                    .put("categories", h.optJSONArray("display_categories") == null ? new JSONArray() : h.optJSONArray("display_categories"))
                    .put("minecraft", newest == null ? "" : newest)
                    .put("installed", installedPack(c, h.optString("project_id")))
                    .put("url", "https://modrinth.com/modpack/" + h.optString("slug")));
        }
        return new JSONObject().put("hits", hits).put("total", r.optInt("total_hits", hits.length()));
    }

    private static boolean installedPack(Context c, String project) {
        try {
            JSONArray list = Game.profiles(c).getJSONArray("profiles");
            for (int i = 0; i < list.length(); i++) {
                JSONObject p = list.getJSONObject(i).optJSONObject("pack");
                if (p != null && project.equals(p.optString("project"))) return true;
            }
        } catch (Exception ignored) {
        }
        return false;
    }

    /** The pack's versions this phone can play, newest first: [{id, name, minecraft, loader, date}]. */
    static JSONArray versions(Context c, String project) throws Exception {
        List<String> releases = releases(c);
        JSONArray all = (JSONArray) JavaMods.json(MODRINTH + "/project/" + q(project) + "/version?loaders="
                + q("[\"fabric\",\"quilt\"]"));
        JSONArray out = new JSONArray();
        for (int i = 0; i < all.length() && out.length() < 40; i++) {
            JSONObject v = all.getJSONObject(i);
            // The newest release it's for that this phone runs.
            Set<String> gv = new HashSet<>();
            JSONArray list = v.optJSONArray("game_versions");
            for (int k = 0; list != null && k < list.length(); k++) gv.add(list.optString(k));
            String mc = null;
            for (String r : releases) if (gv.contains(r)) { mc = r; break; }
            if (mc == null || packFile(v) == null) continue;
            JSONArray loaders = v.optJSONArray("loaders");
            String loader = loaders != null && loaders.toString().contains("\"fabric\"") ? "fabric" : "quilt";
            out.put(new JSONObject().put("id", v.optString("id")).put("name", v.optString("version_number"))
                    .put("minecraft", mc).put("loader", loader).put("date", v.optString("date_published")));
        }
        return out;
    }

    private static JSONObject packFile(JSONObject version) {
        JSONArray files = version.optJSONArray("files");
        JSONObject any = null;
        for (int i = 0; files != null && i < files.length(); i++) {
            JSONObject f = files.optJSONObject(i);
            if (f == null || !f.optString("filename").endsWith(".mrpack")) continue;
            if (f.optBoolean("primary")) return f;
            if (any == null) any = f;
        }
        return any;
    }

    // ---------- installing ----------

    /** Starts installing a pack (its newest version this phone plays, or `versionId`) in the download service. */
    static void start(Context c, String project, String versionId, String title, String icon) throws Exception {
        if (!JavaEngine.available(c)) throw new Game.Fail("This build of Vesper can't run the Java engine on this phone.");
        if (Game.running(c)) throw new Game.Fail("The game is running. Get the pack once it has stopped.");
        if (!PrepareService.start(c, ctx -> install(ctx, project, versionId, title, icon))) {
            throw new Game.Fail("Vesper is already downloading.");
        }
    }

    private static File install(Context c, String project, String versionId, String title, String icon) throws Exception {
        String name = title == null || title.isEmpty() ? "Mod pack" : title;
        Prepare.set("Getting " + name, 0, "From Modrinth");
        JSONArray playable = versions(c, project);
        JSONObject pick = null;
        for (int i = 0; i < playable.length(); i++) {
            JSONObject v = playable.getJSONObject(i);
            if (versionId == null || versionId.isEmpty() || versionId.equals(v.getString("id"))) { pick = v; break; }
        }
        if (pick == null) throw new Game.Fail(name + " has no version for a Minecraft release Vesper for Android runs, with Fabric or Quilt.");
        JSONObject version = (JSONObject) JavaMods.json(MODRINTH + "/version/" + q(pick.getString("id")));
        JSONObject file = packFile(version);
        if (file == null) throw new Game.Fail(name + " has no .mrpack file.");

        File cache = new File(c.getCacheDir(), "packs");
        File mrpack = new File(cache, pick.getString("id") + ".mrpack");
        JSONObject hashes = file.optJSONObject("hashes");
        Prepare.fetch(new Prepare.Job(checked(file.getString("url")), mrpack, hashes == null ? null : hashes.optString("sha1", null),
                file.optLong("size", -1)), null);

        try (ZipFile zip = new ZipFile(mrpack)) {
            ZipEntry e = zip.getEntry("modrinth.index.json");
            if (e == null) throw new Game.Fail(name + " isn't a Modrinth pack (no modrinth.index.json).");
            JSONObject index = new JSONObject(new String(ShareClient.readAll(zip.getInputStream(e)), java.nio.charset.StandardCharsets.UTF_8));
            JSONObject deps = index.getJSONObject("dependencies");
            String mc = deps.optString("minecraft", null);
            String loader = deps.has("fabric-loader") ? "fabric" : deps.has("quilt-loader") ? "quilt" : null;
            if (mc == null) throw new Game.Fail(name + " doesn't say which Minecraft it's for.");
            if (loader == null) {
                String other = deps.has("forge") ? "Forge" : deps.has("neoforge") ? "NeoForge" : null;
                throw new Game.Fail(name + (other != null ? " needs " + other + ", which Vesper for Android doesn't run yet." : " needs a mod loader Vesper for Android doesn't run."));
            }
            if (!releases(c).contains(mc)) throw new Game.Fail(name + " is for Minecraft " + mc + ", which Vesper for Android doesn't run.");

            // Minecraft and the loader, unless they're here already.
            if (!JavaEngine.installed(c, mc)) JavaEngine.install(c, mc);
            if (JavaEngine.loaderProfile(c, mc, loader) == null) JavaEngine.installLoader(c, mc, loader);

            // The pack's own profile, with its files and overrides.
            JSONObject pack = new JSONObject().put("project", project).put("version", pick.getString("id"))
                    .put("versionName", pick.optString("name")).put("title", name).put("icon", icon == null ? "" : icon);
            String id = Game.addProfile(c, uniqueName(c, name), mc, loader, pack);
            try {
                File dir = Game.dirOf(c, id);
                List<Prepare.Job> jobs = new ArrayList<>();
                JSONArray files = index.optJSONArray("files");
                for (int i = 0; files != null && i < files.length(); i++) {
                    JSONObject f = files.getJSONObject(i);
                    JSONObject env = f.optJSONObject("env");
                    if (env != null && "unsupported".equals(env.optString("client"))) continue;
                    JSONArray urls = f.optJSONArray("downloads");
                    if (urls == null || urls.length() == 0) continue;
                    File dest = inside(dir, f.getString("path"));
                    JSONObject h = f.optJSONObject("hashes");
                    jobs.add(new Prepare.Job(checked(urls.getString(0)), dest, h == null ? null : h.optString("sha1", null), f.optLong("fileSize", -1)));
                }
                ExecutorService pool = Executors.newFixedThreadPool(Prepare.DOWNLOADS);
                try {
                    new Prepare.Batch(pool, jobs).await("Downloading " + name);
                } finally {
                    pool.shutdownNow();
                }
                Prepare.set("Unpacking " + name, 1, null);
                extract(zip, "overrides/", dir);
                extract(zip, "client-overrides/", dir);
                Game.selectProfile(c, id);
            } catch (Exception failed) {
                try {
                    Game.removeProfile(c, id);
                } catch (Exception ignored) {
                }
                throw failed;
            }
        } finally {
            //noinspection ResultOfMethodCallIgnored
            mrpack.delete();
        }
        return JavaEngine.minecraft(c);
    }

    /** A pack's download, only over HTTPS from the hosts the format allows. */
    private static String checked(String url) throws Exception {
        URL u = new URL(url);
        if (!"https".equals(u.getProtocol()) || !HOSTS.contains(u.getHost())) {
            throw new Game.Fail("The pack wants a file from " + u.getHost() + ", which Vesper doesn't download from.");
        }
        return url;
    }

    /** A path from the pack, kept inside the profile's folder. */
    private static File inside(File dir, String path) throws IOException {
        File f = new File(dir, path);
        String root = dir.getCanonicalPath() + File.separator;
        if (path.isEmpty() || path.startsWith("/") || path.contains("\\") || !f.getCanonicalPath().startsWith(root)) {
            throw new Game.Fail("The pack has a file outside its folder (" + path + ").");
        }
        return f;
    }

    private static void extract(ZipFile zip, String prefix, File dir) throws IOException {
        Enumeration<? extends ZipEntry> entries = zip.entries();
        while (entries.hasMoreElements()) {
            ZipEntry e = entries.nextElement();
            String n = e.getName();
            if (!n.startsWith(prefix) || n.length() == prefix.length()) continue;
            File out = inside(dir, n.substring(prefix.length()));
            if (e.isDirectory()) {
                //noinspection ResultOfMethodCallIgnored
                out.mkdirs();
                continue;
            }
            //noinspection ResultOfMethodCallIgnored
            out.getParentFile().mkdirs();
            try (InputStream in = zip.getInputStream(e); OutputStream o = new FileOutputStream(out)) {
                byte[] b = new byte[65536];
                int k;
                while ((k = in.read(b)) > 0) o.write(b, 0, k);
            }
        }
    }

    private static String uniqueName(Context c, String name) throws JSONException {
        String base = name.length() > 28 ? name.substring(0, 28).trim() : name;
        JSONArray list = Game.profiles(c).getJSONArray("profiles");
        for (int n = 1; n < 50; n++) {
            String candidate = n == 1 ? base : base + " " + n;
            boolean taken = false;
            for (int i = 0; i < list.length(); i++) taken |= list.getJSONObject(i).getString("name").equalsIgnoreCase(candidate);
            if (!taken) return candidate;
        }
        return base + " " + System.currentTimeMillis() % 1000;
    }
}
