package xyz.playvesper.android;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;

import org.json.JSONObject;

/**
 * Keeps Set up on this phone (Prepare) running while Vesper is in the background: a foreground service with a
 * notification that shows how far it is, and a partial wake lock so the screen turning off doesn't pause it.
 */
public class PrepareService extends Service {
    private static final String CHANNEL = "prepare";
    private static final int ONGOING = 1, RESULT = 2;
    static final String ACTION_CANCEL = "xyz.playvesper.android.PREPARE_CANCEL";

    private long lastShown;

    /** Starts the preparation; false when one is already running. */
    static boolean start(Context c) {
        return start(c, null);
    }

    /** Runs `task` (null: the preparation) in the service; false when the slot is taken. */
    static boolean start(Context c, Prepare.Task task) {
        if (!(task == null ? Prepare.claim() : Prepare.claim(task))) return false;
        Intent i = new Intent(c, PrepareService.class);
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i);
        else c.startService(i);
        return true;
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_CANCEL.equals(intent.getAction())) {
            Prepare.cancel();
            return START_NOT_STICKY;
        }
        channel();
        Notification n = notification("Setting up Java Edition", "Getting ready", 0, true);
        if (Build.VERSION.SDK_INT >= 29) startForeground(ONGOING, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        else startForeground(ONGOING, n);
        if (!Prepare.state().optBoolean("running")) {
            // Restarted by the system after Vesper's process went: nothing to carry on.
            stopSelf();
            return START_NOT_STICKY;
        }
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        PowerManager.WakeLock wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "vesper:prepare");
        wake.acquire(3 * 60 * 60 * 1000L);
        Context app = getApplicationContext();
        Thread t = new Thread(() -> {
            Prepare.notification = this::update;
            try {
                Prepare.run(app);
            } finally {
                Prepare.notification = null;
                if (wake.isHeld()) wake.release();
                JSONObject s = Prepare.state();
                stopForeground(STOP_FOREGROUND_REMOVE);
                String error = s.optString("error", "");
                if (!error.equals("Cancelled.")) {
                    NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
                    nm.notify(RESULT, error.isEmpty()
                            ? notification("Java Edition is ready", "Open Vesper and tap Play.", -1, false)
                            : notification("Couldn't set up Java Edition", error, -1, false));
                }
                stopSelf();
            }
        }, "vesper-prepare");
        t.start();
        return START_NOT_STICKY;
    }

    private void update(JSONObject s) {
        long now = System.currentTimeMillis();
        if (now - lastShown < 1000) return;
        lastShown = now;
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        double f = s.optDouble("fraction", 0);
        nm.notify(ONGOING, notification("Setting up Java Edition", s.optString("label", "Working"), (int) Math.round(f * 100), true));
    }

    private void channel() {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        NotificationChannel ch = new NotificationChannel(CHANNEL, "Setting up Java Edition", NotificationManager.IMPORTANCE_LOW);
        ch.setDescription("Progress while Vesper prepares Java Edition on this phone");
        nm.createNotificationChannel(ch);
    }

    private Notification notification(String title, String text, int percent, boolean ongoing) {
        Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(this, CHANNEL) : new Notification.Builder(this);
        Intent open = new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
        b.setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(new Notification.BigTextStyle().bigText(text))
                .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT))
                .setOngoing(ongoing)
                .setOnlyAlertOnce(true)
                .setAutoCancel(!ongoing);
        if (percent >= 0) b.setProgress(100, percent, percent == 0);
        if (ongoing) {
            Intent cancel = new Intent(this, PrepareService.class).setAction(ACTION_CANCEL);
            b.addAction(new Notification.Action.Builder(null, "Cancel",
                    PendingIntent.getService(this, 1, cancel, PendingIntent.FLAG_IMMUTABLE)).build());
        }
        return b.build();
    }
}
