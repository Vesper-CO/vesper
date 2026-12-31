package xyz.playvesper.android;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import java.util.ArrayList;
import java.util.List;

/**
 * Vesper's home screen: the launcher page (assets/vesper-ui, the same page as Vesper for iOS) in a WebView.
 * The page's commands go to Launcher.
 */
public class MainActivity extends Activity {
    private static final int PICK = 1;
    private WebView web;
    private Launcher launcher;

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        launcher = new Launcher(this);
        // Debug builds: the page can be inspected (chrome://inspect), for emulator tests.
        if (BuildConfig.DEBUG) WebView.setWebContentsDebuggingEnabled(true);
        web = new WebView(this);
        web.setBackgroundColor(Color.rgb(0x0B, 0x0A, 0x16));
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setMediaPlaybackRequiresUserGesture(true);
        web.addJavascriptInterface(new Object() {
            @JavascriptInterface
            public void post(String message) {
                launcher.post(message);
            }
        }, "VesperAndroid");
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                // The page stays the page; links open in the browser.
                Uri u = request.getUrl();
                if ("file".equals(u.getScheme())) return false;
                try {
                    startActivity(new Intent(Intent.ACTION_VIEW, u));
                } catch (RuntimeException ignored) {
                }
                return true;
            }
        });
        setContentView(web);
        web.loadUrl("file:///android_asset/vesper-ui/index.html");
    }

    void runJs(String script) {
        runOnUiThread(() -> {
            if (web != null) web.evaluateJavascript(script, null);
        });
    }

    /** Android 13+: asks once to show notifications (Set up on this phone's progress while Vesper is away). */
    void askNotifications() {
        if (android.os.Build.VERSION.SDK_INT < 33) return;
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED) return;
        runOnUiThread(() -> requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS}, 2));
    }

    void pickFile(boolean many) {
        Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, many);
        try {
            startActivityForResult(i, PICK);
        } catch (RuntimeException e) {
            launcher.picked(new ArrayList<>());
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != PICK) return;
        List<Uri> files = new ArrayList<>();
        if (resultCode == RESULT_OK && data != null) {
            ClipData several = data.getClipData();
            for (int i = 0; several != null && i < several.getItemCount(); i++) files.add(several.getItemAt(i).getUri());
            if (files.isEmpty() && data.getData() != null) files.add(data.getData());
        }
        launcher.picked(files);
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        // Back closes an open sheet first; otherwise Vesper goes to the background.
        web.evaluateJavascript("(function(){var s=document.getElementById('sheet');"
                + "if(s&&!s.hidden&&typeof closeSheet==='function'){closeSheet();return true}return false})()", r -> {
            if (!"true".equals(r)) moveTaskToBack(true);
        });
    }

    void keepAwake(boolean on) {
        runOnUiThread(() -> {
            if (on) getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            else getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        });
    }

    @Override
    protected void onResume() {
        super.onResume();
        web.onResume();
        launcher.resumed();
    }

    @Override
    protected void onPause() {
        web.onPause();
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        launcher.close();
        web.destroy();
        web = null;
        super.onDestroy();
    }
}
