package chat.ssh.sshchat

import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import android.view.View
import android.view.WindowManager
import android.webkit.WebChromeClient
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import android.widget.FrameLayout
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import chat.ssh.sshchat.databinding.ActivityWebInviteBinding
import java.io.File

/**
 * Opens canvas / upload HTML pages and auto-fills the 6-char key.
 */
class WebInviteActivity : AppCompatActivity() {
    private lateinit var binding: ActivityWebInviteBinding
    private var keyInjected = false
    private var maximized = false
    private var isCanvas = false
    private var isPiano = false
    private var isClock = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        binding = ActivityWebInviteBinding.inflate(layoutInflater)
        setContentView(binding.root)

        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val key = intent.getStringExtra(EXTRA_KEY).orEmpty().uppercase()
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty().ifBlank { "SSHChat" }
        isCanvas = intent.getBooleanExtra(EXTRA_CANVAS, false)
        isPiano = intent.getBooleanExtra(EXTRA_PIANO, false)
        isClock = intent.getBooleanExtra(EXTRA_CLOCK, false)
        // Keep chrome language in sync even if this Activity was started after a toggle.
        UiStrings.locale = UiLocale.load(this)

        if (url.isBlank() || (!isClock && key.isBlank())) {
            Toast.makeText(this, UiStrings.t("web.invalid_invite"), Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        binding.tvTitle.text = title
        binding.btnClose.text = UiStrings.t("common.close")
        binding.btnCloseFloating.text = UiStrings.t("common.close")
        binding.btnMaximize.text = UiStrings.t("common.maximize")
        binding.btnRestore.text = UiStrings.t("common.restore")
        binding.btnClose.setOnClickListener { finish() }
        binding.btnCloseFloating.setOnClickListener { finish() }
        // Canvas/piano/clock close lives in the page toolbar — do not overlay sync status / keys.
        val pageOwnsClose = isCanvas || isPiano || isClock
        binding.btnMaximize.setOnClickListener {
            setMaximized(true, showFloatingChrome = !pageOwnsClose)
        }
        binding.btnRestore.setOnClickListener { setMaximized(false) }
        // Keep floating close/restore above WebView and clear of cutout / status edge.
        ViewCompat.setOnApplyWindowInsetsListener(binding.floatingChrome) { v, insets ->
            val bars = insets.getInsetsIgnoringVisibility(
                WindowInsetsCompat.Type.statusBars() or WindowInsetsCompat.Type.displayCutout(),
            )
            val lp = v.layoutParams as FrameLayout.LayoutParams
            val base = (12 * resources.displayMetrics.density).toInt()
            lp.topMargin = base + bars.top
            lp.marginEnd = base + bars.right
            v.layoutParams = lp
            insets
        }
        binding.floatingChrome.bringToFront()

        binding.web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
            mediaPlaybackRequiresUserGesture = false
        }
        binding.web.addJavascriptInterface(NativeBridge(this), "SSHChatNative")
        binding.web.webChromeClient = WebChromeClient()
        val safeKey = key.replace("\\", "\\\\").replace("'", "\\'")
        binding.web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = false

            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                view.evaluateJavascript("window.__SSHCHAT_EMBEDDED__=true;", null)
                if (!isClock) {
                    // Before deferred ES modules run — canvas page reads this after CDN load.
                    view.evaluateJavascript("window.__SSHCHAT_KEY='$safeKey';", null)
                }
            }

