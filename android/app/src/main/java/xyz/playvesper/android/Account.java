package xyz.playvesper.android;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.KeyStore;
import java.util.Iterator;
import java.util.Map;
import java.util.TreeMap;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * Microsoft sign-in for Java Edition, the same flow as desktop Vesper (src-tauri/src/auth.rs) and Vesper for iOS
 * (VesperAccount.m): a device code from Microsoft (the player enters it at microsoft.com/link), then Xbox Live,
 * XSTS and Minecraft services. Only the refresh token and the current Minecraft token are kept, encrypted with a
 * key in the Android Keystore that never leaves this device. Horizon gets the session as a one-time file at Play.
 * Everything here blocks: it's only called on the launcher's worker threads.
 */
final class Account {
    // Vesper's Azure application (client) ID, the same public identifier desktop Vesper uses. Not a secret.
    private static final String CLIENT_ID = "c5249c24-698c-49e5-b047-eb7ae88913a4";
    private static final String SCOPE = "XboxLive.signin offline_access";
    private static final String TENANT = "https://login.microsoftonline.com/consumers/oauth2/v2.0";
    private static final String KEY_ALIAS = "vesper-account";
    private static final String FILE = "account.bin";

    private static volatile boolean cancelled;

    private Account() {
    }

    // ---------- HTTP ----------

    private static final class Reply {
        final int status;
        final JSONObject json;

        Reply(int status, JSONObject json) {
            this.status = status;
            this.json = json;
        }
    }

    private static Reply send(String url, String method, String contentType, byte[] body, String bearer) throws IOException {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        try {
            c.setConnectTimeout(30000);
            c.setReadTimeout(30000);
            c.setRequestMethod(method);
            c.setRequestProperty("Accept", "application/json");
            if (bearer != null) c.setRequestProperty("Authorization", "Bearer " + bearer);
            if (body != null) {
                c.setDoOutput(true);
                c.setRequestProperty("Content-Type", contentType);
                try (OutputStream out = c.getOutputStream()) {
                    out.write(body);
                }
            }
            int status = c.getResponseCode();
            InputStream in = status >= 400 ? c.getErrorStream() : c.getInputStream();
            String text = in == null ? "" : read(in);
            JSONObject json;
            try {
                json = text.isEmpty() ? new JSONObject() : new JSONObject(text);
            } catch (JSONException e) {
                throw new IOException("The server sent something that isn't JSON (" + status + ").");
            }
            return new Reply(status, json);
        } finally {
            c.disconnect();
        }
    }

