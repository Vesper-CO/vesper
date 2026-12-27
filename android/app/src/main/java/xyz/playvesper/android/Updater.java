package xyz.playvesper.android;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.net.ConnectivityManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.security.MessageDigest;
import java.util.Locale;

/**
 * Updates Vesper from inside the app: the release's .apk goes straight into an install session of Android's own
 * package installer (no second copy on the phone), and is only installed if its SHA-256 is the one GitHub lists for
 * it. Android checks that it has the same signature as the installed app. Where Android allows it (12 and newer,
 * once Vesper installed itself before) it doesn't ask again; otherwise it shows its own confirmation.
 * The page hears about it as "update-progress" events: {stage, got, total, error}.
 */
final class Updater {
    static final String FROM = "https://github.com/Vesper-CO/vesper/releases/download/";
    private static final int TRIES = 6;

    interface Listener {
        void changed(JSONObject state);
    }

    static volatile Listener listener;
    private static final Object LOCK = new Object();
    private static boolean busy;
    private static volatile boolean cancelled;
    // The update waiting for the player to allow installs in Android's settings.
    private static JSONObject waiting;

    private Updater() {}

    static boolean metered(Context c) {
        ConnectivityManager cm = (ConnectivityManager) c.getSystemService(Context.CONNECTIVITY_SERVICE);
        return cm != null && cm.isActiveNetworkMetered();
    }

