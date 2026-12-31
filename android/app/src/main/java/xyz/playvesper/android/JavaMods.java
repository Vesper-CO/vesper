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
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * The Java engine's mod library, as desktop Vesper's: mods, resource packs and shader packs from Modrinth and
 * CurseForge, for the version and mod loader picked (JavaEngine), into the current profile's folder (mods,
 * resourcepacks, shaderpacks), with their required dependencies. What Vesper installed is listed in the profile's
 * vesper-mods.json, so it can be switched off (renamed .disabled, as desktop does), updated and removed.
 */
final class JavaMods {
    private static final String MODRINTH = "https://api.modrinth.com/v2";
    private static final String CURSEFORGE = "https://api.curseforge.com/v1";
    private static final int CF_JAVA = 432;
    private static final int PAGE = 20;

    private JavaMods() {}

    // ---------- kinds ----------

    /** The folder under the profile for a kind of content. */
    private static String folder(String kind) {
        switch (kind) {
            case "mod": return "mods";
            case "resourcepack": return "resourcepacks";
            case "shader": return "shaderpacks";
            case "hmod": return "horizon-mods";
            default: throw new Game.Fail("Vesper can't install " + kind + " here.");
        }
    }

    private static int cfClass(String kind) {
        switch (kind) {
            case "mod": return 6;
            case "resourcepack": return 12;
            case "shader": return 6552;
            default: throw new Game.Fail("Vesper can't install " + kind + " here.");
        }
    }

    /** CurseForge's numbers for the mod loaders Vesper runs. */
    private static int cfLoader(String loader) {
        return "quilt".equals(loader) ? 5 : 4;
    }

    /** The loaders whose mods a loader runs (Quilt runs Fabric's too). */
    private static List<String> loaders(String loader) {
        List<String> out = new ArrayList<>();
        out.add(loader);
        if ("quilt".equals(loader)) out.add("fabric");
        return out;
    }

    // ---------- the web ----------

