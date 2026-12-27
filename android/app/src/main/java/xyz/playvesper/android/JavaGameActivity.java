package xyz.playvesper.android;

import android.app.Activity;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.os.Process;
import android.system.Os;
import android.view.KeyEvent;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.widget.FrameLayout;

import net.kdt.pojavlaunch.ExitActivity;
import net.kdt.pojavlaunch.Logger;
import net.kdt.pojavlaunch.utils.JREUtils;

import org.json.JSONObject;
import org.libsdl.app.SDL;
import org.libsdl.app.SDLActivity;
import org.libsdl.app.SDLSurface;
import org.lwjgl.glfw.CallbackBridge;

import java.io.File;

/**
 * The Java engine's game (JavaEngine): Mojang's Minecraft in a JVM in this process (":game", like Horizon's
 * GameActivity), drawing on a SurfaceView through libpojavexec (GLFW versions) or SDL3 (26.3-snapshot-4 and later),
 * with Vesper's touch controls above it. The game ending ends the process; the launcher's Play starts a fresh one.
 */
public class JavaGameActivity extends Activity implements SurfaceHolder.Callback {
    static final String EXTRA_VERSION = "version", EXTRA_GAME_DIR = "gameDir", EXTRA_SESSION = "session",
            EXTRA_CONTROLS = "controlsSize", EXTRA_TOKEN = "token";

