package chat.ssh.sshchat

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.text.Editable
import android.text.TextWatcher
import android.graphics.BitmapFactory
import android.graphics.Typeface
import android.util.TypedValue
import androidx.core.content.res.ResourcesCompat
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import chat.ssh.sshchat.databinding.ActivityMainBinding
import chat.ssh.sshchat.games.GameParser
import chat.ssh.sshchat.library.LibraryParser
import chat.ssh.sshchat.news.NewsParser
import java.io.File
import java.util.concurrent.Executors

class MainActivity : AppCompatActivity() {
    private lateinit var binding: ActivityMainBinding
    private lateinit var keys: DeviceKeyStore.Keys
    private var client: SshChatClient? = null
    private val bg = Executors.newSingleThreadExecutor()
    private var chatSp = 13f
    /** Bundled mono — OEM system fonts must not replace Typeface.MONOSPACE on board rows. */
    private var boardMono: Typeface? = null
    private val pendingFileMeta = SecureInvite.FileMeta()
    /** Local file waiting for gui-open upload after /sendfile. */
    @Volatile private var pendingUpload: File? = null
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var uploadWaitRunnable: Runnable? = null
    private var cameraTarget: File? = null
    private var videoTarget: File? = null
    /** 棋盘全屏时：从聊天栏挪到 root FrameLayout 前的宿主与下标。 */
    private var gamePanelHost: ViewGroup? = null
    private var gamePanelIndex = -1
    private var gamePanelHostLp: ViewGroup.LayoutParams? = null
    private var gamePanelFullscreen = false
    private val libraryParser = LibraryParser()
    private val libraryFlush = Runnable {
        val events = libraryParser.flush()
        if (events.isNotEmpty()) binding.libraryReader.handle(events)
    }
    private val newsParser = NewsParser()
    private val newsFlush = Runnable {
        val events = newsParser.flush()
        if (events.isNotEmpty()) binding.newsPanel.handle(events)
    }
    private var voiceRecorder: VoiceRecorder? = null
    /** Camera/gallery/video is open — SSH may drop; reconnect on return. */
    @Volatile private var mediaPickerOpen = false
    /** User pressed "断开" — disable auto-reconnect. */
    @Volatile private var userDisconnectRequested = false
    /** True after the user taps 连接 until they tap 断开. */
    @Volatile private var wantSession = false
    /** Exponential backoff attempt counter for auto-reconnect. */
    private var reconnectAttempt = 0
    private var reconnectRunnable: Runnable? = null
    private var onConnectedOnce: (() -> Unit)? = null
    private var sendTarget: SendTarget = SendTarget.CurrentRoom("default")
    private var onlineUsers: List<String> = emptyList()
    private var knownRooms: List<String> = emptyList()
    private var expectingNames = false
    @Volatile private var expectingOwnCanvas = false
    @Volatile private var expectingOwnPiano = false
    private val seenPianoTokens = mutableSetOf<String>()
    @Volatile private var pendingPadEdit = false
    private var padEditTimeout: Runnable? = null
    private var padEditDialog: android.app.AlertDialog? = null
    private var suggestRunnable: Runnable? = null

    private fun t(key: String, vararg vars: Pair<String, Any?>) = UiStrings.t(key, *vars)

    private fun toast(key: String, vararg vars: Pair<String, Any?>) =
        Toast.makeText(this, t(key, *vars), Toast.LENGTH_SHORT).show()

    private val requestNotifyPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { /* keep-alive still works without; notification may be hidden */ }