            override fun onPageFinished(view: WebView, url: String?) {
                if (!isClock) {
                    // Retry until board unlocks: Excalidraw listeners bind only after esm.sh loads.
                    attemptUnlock(view, 0)
                }
            }
        }
        binding.web.loadUrl(url)

        // Canvas / piano / clock start maximized so the page fills the screen.
        if (isCanvas || isPiano || isClock) {
            setMaximized(true, showFloatingChrome = !pageOwnsClose)
        }
        if (isPiano) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
    }

    private fun setMaximized(on: Boolean, showFloatingChrome: Boolean = true) {
        maximized = on
        binding.toolbar.visibility = if (on) View.GONE else View.VISIBLE
        // Page-owned close (canvas/piano/clock): never show floating overlay.
        val chrome = on && showFloatingChrome && !(isCanvas || isPiano || isClock)
        binding.floatingChrome.visibility = if (chrome) View.VISIBLE else View.GONE
        if (chrome) {
            binding.floatingChrome.bringToFront()
            binding.floatingChrome.requestApplyInsets()
        }

        WindowCompat.setDecorFitsSystemWindows(window, !on)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        if (on) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            // Full immersive without TRANSIENT swipe-to-show: that edge gesture
            // ate taps on the top-right close button for piano/clock.
            controller.hide(WindowInsetsCompat.Type.systemBars())
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (maximized && (isCanvas || isClock)) {
            setMaximized(false)
            return
        }
        @Suppress("DEPRECATION")
        super.onBackPressed()
    }

    override fun onResume() {
        super.onResume()
        // WebView may discard the canvas bitmap while paused; ask the page to repaint.
        if (::binding.isInitialized) {
            binding.web.evaluateJavascript(
                "(function(){ try { if (typeof paintAll === 'function') paintAll(); } catch(e) {} })();",
                null,
            )
        }
    }

    private fun attemptUnlock(view: WebView, attempt: Int) {
        if (keyInjected || isFinishing || isDestroyed || attempt >= 40) return
        val safe = intent.getStringExtra(EXTRA_KEY).orEmpty().uppercase()
            .replace("\\", "\\\\").replace("'", "\\'")
        view.evaluateJavascript(
            """
            (function(){
              window.__SSHCHAT_KEY = '$safe';
              var board = document.getElementById('board');
              if (board) {
                var d = board.style.display;
                if (d === 'flex' || d === 'block') return 'done';
              }
              var stage = document.getElementById('stageWrap');
              if (stage && stage.style.display === 'flex') return 'done';
              var el = document.getElementById('key');
              if (!el) return 'wait';
              el.value = '$safe';
              el.dispatchEvent(new Event('input', {bubbles:true}));
              if (!/^[A-Z0-9]{6}$/.test('$safe')) return 'wait';
              var btn = document.getElementById('unlockBtn');
              if (btn && !btn.disabled) btn.click();
              return 'pending';
            })();
            """.trimIndent(),
        ) { result ->
            if (result == "\"done\"") {
                keyInjected = true
                return@evaluateJavascript
            }
            view.postDelayed({
                if (isFinishing || isDestroyed) return@postDelayed
                attemptUnlock(view, attempt + 1)
            }, 250L)
        }
    }

    override fun onDestroy() {
        if (isPiano) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        binding.web.destroy()
        super.onDestroy()
    }

    private class NativeBridge(private val activity: WebInviteActivity) {
        @JavascriptInterface
        fun close() {
            activity.runOnUiThread { activity.finish() }
        }

        @JavascriptInterface
        fun saveBlob(base64: String, filename: String, mime: String) {
            activity.runOnUiThread {
                try {
                    val bytes = Base64.decode(base64, Base64.DEFAULT)
                    saveBytesToDownloads(activity, bytes, filename, mime)
                    Toast.makeText(activity, "MP3 已保存到下载", Toast.LENGTH_SHORT).show()
                } catch (e: Exception) {
                    Toast.makeText(
                        activity,
                        "保存失败: ${e.message ?: e.javaClass.simpleName}",
                        Toast.LENGTH_LONG,
                    ).show()
                }
            }
        }

        private fun saveBytesToDownloads(
            context: Context,
            bytes: ByteArray,
            filename: String,
            mime: String,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime.ifBlank { "audio/mpeg" })
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                }
                val uri = context.contentResolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    values,
                ) ?: error("无法创建下载文件")
                context.contentResolver.openOutputStream(uri)?.use { out ->
                    out.write(bytes)
                } ?: error("无法写入下载文件")
                return
            }
            @Suppress("DEPRECATION")
            val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (!dir.exists() && !dir.mkdirs()) error("无法访问下载目录")
            File(dir, filename).writeBytes(bytes)
        }
    }

    companion object {
        private const val EXTRA_URL = "url"
        private const val EXTRA_KEY = "key"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_CANVAS = "canvas"
        private const val EXTRA_PIANO = "piano"
        private const val EXTRA_CLOCK = "clock"

        fun canvas(ctx: Context, url: String, key: String): Intent =
            Intent(ctx, WebInviteActivity::class.java)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_KEY, key)
                .putExtra(EXTRA_TITLE, UiStrings.t("web.title.canvas"))
                .putExtra(EXTRA_CANVAS, true)

        fun piano(ctx: Context, url: String, key: String): Intent =
            Intent(ctx, WebInviteActivity::class.java)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_KEY, key)
                .putExtra(EXTRA_TITLE, UiStrings.t("web.title.piano"))
                .putExtra(EXTRA_CANVAS, true)
                .putExtra(EXTRA_PIANO, true)

        fun upload(ctx: Context, url: String, key: String): Intent =
            Intent(ctx, WebInviteActivity::class.java)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_KEY, key)
                .putExtra(EXTRA_TITLE, UiStrings.t("web.title.upload"))
                .putExtra(EXTRA_CANVAS, false)

        fun clock(ctx: Context, url: String): Intent =
            Intent(ctx, WebInviteActivity::class.java)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_KEY, "")
                .putExtra(EXTRA_TITLE, UiStrings.t("web.title.clock"))
                .putExtra(EXTRA_CANVAS, true)
                .putExtra(EXTRA_CLOCK, true)

        fun music(ctx: Context, url: String, key: String): Intent =
            Intent(ctx, WebInviteActivity::class.java)
                .putExtra(EXTRA_URL, url)
                .putExtra(EXTRA_KEY, key)
                .putExtra(EXTRA_TITLE, UiStrings.t("web.title.music"))
                .putExtra(EXTRA_CANVAS, false)
    }
}