    private static boolean started;
    private static volatile int exitCode;
    private Controls controls;
    private final JavaInput input = new JavaInput();
    private SurfaceView view;
    private FrameLayout layout;
    // The game's window is SDL3's (JavaEngine.usesSdl).
    private static boolean sdl;
    private Thread game;
    private final Object surfaceLock = new Object();
    private SurfaceHolder holder;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent intent = getIntent();
        String version = intent.getStringExtra(EXTRA_VERSION);
        if (version == null || (!started && !Game.takeLaunch(this, intent.getStringExtra(EXTRA_TOKEN)))) {
            // Android starting this again after the game's process ended: back to the launcher (see GameActivity).
            finish();
            startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            Process.killProcess(Process.myPid());
            return;
        }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (Build.VERSION.SDK_INT >= 28) {
            WindowManager.LayoutParams lp = getWindow().getAttributes();
            lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
            getWindow().setAttributes(lp);
        }
        CallbackBridge.context = getApplicationContext();
        if (!started) sdl = JavaEngine.usesSdl(this, version);
        // SDL's classes make their handler when first used: on this thread, which has a looper.
        if (sdl) SDLActivity.getSDLSurface();
        view = new SurfaceView(this);
        view.getHolder().addCallback(this);
        // The game's window follows the view: on a phone still turning to landscape when the game started, the
        // first size was portrait (the game drawn sideways), and after other apps the size can come back different.
        view.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (r - l != or - ol || b - t != ob - ot) resizeGame(r - l, b - t);
        });
        // A layout, not just the surface: SDL adds its views to it.
        layout = new FrameLayout(this);
        layout.addView(view, new FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
        setContentView(layout);
        hideBars();
        double size = intent.getDoubleExtra(EXTRA_CONTROLS, 1.0);
        String gameDir = intent.getStringExtra(EXTRA_GAME_DIR);
        getWindow().getDecorView().post(() -> {
            if (!isFinishing() && controls == null) {
                Controls.input = input;
                controls = Controls.attach(this, size, gameDir);
            }
        });
        if (started) return;
        started = true;
        JavaEngine.Launch l = new JavaEngine.Launch();
        l.version = version;
        l.gameDir = gameDir;
        readSession(intent.getStringExtra(EXTRA_SESSION), l);
        game = new Thread(() -> play(l), "JVM Main thread");
        game.start();
    }

    /** The signed-in account's one-time session file (Launcher.play), read and deleted; none: offline. */
    private void readSession(String path, JavaEngine.Launch l) {
        if (path == null) return;
        File f = new File(path);
        try {
            JSONObject s = new JSONObject(Game.read(f));
            l.name = s.optString("name", "Player");
            l.uuid = s.optString("uuid", null);
            l.token = s.optString("access_token", null);
            l.userType = "msa";
        } catch (Exception ignored) {
        } finally {
            //noinspection ResultOfMethodCallIgnored
            f.delete();
        }
    }

    private void play(JavaEngine.Launch l) {
        File exit = Game.exitFile(this);
        try {
            File natives = new File(JavaEngine.unpackRuntime(getApplicationContext()), "natives");
            // libexithook finds SDL3 there when it loads (JavaEngine.run sets the rest of the game's environment).
            Os.setenv("POJAV_NATIVEDIR", natives.getPath(), true);
            // In dependency order, from the one folder the game's JVM loads them from too (so each loads once).
            // libshadowhook: bytehook 1.1's (arm64 builds); emulator builds have bytehook 1.0 without it.
            for (String lib : new String[]{"libc++_shared.so", "libandroidnsbypass.so", "libshadowhook.so", "libbytehook.so",
                    "libpojavexec.so", "libexithook.so"}) {
                File f = new File(natives, lib);
                if (f.isFile() || !lib.equals("libshadowhook.so")) System.load(f.getPath());
            }
            // SDL3 on Android's side first, so its JNI_OnLoad is Android's (the game loads it next).
            if (sdl) CallbackBridge.enableSdl();
            // How the game ends: 0 unless libpojavexec reports another code (a crash, or the game's own).
            exitCode = 0;
            ExitActivity.listener = (code, signal) -> exitCode = code;
            Runtime.getRuntime().addShutdownHook(new Thread(() -> Game.write(exit, String.valueOf(exitCode))));
            SurfaceHolder h;
            synchronized (surfaceLock) {
                while (holder == null) surfaceLock.wait();
                h = holder;
            }
            // Landscape first (sensorLandscape): the phone may still be turning from the launcher's portrait.
            for (int i = 0; i < 60 && view.getWidth() <= view.getHeight(); i++) Thread.sleep(50);
            int vw = view.getWidth(), vh = view.getHeight();
            int[] size = JavaEngine.size(getResources().getDisplayMetrics(), vw, vh);
            l.width = size[0];
            l.height = size[1];
            runOnUiThread(() -> h.setFixedSize(l.width, l.height));
            input.scale = vw > 0 ? (float) l.width / vw : 1;
            CallbackBridge.windowWidth = CallbackBridge.physicalWidth = l.width;
            CallbackBridge.windowHeight = CallbackBridge.physicalHeight = l.height;
            JREUtils.setupBridgeWindow(h.getSurface());
            CallbackBridge.sdlResize();
            int code = JavaEngine.run(this, l);
            exitCode = code;
        } catch (Throwable e) {
            exitCode = 1;
            String m = e instanceof Game.Fail ? e.getMessage() : e.toString();
            File logs = new File(Game.horizonDir(this), "logs");
            Game.write(new File(logs, "java-latest.log"), "Vesper couldn't start the game: " + m + "\n" + android.util.Log.getStackTraceString(e));
            try {
                Logger.appendToLog("Vesper couldn't start the game: " + m);
            } catch (Throwable ignored) {
            }
        }
        Game.write(exit, String.valueOf(exitCode));
        runOnUiThread(this::endGame);
    }

    private void endGame() {
        startActivity(new Intent(this, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        finishAndRemoveTask();
        Process.killProcess(Process.myPid());
    }

    @Override
    public void surfaceCreated(SurfaceHolder h) {
        note("surface created, " + view.getWidth() + "x" + view.getHeight());
        if (sdl) {
            if (SDLActivity.getSDLSurface() == null) {
                // SDL's Java side, as Amethyst sets it up: on this thread (its handler needs a looper), with the
                // game's surface as SDL's window.
                SDLSurface s = new SDLSurface(this);
                SDL.initialize();
                SDL.setContext(this);
                SDLActivity.externalInitialize(s, layout, h.getSurface());
            } else {
                SDLSurface.setNativeSurface(h.getSurface());
            }
        } else if (CallbackBridge.windowWidth != 0) {
            // Back from another screen (the controls editor, home): the old surface is gone, so the game draws on
            // the new one (the GL bridge switches to it at its next frame).
            h.setFixedSize(CallbackBridge.windowWidth, CallbackBridge.windowHeight);
            JREUtils.setupBridgeWindow(h.getSurface());
        }
        synchronized (surfaceLock) {
            holder = h;
            surfaceLock.notifyAll();
        }
    }

    /** A line in the game's log (java-latest.log) once the game has started, for bug reports. */
    private static void note(String s) {
        if (CallbackBridge.windowWidth == 0) return;
        try {
            net.kdt.pojavlaunch.Logger.appendToLog("Vesper: " + s);
        } catch (Throwable ignored) {
        }
    }

    /** The view's size changed after the game started: its window and the touch scale follow. */
    private void resizeGame(int vw, int vh) {
        if (CallbackBridge.windowWidth == 0 || vw <= 0 || vh <= 0) return;
        note("view is now " + vw + "x" + vh);
        int[] size = JavaEngine.size(getResources().getDisplayMetrics(), vw, vh);
        input.scale = (float) size[0] / vw;
        if (size[0] == CallbackBridge.windowWidth && size[1] == CallbackBridge.windowHeight) return;
        CallbackBridge.windowWidth = CallbackBridge.physicalWidth = size[0];
        CallbackBridge.windowHeight = CallbackBridge.physicalHeight = size[1];
        // The surface takes the new size; surfaceChanged then tells the game.
        view.getHolder().setFixedSize(size[0], size[1]);
    }

    @Override
    public void surfaceChanged(SurfaceHolder h, int format, int width, int height) {
        note("surface changed, " + width + "x" + height);
        if (CallbackBridge.windowWidth == 0) return;
        SDLSurface s = sdl ? SDLActivity.getSDLSurface() : null;
        if (s != null && CallbackBridge.sdlEnabled) {
            s.surfaceChanged(h, format, CallbackBridge.windowWidth, CallbackBridge.windowHeight);
            CallbackBridge.sdlResize();
            return;
        }
        try {
            CallbackBridge.sendUpdateWindowSize(CallbackBridge.windowWidth, CallbackBridge.windowHeight);
        } catch (UnsatisfiedLinkError ignored) {
        }
    }

    @Override
    public void surfaceDestroyed(SurfaceHolder h) {
        note("surface destroyed");
        SDLSurface s = sdl ? SDLActivity.getSDLSurface() : null;
        if (s != null) s.surfaceDestroyed(h);
    }

    /** A real keyboard's keys (MouseKeys); a mouse is the controls' (Controls). */
    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        return MouseKeys.key(event) || controls != null && controls.typeKey(event) || super.dispatchKeyEvent(event);
    }

    @Override
    protected void onPause() {
        MouseKeys.rest(); // nothing stays held while the game is away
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

    @Override
    public void onBackPressed() {
        // Back is Escape in the game (the controls' Pause does the same); leaving is the game's Quit.
        try {
            CallbackBridge.sendKey(256, 0, true);
            CallbackBridge.sendKey(256, 0, false);
        } catch (UnsatisfiedLinkError ignored) {
        }
    }

    @Override
    protected void onDestroy() {
        if (controls != null) controls.detach();
        controls = null;
        super.onDestroy();
    }
}