    private val requestAudioPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            toast("toast.mic_granted")
        } else {
            toast("toast.mic_needed")
        }
    }

    private val requestCameraPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) pendingCameraAction?.invoke()
        else {
            mediaPickerOpen = false
            toast("toast.camera_needed")
        }
        pendingCameraAction = null
    }
    private var pendingCameraAction: (() -> Unit)? = null

    private val takePicture = registerForActivityResult(
        ActivityResultContracts.TakePicture(),
    ) { ok ->
        mediaPickerOpen = false
        val file = cameraTarget
        cameraTarget = null
        if (ok && file != null && file.isFile && file.length() > 0L) {
            ensureConnectedThen { beginSendFile(file) }
        } else {
            file?.delete()
            toast("toast.no_photo")
        }
    }

    private val takeVideo = registerForActivityResult(
        ActivityResultContracts.CaptureVideo(),
    ) { ok ->
        mediaPickerOpen = false
        val file = videoTarget
        videoTarget = null
        if (ok && file != null && file.isFile && file.length() > 0L) {
            ensureConnectedThen { beginSendFile(file) }
        } else {
            file?.delete()
            toast("toast.no_video")
        }
    }

    private val pickImage = registerForActivityResult(
        ActivityResultContracts.GetContent(),
    ) { uri: Uri? ->
        mediaPickerOpen = false
        if (uri == null) return@registerForActivityResult
        copyUriAndSend(uri, "pick-${System.currentTimeMillis()}.jpg")
    }

    private val pickFile = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        mediaPickerOpen = false
        if (uri == null) return@registerForActivityResult
        val name = guessDisplayName(uri) ?: "file-${System.currentTimeMillis()}"
        copyUriAndSend(uri, name)
    }

    private val pickIdentity = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        if (uri == null) return@registerForActivityResult
        try {
            keys = DeviceKeyStore.importFromUri(this, uri)
            refreshKeyUi()
            Toast.makeText(this, t("toast.key_restored"), Toast.LENGTH_LONG).show()
        } catch (e: Exception) {
            Toast.makeText(this, t("toast.restore_failed", "error" to e.message), Toast.LENGTH_LONG).show()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        UiStrings.locale = UiLocale.load(this)
        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)

        CommandUsage.init(this)
        keys = DeviceKeyStore.getOrCreate(this)
        binding.etHost.setText(ServerSettings.loadHost(this))
        binding.etPort.setText(ServerSettings.loadPort(this).toString())
        refreshHostLabel()
        refreshKeyUi()

        binding.btnCopyPubkey.setOnClickListener {
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("sshchat-pubkey", keys.publicOpenSshLine))
            toast("toast.pubkey_copied")
        }
        binding.btnRestoreKey.setOnClickListener {
            pickIdentity.launch(arrayOf("*/*", "text/*", "application/octet-stream"))
        }

        binding.btnConnect.setOnClickListener { connect() }
        binding.btnDisconnect.setOnClickListener {
            hidePlusPanel()
            confirmDisconnect()
        }
        binding.btnSend.setOnClickListener {
            hidePlusPanel()
            send()
        }
        binding.btnPlus.setOnClickListener { togglePlusPanel() }
        binding.btnPhoto.setOnClickListener {
            hidePlusPanel()
            showPhotoMenu()
        }
        binding.btnPhoto.setOnLongClickListener {
            hidePlusPanel()
            ensureCameraThen { launchVideo() }
            true
        }
        binding.btnFile.setOnClickListener {
            hidePlusPanel()
            pickAndSendFile()
        }
        binding.btnCanvas.setOnClickListener {
            hidePlusPanel()
            startCanvas()
        }
        binding.btnPiano.setOnClickListener {
            hidePlusPanel()
            startPiano()
        }
        binding.btnClock.setOnClickListener {
            hidePlusPanel()
            startClock()
        }
        binding.btnBoard.setOnClickListener {
            hidePlusPanel()
            toggleGamePanel()
        }
        binding.btnPad.setOnClickListener {
            hidePlusPanel()
            startPadEdit()
        }
        binding.btnGuest.setOnClickListener {
            hidePlusPanel()
            startGuest()
        }
        binding.btnAgent.setOnClickListener {
            hidePlusPanel()
            startAgent()
        }
        binding.btnPoll.setOnClickListener {
            hidePlusPanel()
            openPollMenu()
        }
        binding.btnClear.setOnClickListener {
            hidePlusPanel()
            clearScreen(announce = true)
        }
        binding.btnLibrary.setOnClickListener {
            hidePlusPanel()
            if (client == null) {
                toast("toast.connect_first")
            } else {
                CommandUsage.record("/library")
                binding.newsPanel.hide()
                binding.libraryReader.openCatalog()
            }
        }
        binding.btnNews.setOnClickListener {
            hidePlusPanel()
            if (client == null) {
                toast("toast.connect_first")
            } else {
                CommandUsage.record("/news")
                binding.libraryReader.hide()
                newsParser.reset()
                binding.newsPanel.open()
            }
        }
        binding.btnMusic.setOnClickListener {
            hidePlusPanel()
            startMusic()
        }
        binding.btnHelp.setOnClickListener {
            hidePlusPanel()
            sendSlashCommand("/help")
        }
        binding.btnSlash.setOnClickListener { insertSlash() }
        binding.btnTab.setOnClickListener { applyTabComplete() }
        binding.btnClearDraft.setOnClickListener {
            binding.etDraft.setText("")
            binding.etDraft.requestFocus()
        }
        binding.etDraft.setOnFocusChangeListener { _, hasFocus ->
            if (hasFocus) hidePlusPanel()
        }
        setupVoiceButton()
        sendTarget = SendTargetStore.loadTarget(this)
        knownRooms = SendTargetStore.loadKnownRooms(this)
        refreshSendTargetButton()
        binding.btnSendTarget.setOnClickListener { showSendTargetPicker() }
        binding.btnFontMinus.setOnClickListener { bumpFont(-1f) }
        binding.btnFontPlus.setOnClickListener { bumpFont(1f) }
        binding.gamePanel.onSend = { cmd ->
            if (cmd.startsWith("/")) CommandUsage.record(cmd)
            client?.send(cmd)
        }
        binding.gamePanel.onMaximizeChanged = { max ->
            applyGamePanelMaximize(max)
        }
        binding.libraryReader.onSend = { cmd ->
            val c = client
            if (c == null) {
                toast("toast.disconnected_retry")
                false
            } else {
                c.send(cmd)
                true
            }
        }
        binding.newsPanel.onSend = { cmd ->
            val c = client
            if (c == null) {
                toast("toast.disconnected_retry")
                false
            } else {
                newsParser.reset()
                c.send(cmd)
                true
            }
        }
        binding.libraryReader.onChromeChanged = { visible, color, light ->
            applyReaderChrome(visible, color, light)
        }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (binding.newsPanel.handleBack()) {
                    return
                } else if (binding.libraryReader.handleBack()) {
                    return
                } else if (binding.gamePanel.isMaximized()) {
                    binding.gamePanel.setMaximized(false)
                } else {
                    isEnabled = false
                    onBackPressedDispatcher.onBackPressed()
                    isEnabled = true
                }
            }
        })
        binding.etDraft.setOnEditorActionListener { _, actionId, event ->
            val fromIme = actionId == android.view.inputmethod.EditorInfo.IME_ACTION_SEND ||
                actionId == android.view.inputmethod.EditorInfo.IME_ACTION_DONE
            val fromEnter = event != null &&
                event.keyCode == android.view.KeyEvent.KEYCODE_ENTER &&
                event.action == android.view.KeyEvent.ACTION_DOWN
            if (fromIme || fromEnter) {
                send()
                true
            } else {
                false
            }
        }
        binding.etDraft.setOnKeyListener { _, keyCode, event ->
            if (keyCode == android.view.KeyEvent.KEYCODE_TAB &&
                event.action == android.view.KeyEvent.ACTION_DOWN &&
                binding.etDraft.text?.toString().orEmpty().startsWith("/")
            ) {
                applyTabComplete()
                true
            } else {
                false
            }
        }
        binding.etDraft.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                val text = s?.toString().orEmpty()
                binding.btnClearDraft.visibility =
                    if (text.isNotEmpty()) View.VISIBLE else View.GONE
                // Defer chip rebuild so the typed/inserted char paints first.
                scheduleSuggestions(text)
            }
        })
        chatSp = uiPrefs().getFloat(PREF_CHAT_FONT_SP, 13f).coerceIn(7f, 22f)
        applyFont()
        binding.btnLang.setOnClickListener {
            val next = UiStrings.locale.toggle()
            UiLocale.save(this, next)
            UiStrings.locale = next
            applyUiLocale()
            if (client != null) {
                CommandUsage.record("/lang")
                client?.send("/lang ${UiStrings.locale.code}")
            }
        }
        applyUiLocale()
        setConnected(false)
    }

    private fun scheduleSuggestions(text: String) {
        suggestRunnable?.let { mainHandler.removeCallbacks(it) }
        val snapshot = text
        val r = Runnable {
            if (binding.etDraft.text?.toString().orEmpty() == snapshot) {
                refreshSuggestions(snapshot)
            }
        }
        suggestRunnable = r
        // Next frame: draft "/" is already on screen before chips rebuild.
        mainHandler.post(r)
    }

    private fun refreshSuggestions(text: String) {
        val users = completionUsers()
        val items = if (text.startsWith("/")) {
            CommandCompletions.completions(text, knownRooms, users).take(12)
        } else {
            emptyList()
        }
        val row = binding.suggestRow
        row.removeAllViews()
        if (items.isEmpty()) {
            binding.suggestScroll.visibility = View.GONE
            return
        }
        binding.suggestScroll.visibility = View.VISIBLE
        val pad = (6 * resources.displayMetrics.density).toInt()
        for (item in items) {
            val b = Button(this).apply {
                this.text = item
                textSize = 11f
                isAllCaps = false
                setPadding(pad, pad / 2, pad, pad / 2)
                setOnClickListener { applySuggestion(item) }
            }
            row.addView(b)
        }
    }

    private fun completionUsers(): List<String> {
        val me = binding.etUsername.text?.toString()?.trim().orEmpty().lowercase()
        val seen = linkedSetOf<String>()
        val out = mutableListOf<String>()
        for (nick in onlineUsers + SendTargetStore.loadRecentUsers(this)) {
            val n = nick.trim()
            if (n.isEmpty() || n.lowercase() == me) continue
            if (!seen.add(n.lowercase())) continue
            out.add(n)
        }
        return out
    }

    private fun applySuggestion(chosen: String) {
        val fill = if (chosen.endsWith(" ")) chosen else "$chosen "
        binding.etDraft.setText(fill)
        binding.etDraft.setSelection(fill.length)
        // TextWatcher schedules suggestions.
    }

    private fun insertSlash() {
        val et = binding.etDraft
        et.requestFocus()
        val editable = et.text ?: return
        var start = et.selectionStart
        var end = et.selectionEnd
        if (start < 0) start = editable.length
        if (end < 0) end = editable.length
        if (end < start) {
            val tmp = start
            start = end
            end = tmp
        }
        // Insert immediately; suggestion chips rebuild on the next frame.
        editable.replace(start, end, "/")
        et.setSelection(start + 1)
    }

    private fun applyTabComplete() {
        val text = binding.etDraft.text?.toString().orEmpty()
        val next = CommandCompletions.applyTab(text, knownRooms, completionUsers())
        if (next != null) {
            binding.etDraft.setText(next)
            binding.etDraft.setSelection(next.length)
        }
        // TextWatcher schedules suggestions.
    }


    private fun applyUiLocale() {
        binding.btnCopyPubkey.text = t("login.copy_pubkey")
        binding.btnRestoreKey.text = t("login.restore_key")
        binding.etHost.hint = t("login.host")
        binding.etPort.hint = t("login.port")
        binding.etUsername.hint = t("login.username")
        binding.btnConnect.text = t("login.connect")
        refreshKeyUi()
        binding.tvChatHint.text = t("status.chat_hint")
        binding.labelSendTo.text = t("send_to.label")
        binding.etDraft.hint = t("draft.hint")
        binding.btnClearDraft.contentDescription = t("draft.clear")
        binding.btnPlus.contentDescription = t("action.more")
        binding.btnSend.text = t("action.send")
        binding.btnDisconnect.text = t("action.disconnect_short")
        binding.labelDisconnect.text = t("action.disconnect")
        binding.labelVoice.text = t("action.voice")
        binding.labelPhoto.text = t("action.photo")
        binding.labelFile.text = t("action.file")
        binding.labelCanvas.text = t("action.canvas")
        binding.labelPiano.text = t("action.piano")
        binding.labelClock.text = t("action.clock")
        binding.labelBoard.text = t("action.board")
        binding.labelClear.text = t("action.clear")
        binding.labelLibrary.text = t("action.library")
        binding.labelNews.text = t("action.news")
        binding.labelMusic.text = t("action.music")
        binding.labelPad.text = t("action.pad")
        binding.labelGuest.text = t("action.guest")
        binding.labelAgent.text = t("action.agent")
        binding.labelPoll.text = t("action.poll")
        binding.labelHelp.text = t("action.help")
        binding.btnVoice.contentDescription =
            if (voiceRecorder != null) t("action.voice_release") else t("action.voice_hold")
        binding.btnPhoto.contentDescription = t("action.photo_desc")
        binding.btnFile.contentDescription = t("action.file_desc")
        binding.btnCanvas.contentDescription = t("action.canvas_desc")
        binding.btnPiano.contentDescription = t("action.piano_desc")
        binding.btnClock.contentDescription = t("action.clock_desc")
        binding.btnBoard.contentDescription = t("action.board_desc")
        binding.btnClear.contentDescription = t("action.clear_desc")
        binding.btnLibrary.contentDescription = t("action.library_desc")
        binding.btnNews.contentDescription = t("action.news_desc")
        binding.btnMusic.contentDescription = t("action.music_desc")
        binding.btnPad.contentDescription = t("action.pad_desc")
        binding.btnGuest.contentDescription = t("action.guest_desc")
        binding.btnAgent.contentDescription = t("action.agent_desc")
        binding.btnPoll.contentDescription = t("action.poll_desc")
        binding.btnHelp.contentDescription = t("action.help_desc")
        if (UiStrings.locale == UiLocale.ZH) {
            binding.btnLang.text = t("lang.button_to_en")
            binding.btnLang.contentDescription = t("lang.switch_to_en")
        } else {
            binding.btnLang.text = t("lang.button_to_zh")
            binding.btnLang.contentDescription = t("lang.switch_to_zh")
        }
        if (client == null && reconnectRunnable == null && voiceRecorder == null) {
            binding.tvStatus.text = t("status.disconnected")
        }
        refreshSendTargetButton()
        binding.newsPanel.applyLocale()
        binding.libraryReader.applyLocale()
        binding.gamePanel.applyLocale()
    }

    private fun refreshKeyUi() {
        binding.tvPubkey.text = keys.publicOpenSshLine
        binding.tvKeyHint.text = when {
            keys.freshlyGenerated -> t("login.key_hint_new", "file" to DURABLE)
            keys.restoredFromBackup -> t("login.key_hint_restored")
            else -> t("login.key_hint_existing", "file" to DURABLE)
        }
    }

    private companion object {
        const val DURABLE = "SSHChat/${DeviceKeyStore.DURABLE_NAME}"
        const val PREFS_UI = "sshchat_ui"
        const val PREF_CHAT_FONT_SP = "chat_font_sp"
    }

    private fun setupVoiceButton() {
        binding.btnVoice.setOnTouchListener { v, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    if (client == null) {
                        toast("toast.connect_first")
                        return@setOnTouchListener true
                    }
                    if (pendingUpload != null) {
                        toast("toast.upload_busy")
                        return@setOnTouchListener true
                    }
                    if (!hasAudioPermission()) {
                        requestAudioPermission.launch(Manifest.permission.RECORD_AUDIO)
                        return@setOnTouchListener true
                    }
                    startVoiceRecord()
                    v.parent?.requestDisallowInterceptTouchEvent(true)
                    true
                }
                MotionEvent.ACTION_UP -> {
                    finishVoiceRecord(send = true)
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    finishVoiceRecord(send = false)
                    true
                }
                else -> false
            }
        }
    }

    private fun hasAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun setVoiceRecordingUi(active: Boolean) {
        binding.voiceRecordingOverlay.visibility = if (active) View.VISIBLE else View.GONE
        if (active) {
            binding.btnVoice.setColorFilter(0xFFC62828.toInt())
            binding.btnVoice.contentDescription = t("action.voice_release")
            binding.tvStatus.text = t("status.recording")
        } else {
            binding.btnVoice.clearColorFilter()
            binding.btnVoice.contentDescription = t("action.voice_hold")
        }
    }

    private fun startVoiceRecord() {
        try {
            val dir = File(cacheDir, "sshchat-voice").also { it.mkdirs() }
            val rec = VoiceRecorder(this, dir)
            rec.start()
            voiceRecorder = rec
            setVoiceRecordingUi(true)
        } catch (e: Exception) {
            voiceRecorder = null
            setVoiceRecordingUi(false)
            toast("toast.record_failed", "error" to e.message)
        }
    }

    private fun finishVoiceRecord(send: Boolean) {
        val rec = voiceRecorder ?: return
        voiceRecorder = null
        setVoiceRecordingUi(false)
        if (!send) {
            rec.cancel()
            binding.tvStatus.text = t("status.recording_cancelled")
            return
        }
        val file = rec.stop(minMs = 400L)
        if (file == null) {
            binding.tvStatus.text = t("status.recording_short")
            toast("toast.recording_short")
            return
        }
        ensureConnectedThen { beginSendFile(file) }
    }

    private fun pickAndSendFile() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (pendingUpload != null) {
            toast("toast.upload_busy")
            return
        }
        mediaPickerOpen = true
        pickFile.launch(arrayOf("*/*"))
    }

    private fun startCanvas() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        appendLine(t("line.canvas_creating"))
        expectingOwnCanvas = true
        client?.send("/canvas")
    }

    private fun startClock() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        appendLine(t("line.clock_creating"))
        client?.send("/clock")
    }

    private fun toggleGamePanel() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        binding.gamePanel.myName = binding.etUsername.text?.toString()?.trim().orEmpty()
        val show = !binding.gamePanel.isPanelVisible()
        binding.gamePanel.setPanelVisible(show)
        if (show) {
            toast("toast.board_open")
        }
    }

    private fun applyGamePanelMaximize(max: Boolean) {
        val panel = binding.gamePanel
        val root = binding.root
        if (max == gamePanelFullscreen) return
        gamePanelFullscreen = max
        if (max) {
            val host = panel.parent as? ViewGroup ?: return
            // 已在 root 上则无需再挂
            if (host === root) {
                setGamePanelImmersive(true)
                ViewCompat.requestApplyInsets(panel)
                return
            }
            gamePanelHost = host
            gamePanelIndex = host.indexOfChild(panel)
            gamePanelHostLp = panel.layoutParams
            host.removeView(panel)
            root.addView(
                panel,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                ),
            )
            panel.bringToFront()
            setGamePanelImmersive(true)
            ViewCompat.requestApplyInsets(panel)
        } else {
            val host = gamePanelHost
            val curParent = panel.parent as? ViewGroup
            if (curParent != null) {
                curParent.removeView(panel)
            }
            if (host != null) {
                val idx = gamePanelIndex.coerceIn(0, host.childCount)
                val lp = gamePanelHostLp ?: LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
                // 避免重复 add
                if (panel.parent == null) {
                    host.addView(panel, idx, lp)
                }
            }
            gamePanelHost = null
            gamePanelIndex = -1
            gamePanelHostLp = null
            setGamePanelImmersive(false)
        }
        panel.requestLayout()
    }

    private fun setGamePanelImmersive(on: Boolean) {
        WindowCompat.setDecorFitsSystemWindows(window, !on)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        if (on) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            controller.hide(WindowInsetsCompat.Type.systemBars())
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    private fun startPiano() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        appendLine(t("line.piano_creating"))
        expectingOwnPiano = true
        client?.send("/piano")
    }

    private fun startMusic() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        appendLine(t("line.music_creating"))
        CommandUsage.record("/music play")
        client?.send("/music play")
    }

    private fun startGuest() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (isFinishing || isDestroyed) return
        val presets = intArrayOf(5, 10, 15, 30, 60)
        val labels = arrayOf(t("guest.m5"), t("guest.m10"), t("guest.m15"), t("guest.m30"), t("guest.m60"), t("common.custom"))
        AlertDialog.Builder(this)
            .setTitle(t("guest.title"))
            .setItems(labels) { _, which ->
                if (which in presets.indices) sendGuest(presets[which])
                else showGuestCustomMinutes()
            }
            .setNegativeButton(t("common.cancel"), null)
            .show()
    }

    private fun showGuestCustomMinutes() {
        if (isFinishing || isDestroyed) return
        val pad = dp(20)
        val et = android.widget.EditText(this).apply {
            hint = t("guest.minutes_hint")
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
            setText("5")
            setSelection(text.length)
        }
        val wrap = FrameLayout(this).apply {
            setPadding(pad, dp(8), pad, 0)
            addView(et)
        }
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(t("guest.custom_title"))
            .setMessage(t("guest.message"))
            .setView(wrap)
            .setPositiveButton(t("common.generate"), null)
            .setNegativeButton(t("common.cancel"), null)
            .create()
        dialog.setOnShowListener {
            dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val n = et.text?.toString()?.trim()?.toIntOrNull()
                if (n == null || n !in 1..60) {
                    toast("toast.minutes_invalid")
                    return@setOnClickListener
                }
                sendGuest(n)
                dialog.dismiss()
            }
        }
        dialog.show()
    }

    private fun sendGuest(minutes: Int) {
        val mins = minutes.coerceIn(1, 60)
        val cmd = "/guest $mins"
        appendLine(t("line.guest_creating", "cmd" to cmd))
        CommandUsage.record("/guest")
        client?.send(cmd)
    }

    private fun startAgent() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (isFinishing || isDestroyed) return
        val presets = intArrayOf(5, 10, 15, 30, 60)
        val labels = arrayOf(t("guest.m5"), t("guest.m10"), t("guest.m15"), t("guest.m30"), t("guest.m60"), t("common.custom"))
        AlertDialog.Builder(this)
            .setTitle(t("agent.title"))
            .setItems(labels) { _, which ->
                if (which in presets.indices) sendAgent(presets[which])
                else showAgentCustomMinutes()
            }
            .setNegativeButton(t("common.cancel"), null)
            .show()
    }

    private fun showAgentCustomMinutes() {
        if (isFinishing || isDestroyed) return
        val pad = dp(20)
        val et = android.widget.EditText(this).apply {
            hint = t("guest.minutes_hint")
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
            setText("5")
            setSelection(text.length)
        }
        val wrap = FrameLayout(this).apply {
            setPadding(pad, dp(8), pad, 0)
            addView(et)
        }
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(t("guest.custom_title"))
            .setMessage(t("agent.message"))
            .setView(wrap)
            .setPositiveButton(t("common.generate"), null)
            .setNegativeButton(t("common.cancel"), null)
            .create()
        dialog.setOnShowListener {
            dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val n = et.text?.toString()?.trim()?.toIntOrNull()
                if (n == null || n !in 1..60) {
                    toast("toast.minutes_invalid")
                    return@setOnClickListener
                }
                sendAgent(n)
                dialog.dismiss()
            }
        }
        dialog.show()
    }

    private fun sendAgent(minutes: Int) {
        if (isFinishing || isDestroyed) return
        val mins = minutes.coerceIn(1, 60)
        val pad = dp(20)
        val et = android.widget.EditText(this).apply {
            hint = t("agent.password_hint")
            inputType =
                android.text.InputType.TYPE_CLASS_TEXT or
                    android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        val wrap = FrameLayout(this).apply {
            setPadding(pad, dp(8), pad, 0)
            addView(et)
        }
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(t("agent.password_title"))
            .setMessage(t("agent.password_message"))
            .setView(wrap)
            .setPositiveButton(t("common.generate"), null)
            .setNegativeButton(t("common.cancel"), null)
            .create()
        dialog.setOnShowListener {
            dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val pw = et.text?.toString()?.trim().orEmpty()
                if (pw.isEmpty()) {
                    toast("toast.agent_password_required")
                    return@setOnClickListener
                }
                val cmd = "/agent $pw $mins"
                appendLine(t("line.agent_creating", "mins" to mins))
                CommandUsage.record("/agent")
                client?.send(cmd)
                dialog.dismiss()
            }
        }
        dialog.show()
    }

    private fun openPollMenu() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        val items = arrayOf(t("poll.start"), t("poll.view"), t("poll.close"))
        AlertDialog.Builder(this)
            .setTitle(t("poll.title"))
            .setItems(items) { _, which ->
                when (which) {
                    0 -> showPollCreateDialog()
                    1 -> {
                        appendLine(t("line.poll_view"))
                        CommandUsage.record("/poll")
                        client?.send("/poll")
                    }
                    2 -> {
                        appendLine(t("line.poll_close"))
                        CommandUsage.record("/poll close")
                        client?.send("/poll close")
                    }
                }
            }
            .setNegativeButton(t("common.cancel"), null)
            .show()
    }

    private fun showPollCreateDialog() {
        if (isFinishing || isDestroyed) return
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        val pad = dp(16)
        val gap = dp(8)
        val question = android.widget.EditText(this).apply {
            hint = t("poll.question_hint")
            maxLines = 2
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        }
        val optionsBox = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
        }
        fun addOptionField(hintText: String) {
            if (optionsBox.childCount >= 8) {
                toast("toast.poll_max_options")
                return
            }
            val et = android.widget.EditText(this).apply {
                hint = hintText
                maxLines = 1
                inputType = android.text.InputType.TYPE_CLASS_TEXT or
                    android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            }
            val lp = android.widget.LinearLayout.LayoutParams(
                android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = gap }
            optionsBox.addView(et, lp)
        }
        addOptionField(t("poll.option_n", "n" to 1))
        addOptionField(t("poll.option_n", "n" to 2))
        val addBtn = android.widget.Button(this).apply {
            text = t("poll.add_option")
            setOnClickListener {
                addOptionField(t("poll.option_n", "n" to optionsBox.childCount + 1))
                isEnabled = optionsBox.childCount < 8
            }
        }
        val form = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding(pad, dp(8), pad, dp(4))
            addView(
                question,
                android.widget.LinearLayout.LayoutParams(
                    android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                    android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            addView(
                optionsBox,
                android.widget.LinearLayout.LayoutParams(
                    android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                    android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            addView(
                addBtn,
                android.widget.LinearLayout.LayoutParams(
                    android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                    android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = gap },
            )
        }
        val scroll = android.widget.ScrollView(this).apply { addView(form) }
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(t("poll.new_title"))
            .setView(scroll)
            .setPositiveButton(t("poll.create"), null)
            .setNegativeButton(t("common.cancel"), null)
            .create()
        dialog.setOnShowListener {
            dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val q = question.text?.toString().orEmpty().replace("|", " ").trim()
                if (q.isEmpty()) {
                    toast("toast.poll_question_required")
                    return@setOnClickListener
                }
                if (q.length > 120) {
                    toast("toast.poll_question_long")
                    return@setOnClickListener
                }
                val opts = mutableListOf<String>()
                for (i in 0 until optionsBox.childCount) {
                    val et = optionsBox.getChildAt(i) as? android.widget.EditText ?: continue
                    val t = et.text?.toString().orEmpty().replace("|", " ").trim()
                    if (t.isEmpty()) continue
                    if (t.length > 60) {
                        toast("toast.poll_option_long")
                        return@setOnClickListener
                    }
                    opts.add(t)
                }
                if (opts.size < 2) {
                    toast("toast.poll_min_options")
                    return@setOnClickListener
                }
                val cmd = "/poll new " + (listOf(q) + opts).joinToString(" | ")
                appendLine(t("line.poll_creating"))
                CommandUsage.record("/poll new")
                client?.send(cmd)
                dialog.dismiss()
            }
        }
        dialog.show()
    }

    private fun cancelPadEditWait() {
        padEditTimeout?.let { binding.root.removeCallbacks(it) }
        padEditTimeout = null
        pendingPadEdit = false
    }

    private fun startPadEdit() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (pendingPadEdit) {
            toast("toast.pad_opening")
            return
        }
        pendingPadEdit = true
        appendLine(t("line.pad_creating"))
        val timeout = Runnable {
            if (pendingPadEdit) {
                pendingPadEdit = false
                toast("toast.pad_timeout")
                appendLine(t("line.pad_timeout"))
            }
        }
        padEditTimeout = timeout
        binding.root.postDelayed(timeout, 8_000L)
        client?.send("/pad dump")
    }

    private fun showPadEditorDialog(text: String) {
        if (isFinishing || isDestroyed) return
        padEditDialog?.dismiss()
        val input = android.widget.EditText(this).apply {
            setText(text)
            setSelection(text.length)
            minLines = 8
            maxLines = 16
            gravity = android.view.Gravity.TOP or android.view.Gravity.START
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                android.text.InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            setHorizontallyScrolling(false)
            hint = t("pad.hint")
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        val scroll = android.widget.ScrollView(this).apply {
            addView(
                input,
                android.widget.FrameLayout.LayoutParams(
                    android.widget.FrameLayout.LayoutParams.MATCH_PARENT,
                    android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            setPadding(0, dp(8), 0, 0)
        }
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle(t("pad.title"))
            .setView(scroll)
            .setPositiveButton(t("common.save")) { _, _ ->
                val body = input.text?.toString().orEmpty()
                val b64 = android.util.Base64.encodeToString(
                    body.toByteArray(Charsets.UTF_8),
                    android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP,
                )
                client?.send("/pad load $b64")
            }
            .setNeutralButton(t("common.clear")) { _, _ ->
                client?.send("/pad clear")
            }
            .setNegativeButton(t("common.cancel"), null)
            .create()
        padEditDialog = dialog
        dialog.setOnDismissListener { padEditDialog = null }
        dialog.show()
    }

    private fun sendSlashCommand(command: String) {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        val cmd = command.trim()
        if (cmd.isEmpty()) return
        if (cmd.startsWith("/")) CommandUsage.record(cmd)
        client?.send(cmd)
    }

    private fun copyUriAndSend(uri: Uri, fallbackName: String) {
        bg.execute {
            try {
                val dir = File(cacheDir, "sshchat-media").also { it.mkdirs() }
                val safe = fallbackName.replace(Regex("""[\\/]"""), "_").take(180)
                val out = File(dir, "${System.currentTimeMillis()}-$safe")
                contentResolver.openInputStream(uri)?.use { input ->
                    out.outputStream().use { input.copyTo(it) }
                } ?: error(t("toast.file_missing"))
                runOnUiThread { ensureConnectedThen { beginSendFile(out) } }
            } catch (e: Exception) {
                runOnUiThread {
                    toast("toast.read_failed", "error" to e.message)
                }
            }
        }
    }

    private fun guessDisplayName(uri: Uri): String? {
        contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c ->
                if (c.moveToFirst()) {
                    val i = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                    if (i >= 0) return c.getString(i)?.takeIf { it.isNotBlank() }
                }
            }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    private fun showPhotoMenu() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (pendingUpload != null) {
            toast("toast.upload_busy")
            return
        }
        AlertDialog.Builder(this)
            .setTitle(t("media.pick_title"))
            .setItems(arrayOf(t("media.take_photo"), t("media.pick_gallery"), t("media.record_video"))) { _, which ->
                when (which) {
                    0 -> ensureCameraThen { launchCamera() }
                    1 -> {
                        mediaPickerOpen = true
                        pickImage.launch("image/*")
                    }
                    2 -> ensureCameraThen { launchVideo() }
                }
            }
            .show()
    }

    private fun ensureCameraThen(action: () -> Unit) {
        val ok = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED
        if (ok) action()
        else {
            pendingCameraAction = action
            requestCameraPermission.launch(Manifest.permission.CAMERA)
        }
    }

    private fun launchCamera() {
        mediaPickerOpen = true
        val dir = File(cacheDir, "sshchat-camera").also { it.mkdirs() }
        val file = File(dir, "cap-${System.currentTimeMillis()}.jpg")
        cameraTarget = file
        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
        takePicture.launch(uri)
    }

    private fun launchVideo() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        if (pendingUpload != null) {
            toast("toast.upload_busy")
            return
        }
        mediaPickerOpen = true
        val dir = File(cacheDir, "sshchat-camera").also { it.mkdirs() }
        val file = File(dir, "vid-${System.currentTimeMillis()}.mp4")
        videoTarget = file
        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
        takeVideo.launch(uri)
    }

    private fun beginSendFile(file: File) {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        pendingUpload = file
        binding.tvStatus.text = t("status.waiting_upload")
        appendLine(t("line.sending_file", "name" to file.name, "cmd" to sendTarget.sendfileCommand()))
        scheduleUploadWaitTimeout()
        client?.send(sendTarget.sendfileCommand())
    }

    private fun cancelUploadWait() {
        uploadWaitRunnable?.let { mainHandler.removeCallbacks(it) }
        uploadWaitRunnable = null
    }

    private fun scheduleUploadWaitTimeout() {
        cancelUploadWait()
        val r = Runnable {
            uploadWaitRunnable = null
            if (pendingUpload != null) {
                pendingUpload = null
                appendLine(t("line.send_timeout"))
                binding.tvStatus.text = t("status.upload_failed")
            }
        }
        uploadWaitRunnable = r
        mainHandler.postDelayed(r, 45_000L)
    }

    /** Reconnect if camera/gallery killed the SSH socket, then run [block]. */
    private fun ensureConnectedThen(block: () -> Unit) {
        if (client != null) {
            block()
            return
        }
        val user = binding.etUsername.text?.toString()?.trim().orEmpty().ifEmpty {
            getSharedPreferences("sshchat_ui", MODE_PRIVATE).getString("username", "").orEmpty()
        }
        if (user.isEmpty()) {
            toast("toast.session_lost")
            setConnected(false)
            return
        }
        if (binding.etUsername.text.isNullOrEmpty()) {
            binding.etUsername.setText(user)
        }
        appendLine(t("line.reconnect_media"))
        onConnectedOnce = block
        connect(clearChat = false)
    }

    private fun bumpFont(delta: Float) {
        chatSp = (chatSp + delta).coerceIn(7f, 22f)
        uiPrefs().edit().putFloat(PREF_CHAT_FONT_SP, chatSp).apply()
        applyFont()
    }

    private fun uiPrefs() = getSharedPreferences(PREFS_UI, MODE_PRIVATE)

    private fun boardTypeface(): Typeface {
        boardMono?.let { return it }
        val tf = ResourcesCompat.getFont(this, R.font.board_mono) ?: Typeface.MONOSPACE
        boardMono = tf
        return tf
    }

    private fun styleBoardTextView(tv: TextView) {
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, chatSp)
        tv.typeface = boardTypeface()
        tv.letterSpacing = 0f
        tv.includeFontPadding = false
    }

    private fun applyFont() {
        for (i in 0 until binding.chatLog.childCount) {
            when (val child = binding.chatLog.getChildAt(i)) {
                is TextView -> applyFontToTextView(child)
                is ViewGroup -> applyFontToGroup(child)
            }
        }
    }

    private fun applyFontToTextView(tv: TextView) {
        if (tv is Button) return
        if (tv.tag == "board") {
            styleBoardTextView(tv)
            return
        }
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, chatSp)
    }

    private fun applyFontToGroup(group: ViewGroup) {
        for (i in 0 until group.childCount) {
            when (val child = group.getChildAt(i)) {
                is TextView -> applyFontToTextView(child)
                is ViewGroup -> applyFontToGroup(child)
            }
        }
    }

    private fun refreshHostLabel() {
        val host = binding.etHost.text?.toString()?.trim().orEmpty()
            .ifEmpty { BuildConfig.DEFAULT_HOST }
        val port = ServerSettings.parsePort(binding.etPort.text?.toString())
            ?: BuildConfig.DEFAULT_PORT
        binding.tvHost.text = "$host:$port"
    }

    private fun connect(clearChat: Boolean = true) {
        val user = binding.etUsername.text?.toString()?.trim().orEmpty()
        if (user.isEmpty()) {
            toast("toast.user_required")
            onConnectedOnce = null
            return
        }
        val host = binding.etHost.text?.toString()?.trim().orEmpty()
        if (host.isEmpty()) {
            toast("toast.host_required")
            onConnectedOnce = null
            return
        }
        val port = ServerSettings.parsePort(binding.etPort.text?.toString())
        if (port == null) {
            toast("toast.port_invalid")
            onConnectedOnce = null
            return
        }
        ServerSettings.save(this, host, port)
        refreshHostLabel()
        maybeAskNotifyPermission()
        userDisconnectRequested = false
        wantSession = true
        cancelReconnect()
        client?.disconnect()
        client = null
        libraryParser.reset()
        newsParser.reset()
        if (clearChat) {
            binding.chatLog.removeAllViews()
            appendLine("[*] connecting…")
        }
        val kp = DeviceKeyStore.toKeyPair(keys.privateSeed)
        val c = SshChatClient(
            host = host,
            port = port,
            username = user,
            keyPair = kp,
            onLine = { line -> runOnUiThread { handleIncoming(line) } },
            onStatus = { s ->
                runOnUiThread {
                    val connected = s.startsWith(t("status.connected")) ||
                        s.startsWith("已连接") ||
                        s.startsWith("Connected", ignoreCase = true)
                    binding.tvStatus.text = s
                    if (connected) {
                        reconnectAttempt = 0
                        SshKeepAliveService.start(this)
                        sendTarget = SendTargetStore.loadTarget(this@MainActivity)
                        refreshSendTargetButton()
                        refreshOnlineUsers()
                        client?.send("/lang ${UiStrings.locale.code}")
                        val once = onConnectedOnce
                        onConnectedOnce = null
                        once?.invoke()
                    }
                }
            },
            onDisconnected = { reason ->
                runOnUiThread {
                    client = null
                    SshKeepAliveService.stop(this)
                    if (mediaPickerOpen) {
                        setConnected(false)
                        binding.tvStatus.text = t("status.media_picker")
                        return@runOnUiThread
                    }
                    if (userDisconnectRequested) {
                        setConnected(false)
                        binding.tvStatus.text = reason?.let { t("status.disconnect_err", "error" to it) } ?: t("status.disconnected_named")
                        return@runOnUiThread
                    }
                    setConnected(false)
                    binding.tvStatus.text = reason?.let { t("status.disconnect_err", "error" to it) } ?: t("status.disconnected_named")
                    scheduleReconnect(reason)
                }
            },
        )
        client = c
        setConnected(true)
        c.connect()
        getSharedPreferences("sshchat_ui", MODE_PRIVATE)
            .edit()
            .putString("username", user)
            .apply()
    }

    private fun maybeAskNotifyPermission() {
        if (android.os.Build.VERSION.SDK_INT < 33) return
        val ok = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!ok) requestNotifyPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun confirmDisconnect() {
        if (client == null && reconnectRunnable == null) return
        AlertDialog.Builder(this)
            .setTitle(t("disconnect.title"))
            .setMessage(t("disconnect.message"))
            .setPositiveButton(t("disconnect.confirm")) { _, _ -> disconnect() }
            .setNegativeButton(t("common.cancel"), null)
            .show()
    }

    private fun disconnect() {
        userDisconnectRequested = true
        wantSession = false
        cancelReconnect()
        mediaPickerOpen = false
        onConnectedOnce = null
        cancelUploadWait()
        pendingUpload = null
        voiceRecorder?.cancel()
        voiceRecorder = null
        setVoiceRecordingUi(false)
        SshKeepAliveService.stop(this)
        client?.disconnect()
        client = null
        libraryParser.reset()
        newsParser.reset()
        binding.libraryReader.reset()
        binding.newsPanel.reset()
        setConnected(false)
        binding.tvStatus.text = t("status.disconnected")
    }

    private fun cancelReconnect() {
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        reconnectRunnable = null
    }

    private fun scheduleReconnect(reason: String? = null) {
        if (userDisconnectRequested || !wantSession || mediaPickerOpen) return
        cancelReconnect()
        val attempt = reconnectAttempt.coerceAtMost(6)
        val delayMs = minOf(60_000L, 1_000L shl attempt)
        reconnectAttempt = attempt + 1
        val sec = delayMs / 1000
        binding.tvStatus.text = reason?.let { t("status.disconnect_err_retry", "error" to it, "sec" to sec) }
            ?: t("status.reconnect_in", "sec" to sec)
        val r = Runnable {
            reconnectRunnable = null
            if (userDisconnectRequested || !wantSession || mediaPickerOpen) return@Runnable
            connect(clearChat = false)
        }
        reconnectRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    override fun onResume() {
        super.onResume()
        if (!wantSession || userDisconnectRequested || mediaPickerOpen || client != null) return
        val user = binding.etUsername.text?.toString()?.trim().orEmpty().ifEmpty {
            uiPrefs().getString("username", "").orEmpty()
        }
        if (user.isEmpty()) return
        if (binding.etUsername.text.isNullOrEmpty()) binding.etUsername.setText(user)
        cancelReconnect()
        connect(clearChat = false)
    }

    private var lastSendAt = 0L
    private var lastSendText = ""

    private fun send() {
        val text = binding.etDraft.text?.toString().orEmpty()
        if (text.isBlank()) return
        val now = android.os.SystemClock.elapsedRealtime()
        // Soft keyboard + Send button (or repeated IME_ACTION) can fire twice quickly.
        if (text == lastSendText && now - lastSendAt < 500L) return
        lastSendText = text
        lastSendAt = now
        if (text.startsWith("/")) CommandUsage.record(text)
        binding.etDraft.setText("")
        val cmd = text.trim().lowercase()
        if (cmd == "/cls" || cmd == "/clear") {
            // Clear locally like PC/terminal clients; still notify server for ack.
            clearScreen(announce = false)
            client?.send(text.trim())
            return
        }
        // Don't local-echo: server broadcast is the source of truth (same as desktop GUI).
        val outbound = SendTarget.outboundText(sendTarget, text)
        val trimmed = text.trim()
        val bodyForEcho = when {
            trimmed.lowercase().startsWith("/msg ") -> {
                val parts = trimmed.split(Regex("""\s+"""), limit = 3)
                if (parts.size >= 3) parts[2] else trimmed
            }
            else -> trimmed
        }
        MessageAlert.noteOutbound(bodyForEcho)
        client?.send(outbound)
    }

    private fun refreshSendTargetButton() {
        binding.btnSendTarget.text = sendTarget.label()
        binding.btnSendTarget.isEnabled = client != null
    }

    private fun setSendTarget(target: SendTarget) {
        sendTarget = target
        SendTargetStore.saveTarget(this, target)
        refreshSendTargetButton()
    }

    private fun refreshOnlineUsers() {
        expectingNames = true
        client?.send("/names")
        client?.send("/rooms")
    }

    private fun showSendTargetPicker() {
        if (client == null) {
            toast("toast.connect_first")
            return
        }
        val me = binding.etUsername.text?.toString()?.trim().orEmpty()
        val room = SendTargetStore.loadCurrentRoom(this)
        val items = mutableListOf<String>()
        val actions = mutableListOf<() -> Unit>()

        items.add(t("send_to.current_room", "room" to room))
        actions.add {
            setSendTarget(SendTarget.CurrentRoom(room))
        }

        val seen = mutableSetOf<String>()
        fun addUser(nick: String) {
            val n = nick.trim()
            if (n.isEmpty() || n.equals(me, ignoreCase = true)) return
            val key = n.lowercase()
            if (!seen.add(key)) return
            items.add(t("send_to.pm", "nick" to n))
            actions.add { setSendTarget(SendTarget.User(n)) }
        }

        onlineUsers.forEach { addUser(it) }
        SendTargetStore.loadRecentUsers(this).forEach { addUser(it) }

        items.add(t("send_to.pick_user"))
        actions.add {
            val input = android.widget.EditText(this).apply {
                hint = t("send_to.user_hint")
                setText("")
            }
            AlertDialog.Builder(this)
                .setTitle(t("send_to.user_title"))
                .setView(input)
                .setPositiveButton(t("common.ok")) { _, _ ->
                    val n = input.text?.toString()?.trim().orEmpty()
                    if (n.isNotEmpty()) setSendTarget(SendTarget.User(n))
                }
                .setNegativeButton(t("common.cancel"), null)
                .show()
        }

        items.add(t("send_to.pick_room"))
        actions.add {
            val input = android.widget.EditText(this).apply {
                hint = t("send_to.room_hint")
                setText("")
            }
            AlertDialog.Builder(this)
                .setTitle(t("send_to.room_title"))
                .setView(input)
                .setPositiveButton(t("common.ok")) { _, _ ->
                    val r = input.text?.toString()?.trim()?.removePrefix("#").orEmpty()
                    if (r.isNotEmpty()) setSendTarget(SendTarget.NamedRoom(r))
                }
                .setNegativeButton(t("common.cancel"), null)
                .show()
        }

        items.add(t("send_to.refresh_users"))
        actions.add { refreshOnlineUsers() }

        AlertDialog.Builder(this)
            .setTitle(t("send_to.title"))
            .setItems(items.toTypedArray()) { _, which ->
                actions.getOrNull(which)?.invoke()
            }
            .show()
    }

    private fun applyRoomFromServer(line: String) {
        ChatLineParsers.parseRoomsList(line)?.let { rooms ->
            SendTargetStore.rememberRooms(this, rooms)
            knownRooms = SendTargetStore.loadKnownRooms(this)
        }
        ChatLineParsers.parseActiveRoom(line)?.let { room ->
            if (pendingUpload != null) {
                cancelUploadWait()
                pendingUpload = null
                binding.tvStatus.text = t("status.room_switched_cancel_file")
            }
            SendTargetStore.saveCurrentRoom(this, room)
            knownRooms = SendTargetStore.loadKnownRooms(this)
            if (sendTarget is SendTarget.CurrentRoom) {
                sendTarget = SendTarget.CurrentRoom(room)
                SendTargetStore.saveTarget(this, sendTarget)
            }
            refreshSendTargetButton()
        }
    }

    private fun clearScreen(announce: Boolean) {
        binding.chatLog.removeAllViews()
        binding.gamePanel.clear()
        if (announce) {
            appendLine("[*] Screen cleared.")
        }
    }

    private val screenCleared = Regex(
        """^(?:\[[\d:.\sAPMapm/-]+]\s*)?(?:\[\*]\s*)?Screen cleared\.?\s*$""",
        RegexOption.IGNORE_CASE,
    )
    private val ansiClear = Regex("""\u001B\[[0-9;]*[HJKjk]""")

    private fun handleIncoming(line: String) {
        if (PtyNoise.shouldDrop(line)) return
        val stripped = ansiClear.replace(line, "").trimEnd()
        if (stripped.isEmpty()) return
        if (screenCleared.matches(stripped) ||
            stripped.equals("Screen cleared.", ignoreCase = true) ||
            stripped.equals("[*] Screen cleared.", ignoreCase = true)
        ) {
            clearScreen(announce = false)
            appendLine("[*] Screen cleared.")
            return
        }
        applyRoomFromServer(stripped)
        if (expectingNames) {
            ChatLineParsers.parseNames(stripped)?.let { names ->
                onlineUsers = names.members
                expectingNames = false
                SendTargetStore.rememberRooms(this, listOf(names.room))
                knownRooms = SendTargetStore.loadKnownRooms(this)
                if (sendTarget is SendTarget.CurrentRoom) {
                    sendTarget = SendTarget.CurrentRoom(names.room)
                    SendTargetStore.saveCurrentRoom(this, names.room)
                    refreshSendTargetButton()
                }
                return
            }
        }
        ChatLineParsers.parsePm(stripped)?.let { pm ->
            MessageAlert.playIfNeeded(this, stripped, binding.etUsername.text?.toString().orEmpty())
            SendTargetStore.rememberRecent(this, pm.from)
            appendPmLine(pm.from, pm.body)
            return
        }
        ChatLineParsers.parsePadDump(stripped)?.let { b64 ->
            if (!pendingPadEdit) {
                // Unsolicited dump — ignore quietly (another client may have requested it).
                return
            }
            cancelPadEditWait()
            try {
                val text = if (b64.isEmpty()) {
                    ""
                } else {
                    val bytes = android.util.Base64.decode(
                        b64,
                        android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP,
                    )
                    String(bytes, Charsets.UTF_8)
                }
                showPadEditorDialog(text)
            } catch (_: Exception) {
                Toast.makeText(
                    this,
                    t("line.pad_invalid").removePrefix("[*]").trim(),
                    Toast.LENGTH_SHORT,
                ).show()
                appendLine(t("line.pad_invalid"))
            }
            return
        }
        SecureInvite.absorbFileMeta(stripped, pendingFileMeta)
        val open = SecureInvite.parseGuiOpen(stripped)
        if (open != null) {
            when (open.kind) {
                SecureInvite.Kind.DOWNLOAD -> {
                    val from = pendingFileMeta.sender
                    val me = binding.etUsername.text?.toString()?.trim().orEmpty()
                    val ownCopy = !from.isNullOrBlank() && me.isNotEmpty() && from.equals(me, ignoreCase = true)
                    if (!ownCopy) {
                        MessageAlert.play(this)
                    }
                    startDownload(open.url, open.key, from)
                }
                SecureInvite.Kind.CANVAS -> {
                    val own = expectingOwnCanvas
                    expectingOwnCanvas = false
                    val me = binding.etUsername.text?.toString()?.trim().orEmpty()
                    val creator = pendingFileMeta.sender?.trim().orEmpty()
                    pendingFileMeta.reset()
                    val sameNickOtherDevice =
                        !own && creator.isNotEmpty() && me.isNotEmpty() &&
                            creator.equals(me, ignoreCase = true)
                    if (sameNickOtherDevice) {
                        appendLine(t("line.canvas_other"))
                        appendLine("[*] ${open.url}")
                        appendLine(t("line.key", "key" to open.key))
                    } else {
                        appendLine(t("line.canvas_open"))
                        startActivity(WebInviteActivity.canvas(this, open.url, open.key))
                    }
                }
                SecureInvite.Kind.PIANO -> {
                    val own = expectingOwnPiano
                    expectingOwnPiano = false
                    val me = binding.etUsername.text?.toString()?.trim().orEmpty()
                    val creator = pendingFileMeta.sender?.trim().orEmpty()
                    pendingFileMeta.reset()
                    val token = SecureInvite.pathToken(open.url, "piano")
                    if (token != null) {
                        if (!own && token in seenPianoTokens) return
                        seenPianoTokens.add(token)
                    }
                    val sameNickOtherDevice =
                        !own && creator.isNotEmpty() && me.isNotEmpty() &&
                            creator.equals(me, ignoreCase = true)
                    if (sameNickOtherDevice) {
                        appendLine(t("line.piano_other"))
                        appendLine("[*] ${open.url}")
                        appendLine(t("line.key", "key" to open.key))
                    } else {
                        appendLine(t("line.piano_open"))
                        startActivity(WebInviteActivity.piano(this, open.url, open.key))
                    }
                }
                SecureInvite.Kind.UPLOAD -> {
                    val pending = pendingUpload
                    if (pending != null) {
                        cancelUploadWait()
                        pendingUpload = null
                        startUpload(open.url, open.key, pending)
                    } else {
                        appendLine(t("line.upload_open"))
                        startActivity(WebInviteActivity.upload(this, open.url, open.key))
                    }
                }
                SecureInvite.Kind.CLOCK -> {
                    MessageAlert.play(this)
                    val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
                    cm.setPrimaryClip(ClipData.newPlainText("sshchat-clock", open.url))
                    toast("toast.clock_copied")
                    appendLine(t("line.clock_open"))
                    startActivity(WebInviteActivity.clock(this, open.url))
                }
                SecureInvite.Kind.MUSIC -> {
                    pendingFileMeta.reset()
                    appendLine(t("line.music_open"))
                    startActivity(WebInviteActivity.music(this, open.url, open.key))
                }
            }
            return
        }
        SecureInvite.parseClockUrl(stripped)?.let { clockUrl ->
            MessageAlert.play(this)
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("sshchat-clock", clockUrl))
            toast("toast.clock_copied")
            appendLine(t("line.clock_open"))
            startActivity(WebInviteActivity.clock(this, clockUrl))
            return
        }
        SecureInvite.parseGuestUrl(stripped)?.let { guestUrl ->
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("sshchat-guest", guestUrl))
            toast("toast.invite_copied")
            appendLine(stripped)
            return
        }
        if (pendingUpload != null && SecureInvite.isSendfileFailure(stripped)) {
            cancelUploadWait()
            pendingUpload = null
            appendLine(stripped)
            binding.tvStatus.text = t("status.upload_failed")
            return
        }
        if (SecureInvite.isInviteNoise(stripped)) return
        MessageAlert.playIfNeeded(this, stripped, binding.etUsername.text?.toString().orEmpty())
        appendLine(stripped)
    }

    private fun startUpload(url: String, key: String, file: File) {
        cancelUploadWait()
        binding.tvStatus.text = t("status.uploading", "name" to file.name)
        appendLine(t("line.uploading", "name" to file.name))
        bg.execute {
            try {
                val remote = SecureUpload.upload(url, key, file)
                val mime = MediaMime.guess(remote.ifBlank { file.name })
                val who = binding.etUsername.text?.toString()?.trim().orEmpty()
                val media = DownloadedMedia(
                    file,
                    remote.ifBlank { file.name },
                    mime,
                    sender = who.ifBlank { null },
                )
                runOnUiThread {
                    binding.tvStatus.text = t("status.uploaded", "name" to media.name)
                    appendMediaEntry(media, autoOpen = media.isImage || media.isVideo)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    binding.tvStatus.text = t("status.upload_failed")
                    appendLine(t("line.send_failed", "name" to file.name, "error" to e.message))
                }
            }
        }
    }

    private fun startDownload(url: String, key: String, sender: String?) {
        binding.tvStatus.text = t("status.receiving")
        val from = sender?.trim()?.ifBlank { null }
        pendingFileMeta.reset()
        bg.execute {
            try {
                val dir = File(cacheDir, "sshchat-media")
                val fetched = SecureDownload.fetch(url, key, dir)
                val media = fetched.copy(sender = from)
                runOnUiThread {
                    binding.tvStatus.text = t("status.received", "name" to media.name)
                    appendMediaEntry(media, autoOpen = media.isImage || media.isVideo || media.isAudio)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    binding.tvStatus.text = t("status.recv_failed")
                    appendLine(t("line.recv_failed", "error" to e.message))
                }
            }
        }
    }

    /** Chat chip + optional thumb; tap anytime to reopen preview (like PC 预览). */
    private fun appendMediaEntry(media: DownloadedMedia, autoOpen: Boolean) {
        val kind = MediaMime.kindLabel(media.mime, media.name)
        val action = when {
            media.isAudio -> t("bubble.tap_play")
            media.isVideo -> t("bubble.tap_play")
            media.isImage -> t("bubble.tap_again")
            else -> t("bubble.tap_open")
        }
        val size = formatSize(media.file.length())
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), dp(8), dp(10), dp(8))
            background = bubbleDrawable(0xFFE8F5E9.toInt())
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).also {
                it.topMargin = dp(4)
                it.bottomMargin = dp(4)
                it.marginEnd = dp(36)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener {
                if (!media.file.isFile) {
                    toast("toast.local_file_gone")
                    return@setOnClickListener
                }
                startActivity(MediaPreviewActivity.intent(this@MainActivity, media))
            }
        }
        val title = TextView(this).apply {
            text = buildString {
                media.sender?.takeIf { it.isNotBlank() }?.let { append(t("bubble.from", "nick" to it)) }
                append("[$kind] ${media.name} ($size)")
            }
            setTextSize(TypedValue.COMPLEX_UNIT_SP, chatSp)
            setTextColor(0xFF1B5E20.toInt())
            typeface = Typeface.MONOSPACE
            setTypeface(typeface, Typeface.BOLD)
        }
        val hint = TextView(this).apply {
            text = action
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 1f).coerceAtLeast(10f))
            setTextColor(0xFF0B57D0.toInt())
            paint.isUnderlineText = true
            setPadding(0, dp(2), 0, 0)
        }
        card.addView(title)
        if (media.isImage && media.file.isFile) {
            val thumb = ImageView(this).apply {
                adjustViewBounds = true
                scaleType = ImageView.ScaleType.FIT_START
                maxHeight = dp(160)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).also { it.topMargin = dp(6) }
                contentDescription = media.name
                setImageBitmap(decodeThumb(media.file, dp(320)))
            }
            card.addView(thumb)
        }
        card.addView(hint)
        binding.chatLog.addView(card)
        scrollChatToBottom()
        if (autoOpen) {
            binding.chatLog.postDelayed({
                if (media.file.isFile) {
                    startActivity(MediaPreviewActivity.intent(this, media))
                }
            }, 80L)
        }
    }

    private fun decodeThumb(file: File, maxPx: Int): android.graphics.Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            var sample = 1
            val w = bounds.outWidth.coerceAtLeast(1)
            val h = bounds.outHeight.coerceAtLeast(1)
            while (w / sample > maxPx || h / sample > maxPx) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            BitmapFactory.decodeFile(file.absolutePath, opts)
        } catch (_: Exception) {
            null
        }
    }

    private fun appendPmLine(from: String, body: String) {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).also { it.topMargin = dp(3); it.bottomMargin = dp(3) }
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = bubbleDrawable(0xFFE3F2FD.toInt())
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).also {
                it.marginEnd = dp(36)
            }
        }
        val tag = TextView(this).apply {
            text = t("bubble.pm_chip", "nick" to from)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 1f).coerceAtLeast(10f))
            setTextColor(0xFF1565C0.toInt())
            typeface = Typeface.DEFAULT_BOLD
        }
        val bodyTv = TextView(this).apply {
            text = body
            setTextSize(TypedValue.COMPLEX_UNIT_SP, chatSp)
            setTextColor(0xFF222222.toInt())
            setTextIsSelectable(true)
        }
        val hint = TextView(this).apply {
            text = t("bubble.reply_pm")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 1f).coerceAtLeast(10f))
            setTextColor(0xFF0B57D0.toInt())
            paint.isUnderlineText = true
            setPadding(0, dp(2), 0, 0)
            isClickable = true
            isFocusable = true
            setOnClickListener {
                setSendTarget(SendTarget.User(from))
                toast("status.pm_switched", "nick" to from)
            }
        }
        card.addView(tag)
        card.addView(bodyTv)
        card.addView(hint)
        card.addView(TextView(this).apply {
            text = ChatLineParsers.extractDisplayTime("")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 3f).coerceAtLeast(9f))
            setTextColor(0xFF999999.toInt())
            setPadding(0, dp(2), 0, 0)
        })
        row.addView(card)
        row.tag = "pm"
        binding.chatLog.addView(row)
        scrollChatToBottom()
    }

    private fun appendLine(line: String) {
        val me = binding.etUsername.text?.toString().orEmpty()
        when (val kind = ChatLineParsers.classifyForDisplay(line, me)) {
            is ChatLineParsers.DisplayKind.Bubble -> appendBubble(kind)
            is ChatLineParsers.DisplayKind.BoardLine -> appendBoardLine(kind.text)
            is ChatLineParsers.DisplayKind.System -> appendSystem(kind.text)
        }
    }

    private fun appendBubble(kind: ChatLineParsers.DisplayKind.Bubble) {
        val maxBubble = (resources.displayMetrics.widthPixels * 0.72f).toInt()
        val inner = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            tag = "bubble"
        }
        if (!kind.mine) {
            inner.addView(TextView(this).apply {
                text = buildString {
                    if (!kind.room.isNullOrBlank()) append("#${kind.room} · ")
                    append(kind.sender)
                }
                setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 2f).coerceAtLeast(9f))
                setTextColor(0xFF737373.toInt())
                setPadding(dp(4), 0, dp(4), dp(2))
            })
        }
        inner.addView(TextView(this).apply {
            text = kind.body
            setTextSize(TypedValue.COMPLEX_UNIT_SP, chatSp)
            setTextColor(0xFF1F1F1F.toInt())
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = bubbleDrawable(
                fill = if (kind.mine) 0xFF95EC69.toInt() else 0xFFFFFFFF.toInt(),
                stroke = if (kind.mine) null else 0xFFD9D9D9.toInt(),
            )
            maxWidth = maxBubble
            setTextIsSelectable(true)
        })
        inner.addView(TextView(this).apply {
            text = kind.time
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 3f).coerceAtLeast(9f))
            setTextColor(0xFF999999.toInt())
            setPadding(dp(4), dp(2), dp(4), 0)
            gravity = if (kind.mine) Gravity.END else Gravity.START
        })
        val wrapper = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).also {
                it.topMargin = dp(3)
                it.bottomMargin = dp(3)
            }
        }
        wrapper.addView(
            inner,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                if (kind.mine) Gravity.END else Gravity.START,
            ).also {
                val pad = dp(6)
                if (kind.mine) it.marginStart = pad else it.marginEnd = pad
            },
        )
        binding.chatLog.addView(wrapper)
        scrollChatToBottom()
    }

    private fun appendSystem(text: String) {
        val tv = TextView(this).apply {
            this.text = text
            setTextSize(TypedValue.COMPLEX_UNIT_SP, (chatSp - 1f).coerceAtLeast(10f))
            setTextColor(0xFF737373.toInt())
            gravity = Gravity.START
            textAlignment = View.TEXT_ALIGNMENT_VIEW_START
            setPadding(dp(4), dp(3), dp(4), dp(3))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            tag = "system"
        }
        binding.chatLog.addView(tv)
        scrollChatToBottom()
    }

    /** Same as pre-bubble board UX: monospace, left-aligned, outer h-scroll aligns columns. */
    private fun appendBoardLine(text: String) {
        if (feedLibrary(text)) return
        if (feedNews(text)) return
        // Feed UI board panel (silent). Keep monospace dump in chat as fallback.
        binding.gamePanel.myName = binding.etUsername.text?.toString()?.trim().orEmpty()
        binding.gamePanel.feedLine(text)
        // When panel is open and this looks like a board row, skip dumping ASCII to chat
        // to reduce flood — still keep non-board game system lines.
        if (binding.gamePanel.isPanelVisible() &&
            (GameParser.detectHeader(text) != null || ChatLineParsers.looksLikeGameBoardContent(text))
        ) {
            // Still merge into a compact board block so user can scroll history if needed,
            // but prefer not to spam every row when panel shows the board.
            val log = binding.chatLog
            val lastIdx = log.childCount - 1
            if (lastIdx >= 0) {
                val last = log.getChildAt(lastIdx)
                if (last is TextView && last.tag == "board") {
                    // Keep last board block updating so /game show still has a text trail.
                    last.text = "${last.text}\n$text"
                    return
                }
            }
        }
        val log = binding.chatLog
        val lastIdx = log.childCount - 1
        if (lastIdx >= 0) {
            val last = log.getChildAt(lastIdx)
            if (last is TextView && last.tag == "board") {
                last.text = "${last.text}\n$text"
                scrollChatToBottom()
                return
            }
        }
        val tv = TextView(this).apply {
            this.text = text
            setTextColor(0xFF222222.toInt())
            styleBoardTextView(this)
            gravity = Gravity.START
            textAlignment = View.TEXT_ALIGNMENT_VIEW_START
            setTextIsSelectable(true)
            tag = "board"
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        binding.chatLog.addView(tv)
        scrollChatToBottom()
    }

    /** @return true when the line belongs to the open library reader and must stay out of chat. */
    private fun feedLibrary(text: String): Boolean {
        val reader = binding.libraryReader
        if (reader.feedDict(text)) return true
        val r = libraryParser.feed(text)
        if (r.events.isNotEmpty()) reader.handle(r.events)
        mainHandler.removeCallbacks(libraryFlush)
        if (r.libraryLine) mainHandler.postDelayed(libraryFlush, 350)
        return r.libraryLine && reader.isActive()
    }

    /** @return true when the line belongs to the open news panel and must stay out of chat. */
    private fun feedNews(text: String): Boolean {
        val panel = binding.newsPanel
        val r = newsParser.feed(text)
        if (r.events.isNotEmpty()) panel.handle(r.events)
        mainHandler.removeCallbacks(newsFlush)
        if (r.newsLine) mainHandler.postDelayed(newsFlush, 350)
        return r.newsLine && panel.isActive()
    }

    private fun applyReaderChrome(visible: Boolean, color: Int, light: Boolean) {
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        if (visible) {
            binding.root.setBackgroundColor(color)
            @Suppress("DEPRECATION")
            window.statusBarColor = color
            @Suppress("DEPRECATION")
            window.navigationBarColor = color
            controller.isAppearanceLightStatusBars = light
            controller.isAppearanceLightNavigationBars = light
            controller.hide(WindowInsetsCompat.Type.ime())
        } else {
            binding.root.setBackgroundColor(0xFFFFFFFF.toInt())
            @Suppress("DEPRECATION")
            window.statusBarColor = 0xFF1B5E20.toInt()
            @Suppress("DEPRECATION")
            window.navigationBarColor = 0xFFFAFAFA.toInt()
            controller.isAppearanceLightStatusBars = false
            controller.isAppearanceLightNavigationBars = true
        }
    }

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        val reader = binding.libraryReader
        if (reader.isReading()) {
            when (event.keyCode) {
                android.view.KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    if (event.action == android.view.KeyEvent.ACTION_DOWN) reader.stepForward()
                    return true
                }
                android.view.KeyEvent.KEYCODE_VOLUME_UP -> {
                    if (event.action == android.view.KeyEvent.ACTION_DOWN) reader.stepBackward()
                    return true
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }

    private fun bubbleDrawable(fill: Int, stroke: Int? = null): android.graphics.drawable.GradientDrawable =
        android.graphics.drawable.GradientDrawable().apply {
            setColor(fill)
            cornerRadius = dp(10).toFloat()
            if (stroke != null) {
                setStroke(dp(1), stroke)
            }
        }

    private fun scrollChatToBottom() {
        binding.scrollChat.post {
            binding.scrollChat.fullScroll(ScrollView.FOCUS_DOWN)
        }
    }

    private fun dp(v: Int): Int =
        (v * resources.displayMetrics.density).toInt()

    private fun formatSize(bytes: Long): String = when {
        bytes < 1024 -> "$bytes B"
        bytes < 1024 * 1024 -> String.format("%.1f KB", bytes / 1024.0)
        else -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
    }

    private fun togglePlusPanel() {
        if (!binding.etDraft.isEnabled) return
        val open = binding.plusPanel.visibility != View.VISIBLE
        binding.plusPanel.visibility = if (open) View.VISIBLE else View.GONE
        binding.btnPlus.setImageResource(
            if (open) android.R.drawable.ic_menu_close_clear_cancel
            else android.R.drawable.ic_input_add,
        )
        if (open) binding.etDraft.clearFocus()
    }

    private fun hidePlusPanel() {
        binding.plusPanel.visibility = View.GONE
        binding.btnPlus.setImageResource(android.R.drawable.ic_input_add)
    }

    private fun setConnected(on: Boolean) {
        binding.btnConnect.isEnabled = !on
        binding.btnDisconnect.isEnabled = on
        binding.etDraft.isEnabled = on
        binding.btnSend.isEnabled = on
        binding.btnSendTarget.isEnabled = on
        binding.btnPlus.isEnabled = on
        binding.btnPhoto.isEnabled = on
        binding.btnVoice.isEnabled = on
        binding.btnFile.isEnabled = on
        binding.btnCanvas.isEnabled = on
        binding.btnPiano.isEnabled = on
        binding.btnClock.isEnabled = on
        binding.btnBoard.isEnabled = on
        binding.btnPad.isEnabled = on
        binding.btnGuest.isEnabled = on
        binding.btnAgent.isEnabled = on
        binding.btnPoll.isEnabled = on
        binding.btnLibrary.isEnabled = on
        binding.btnNews.isEnabled = on
        binding.btnHelp.isEnabled = on
        binding.btnClear.isEnabled = true
        binding.btnSlash.isEnabled = on
        binding.btnTab.isEnabled = on
        binding.btnClearDraft.isEnabled = on
        val iconAlpha = if (on) 1f else 0.35f
        binding.btnPlus.alpha = iconAlpha
        binding.btnSlash.alpha = iconAlpha
        binding.btnPhoto.alpha = iconAlpha
        binding.btnVoice.alpha = iconAlpha
        binding.btnFile.alpha = iconAlpha
        binding.btnCanvas.alpha = iconAlpha
        binding.btnPiano.alpha = iconAlpha
        binding.btnClock.alpha = iconAlpha
        binding.btnBoard.alpha = iconAlpha
        binding.btnPad.alpha = iconAlpha
        binding.btnGuest.alpha = iconAlpha
        binding.btnAgent.alpha = iconAlpha
        binding.btnPoll.alpha = iconAlpha
        binding.btnLibrary.alpha = iconAlpha
        binding.btnNews.alpha = iconAlpha
        binding.btnHelp.alpha = iconAlpha
        binding.btnClear.alpha = 1f
        binding.loginPanel.visibility = if (on) View.GONE else View.VISIBLE
        if (!on) {
            cancelPadEditWait()
            padEditDialog?.dismiss()
            hidePlusPanel()
            if (binding.gamePanel.isMaximized()) {
                binding.gamePanel.setMaximized(false)
            }
            binding.gamePanel.setPanelVisible(false)
            binding.gamePanel.clear()
            binding.suggestScroll.visibility = View.GONE
            binding.suggestRow.removeAllViews()
            val prefs = uiPrefs()
            if (binding.etHost.text.isNullOrBlank()) {
                binding.etHost.setText(ServerSettings.loadHost(this))
            }
            if (binding.etPort.text.isNullOrBlank()) {
                binding.etPort.setText(ServerSettings.loadPort(this).toString())
            }
            refreshHostLabel()
            val saved = prefs.getString("username", "")
            if (!saved.isNullOrEmpty() && binding.etUsername.text.isNullOrEmpty()) {
                binding.etUsername.setText(saved)
            }
        }
    }

    override fun onDestroy() {
        disconnect()
        bg.shutdownNow()
        super.onDestroy()
    }
}
