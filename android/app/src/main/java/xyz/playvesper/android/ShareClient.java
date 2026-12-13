package xyz.playvesper.android;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.DataInputStream;
import java.io.EOFException;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * Get from computer: desktop Vesper's "Send to iPhone" (src-tauri/src/phone.rs) hands its prepared Rust
 * resources to a phone on the same network. The computer advertises `_vesper-share._tcp` and shows a code; this
 * fetches GET /v1/info, then /v1/resources (one stream: "VSPR1\n", then per file a u16 path length, the path, a
 * u64 size and the bytes, big-endian; then a u16 0 and the SHA-256 of everything before), then /v1/done.
 * Everything is written to Horizon/resources.incoming and swapped in only when the checksum matches.
 */
final class ShareClient {
    private static final String SERVICE = "_vesper-share._tcp";
    private static final byte[] MAGIC = "VSPR1\n".getBytes(StandardCharsets.US_ASCII);

    private final Context context;
    private NsdManager nsd;
    private NsdManager.DiscoveryListener discovery;
    private WifiManager.MulticastLock lock;
    private final List<JSONObject> found = new ArrayList<>();
    private final ArrayDeque<NsdServiceInfo> toResolve = new ArrayDeque<>();
    private boolean resolving;
    private volatile boolean receiving, cancelled;

    ShareClient(Context context) {
        this.context = context.getApplicationContext();
    }

    // ---------- finding computers ----------

    /** Looks for computers sharing; `found` gets the whole list each time it changes. */
    synchronized void browse(Consumer<JSONArray> onFound) {
        stopBrowse();
        found.clear();
        nsd = (NsdManager) context.getSystemService(Context.NSD_SERVICE);
        WifiManager wifi = (WifiManager) context.getSystemService(Context.WIFI_SERVICE);
        if (wifi != null) {
            lock = wifi.createMulticastLock("vesper-share");
            lock.setReferenceCounted(false);
            lock.acquire();
        }
        discovery = new NsdManager.DiscoveryListener() {
            @Override public void onStartDiscoveryFailed(String type, int code) {}
            @Override public void onStopDiscoveryFailed(String type, int code) {}
            @Override public void onDiscoveryStarted(String type) {}
            @Override public void onDiscoveryStopped(String type) {}

            @Override
            public void onServiceFound(NsdServiceInfo info) {
                synchronized (ShareClient.this) {
                    toResolve.add(info);
                    resolveNext(onFound);
                }
            }

            @Override
            public void onServiceLost(NsdServiceInfo info) {
                synchronized (ShareClient.this) {
                    found.removeIf(o -> o.optString("name").equals(info.getServiceName()));
                    onFound.accept(new JSONArray(found));
                }
            }
        };
        try {
            nsd.discoverServices(SERVICE, NsdManager.PROTOCOL_DNS_SD, discovery);
        } catch (RuntimeException e) {
            discovery = null;
        }
    }

    // NsdManager resolves one service at a time.
    @SuppressWarnings("deprecation")
    private void resolveNext(Consumer<JSONArray> onFound) {
        if (resolving || toResolve.isEmpty() || nsd == null) return;
        resolving = true;
        nsd.resolveService(toResolve.poll(), new NsdManager.ResolveListener() {
            @Override
            public void onResolveFailed(NsdServiceInfo info, int code) {
                synchronized (ShareClient.this) {
                    resolving = false;
                    resolveNext(onFound);
                }
            }

            @Override
            public void onServiceResolved(NsdServiceInfo info) {
                synchronized (ShareClient.this) {
                    resolving = false;
                    if (info.getHost() != null) {
                        String host = info.getHost().getHostAddress();
                        found.removeIf(o -> o.optString("name").equals(info.getServiceName()));
                        try {
                            found.add(new JSONObject().put("name", info.getServiceName()).put("host", host).put("port", info.getPort()));
                        } catch (JSONException ignored) {
                        }
                        onFound.accept(new JSONArray(found));
                    }
                    resolveNext(onFound);
                }
            }
        });
    }

    synchronized void stopBrowse() {
        if (nsd != null && discovery != null) {
            try {
                nsd.stopServiceDiscovery(discovery);
            } catch (RuntimeException ignored) {
            }
        }
        discovery = null;
        toResolve.clear();
        resolving = false;
        if (lock != null && lock.isHeld()) lock.release();
        lock = null;
    }

    // ---------- receiving ----------

    void cancel() {
        cancelled = true;
    }

    private static HttpURLConnection open(String host, int port, String path, String code) throws IOException {
        String h = host.contains(":") && !host.startsWith("[") ? "[" + host + "]" : host;
        HttpURLConnection c = (HttpURLConnection) new URL("http", h, port, path).openConnection();
        c.setRequestProperty("X-Vesper-Code", code);
        c.setConnectTimeout(8000);
        c.setReadTimeout(60000);
        c.setUseCaches(false);
        return c;
    }

    private static String errorOf(HttpURLConnection c) {
        try (InputStream in = c.getErrorStream()) {
            if (in == null) return null;
            byte[] b = readAll(in);
            return new JSONObject(new String(b, StandardCharsets.UTF_8)).optString("error", null);
        } catch (Exception e) {
            return null;
        }
    }