    /** Starts {url, size, sha256}, or asks for the permission first. Returns {state: "started" | "permission"}. */
    static JSONObject start(Activity activity, JSONObject update) throws Exception {
        Context app = activity.getApplicationContext();
        String url = update.optString("url"), sha = update.optString("sha256").toLowerCase(Locale.ROOT);
        long size = update.optLong("size");
        if (!url.startsWith(FROM) || url.contains("..") || !sha.matches("[0-9a-f]{64}") || size <= 0) {
            throw new Game.Fail("This update can't be checked, so Vesper won't install it. Download it from the website instead.");
        }
        notPlaying(app);
        if (!app.getPackageManager().canRequestPackageInstalls()) {
            synchronized (LOCK) {
                waiting = update;
            }
            activity.runOnUiThread(() -> {
                try {
                    activity.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.getPackageName())));
                } catch (Exception e) {
                    tell("error", 0, 0, "Android didn't open its settings. Allow Vesper to install apps there, then try again.");
                }
            });
            return new JSONObject().put("state", "permission");
        }
        synchronized (LOCK) {
            waiting = null;
            if (busy) return new JSONObject().put("state", "started");
            busy = true;
            cancelled = false;
        }
        new Thread(() -> run(app, url, size, sha), "updater").start();
        return new JSONObject().put("state", "started");
    }

    /** Back from Android's settings: carries on if installs are allowed now, or says they still aren't. */
    static void resumed(Activity activity) {
        JSONObject update;
        synchronized (LOCK) {
            update = waiting;
            waiting = null;
        }
        if (update == null) return;
        if (!activity.getPackageManager().canRequestPackageInstalls()) {
            tell("error", 0, 0, "Android needs \"Allow from this source\" on for Vesper before it can update itself.");
            return;
        }
        try {
            start(activity, update);
        } catch (Exception e) {
            tell("error", 0, 0, e.getMessage());
        }
    }

    static void cancel() {
        cancelled = true;
        synchronized (LOCK) {
            waiting = null;
        }
    }

    private static void notPlaying(Context app) throws Game.Fail {
        if (Game.running(app)) throw new Game.Fail("Close the game first: updating closes Vesper.");
        if (Prepare.state().optBoolean("running")) throw new Game.Fail("Java Edition is still being set up. Update when it's done.");
    }

    private static void run(Context app, String url, long size, String sha) {
        PackageInstaller installer = app.getPackageManager().getPackageInstaller();
        int id = -1;
        try {
            // Left over from an update that was cut off.
            for (PackageInstaller.SessionInfo s : installer.getMySessions()) {
                try {
                    installer.abandonSession(s.getSessionId());
                } catch (RuntimeException ignored) {
                }
            }
            PackageInstaller.SessionParams p = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
            p.setAppPackageName(app.getPackageName());
            p.setSize(size);
            if (Build.VERSION.SDK_INT >= 31) p.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED);
            id = installer.createSession(p);
            try (PackageInstaller.Session session = installer.openSession(id)) {
                String got;
                try (OutputStream out = session.openWrite("vesper.apk", 0, size)) {
                    got = download(url, size, out);
                    session.fsync(out);
                }
                if (!got.equals(sha)) throw new Game.Fail("The download doesn't match the release, so it wasn't installed. Try again.");
                notPlaying(app);
                tell("installing", size, size, null);
                Intent back = new Intent(app, Result.class).setPackage(app.getPackageName());
                // Android adds the result to it.
                int flags = PendingIntent.FLAG_UPDATE_CURRENT | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
                session.commit(PendingIntent.getBroadcast(app, id, back, flags).getIntentSender());
                id = -1;
            }
        } catch (Exception e) {
            if (id != -1) {
                try {
                    installer.abandonSession(id);
                } catch (RuntimeException ignored) {
                }
            }
            if (cancelled) tell("cancelled", 0, 0, null);
            else tell("error", 0, 0, e instanceof Game.Fail ? e.getMessage()
                    : e instanceof IOException && String.valueOf(e.getMessage()).contains("ENOSPC") ? "There isn't enough free space for the update."
                    : "The update stopped: " + (e.getMessage() != null ? e.getMessage() : e.toString()));
        } finally {
            synchronized (LOCK) {
                busy = false;
            }
        }
    }

    /** Writes the file to out and returns its SHA-256; a dropped connection carries on where it stopped. */
    private static String download(String url, long size, OutputStream out) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        byte[] buf = new byte[1 << 16];
        long got = 0, shown = 0;
        for (int failed = 0; got < size; ) {
            long before = got;
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection) new URL(url).openConnection();
                c.setConnectTimeout(15000);
                c.setReadTimeout(30000);
                c.setRequestProperty("User-Agent", "Vesper-Android/" + BuildConfig.VERSION_NAME);
                c.setRequestProperty("Accept-Encoding", "identity");
                if (got > 0) c.setRequestProperty("Range", "bytes=" + got + "-");
                int status = c.getResponseCode();
                if (status != (got > 0 ? 206 : 200)) throw new IOException("GitHub answered " + status);
                try (InputStream in = c.getInputStream()) {
                    for (int n; (n = in.read(buf)) > 0; ) {
                        if (cancelled) throw new Game.Fail("cancelled");
                        if (got + n > size) throw new Game.Fail("The download is bigger than the release says, so it wasn't installed.");
                        out.write(buf, 0, n);
                        digest.update(buf, 0, n);
                        got += n;
                        long now = System.currentTimeMillis();
                        if (now - shown > 200) {
                            shown = now;
                            tell("downloading", got, size, null);
                        }
                    }
                }
                if (got < size) throw new IOException("The connection dropped");
            } catch (IOException e) {
                if (cancelled) throw new Game.Fail("cancelled");
                // Progress since the last try starts the count again.
                failed = got > before ? 1 : failed + 1;
                if (failed >= TRIES || String.valueOf(e.getMessage()).contains("ENOSPC")) throw e;
                Thread.sleep(1000L * failed);
            } finally {
                if (c != null) c.disconnect();
            }
        }
        tell("checking", got, size, null);
        StringBuilder hex = new StringBuilder();
        for (byte b : digest.digest()) hex.append(String.format(Locale.ROOT, "%02x", b));
        return hex.toString();
    }

    private static void tell(String stage, long got, long total, String error) {
        Listener l = listener;
        if (l == null) return;
        try {
            l.changed(new JSONObject().put("stage", stage).put("got", got).put("total", total).put("error", error == null ? JSONObject.NULL : error));
        } catch (JSONException ignored) {
        }
    }

    /** Android closes Vesper to put the new one in: once it's there, a notification opens it again. */
    public static final class Updated extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            NotificationManager nm = (NotificationManager) c.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null || !Intent.ACTION_MY_PACKAGE_REPLACED.equals(i.getAction())) return;
            nm.createNotificationChannel(new NotificationChannel("updated", "Vesper updates", NotificationManager.IMPORTANCE_DEFAULT));
            Intent open = new Intent(c, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            nm.notify(40, new Notification.Builder(c, "updated").setSmallIcon(android.R.drawable.stat_sys_download_done)
                    .setContentTitle("Vesper " + BuildConfig.VERSION_NAME + " is installed").setContentText("Tap to open it.")
                    .setAutoCancel(true).setContentIntent(PendingIntent.getActivity(c, 0, open, PendingIntent.FLAG_IMMUTABLE)).build());
        }
    }

    /** What Android's installer says: its confirmation to show, or why it didn't install. */
    public static final class Result extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            int status = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                Intent ask = i.getParcelableExtra(Intent.EXTRA_INTENT);
                if (ask == null) return;
                tell("confirm", 0, 0, null);
                try {
                    c.startActivity(ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                } catch (RuntimeException e) {
                    tell("error", 0, 0, "Android didn't show its install question. Try again with Vesper open.");
                }
            } else if (status == PackageInstaller.STATUS_FAILURE_ABORTED) {
                tell("cancelled", 0, 0, null);
            } else if (status != PackageInstaller.STATUS_SUCCESS) {
                String why = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
                tell("error", 0, 0, status == PackageInstaller.STATUS_FAILURE_STORAGE ? "There isn't enough free space for the update."
                        : status == PackageInstaller.STATUS_FAILURE_CONFLICT || status == PackageInstaller.STATUS_FAILURE_INCOMPATIBLE
                        ? "Android won't install this over your Vesper: the one you have didn't come from Vesper's releases."
                        : status == PackageInstaller.STATUS_FAILURE_BLOCKED ? "Android blocked the update."
                        : "Android didn't install the update" + (why == null ? "." : ": " + why));
            }
        }
    }
}