    /** JSON from Modrinth, CurseForge or the mod loaders' own servers; CurseForge's key is added here. */
    static Object json(String url) throws Exception {
        URL u = new URL(url);
        String host = u.getHost();
        if (!"https".equals(u.getProtocol()) || !(host.equals("api.curseforge.com") || host.equals("api.modrinth.com")
                || host.equals("meta.fabricmc.net") || host.equals("meta.quiltmc.org"))) {
            throw new Game.Fail("Vesper doesn't ask " + host + ".");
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
        InputStream in = status >= 400 ? c.getErrorStream() : c.getInputStream();
        String body = in == null ? "" : new String(ShareClient.readAll(in), StandardCharsets.UTF_8);
        if (host.equals("api.curseforge.com") && (status == 401 || status == 403)) throw new Game.Fail("CurseForge turned Vesper's key down (" + status + ").");
        if (status == 404) throw new Game.Fail("Not found on " + host + ".");
        if (status < 200 || status >= 300) throw new Game.Fail(host + " answered " + status + ".");
        String t = body.trim();
        return t.startsWith("[") ? new JSONArray(t) : new JSONObject(t);
    }

    private static String q(String s) {
        return Uri.encode(s == null ? "" : s);
    }

    /** Downloads a file, checking its SHA-1 when there is one; into place only once whole. */
    private static void download(String url, File dest, String sha1) throws Exception {
        URL u = new URL(url);
        if (!"https".equals(u.getProtocol())) throw new Game.Fail("Vesper only downloads over HTTPS.");
        dest.getParentFile().mkdirs();
        File part = new File(dest.getPath() + ".part");
        HttpURLConnection c = (HttpURLConnection) u.openConnection();
        c.setConnectTimeout(20000);
        c.setReadTimeout(60000);
        c.setRequestProperty("User-Agent", "Vesper-Android/" + BuildConfig.VERSION_NAME);
        if (c.getResponseCode() != 200) throw new Game.Fail("Couldn't download " + dest.getName() + " (" + c.getResponseCode() + ").");
        MessageDigest md = MessageDigest.getInstance("SHA-1");
        try (InputStream in = c.getInputStream(); OutputStream out = new FileOutputStream(part)) {
            byte[] b = new byte[65536];
            int n;
            while ((n = in.read(b)) > 0) {
                out.write(b, 0, n);
                md.update(b, 0, n);
            }
        } catch (IOException e) {
            //noinspection ResultOfMethodCallIgnored
            part.delete();
            throw e;
        }
        StringBuilder hex = new StringBuilder();
        for (byte x : md.digest()) hex.append(String.format("%02x", x));
        if (sha1 != null && !sha1.isEmpty() && !sha1.equalsIgnoreCase(hex.toString())) {
            //noinspection ResultOfMethodCallIgnored
            part.delete();
            throw new Game.Fail(dest.getName() + " didn't download right (its checksum is wrong).");
        }
        if (dest.exists()) Game.deleteTree(dest);
        if (!part.renameTo(dest)) throw new Game.Fail("Couldn't save " + dest.getName() + ".");
    }

    // ---------- searching ----------

    /**
     * One page of results, the same shape from both: {hits: [{id, title, author, summary, icon, downloads, categories,
     * url}], total}. Compatible: only what has a file for this version (and loader, for mods).
     */
    static JSONObject search(Context c, String source, String kind, String query, String sort, int offset, boolean compatible) throws Exception {
        String version = JavaEngine.version(c), loader = JavaEngine.loader(c);
        JSONArray hits = new JSONArray();
        int total;
        if ("curseforge".equals(source)) {
            int field = "downloads".equals(sort) ? 6 : "updated".equals(sort) ? 3 : "newest".equals(sort) ? 11 : "name".equals(sort) ? 4 : 2;
            StringBuilder url = new StringBuilder(CURSEFORGE + "/mods/search?gameId=" + CF_JAVA + "&classId=" + cfClass(kind)
                    + "&searchFilter=" + q(query) + "&sortField=" + field + "&sortOrder=" + (field == 4 ? "asc" : "desc")
                    + "&index=" + offset + "&pageSize=" + PAGE);
            if (compatible && version != null) url.append("&gameVersion=").append(q(version));
            if (compatible && "mod".equals(kind) && !"vanilla".equals(loader)) url.append("&modLoaderType=").append(cfLoader(loader));
            JSONObject r = (JSONObject) json(url.toString());
            JSONArray data = r.optJSONArray("data");
            for (int i = 0; data != null && i < data.length(); i++) hits.put(cfHit(data.getJSONObject(i)));
            JSONObject page = r.optJSONObject("pagination");
            // CurseForge pages no further than 10,000 results.
            total = Math.min(10000, page == null ? hits.length() : page.optInt("totalCount", hits.length()));
        } else {
            JSONArray facets = new JSONArray().put(new JSONArray().put("project_type:" + kind));
            if (compatible && version != null) facets.put(new JSONArray().put("versions:" + version));
            if (compatible && "mod".equals(kind) && !"vanilla".equals(loader)) {
                JSONArray any = new JSONArray();
                for (String l : loaders(loader)) any.put("categories:" + l);
                facets.put(any);
            }
            String index = "downloads".equals(sort) ? "downloads" : "updated".equals(sort) ? "updated" : "newest".equals(sort) ? "newest"
                    : "follows".equals(sort) ? "follows" : "relevance";
            JSONObject r = (JSONObject) json(MODRINTH + "/search?query=" + q(query) + "&facets=" + q(facets.toString())
                    + "&index=" + index + "&offset=" + offset + "&limit=" + PAGE);
            JSONArray data = r.optJSONArray("hits");
            for (int i = 0; data != null && i < data.length(); i++) {
                JSONObject h = data.getJSONObject(i);
                hits.put(new JSONObject().put("id", h.optString("project_id")).put("title", h.optString("title"))
                        .put("author", h.optString("author")).put("summary", h.optString("description"))
                        .put("icon", h.optString("icon_url")).put("downloads", h.optLong("downloads"))
                        .put("categories", h.optJSONArray("display_categories") == null ? new JSONArray() : h.optJSONArray("display_categories"))
                        .put("url", "https://modrinth.com/" + kind + "/" + h.optString("slug")));
            }
            total = r.optInt("total_hits", hits.length());
        }
        markInstalled(c, source, hits);
        return new JSONObject().put("hits", hits).put("total", total);
    }

    private static JSONObject cfHit(JSONObject m) throws JSONException {
        JSONArray authors = m.optJSONArray("authors"), cats = m.optJSONArray("categories"), names = new JSONArray();
        for (int i = 0; cats != null && i < cats.length() && i < 3; i++) names.put(cats.getJSONObject(i).optString("name"));
        JSONObject logo = m.optJSONObject("logo"), links = m.optJSONObject("links");
        return new JSONObject().put("id", String.valueOf(m.optLong("id"))).put("title", m.optString("name"))
                .put("author", authors != null && authors.length() > 0 ? authors.getJSONObject(0).optString("name") : "")
                .put("summary", m.optString("summary")).put("icon", logo == null ? "" : logo.optString("thumbnailUrl"))
                .put("downloads", m.optLong("downloadCount")).put("categories", names)
                .put("url", links == null ? "" : links.optString("websiteUrl"));
    }

    private static void markInstalled(Context c, String source, JSONArray hits) throws JSONException {
        Set<String> have = new HashSet<>();
        JSONArray items = manifest(c).getJSONArray("items");
        for (int i = 0; i < items.length(); i++) {
            JSONObject it = items.getJSONObject(i);
            if (source.equals(it.optString("source"))) have.add(it.optString("project"));
        }
        for (int i = 0; i < hits.length(); i++) {
            JSONObject h = hits.getJSONObject(i);
            h.put("installed", have.contains(h.optString("id")));
        }
    }

    /** A project's page: {id, title, author, summary, description (plain text), icon, downloads, url, gallery}. */
    static JSONObject project(Context c, String source, String id) throws Exception {
        if ("curseforge".equals(source)) {
            JSONObject m = ((JSONObject) json(CURSEFORGE + "/mods/" + q(id))).getJSONObject("data");
            JSONObject out = cfHit(m);
            String html = "";
            try {
                html = ((JSONObject) json(CURSEFORGE + "/mods/" + q(id) + "/description")).optString("data");
            } catch (Exception ignored) {
            }
            JSONArray shots = m.optJSONArray("screenshots"), gallery = new JSONArray();
            for (int i = 0; shots != null && i < shots.length() && i < 8; i++) gallery.put(shots.getJSONObject(i).optString("url"));
            return out.put("description", plain(html)).put("gallery", gallery);
        }
        JSONObject p = (JSONObject) json(MODRINTH + "/project/" + q(id));
        JSONArray shots = p.optJSONArray("gallery"), gallery = new JSONArray();
        for (int i = 0; shots != null && i < shots.length() && i < 8; i++) gallery.put(shots.getJSONObject(i).optString("url"));
        return new JSONObject().put("id", p.optString("id")).put("title", p.optString("title"))
                .put("summary", p.optString("description")).put("description", plain(p.optString("body")))
                .put("icon", p.optString("icon_url")).put("downloads", p.optLong("downloads"))
                .put("url", "https://modrinth.com/" + p.optString("project_type") + "/" + p.optString("slug")).put("gallery", gallery)
                .put("license", p.optJSONObject("license") == null ? "" : p.optJSONObject("license").optString("id"));
    }

    /** Markdown or HTML as plain text, for the details sheet. */
    private static String plain(String s) {
        if (s == null) return "";
        String t = s.replace("\r", "").replaceAll("(?i)<br\\s*/?>|</p>|</li>|</h[1-6]>|</div>", "\n").replaceAll("(?i)<li[^>]*>", "• ")
                .replaceAll("<[^>]+>", "").replace("&nbsp;", " ").replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
                .replace("&quot;", "\"").replace("&#39;", "'")
                .replaceAll("!\\[[^]]*]\\([^)]*\\)", "").replaceAll("\\[([^]]*)]\\([^)]*\\)", "$1").replaceAll("(?m)^#{1,6}\\s*", "")
                .replaceAll("\\*\\*|__|`", "").replaceAll("(?m)^\\s*(-{3,}|\\*{3,}|_{3,})\\s*$", "")
                .replaceAll("(?m)^[ \t]+$", "").replaceAll("\n{3,}", "\n\n").trim();
        return t.length() > 6000 ? t.substring(0, 6000) + "…" : t;
    }

    // ---------- the profile's manifest ----------

    private static File manifestFile(Context c) {
        return new File(Game.gameDir(c), "vesper-mods.json");
    }

    /** {items: [{source, project, file, kind, filename, title, icon, versionName}]}. */
    private static JSONObject manifest(Context c) {
        try {
            JSONObject m = new JSONObject(Game.read(manifestFile(c)));
            if (m.optJSONArray("items") != null) return m;
        } catch (JSONException ignored) {
        }
        try {
            return new JSONObject().put("items", new JSONArray());
        } catch (JSONException e) {
            throw new IllegalStateException(e);
        }
    }

    private static void save(Context c, JSONObject m) {
        if (!Game.write(manifestFile(c), m.toString())) throw new Game.Fail("Couldn't save the profile's list of mods.");
    }

    private static JSONObject find(JSONObject m, String source, String project) throws JSONException {
        JSONArray items = m.getJSONArray("items");
        for (int i = 0; i < items.length(); i++) {
            JSONObject it = items.getJSONObject(i);
            if (source.equals(it.optString("source")) && project.equals(it.optString("project"))) return it;
        }
        return null;
    }

    // ---------- installing ----------

    /** A file of a project that fits: {file, filename, url, sha1, versionName, deps: [project ids]}. */
    private static JSONObject pick(Context c, String source, String kind, String project, String fileId) throws Exception {
        String version = JavaEngine.version(c), loader = JavaEngine.loader(c);
        if (version == null) throw new Game.Fail("Pick a Minecraft version first.");
        if ("mod".equals(kind) && "vanilla".equals(loader)) throw new Game.Fail("Mods need a mod loader: pick Fabric or Quilt first.");
        if ("curseforge".equals(source)) {
            JSONObject chosen = null;
            if (fileId != null) {
                chosen = ((JSONObject) json(CURSEFORGE + "/mods/" + q(project) + "/files/" + q(fileId))).getJSONObject("data");
            } else {
                String url = CURSEFORGE + "/mods/" + q(project) + "/files?gameVersion=" + q(version) + "&pageSize=50"
                        + ("mod".equals(kind) ? "&modLoaderType=" + cfLoader(loader) : "");
                JSONArray data = ((JSONObject) json(url)).optJSONArray("data");
                // The newest release, or the newest beta or alpha when there's no release.
                JSONObject release = null, any = null;
                for (int i = 0; data != null && i < data.length(); i++) {
                    JSONObject f = data.getJSONObject(i);
                    if (any == null || f.optString("fileDate").compareTo(any.optString("fileDate")) > 0) any = f;
                    if (f.optInt("releaseType") == 1 && (release == null || f.optString("fileDate").compareTo(release.optString("fileDate")) > 0)) release = f;
                }
                chosen = release != null ? release : any;
            }
            if (chosen == null) throw new Game.Fail("It has no file for Minecraft " + version + ("mod".equals(kind) ? " with " + name(loader) : "") + ".");
            String dl = chosen.optString("downloadUrl", "");
            if (dl.isEmpty() || "null".equals(dl)) {
                throw new Game.Fail("Its author doesn't let other apps download it. Get it on CurseForge instead.");
            }
            String sha1 = null;
            JSONArray hashes = chosen.optJSONArray("hashes");
            for (int i = 0; hashes != null && i < hashes.length(); i++) {
                if (hashes.getJSONObject(i).optInt("algo") == 1) sha1 = hashes.getJSONObject(i).optString("value");
            }
            JSONArray deps = new JSONArray(), cd = chosen.optJSONArray("dependencies");
            for (int i = 0; cd != null && i < cd.length(); i++) {
                JSONObject d = cd.getJSONObject(i);
                if (d.optInt("relationType") == 3) deps.put(String.valueOf(d.optLong("modId")));
            }
            return new JSONObject().put("file", String.valueOf(chosen.optLong("id"))).put("filename", chosen.optString("fileName"))
                    .put("url", dl).put("sha1", sha1).put("versionName", chosen.optString("displayName")).put("deps", deps);
        }
        JSONObject chosen = null;
        if (fileId != null) {
            chosen = (JSONObject) json(MODRINTH + "/version/" + q(fileId));
        } else {
            StringBuilder url = new StringBuilder(MODRINTH + "/project/" + q(project) + "/version?game_versions="
                    + q(new JSONArray().put(version).toString()));
            if ("mod".equals(kind)) url.append("&loaders=").append(q(new JSONArray(loaders(loader)).toString()));
            JSONArray vs = (JSONArray) json(url.toString());
            for (int i = 0; i < vs.length() && chosen == null; i++) if ("release".equals(vs.getJSONObject(i).optString("version_type"))) chosen = vs.getJSONObject(i);
            if (chosen == null && vs.length() > 0) chosen = vs.getJSONObject(0);
        }
        if (chosen == null) throw new Game.Fail("It has no version for Minecraft " + version + ("mod".equals(kind) ? " with " + name(loader) : "") + ".");
        JSONArray files = chosen.optJSONArray("files");
        JSONObject file = null;
        for (int i = 0; files != null && i < files.length(); i++) {
            if (file == null || files.getJSONObject(i).optBoolean("primary")) file = files.getJSONObject(i);
        }
        if (file == null) throw new Game.Fail("That version has no file.");
        JSONArray deps = new JSONArray(), md = chosen.optJSONArray("dependencies");
        for (int i = 0; md != null && i < md.length(); i++) {
            JSONObject d = md.getJSONObject(i);
            if ("required".equals(d.optString("dependency_type")) && !d.optString("project_id").isEmpty() && !"null".equals(d.optString("project_id"))) {
                deps.put(d.optString("project_id"));
            }
        }
        JSONObject h = file.optJSONObject("hashes");
        return new JSONObject().put("file", chosen.optString("id")).put("filename", file.optString("filename"))
                .put("url", file.optString("url")).put("sha1", h == null ? null : h.optString("sha1", null))
                .put("versionName", chosen.optString("version_number")).put("deps", deps);
    }

    static String name(String loader) {
        return "quilt".equals(loader) ? "Quilt" : "fabric".equals(loader) ? "Fabric" : "no mod loader";
    }

    /** Installs a project (a given file of it, or the newest that fits) and its required dependencies; their titles. */
    static JSONArray install(Context c, String source, String kind, String project, String fileId, String title, String icon) throws Exception {
        if (Game.running(c)) throw new Game.Fail("The game is running. Install once it has stopped.");
        JSONObject m = manifest(c);
        JSONArray names = new JSONArray();
        installOne(c, m, source, kind, project, fileId, title, icon, names, new HashSet<>(), 0);
        save(c, m);
        return names;
    }

    private static void installOne(Context c, JSONObject m, String source, String kind, String project, String fileId, String title,
                                   String icon, JSONArray names, Set<String> seen, int depth) throws Exception {
        if (!seen.add(project) || depth > 8) return;
        JSONObject had = find(m, source, project);
        if (depth > 0 && had != null) return;
        JSONObject f = pick(c, source, kind, project, fileId);
        if (title == null || title.isEmpty() || icon == null) {
            try {
                JSONObject p = "curseforge".equals(source)
                        ? cfHit(((JSONObject) json(CURSEFORGE + "/mods/" + q(project))).getJSONObject("data"))
                        : (JSONObject) json(MODRINTH + "/project/" + q(project));
                if (title == null || title.isEmpty()) title = p.optString("title");
                if (icon == null) icon = p.has("icon") ? p.optString("icon") : p.optString("icon_url");
            } catch (Exception ignored) {
            }
        }
        String filename = new File(f.getString("filename")).getName();
        if (filename.isEmpty() || filename.startsWith(".")) throw new Game.Fail("That file has no usable name.");
        File dir = new File(Game.gameDir(c), folder(kind));
        // Required dependencies first, so a mod is never there without them.
        JSONArray deps = f.getJSONArray("deps");
        for (int i = 0; i < deps.length(); i++) installOne(c, m, source, "mod", deps.getString(i), null, null, null, names, seen, depth + 1);
        download(f.getString("url"), new File(dir, filename), f.optString("sha1", null));
        if (had != null) {
            String old = had.optString("filename");
            if (!old.equals(filename)) {
                Game.deleteTree(new File(dir, old));
                Game.deleteTree(new File(dir, old + ".disabled"));
            }
            JSONArray items = m.getJSONArray("items");
            for (int i = 0; i < items.length(); i++) if (items.get(i) == had) items.remove(i);
        }
        m.getJSONArray("items").put(new JSONObject().put("source", source).put("project", project).put("file", f.getString("file"))
                .put("kind", kind).put("filename", filename).put("title", title == null || title.isEmpty() ? filename : title)
                .put("icon", icon == null ? "" : icon).put("versionName", f.optString("versionName")).put("enabled", true)
                .put("game", JavaEngine.version(c)).put("loader", JavaEngine.loader(c)));
        names.put(title == null || title.isEmpty() ? filename : title);
    }

    // ---------- installed ----------

    /**
     * What's in the profile: Vesper's installs (with their source) and any other file in mods, resourcepacks and
     * shaderpacks (added from the phone or by hand): [{source, project, kind, filename, title, icon, versionName,
     * enabled}]. The Rust engine shares the packs, and has its own mods (.hmod in horizon-mods) in place of .jar ones.
     */
    static JSONArray installed(Context c) throws JSONException {
        boolean rust = !"java".equals(JavaEngine.engine(c));
        JSONObject m = manifest(c);
        JSONArray items = m.getJSONArray("items"), out = new JSONArray();
        Set<String> known = new HashSet<>();
        boolean changed = false;
        for (int i = items.length() - 1; i >= 0; i--) {
            JSONObject it = items.getJSONObject(i);
            File dir = new File(Game.gameDir(c), folder(it.optString("kind")));
            String fn = it.optString("filename");
            boolean on = new File(dir, fn).isFile(), off = new File(dir, fn + ".disabled").isFile();
            if (!on && !off) {
                // Deleted by hand.
                items.remove(i);
                changed = true;
                continue;
            }
            it.put("enabled", on);
            known.add(it.optString("kind") + "/" + fn);
        }
        if (changed) save(c, m);
        for (int i = 0; i < items.length(); i++) {
            if (!rust || !"mod".equals(items.getJSONObject(i).optString("kind"))) out.put(items.getJSONObject(i));
        }
        for (String kind : new String[]{rust ? "hmod" : "mod", "resourcepack", "shader"}) {
            File[] files = new File(Game.gameDir(c), folder(kind)).listFiles();
            for (File f : files == null ? new File[0] : files) {
                String fn = f.getName();
                boolean off = fn.endsWith(".disabled");
                String base = off ? fn.substring(0, fn.length() - ".disabled".length()) : fn;
                if (known.contains(kind + "/" + base) || fn.endsWith(".part") || fn.startsWith(".")) continue;
                String lower = base.toLowerCase(Locale.ROOT);
                if ("mod".equals(kind) && !lower.endsWith(".jar")) continue;
                // The game keeps a shader pack's options beside it (<name>.txt).
                if ("shader".equals(kind) && lower.endsWith(".txt")) continue;
                if ("hmod".equals(kind)) {
                    if (!lower.endsWith(".hmod")) continue;
                    try {
                        OwnFiles.Info mod = OwnFiles.inspect(f, base, true);
                        out.put(new JSONObject().put("source", "file").put("project", "").put("kind", kind).put("filename", base)
                                .put("title", mod.title).put("icon", "").put("versionName", mod.version).put("enabled", Game.modOn(c, mod.id)));
                    } catch (Game.Fail ignored) {
                        // The game can't read it either.
                    }
                    continue;
                }
                out.put(new JSONObject().put("source", "file").put("project", "").put("kind", kind).put("filename", base)
                        .put("title", base).put("icon", "").put("versionName", "").put("enabled", !off));
            }
        }
        return out;
    }

    /** Switches one off (renamed .disabled, so the game skips it) or back on; whether it's on. */
    static boolean toggle(Context c, String kind, String filename) {
        if (Game.running(c)) throw new Game.Fail("The game is running. Change mods once it has stopped.");
        File dir = new File(Game.gameDir(c), folder(kind));
        String fn = new File(filename).getName();
        File on = new File(dir, fn), off = new File(dir, fn + ".disabled");
        if ("hmod".equals(kind)) {
            if (!on.isFile()) throw new Game.Fail(fn + " isn't there any more.");
            String id = OwnFiles.inspect(on, fn, true).id;
            return Game.setModOn(c, id, !Game.modOn(c, id));
        }
        if (on.isFile()) {
            if (!on.renameTo(off)) throw new Game.Fail("Couldn't switch it off.");
            return false;
        }
        if (off.isFile()) {
            if (!off.renameTo(on)) throw new Game.Fail("Couldn't switch it on.");
            return true;
        }
        throw new Game.Fail(fn + " isn't there any more.");
    }

    /** Copies one of the player's own files into the profile (`f` is a copy to move): {title, kind}. */
    static JSONObject add(Context c, File f, String name) throws JSONException {
        if (Game.running(c)) throw new Game.Fail("The game is running. Add packs and mods once it has stopped.");
        OwnFiles.Info info = OwnFiles.inspect(f, name, !"java".equals(JavaEngine.engine(c)));
        File dir = new File(Game.gameDir(c), folder(info.kind)), dest = new File(dir, name);
        JSONArray items = manifest(c).getJSONArray("items");
        for (int i = 0; i < items.length(); i++) {
            JSONObject it = items.getJSONObject(i);
            if (info.kind.equals(it.optString("kind")) && name.equals(it.optString("filename"))) {
                throw new Game.Fail(it.optString("title", name) + " is installed from the library already. Remove it first.");
            }
        }
        //noinspection ResultOfMethodCallIgnored
        dir.mkdirs();
        if ("hmod".equals(info.kind)) {
            // Another file of the same mod would be a second copy of it: the new one replaces it.
            File[] files = dir.listFiles();
            for (File other : files == null ? new File[0] : files) {
                if (!other.getName().toLowerCase(Locale.ROOT).endsWith(".hmod")) continue;
                try {
                    if (info.id.equals(OwnFiles.inspect(other, other.getName(), true).id)) Game.deleteTree(other);
                } catch (Game.Fail ignored) {
                }
            }
        }
        Game.deleteTree(dest);
        Game.deleteTree(new File(dir, name + ".disabled"));
        if (!f.renameTo(dest)) throw new Game.Fail("Couldn't save " + name + ".");
        if (info.id != null) Game.setModOn(c, info.id, true);
        return new JSONObject().put("title", info.title).put("kind", info.kind);
    }

    static void remove(Context c, String kind, String filename) throws JSONException {
        if (Game.running(c)) throw new Game.Fail("The game is running. Remove mods once it has stopped.");
        File dir = new File(Game.gameDir(c), folder(kind));
        String fn = new File(filename).getName();
        if ("hmod".equals(kind) && new File(dir, fn).isFile()) {
            try {
                Game.setModOn(c, OwnFiles.inspect(new File(dir, fn), fn, true).id, false);
            } catch (Game.Fail ignored) {
            }
        }
        Game.deleteTree(new File(dir, fn));
        Game.deleteTree(new File(dir, fn + ".disabled"));
        JSONObject m = manifest(c);
        JSONArray items = m.getJSONArray("items");
        for (int i = items.length() - 1; i >= 0; i--) {
            JSONObject it = items.getJSONObject(i);
            if (kind.equals(it.optString("kind")) && fn.equals(it.optString("filename"))) items.remove(i);
        }
        save(c, m);
    }

    /** Brings each of Vesper's installs to its newest file for the version and loader picked: {updated, error}. */
    static JSONObject updateAll(Context c) throws Exception {
        if (Game.running(c)) throw new Game.Fail("The game is running. Update once it has stopped.");
        JSONObject m = manifest(c);
        JSONArray items = m.getJSONArray("items");
        List<JSONObject> list = new ArrayList<>();
        for (int i = 0; i < items.length(); i++) list.add(items.getJSONObject(i));
        int updated = 0;
        String error = null;
        for (JSONObject it : list) {
            try {
                JSONObject f = pick(c, it.optString("source"), it.optString("kind"), it.optString("project"), null);
                if (f.getString("file").equals(it.optString("file"))) continue;
                boolean wasOn = new File(new File(Game.gameDir(c), folder(it.optString("kind"))), it.optString("filename")).isFile();
                installOne(c, m, it.optString("source"), it.optString("kind"), it.optString("project"), f.getString("file"),
                        it.optString("title"), it.optString("icon"), new JSONArray(), new HashSet<>(), 0);
                if (!wasOn) toggle(c, it.optString("kind"), f.getString("filename"));
                updated++;
            } catch (Exception e) {
                if (error == null) error = it.optString("title") + ": " + e.getMessage();
            }
        }
        save(c, m);
        return new JSONObject().put("updated", updated).put("error", error == null ? JSONObject.NULL : error);
    }
}