    private static String read(InputStream in) throws IOException {
        try (InputStream s = in) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            for (int n; (n = s.read(buf)) > 0; ) out.write(buf, 0, n);
            return out.toString("UTF-8");
        }
    }

    private static JSONObject postForm(String url, Map<String, String> form) throws IOException {
        StringBuilder b = new StringBuilder();
        for (Map.Entry<String, String> e : form.entrySet()) {
            if (b.length() > 0) b.append('&');
            b.append(URLEncoder.encode(e.getKey(), "UTF-8")).append('=').append(URLEncoder.encode(e.getValue(), "UTF-8"));
        }
        return send(url, "POST", "application/x-www-form-urlencoded", b.toString().getBytes(StandardCharsets.UTF_8), null).json;
    }

    private static JSONObject postJSON(String url, JSONObject json) throws IOException {
        return send(url, "POST", "application/json", json.toString().getBytes(StandardCharsets.UTF_8), null).json;
    }

    private static Map<String, String> form(String... kv) {
        Map<String, String> m = new TreeMap<>();
        for (int i = 0; i + 1 < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }

    private static String str(JSONObject o, String k) {
        String s = o == null ? "" : o.optString(k, "");
        return s.isEmpty() ? null : s;
    }

    // ---------- Storage: AES-GCM with a Keystore key ----------

    private static SecretKey key() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(KEY_ALIAS)) return ((KeyStore.SecretKeyEntry) ks.getEntry(KEY_ALIAS, null)).getSecretKey();
        KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        g.init(new KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build());
        return g.generateKey();
    }

    private static File file(Context c) {
        return new File(c.getFilesDir(), FILE);
    }

    private static synchronized JSONObject load(Context c) {
        File f = file(c);
        if (!f.isFile()) return new JSONObject();
        try {
            ByteBuffer data = ByteBuffer.wrap(Files.readAllBytes(f.toPath()));
            byte[] iv = new byte[data.get() & 0xff];
            data.get(iv);
            byte[] sealed = new byte[data.remaining()];
            data.get(sealed);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, iv));
            return new JSONObject(new String(cipher.doFinal(sealed), StandardCharsets.UTF_8));
        } catch (Exception e) {
            // Unreadable (the key is gone after a restore, or the file is damaged): signed out.
            return new JSONObject();
        }
    }

    private static synchronized void save(Context c, JSONObject stored) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key());
        byte[] iv = cipher.getIV();
        byte[] sealed = cipher.doFinal(stored.toString().getBytes(StandardCharsets.UTF_8));
        File f = file(c), tmp = new File(f.getPath() + ".tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(iv.length);
            out.write(iv);
            out.write(sealed);
            out.getFD().sync();
        }
        if (!tmp.renameTo(f)) throw new IOException("Couldn't save the account.");
    }

    // ---------- Xbox / Minecraft chain (auth.rs xbox_chain) ----------

    private static String skinOf(JSONObject profile) {
        JSONArray skins = profile.optJSONArray("skins");
        if (skins == null || skins.length() == 0) return "";
        JSONObject skin = null;
        for (int i = 0; i < skins.length(); i++) {
            JSONObject s = skins.optJSONObject(i);
            if (s != null && "ACTIVE".equals(s.optString("state"))) {
                skin = s;
                break;
            }
        }
        if (skin == null) skin = skins.optJSONObject(0);
        String url = skin == null ? "" : skin.optString("url", "");
        return url.startsWith("http://") ? "https://" + url.substring(7) : url;
    }

    /** {name, uuid, skin, mc_token, mc_expires}. */
    private static JSONObject xboxChain(String msAccess) throws Exception {
        JSONObject xbl = postJSON("https://user.auth.xboxlive.com/user/authenticate", new JSONObject()
                .put("Properties", new JSONObject().put("AuthMethod", "RPS").put("SiteName", "user.auth.xboxlive.com")
                        .put("RpsTicket", "d=" + msAccess))
                .put("RelyingParty", "http://auth.xboxlive.com").put("TokenType", "JWT"));
        String xblToken = str(xbl, "Token");
        if (xblToken == null) throw new Game.Fail("Xbox Live sign-in failed.");

        JSONObject xsts = postJSON("https://xsts.auth.xboxlive.com/xsts/authorize", new JSONObject()
                .put("Properties", new JSONObject().put("SandboxId", "RETAIL").put("UserTokens", new JSONArray().put(xblToken)))
                .put("RelyingParty", "rp://api.minecraftservices.com/").put("TokenType", "JWT"));
        if (xsts.has("XErr")) {
            long x = xsts.optLong("XErr");
            throw new Game.Fail(x == 2148916233L ? "This Microsoft account has no Xbox profile. Sign in once at minecraft.net to create one."
                    : x == 2148916235L ? "Xbox Live is not available in your country or region."
                    : x == 2148916238L ? "This is a child account. An adult must add it to a Microsoft family before it can play."
                    : "Xbox sign-in was refused (code " + x + ").");
        }
        String xtoken = str(xsts, "Token");
        JSONObject claims = xsts.optJSONObject("DisplayClaims");
        JSONArray xui = claims == null ? null : claims.optJSONArray("xui");
        String uhs = xui == null || xui.length() == 0 ? null : str(xui.optJSONObject(0), "uhs");
        if (xtoken == null || uhs == null) throw new Game.Fail("Xbox sign-in failed (XSTS).");

        JSONObject mc = postJSON("https://api.minecraftservices.com/authentication/login_with_xbox",
                new JSONObject().put("identityToken", "XBL3.0 x=" + uhs + ";" + xtoken));
        String token = str(mc, "access_token");
        if (token == null) {
            String why = str(mc, "errorMessage");
            throw new Game.Fail("Minecraft sign-in was refused: " + (why != null ? why : "unknown error"));
        }
        long expiresIn = mc.optLong("expires_in", 86400);
        long expires = System.currentTimeMillis() / 1000 + Math.max(0, expiresIn - 60);

        Reply prof = send("https://api.minecraftservices.com/minecraft/profile", "GET", null, null, token);
        if (prof.status == 404) throw new Game.Fail("This account does not own Minecraft: Java Edition.");
        String uuid = str(prof.json, "id");
        if (uuid == null) throw new Game.Fail("Couldn't read the Minecraft profile (" + prof.status + ").");
        String name = str(prof.json, "name");
        return new JSONObject().put("name", name != null ? name : "Player").put("uuid", uuid).put("skin", skinOf(prof.json))
                .put("mc_token", token).put("mc_expires", expires);
    }

    private static JSONObject publicInfo(JSONObject stored) throws JSONException {
        if (str(stored, "refresh_token") == null) return new JSONObject().put("signedIn", false);
        return new JSONObject().put("signedIn", true).put("name", stored.optString("name", "Player"))
                .put("uuid", stored.optString("uuid")).put("skin", stored.optString("skin"));
    }

    // ---------- API (the page's account_* commands) ----------

    /** {signedIn, name, uuid, skin}; never a token. */
    static JSONObject status(Context c) throws JSONException {
        return publicInfo(load(c));
    }

    /** {user_code, verification_uri, device_code, interval, expires_in}. */
    static JSONObject loginStart() throws Exception {
        cancelled = false;
        JSONObject r;
        try {
            r = postForm(TENANT + "/devicecode", form("client_id", CLIENT_ID, "scope", SCOPE));
        } catch (IOException e) {
            throw new Game.Fail("Couldn't reach Microsoft. Check your connection.");
        }
        if (str(r, "error") != null) {
            throw new Game.Fail("Microsoft refused the request: " + r.optString("error_description") + " (" + r.optString("error") + ")");
        }
        String uri = str(r, "verification_uri");
        return new JSONObject().put("user_code", r.optString("user_code")).put("verification_uri", uri != null ? uri : "https://www.microsoft.com/link")
                .put("device_code", r.optString("device_code")).put("interval", r.optInt("interval", 5))
                .put("expires_in", r.optInt("expires_in", 900));
    }

    static void loginCancel() {
        cancelled = true;
    }

    /** Polls Microsoft until the player finished signing in, then fetches the Minecraft profile. */
    static JSONObject loginFinish(Context c, String deviceCode, int interval, int expiresIn) throws Exception {
        if (deviceCode == null || deviceCode.isEmpty()) throw new Game.Fail("No sign-in code.");
        long deadline = System.currentTimeMillis() + Math.max(60, expiresIn) * 1000L;
        int every = Math.max(3, interval);
        for (; ; ) {
            Thread.sleep(every * 1000L);
            if (cancelled) throw new Game.Fail("Sign-in cancelled");
            if (System.currentTimeMillis() > deadline) throw new Game.Fail("The sign-in code expired. Start again.");
            JSONObject r;
            try {
                r = postForm(TENANT + "/token", form("grant_type", "urn:ietf:params:oauth:grant-type:device_code",
                        "client_id", CLIENT_ID, "device_code", deviceCode));
            } catch (IOException e) {
                continue; // offline for a moment (the browser in front, a network switch): try again
            }
            String e = str(r, "error");
            if ("authorization_pending".equals(e)) continue;
            if ("slow_down".equals(e)) {
                every += 5;
                continue;
            }
            if (e != null) throw new Game.Fail("Sign-in failed: " + r.optString("error_description") + " (" + e + ")");
            String access = str(r, "access_token"), refresh = str(r, "refresh_token");
            if (access == null || refresh == null) throw new Game.Fail("Microsoft returned no token.");
            JSONObject stored = xboxChain(access);
            stored.put("refresh_token", refresh);
            save(c, stored);
            return publicInfo(stored);
        }
    }

    static void signOut(Context c) {
        //noinspection ResultOfMethodCallIgnored
        file(c).delete();
    }

    /** A fresh session for Horizon: {name, uuid, access_token, user_type}, refreshing the Minecraft token when needed. */
    static JSONObject session(Context c) throws Exception {
        JSONObject stored = load(c);
        String refresh = str(stored, "refresh_token");
        if (refresh == null) throw new Game.Fail("Not signed in.");
        long now = System.currentTimeMillis() / 1000;
        if (str(stored, "mc_token") == null || stored.optLong("mc_expires") < now + 300) {
            JSONObject r;
            try {
                r = postForm(TENANT + "/token", form("grant_type", "refresh_token", "client_id", CLIENT_ID,
                        "refresh_token", refresh, "scope", SCOPE));
            } catch (IOException e) {
                throw new Game.Fail("Couldn't reach Microsoft: " + e.getMessage() + ". Play offline, or try again.");
            }
            String access = str(r, "access_token");
            if (access == null) throw new Game.Fail("Your Microsoft sign-in has expired. Sign in again.");
            JSONObject chain = xboxChain(access);
            for (Iterator<String> it = chain.keys(); it.hasNext(); ) {
                String k = it.next();
                stored.put(k, chain.get(k));
            }
            String newRefresh = str(r, "refresh_token");
            if (newRefresh != null) stored.put("refresh_token", newRefresh);
            save(c, stored);
        }
        return new JSONObject().put("name", stored.optString("name", "Player")).put("uuid", stored.optString("uuid"))
                .put("access_token", stored.getString("mc_token")).put("user_type", "msa");
    }
}
