package xyz.playvesper.android;

import android.app.NativeActivity;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.os.Process;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;

/**
 * Java Edition: Horizon in its own process (":game", AndroidManifest.xml). NativeActivity loads
 * libvesper_horizon.so and runs its android_main; the touch controls (Controls) sit in a window of their own
 * above the game. When the game ends, so does this process, and the launcher's Play starts a fresh one.
 * Game controllers go to Horizon through Gamepad.
 */
public class GameActivity extends NativeActivity {
    static final String EXTRA_ARGS = "args", EXTRA_ENV = "env", EXTRA_LOG = "log", EXTRA_GAME_DIR = "gameDir",
            EXTRA_CONTROLS = "controlsSize", EXTRA_TOKEN = "token";

    private Controls controls;
    private static boolean prepared;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        Intent intent = getIntent();
        String[] args = intent.getStringArrayExtra(EXTRA_ARGS);
        if (args == null || (!prepared && !Game.takeLaunch(this, intent.getStringExtra(EXTRA_TOKEN)))) {
            // Not a Play from the launcher: Android starting this again after the game's process ended or
            // crashed. Go back to the launcher instead of starting the game again (NativeActivity's onCreate
            // would), which would loop if the game can't start.
            // super.onCreate isn't called: it would start the game. finish() first, so Android drops this
            // activity instead of starting it once more when the process ends (before Android checks).
            finish();
            startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            Process.killProcess(Process.myPid());
            return;
        }
        if (!prepared) {
            String[] env = intent.getStringArrayExtra(EXTRA_ENV);
            Horizon.prepare(args, env == null ? new String[0] : env, intent.getStringExtra(EXTRA_LOG));
            prepared = true;
        }
        super.onCreate(savedInstanceState);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (Build.VERSION.SDK_INT >= 28) {
            WindowManager.LayoutParams lp = getWindow().getAttributes();
            lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
            getWindow().setAttributes(lp);
        }
        hideBars();
        // Controllers, for Horizon's own controller support; the touch controls step aside while one is used.
        Gamepad.start(this, () -> {
            if (controls != null) controls.padTookOver();
        });
        double size = intent.getDoubleExtra(EXTRA_CONTROLS, 1.0);
        String gameDir = intent.getStringExtra(EXTRA_GAME_DIR);
        View decor = getWindow().getDecorView();
        // The controls' window needs the game window's token, which it has once it is attached.
        decor.post(() -> {
            if (!isFinishing() && controls == null) {
                Controls.input = new GameInput.Rust();
                controls = Controls.attach(this, size, gameDir);
            }
        });
    }

    // A controller's buttons, sticks and d-pad come here (the game's window passes them on, prepare.py) and go to
    // Gamepad, not to Android's own handling: B isn't Back, the d-pad doesn't move a focus. A keyboard's keys go to
    // MouseKeys the same way.
    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        return Gamepad.key(event) || MouseKeys.key(event) || controls != null && controls.typeKey(event)
                || super.dispatchKeyEvent(event);
    }

    @Override
    public boolean dispatchGenericMotionEvent(MotionEvent event) {
        return Gamepad.motion(event) || super.dispatchGenericMotionEvent(event);
    }

    @Override
    public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == Controls.MIC_REQUEST && controls != null) controls.micAnswered();
    }

    @Override
    protected void onPause() {
        Gamepad.rest(); // nothing stays held while the game is away
        MouseKeys.rest();
        super.onPause();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) hideBars();
    }

    @SuppressWarnings("deprecation")
    private void hideBars() {
        View decor = getWindow().getDecorView();
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
            WindowInsetsController c = decor.getWindowInsetsController();
            if (c != null) {
                c.hide(WindowInsets.Type.statusBars() | WindowInsets.Type.navigationBars());
                c.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
            }
        } else {
            decor.setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
    }

    /**
     * The game has ended (libvesper_horizon calls this from the game's thread, then ends the process): back to
     * the launcher, which is in a task of its own, and close this one.
     */
    @SuppressWarnings("unused")
    public void endGame() {
        startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        finishAndRemoveTask();
    }

    @Override
    protected void onDestroy() {
        if (controls != null) controls.detach();
        controls = null;
        Gamepad.stop();
        super.onDestroy();
        // The game can't start twice in one process (its event loop and globals are made once).
        if (prepared) Process.killProcess(Process.myPid());
    }
}