    /** Receives the resources; `progress` gets (bytes so far, bytes in all). Returns {files, bytes}. */
    JSONObject receive(String host, int port, String code, BiConsumer<Long, Long> progress) throws Exception {
        if (host == null || host.isEmpty() || port <= 0 || port > 65535) throw new Game.Fail("Enter the computer's address, like 192.168.1.20:53111.");
        synchronized (this) {
            if (receiving) throw new Game.Fail("A transfer is already running.");
            receiving = true;
            cancelled = false;
        }
        File horizon = Game.horizonDir(context);
        File incoming = new File(horizon, "resources.incoming");
        try {
            HttpURLConnection info = open(host, port, "/v1/info", code);
            int status;
            try {
                status = info.getResponseCode();
            } catch (IOException e) {
                throw new Game.Fail("Couldn't reach the computer. Keep both on the same Wi-Fi, with Send to iPhone open there.");
            }
            if (status == 403) {
                String why = errorOf(info);
                throw new Game.Fail(why != null ? why : "That code is not the one on the computer.");
            }
            if (status != 200) throw new Game.Fail("The computer answered " + status + ".");
            JSONObject about;
            try (InputStream in = info.getInputStream()) {
                about = new JSONObject(new String(readAll(in), StandardCharsets.UTF_8));
            }
            long total = about.optLong("bytes", 0);

            Game.deleteTree(incoming);
            incoming.mkdirs();
            HttpURLConnection res = open(host, port, "/v1/resources", code);
            if (res.getResponseCode() != 200) throw new Game.Fail("The computer answered " + res.getResponseCode() + ".");
            long length = res.getContentLengthLong();
            if (length > 0) total = length;
            int files = 0;
            MessageDigest sha = MessageDigest.getInstance("SHA-256");
            String canonical = incoming.getCanonicalPath() + File.separator;
            try (InputStream raw = new BufferedInputStream(res.getInputStream(), 1 << 20)) {
                CountingInputStream counted = new CountingInputStream(raw);
                DataInputStream in = new DataInputStream(new DigestInputStream(counted, sha));
                byte[] magic = new byte[MAGIC.length];
                in.readFully(magic);
                if (!Arrays.equals(magic, MAGIC)) throw new Game.Fail("That isn't Vesper on the other end.");
                byte[] buf = new byte[1 << 20];
                long last = 0;
                while (true) {
                    if (cancelled) throw new Game.Fail("cancelled");
                    int len = in.readUnsignedShort();
                    if (len == 0) break;
                    byte[] name = new byte[len];
                    in.readFully(name);
                    String rel = new String(name, StandardCharsets.UTF_8);
                    long size = in.readLong();
                    File out = new File(incoming, rel);
                    // Only into the folder: no absolute paths, no "..".
                    if (rel.startsWith("/") || rel.contains("\\") || Arrays.asList(rel.split("/")).contains("..")
                            || !out.getCanonicalPath().startsWith(canonical) || size < 0) {
                        throw new Game.Fail("The computer sent a file outside the resources folder.");
                    }
                    out.getParentFile().mkdirs();
                    try (OutputStream o = new FileOutputStream(out)) {
                        long left = size;
                        while (left > 0) {
                            int n = in.read(buf, 0, (int) Math.min(buf.length, left));
                            if (n < 0) throw new EOFException();
                            o.write(buf, 0, n);
                            left -= n;
                            if (counted.count - last > 512 * 1024) {
                                last = counted.count;
                                progress.accept(counted.count, total);
                            }
                        }
                    }
                    files++;
                }
                byte[] want = sha.digest(); // everything before the trailer
                byte[] got = new byte[32];
                new DataInputStream(counted).readFully(got);
                if (!MessageDigest.isEqual(want, got)) throw new Game.Fail("The files arrived damaged (checksum mismatch). Try again.");
                progress.accept(counted.count, total);
            } catch (EOFException e) {
                throw new Game.Fail("The transfer stopped before the end. Try again.");
            }
            if (!new File(incoming, "horizon-resources.json").isFile()) throw new Game.Fail("Those weren't Horizon's resources.");

            // Swap only now, so a failed transfer leaves the old resources (if any) as they were.
            File dest = new File(horizon, "resources"), old = new File(horizon, "resources.old");
            Game.deleteTree(old);
            if (dest.exists() && !dest.renameTo(old)) throw new Game.Fail("Couldn't replace the old resources.");
            if (!incoming.renameTo(dest)) {
                old.renameTo(dest);
                throw new Game.Fail("Couldn't save the resources.");
            }
            Game.deleteTree(old);
            // Tells the computer it can close its window.
            try {
                HttpURLConnection done = open(host, port, "/v1/done", code);
                done.getResponseCode();
                done.disconnect();
            } catch (IOException ignored) {
            }
            return new JSONObject().put("files", files).put("bytes", total);
        } finally {
            Game.deleteTree(incoming);
            synchronized (this) {
                receiving = false;
            }
        }
    }

    /** All of a stream (InputStream.readAllBytes is Android 13 and later). */
    static byte[] readAll(InputStream in) throws IOException {
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        byte[] b = new byte[16384];
        int n;
        while ((n = in.read(b)) > 0) out.write(b, 0, n);
        return out.toByteArray();
    }

    private static final class CountingInputStream extends java.io.FilterInputStream {
        long count;

        CountingInputStream(InputStream in) {
            super(in);
        }

        @Override
        public int read() throws IOException {
            int b = super.read();
            if (b >= 0) count++;
            return b;
        }

        @Override
        public int read(byte[] b, int off, int len) throws IOException {
            int n = super.read(b, off, len);
            if (n > 0) count += n;
            return n;
        }
    }
}
