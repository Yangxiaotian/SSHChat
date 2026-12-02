import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ChatEntry: Identifiable, Equatable {
    case bubble(id: UUID, mine: Bool, room: String?, sender: String, body: String, time: String)
    case pm(id: UUID, from: String, body: String, time: String)
    case system(id: UUID, String)
    case board(id: UUID, text: String)
    case media(DownloadedMedia)

    var id: UUID {
        switch self {
        case .bubble(let id, _, _, _, _, _): return id
        case .pm(let id, _, _, _): return id
        case .system(let id, _): return id
        case .board(let id, _): return id
        case .media(let m): return m.id
        }
    }
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var username = ""
    @Published var sshHost = ""
    @Published var sshPort = ""
    @Published var draft = ""
    @Published var entries: [ChatEntry] = []
    @Published var status = L("status.disconnected")
    @Published var connected = false
    @Published var busy = false
    @Published var keys: DeviceKeyStore.Keys
    @Published var chatFont: CGFloat = 13
    @Published var suggestions: [String] = []
    @Published var mediaHint = "话筒语音 · 相机拍照/长按录像 · 文件夹 · 画板 · 便签 · 垃圾桶清屏"
    @Published var recording = false
    @Published var toast: String?
    @Published var webInvite: WebInvitePayload?
    @Published var previewMedia: DownloadedMedia?
    @Published var showPhotoMenu = false
    @Published var showCameraPhoto = false
    @Published var showCameraVideo = false
    @Published var showFileImporter = false
    @Published var fileImportKind: FileImportKind = .media
    @Published var showPhotoLibrary = false
    @Published var photoItem: PhotosPickerItem?
    @Published var sendTarget: SendTarget = .currentRoom("default")
    @Published var onlineUsers: [String] = []
    @Published var knownRooms: [String] = SendTargetStore.loadKnownRooms()
    @Published var showSendTargetPicker = false
    @Published var showPadEditor = false
    @Published var padEditorText = ""
    @Published var showGuestMenu = false
    @Published var showGuestCustom = false
    @Published var guestMinutesDraft = "5"
    @Published var showAgentMenu = false
    @Published var showAgentCustom = false
    @Published var showAgentPassword = false
    @Published var agentMinutesDraft = "5"
    @Published var agentPasswordDraft = ""
    var pendingAgentMinutes = 5
    @Published var showPollMenu = false
    @Published var showPollEditor = false
    @Published var pollQuestion = ""
    @Published var pollOptions: [PollOptionDraft] = [PollOptionDraft(), PollOptionDraft()]
    @Published var gamePanelVisible = false

    struct PollOptionDraft: Identifiable, Equatable {
        let id = UUID()
        var text = ""
    }
    @Published var libraryVisible = false
    @Published var newsVisible = false
    @Published private(set) var localeVersion = 0
    let gameBoard = GameBoardModel()
    let libraryReader = LibraryReaderModel()
    let newsPanel = NewsPanelModel()

    enum FileImportKind { case media, identity }

    private var expectingNames = false

    private let session = SSHSession()
    private var pendingUpload: URL?
    private var uploadWaitTask: Task<Void, Never>?
    private var voiceRecorder: VoiceRecorder?
    private var voiceFingerDown = false
    private var onConnectedOnce: (() -> Void)?
    var mediaPickerOpen = false
    private var userDisconnectRequested = false
    private var wantSession = false
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var lastSendAt: Date = .distantPast
    private var lastSendText = ""
    private let screenCleared = try! NSRegularExpression(
        pattern: #"^(?:\[[\d:.\sAPMapm/-]+]\s*)?(?:\[\*]\s*)?Screen cleared\.?\s*$"#,
        options: [.caseInsensitive]
    )
    private var pendingFileMeta = SecureInvite.FileMeta()
    private var expectingOwnCanvas = false
    private var expectingOwnPiano = false
    /// Tokens already popped as a piano; tunnel re-invites must not reopen them.
    private var seenPianoTokens: Set<String> = []
    private var pendingPadEdit = false
    private var padEditWaitTask: Task<Void, Never>?
    private let ansiClear = try! NSRegularExpression(pattern: #"\u001B\[[0-9;]*[HJKjk]"#)

    struct WebInvitePayload: Identifiable {
        let id = UUID()
        let title: String
        let url: String
        let key: String
        /// Canvas opens full-screen; upload stays as a sheet.
        var isCanvas: Bool = false
        /// Piano prefers landscape on phone (GarageBand-style split keyboard).
        var allowLandscape: Bool = false
        /// Chess clock has no unlock key.
        var isClock: Bool = false
        /// Native AVPlayer (WKWebView HTML audio stops when the app is minimized).
        var isMusic: Bool = false
    }

    private static let chatFontKey = "chat_font_sp"

    var serverDisplay: String {
        let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let h = host.isEmpty ? AppConfig.defaultHost : host
        let p = AppConfig.parsePort(sshPort) ?? AppConfig.defaultPort
        return "\(h):\(p)"
    }

    init() {
        _ = UiLocale.load()
        keys = DeviceKeyStore.getOrCreate()
        if let u = UserDefaults.standard.string(forKey: "sshchat.username"), !u.isEmpty {
            username = u
        }
        sshHost = AppConfig.sshHost
        sshPort = String(AppConfig.sshPort)
        if UserDefaults.standard.object(forKey: Self.chatFontKey) != nil {
            let saved = UserDefaults.standard.double(forKey: Self.chatFontKey)
            chatFont = min(22, max(7, CGFloat(saved)))
        }
        sendTarget = SendTargetStore.loadTarget()
        gameBoard.onSend = { [weak self] cmd in
            self?.sendSlashCommand(cmd)
        }
        libraryReader.onSend = { [weak self] cmd in
            guard let self else { return false }
            guard self.connected else {
                self.toast = L("toast.disconnected_retry")
                return false
            }
            Task { try? await self.session.send(cmd) }
            return true
        }
        newsPanel.onSend = { [weak self] cmd in
            guard let self else { return false }
            guard self.connected else {
                self.toast = L("toast.disconnected_retry")
                return false
            }
            // prompt_toolkit treats CR as Enter; LF-only sometimes sits in the prompt.
            Task { try? await self.session.send(cmd.hasSuffix("\r") ? cmd : cmd + "\r") }
            return true
        }
    }

    func toggleGamePanel() {
        guard connected else { toast = L("toast.connect_first"); return }
        gameBoard.myName = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let show = !gamePanelVisible
        gamePanelVisible = show
        gameBoard.setVisible(show)
        if show {
            toast = "棋盘已打开：点格子落子 / 点手牌出牌"
        }
    }

    func refreshSendTargetLabel() {
        if case .currentRoom = sendTarget {
            sendTarget = .currentRoom(SendTargetStore.loadCurrentRoom())
        }
    }

    func setSendTarget(_ target: SendTarget) {
        sendTarget = target
        SendTargetStore.saveTarget(target)
    }

    func refreshOnlineUsers() {
        expectingNames = true
        Task {
            try? await session.send("/names")
            try? await session.send("/rooms")
        }
    }

    private var completionUsers: [String] {
        let me = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var out: [String] = []
        for nick in onlineUsers + SendTargetStore.loadRecentUsers() {
            let n = nick.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, n.lowercased() != me else { continue }
            guard seen.insert(n.lowercased()).inserted else { continue }
            out.append(n)
        }
        return out
    }

    private var suggestWorkItem: DispatchWorkItem?

    func scheduleSuggestions() {
        suggestWorkItem?.cancel()
        let snapshot = draft
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.draft == snapshot else { return }
            self.refreshSuggestions()
        }
        suggestWorkItem = work
        // Next runloop: "/" appears in the field before chips rebuild.
        DispatchQueue.main.async(execute: work)
    }

    func refreshSuggestions() {
        suggestions = draft.hasPrefix("/")
            ? Array(CommandCompletions.completions(draft, rooms: knownRooms, users: completionUsers).prefix(12))
            : []
    }

    func applySuggestion(_ chosen: String) {
        let fill = chosen.hasSuffix(" ") ? chosen : "\(chosen) "
        draft = fill
        scheduleSuggestions()
    }

    func insertSlash() {
        draft += "/"
        // onChange also schedules; keep this so slash works even if onChange is coalesced.
        scheduleSuggestions()
    }

    func applyTab() {
        if let next = CommandCompletions.applyTab(draft, rooms: knownRooms, users: completionUsers) {
            draft = next
        }
        scheduleSuggestions()
    }

    func replyToPm(_ nick: String) {
        setSendTarget(.user(nick))
        toast = L("status.pm_switched", ["nick": nick])
    }

    var keyHint: String {
        let file = DeviceKeyStore.durableName
        if keys.freshlyGenerated {
            return L("login.key_hint_new", ["file": file])
        }
        if keys.restoredFromBackup {
            return L("login.key_hint_restored")
        }
        return L("login.key_hint_existing", ["file": file])
    }

    var langToggleLabel: String {
        UiLocale.current == .zh ? L("lang.button_to_en") : L("lang.button_to_zh")
    }

    func toggleUiLocale() {
        UiLocale.toggle()
        localeVersion += 1
        if !connected {
            status = L("status.disconnected")
        }
        if connected {
            sendServerLang()
        }
    }

    private func sendServerLang() {
        Task { try? await session.send("/lang \(UiLocale.current.code)") }
    }

    private static func displaySessionStatus(_ s: String) -> String {
        if s.hasPrefix("已连接") {
            let rest = String(s.dropFirst("已连接".count)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? L("status.connected") : L("status.connected_host", ["host": rest])
        }
        if s.lowercased().hasPrefix("connected") {
            let rest = String(s.dropFirst("connected".count)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? L("status.connected") : L("status.connected_host", ["host": rest])
        }
        if s.hasPrefix("连接中") {
            return L("status.connecting")
        }
        return s
    }

    func bumpFont(_ delta: CGFloat) {
        chatFont = min(22, max(7, chatFont + delta))
        UserDefaults.standard.set(Double(chatFont), forKey: Self.chatFontKey)
    }

    func copyPubkey() {
        UIPasteboard.general.string = keys.publicOpenSshLine
        toast = L("toast.pubkey_copied")
    }

    func importKey(from url: URL) {
        do {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            keys = try DeviceKeyStore.importFromData(data)
            toast = L("toast.key_restored")
        } catch {
            toast = L("toast.restore_failed", ["error": error.localizedDescription])
        }
    }

    func connect(clearChat: Bool = true) {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            toast = L("toast.user_required")
            onConnectedOnce = nil
            return
        }
        let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            toast = L("toast.host_required")
            onConnectedOnce = nil
            return
        }
        guard let port = AppConfig.parsePort(sshPort) else {
            toast = L("toast.port_invalid")
            onConnectedOnce = nil
            return
        }
        AppConfig.saveServer(host: host, port: port)
        guard !busy else { return }
        userDisconnectRequested = false
        wantSession = true
        cancelReconnect()
        busy = true
        if clearChat {
            entries.removeAll()
            appendText("[*] connecting…")
        }
        status = L("status.connecting")
        UIApplication.shared.isIdleTimerDisabled = true

        Task {
            do {
                try await session.connect(
                    host: host,
                    port: port,
                    username: user,
                    privateSeed: keys.privateSeed,
                    onLine: { [weak self] line, serverBell in
                        self?.handleIncoming(line, serverBell: serverBell)
                    },
                    onStatus: { [weak self] s in
                        Task { @MainActor in
                            guard let self else { return }
                            self.status = Self.displaySessionStatus(s)
                            if s.hasPrefix("已连接") || s.lowercased().hasPrefix("connected") {
                                self.reconnectAttempt = 0
                                self.connected = true
                                self.busy = false
                                self.sendTarget = SendTargetStore.loadTarget()
                                self.refreshOnlineUsers()
                                self.sendServerLang()
                                let once = self.onConnectedOnce
                                self.onConnectedOnce = nil
                                once?()
                            }
                        }
                    },
                    onDisconnect: { [weak self] reason in
                        Task { @MainActor in
                            guard let self else { return }
                            self.busy = false
                            self.connected = false
                            UIApplication.shared.isIdleTimerDisabled = false
                            if self.mediaPickerOpen {
                                self.status = L("status.media_picker")
                                return
                            }
                            if self.userDisconnectRequested || !self.wantSession {
                                self.status = reason.map { L("status.disconnect_err", ["error": $0]) }
                                    ?? L("status.disconnected_named")
                                return
                            }
                            self.status = reason.map { L("status.disconnect_err", ["error": $0]) }
                                ?? L("status.disconnected_named")
                            self.scheduleReconnect(reason: reason)
                        }
                    }
                )
                UserDefaults.standard.set(user, forKey: "sshchat.username")
            } catch {
                connected = false
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
                onConnectedOnce = nil
                status = L("status.connect_failed", ["error": error.localizedDescription])
                if wantSession && !userDisconnectRequested && !mediaPickerOpen {
                    scheduleReconnect(reason: error.localizedDescription)
                }
            }
        }
    }

    func disconnect() {
        userDisconnectRequested = true
        wantSession = false
        cancelReconnect()
        mediaPickerOpen = false
        onConnectedOnce = nil
        cancelUploadWait()
        cancelPadEditWait()
        showPadEditor = false
        gamePanelVisible = false
        gameBoard.setVisible(false)
        gameBoard.clear()
        libraryVisible = false
        libraryReader.reset()
        newsVisible = false
        newsPanel.reset()
        pendingUpload = nil
        voiceRecorder?.cancel()
        voiceRecorder = nil
        recording = false
        mediaHint = "话筒语音 · 相机拍照/长按录像 · 文件夹 · 画板 · 便签 · 垃圾桶清屏"
        Task {
            await session.disconnect()
            connected = false
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
            status = L("status.disconnected")
        }
    }

    func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    func scheduleReconnect(reason: String?) {
        guard wantSession, !userDisconnectRequested, !mediaPickerOpen, !busy else { return }
        cancelReconnect()
        let attempt = min(reconnectAttempt, 6)
        let delay = min(60.0, Double(1 << attempt))
        reconnectAttempt = attempt + 1
        let sec = String(Int(delay))
        status = reason.map { L("status.disconnect_err_retry", ["error": $0, "sec": sec]) }
            ?? L("status.reconnect_in", ["sec": sec])
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.reconnectTask = nil
                guard self.wantSession, !self.userDisconnectRequested, !self.mediaPickerOpen, !self.connected, !self.busy else { return }
                self.connect(clearChat: false)
            }
        }
    }

    func handleBecameActive() {
        guard wantSession, !userDisconnectRequested, !mediaPickerOpen, !connected, !busy else { return }
        cancelReconnect()
        connect(clearChat: false)
    }

    func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let now = Date()
        if text == lastSendText && now.timeIntervalSince(lastSendAt) < 0.5 { return }
        lastSendText = text
        lastSendAt = now
        if text.hasPrefix("/") { CommandUsage.record(text) }
        draft = ""
        suggestions = []
        let cmd = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cmd == "/cls" || cmd == "/clear" {
            clearScreen(announce: false)
            Task { try? await session.send(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return
        }
        Task {
            do {
                let outbound = SendTarget.outboundText(target: sendTarget, draft: text)
                // Remember plain chat body so our server echo does not chime.
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let bodyForEcho: String = {
                    if trimmed.lowercased().hasPrefix("/msg ") {
                        let parts = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                        if parts.count >= 3 { return String(parts[2]) }
                    }
                    // When sendTarget is .user, outbound becomes "/msg nick body" but echo body is still draft.
                    if case .user(_) = sendTarget, !trimmed.hasPrefix("/") {
                        return trimmed
                    }
                    return trimmed
                }()
                MessageAlert.noteOutbound(body: bodyForEcho)
                try await session.send(outbound)
            } catch {
                status = "发送失败：\(error.localizedDescription)"
            }
        }
    }

    private func sendfileCommand() -> String {
        sendTarget.sendfileCommand
    }

    func clearScreen(announce: Bool) {
        entries.removeAll()
        gameBoard.clear()
        if announce { appendText("[*] Screen cleared.") }
    }

    func startCanvas() {
        guard connected else { toast = L("toast.connect_first"); return }
        appendText(L("line.canvas_creating"))
        expectingOwnCanvas = true
        Task { try? await session.send("/canvas") }
    }

    func startClock() {
        guard connected else { toast = L("toast.connect_first"); return }
        appendText(L("line.clock_creating"))
        Task { try? await session.send("/clock") }
    }

    func startGuest() {
        guard connected else { toast = L("toast.connect_first"); return }
        showGuestMenu = true
    }

    func sendGuest(minutes: Int) {
        guard connected else { toast = L("toast.connect_first"); return }
        let mins = min(60, max(1, minutes))
        let cmd = "/guest \(mins)"
        appendText(L("line.guest_creating", ["cmd": cmd]))
        CommandUsage.record("/guest")
        Task { try? await session.send(cmd) }
    }

    func openGuestCustom() {
        guestMinutesDraft = "5"
        showGuestCustom = true
    }

    func sendGuestCustom() {
        let raw = guestMinutesDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(raw), (1...60).contains(n) else {
            toast = L("toast.minutes_invalid")
            return
        }
        sendGuest(minutes: n)
    }

    func startAgent() {
        guard connected else { toast = L("toast.connect_first"); return }
        showAgentMenu = true
    }

    func sendAgent(minutes: Int) {
        guard connected else { toast = L("toast.connect_first"); return }
        pendingAgentMinutes = min(60, max(1, minutes))
        agentPasswordDraft = ""
        showAgentPassword = true
    }

    func confirmAgentPassword() {
        guard connected else { toast = L("toast.connect_first"); return }
        let pw = agentPasswordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pw.isEmpty else {
            toast = L("toast.agent_password_required")
            return
        }
        let mins = pendingAgentMinutes
        let cmd = "/agent \(pw) \(mins)"
        appendText(L("line.agent_creating", ["mins": "\(mins)"]))
        CommandUsage.record("/agent")
        agentPasswordDraft = ""
        Task { try? await session.send(cmd) }
    }

    func openAgentCustom() {
        agentMinutesDraft = "5"
        showAgentCustom = true
    }

    func sendAgentCustom() {
        let raw = agentMinutesDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = Int(raw), (1...60).contains(n) else {
            toast = "请填写 1～60 的整数分钟"
            return
        }
        sendAgent(minutes: n)
    }

    func openPollMenu() {
        guard connected else { toast = L("toast.connect_first"); return }
        showPollMenu = true
    }

    func startPollCreate() {
        guard connected else { toast = L("toast.connect_first"); return }
        pollQuestion = ""
        pollOptions = [PollOptionDraft(), PollOptionDraft()]
        showPollEditor = true
    }

    func viewCurrentPoll() {
        guard connected else { toast = L("toast.connect_first"); return }
        appendText(L("line.poll_view"))
        CommandUsage.record("/poll")
        Task { try? await session.send("/poll") }
    }

    func closeCurrentPoll() {
        guard connected else { toast = L("toast.connect_first"); return }
        appendText(L("line.poll_close"))
        CommandUsage.record("/poll close")
        Task { try? await session.send("/poll close") }
    }

    func addPollOption() {
        guard pollOptions.count < 8 else {
            toast = L("toast.poll_max_options")
            return
        }
        pollOptions.append(PollOptionDraft())
    }

    func removePollOption(id: UUID) {
        guard pollOptions.count > 2 else { return }
        pollOptions.removeAll { $0.id == id }
    }

    func submitPoll() {
        guard connected else { toast = L("toast.connect_first"); return }
        let q = pollQuestion
            .replacingOccurrences(of: "|", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            toast = L("toast.poll_question_required")
            return
        }
        if q.count > 120 {
            toast = L("toast.poll_question_long")
            return
        }
        var opts: [String] = []
        for row in pollOptions {
            let t = row.text
                .replacingOccurrences(of: "|", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { continue }
            if t.count > 60 {
                toast = L("toast.poll_option_long")
                return
            }
            opts.append(t)
        }
        guard opts.count >= 2 else {
            toast = L("toast.poll_min_options")
            return
        }
        let body = ([q] + opts).joined(separator: " | ")
        let cmd = "/poll new \(body)"
        appendText(L("line.poll_creating"))
        CommandUsage.record("/poll new")
        showPollEditor = false
        Task { try? await session.send(cmd) }
    }

    func startPiano() {
        guard connected else { toast = L("toast.connect_first"); return }
        appendText(L("line.piano_creating"))
        expectingOwnPiano = true
        Task { try? await session.send("/piano") }
    }

    func startMusic() {
        guard connected else { toast = L("toast.connect_first"); return }
        if MusicPlayback.shared.hasSession, let url = MusicPlayback.shared.pageURLString {
            MusicPlayback.shared.setPanelOpen(true)
            webInvite = WebInvitePayload(
                title: L("web.title.music"),
                url: url,
                key: MusicPlayback.shared.key,
                isMusic: SecureInvite.supportsNativeMusicPlayer(url)
            )
            return
        }
        appendText(L("line.music_creating"))
        CommandUsage.record("/music play")
        Task { try? await session.send("/music play") }
    }

    private func cancelPadEditWait() {
        padEditWaitTask?.cancel()
        padEditWaitTask = nil
        pendingPadEdit = false
    }

    func startPadEdit() {
        guard connected else { toast = L("toast.connect_first"); return }
        if pendingPadEdit {
            toast = L("toast.pad_opening")
            return
        }
        pendingPadEdit = true
        appendText(L("line.pad_creating"))
        padEditWaitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.pendingPadEdit else { return }
                self.pendingPadEdit = false
                self.toast = L("toast.pad_timeout")
                self.appendText(L("line.pad_timeout"))
            }
        }
        Task { try? await session.send("/pad dump") }
    }

    func savePadEditor() {
        let body = padEditorText
        showPadEditor = false
        let data = Data(body.utf8)
        let b64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        Task { try? await session.send("/pad load \(b64)") }
    }

    func clearPadFromEditor() {
        showPadEditor = false
        Task { try? await session.send("/pad clear") }
    }

    private static func inviteToken(from url: String, kind: String) -> String? {
        guard let u = URL(string: url) else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == kind else { return nil }
        return parts[1]
    }

    private static func decodeURLSafeBase64(_ s: String) -> Data? {
        var t = s
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - t.count % 4) % 4
        if pad > 0 {
            t += String(repeating: "=", count: pad)
        }
        return Data(base64Encoded: t)
    }

    func sendSlashCommand(_ command: String) {
        guard connected else { toast = L("toast.connect_first"); return }
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        CommandUsage.record(cmd)
        Task { try? await session.send(cmd) }
    }

    func openLibrary() {
        guard connected else { toast = L("toast.connect_first"); return }
        CommandUsage.record("/library")
        newsVisible = false
        newsPanel.hide()
        libraryVisible = true
        libraryReader.openCatalog()
    }

    func openNews() {
        guard connected else { toast = L("toast.connect_first"); return }
        CommandUsage.record("/news")
        libraryVisible = false
        libraryReader.hide()
        newsVisible = true
        newsPanel.open()
    }

    func openHelp() {
        sendSlashCommand("/help")
    }

    func beginSendFile(_ url: URL) {
        guard connected || onConnectedOnce != nil else {
            toast = L("toast.connect_first")
            return
        }
        pendingUpload = url
        status = "等待上传通道…"
        appendText("[*] 正在发文件: \(url.lastPathComponent)（\(sendfileCommand())）")
        scheduleUploadWaitTimeout()
        Task { try? await session.send(sendfileCommand()) }
    }

    private func cancelUploadWait() {
        uploadWaitTask?.cancel()
        uploadWaitTask = nil
    }

    private func scheduleUploadWaitTimeout() {
        cancelUploadWait()
        uploadWaitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                if self.pendingUpload != nil {
                    self.pendingUpload = nil
                    self.status = "发文件失败"
                    self.appendText("[*] 发文件失败: 等待上传通道超时")
                }
            }
        }
    }

    func ensureConnectedThen(_ block: @escaping () -> Void) {
        if connected {
            block()
            return
        }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            toast = "连接已断，请重新登录"
            connected = false
            return
        }
        appendText("[*] 拍照/录像/选图期间连接中断，正在重连…")
        onConnectedOnce = block
        connect(clearChat: false)
    }

    func pickAndSendFile() {
        guard connected else { toast = L("toast.connect_first"); return }
        if pendingUpload != nil { toast = "已有文件正在上传，请稍候"; return }
        mediaPickerOpen = true
        fileImportKind = .media
        showFileImporter = true
    }

    func openKeyImporter() {
        fileImportKind = .identity
        showFileImporter = true
    }

    func openPhotoMenu() {
        guard connected else { toast = L("toast.connect_first"); return }
        if pendingUpload != nil { toast = "已有文件正在上传，请稍候"; return }
        showPhotoMenu = true
    }

    func launchCameraPhoto() {
        mediaPickerOpen = true
        showCameraPhoto = true
    }

    func launchCameraVideo() {
        guard connected else { toast = L("toast.connect_first"); return }
        if pendingUpload != nil { toast = "已有文件正在上传，请稍候"; return }
        mediaPickerOpen = true
        showCameraVideo = true
    }

    func launchPhotoLibrary() {
        mediaPickerOpen = true
        showPhotoLibrary = true
    }

    func handlePickedMedia(_ url: URL) {
        mediaPickerOpen = false
        ensureConnectedThen { [weak self] in
            self?.beginSendFile(url)
        }
    }

    func handlePickedFile(_ url: URL) {
        mediaPickerOpen = false
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sshchat-media", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = url.lastPathComponent.replacingOccurrences(of: "/", with: "_")
            let out = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(safe)")
            if FileManager.default.fileExists(atPath: out.path) {
                try FileManager.default.removeItem(at: out)
            }
            try FileManager.default.copyItem(at: url, to: out)
            ensureConnectedThen { [weak self] in self?.beginSendFile(out) }
        } catch {
            toast = "读取失败: \(error.localizedDescription)"
        }
    }

    func handlePhotoItem() {
        guard let item = photoItem else { return }
        photoItem = nil
        mediaPickerOpen = false
        Task {
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sshchat-media", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let out = dir.appendingPathComponent("pick-\(Int(Date().timeIntervalSince1970 * 1000)).jpg")
                    try data.write(to: out)
                    ensureConnectedThen { [weak self] in self?.beginSendFile(out) }
                }
            } catch {
                toast = "读取失败: \(error.localizedDescription)"
            }
        }
    }

    func voicePressBegan() {
        guard connected else { toast = L("toast.connect_first"); return }
        if pendingUpload != nil { toast = "已有文件正在上传，请稍候"; return }
        if recording { return }
        voiceFingerDown = true

        let startIfStillHolding = { [weak self] in
            guard let self, self.voiceFingerDown, !self.recording else { return }
            self.startVoiceRecord()
        }

        switch VoicePermission.status() {
        case .granted:
            startIfStillHolding()
        case .denied:
            voiceFingerDown = false
            toast = "需要麦克风权限才能发语音（请在「设置 → SSHChat → 麦克风」中开启）"
        case .undetermined:
            VoicePermission.request { [weak self] ok in
                guard let self else { return }
                guard ok else {
                    self.voiceFingerDown = false
                    self.toast = "需要麦克风权限才能发语音"
                    return
                }
                startIfStillHolding()
            }
        @unknown default:
            voiceFingerDown = false
        }
    }

    func voicePressEnded(send: Bool) {
        voiceFingerDown = false
        finishVoiceRecord(send: send)
    }

    private func startVoiceRecord() {
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sshchat-voice", isDirectory: true)
            let rec = VoiceRecorder()
            _ = try rec.start(outDir: dir)
            voiceRecorder = rec
            recording = true
            status = "正在录音…"
            mediaHint = "松开手指发送"
        } catch {
            voiceRecorder = nil
            recording = false
            toast = "无法录音: \(error.localizedDescription)"
        }
    }

    private func finishVoiceRecord(send: Bool) {
        guard let rec = voiceRecorder else { return }
        voiceRecorder = nil
        recording = false
        mediaHint = "话筒语音 · 相机拍照/长按录像 · 文件夹 · 画板 · 垃圾桶清屏"
        if !send {
            rec.cancel()
            status = "已取消录音"
            return
        }
        guard let file = rec.stop(minMs: 400) else {
            status = "录音太短"
            toast = "录音太短"
            return
        }
        ensureConnectedThen { [weak self] in self?.beginSendFile(file) }
    }

    private func handleIncoming(_ line: String, serverBell: Bool = false) {
        if PtyNoise.shouldDrop(line) { return }
        let stripped = ansiClear.stringByReplacingMatches(
            in: line,
            range: NSRange(line.startIndex..., in: line),
            withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.isEmpty { return }
        // Ignore invisible-only / prompt-redraw leftovers so they don't show as blank bubbles.
        if stripped.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) || $0.properties.isDefaultIgnorableCodePoint }) {
            return
        }

        let clearRange = NSRange(stripped.startIndex..., in: stripped)
        if screenCleared.firstMatch(in: stripped, range: clearRange) != nil
            || stripped.compare("Screen cleared.", options: .caseInsensitive) == .orderedSame
            || stripped.compare("[*] Screen cleared.", options: .caseInsensitive) == .orderedSame
        {
            clearScreen(announce: false)
            appendText("[*] Screen cleared.")
            return
        }

        applyRoomFromServer(stripped)
        if expectingNames, let names = ChatLineParsers.parseNames(stripped) {
            onlineUsers = names.members
            expectingNames = false
            SendTargetStore.rememberRooms([names.room])
            knownRooms = SendTargetStore.loadKnownRooms()
            if case .currentRoom = sendTarget {
                sendTarget = .currentRoom(names.room)
                SendTargetStore.saveCurrentRoom(names.room)
            }
            return
        }
        if let pm = ChatLineParsers.parsePm(stripped) {
            MessageAlert.playIfNeeded(for: stripped, myName: username, serverBell: serverBell)
            SendTargetStore.rememberRecent(pm.from)
            appendPm(from: pm.from, body: pm.body)
            return
        }

        if let b64 = ChatLineParsers.parsePadDump(stripped) {
            guard pendingPadEdit else { return }
            cancelPadEditWait()
            if b64.isEmpty {
                padEditorText = ""
                showPadEditor = true
            } else if let data = Self.decodeURLSafeBase64(b64),
                      let text = String(data: data, encoding: .utf8) {
                padEditorText = text
                showPadEditor = true
            } else {
                toast = L("toast.pad_invalid")
                appendText(L("line.pad_invalid"))
            }
            return
        }

        SecureInvite.absorbFileMeta(stripped, into: &pendingFileMeta)

        if let open = SecureInvite.parseGuiOpen(stripped) {
            switch open.kind {
            case .download:
                let from = pendingFileMeta.sender
                pendingFileMeta.reset()
                let me = username.trimmingCharacters(in: .whitespacesAndNewlines)
                let sender = (from ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let ownCopy = !sender.isEmpty && !me.isEmpty
                    && sender.caseInsensitiveCompare(me) == .orderedSame
                if !ownCopy {
                    MessageAlert.play()
                }
                startDownload(url: open.url, key: open.key, sender: from)
            case .canvas:
                let own = expectingOwnCanvas
                expectingOwnCanvas = false
                let me = username.trimmingCharacters(in: .whitespacesAndNewlines)
                let creator = (pendingFileMeta.sender ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pendingFileMeta.reset()
                let sameNickOtherDevice = !own && !creator.isEmpty && !me.isEmpty
                    && creator.caseInsensitiveCompare(me) == .orderedSame
                if sameNickOtherDevice {
                    appendText("[*] 同账号另一端已打开画布（本机不重复打开）")
                    appendText("[*] \(open.url)")
                    appendText("[*] 密钥: \(open.key)")
                } else {
                    appendText("[*] 打开共享画布…")
                    webInvite = WebInvitePayload(
                        title: "共享画布",
                        url: open.url,
                        key: open.key,
                        isCanvas: true
                    )
                }
            case .piano:
                let own = expectingOwnPiano
                expectingOwnPiano = false
                let me = username.trimmingCharacters(in: .whitespacesAndNewlines)
                let creator = (pendingFileMeta.sender ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pendingFileMeta.reset()
                let token = Self.inviteToken(from: open.url, kind: "piano")
                if let token {
                    let showing = webInvite?.allowLandscape == true
                        && Self.inviteToken(from: webInvite?.url ?? "", kind: "piano") == token
                    if showing {
                        if webInvite?.url != open.url {
                            webInvite = WebInvitePayload(
                                title: L("web.title.piano"),
                                url: open.url,
                                key: open.key,
                                isCanvas: true,
                                allowLandscape: true
                            )
                        }
                        return
                    }
                    if !own, seenPianoTokens.contains(token) {
                        return
                    }
                    seenPianoTokens.insert(token)
                }
                let sameNickOtherDevice = !own && !creator.isEmpty && !me.isEmpty
                    && creator.caseInsensitiveCompare(me) == .orderedSame
                if sameNickOtherDevice {
                    appendText(L("line.piano_other"))
                    appendText("[*] \(open.url)")
                    appendText("[*] 密钥: \(open.key)")
                } else {
                    appendText(L("line.piano_open"))
                    webInvite = WebInvitePayload(
                        title: L("web.title.piano"),
                        url: open.url,
                        key: open.key,
                        isCanvas: true,
                        allowLandscape: true
                    )
                }
            case .upload:
                if let pending = pendingUpload {
                    cancelUploadWait()
                    pendingUpload = nil
                    startUpload(url: open.url, key: open.key, file: pending)
                } else {
                    appendText("[*] 打开上传页…")
                    webInvite = WebInvitePayload(title: "上传文件", url: open.url, key: open.key)
                }
            case .clock:
                MessageAlert.play()
                UIPasteboard.general.string = open.url
                toast = "棋钟链接已复制"
                appendText("[*] 打开棋钟…")
                webInvite = WebInvitePayload(
                    title: "棋钟",
                    url: open.url,
                    key: "",
                    isCanvas: true,
                    isClock: true
                )
            case .music:
                pendingFileMeta.reset()
                // URLSession (native) can't reach LAN http without Local Network
                // permission; WKWebView can — same path Android uses.
                let native = SecureInvite.supportsNativeMusicPlayer(open.url)
                appendText(L("line.music_open"))
                webInvite = WebInvitePayload(
                    title: L("web.title.music"),
                    url: open.url,
                    key: open.key,
                    isCanvas: false,
                    isMusic: native
                )
            }
            return
        }

        if let clockUrl = SecureInvite.parseClockUrl(stripped) {
            MessageAlert.play()
            UIPasteboard.general.string = clockUrl
            toast = "棋钟链接已复制"
            appendText("[*] 打开棋钟…")
            webInvite = WebInvitePayload(
                title: "棋钟",
                url: clockUrl,
                key: "",
                isCanvas: true,
                isClock: true
            )
            return
        }

        if let guestUrl = SecureInvite.parseGuestUrl(stripped) {
            UIPasteboard.general.string = guestUrl
            toast = "临时链接已复制，可粘贴发给对方"
            appendText(stripped)
            return
        }

        if pendingUpload != nil, SecureInvite.isSendfileFailure(stripped) {
            cancelUploadWait()
            pendingUpload = nil
            appendText(stripped)
            status = "发文件失败"
            return
        }

        // Feed the raw PTY line; NewsParser peels [*] / clocks itself.
        if newsPanel.wantsFeed, newsPanel.feedLine(stripped) { return }

        SecureInvite.absorbFileMeta(stripped, into: &pendingFileMeta)
        if SecureInvite.isInviteNoise(stripped) { return }
        MessageAlert.playIfNeeded(for: stripped, myName: username, serverBell: serverBell)
        appendText(stripped)
    }

    private func startUpload(url: String, key: String, file: URL) {
        cancelUploadWait()
        status = "上传中: \(file.lastPathComponent)"
        appendText("[*] 上传中: \(file.lastPathComponent)")
        Task {
            do {
                let remote = try await SecureUpload.upload(url: url, key: key, fileURL: file)
                let mime = MediaMime.guess(remote.isEmpty ? file.lastPathComponent : remote)
                let media = DownloadedMedia(
                    url: file,
                    name: remote.isEmpty ? file.lastPathComponent : remote,
                    mime: mime,
                    sender: username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : username
                )
                status = "已上传: \(media.name)"
                appendMedia(media, autoOpen: media.isImage || media.isVideo)
            } catch {
                status = "发文件失败"
                appendText("[*] 发文件失败（\(file.lastPathComponent)）: \(error.localizedDescription)")
            }
        }
    }

    private func startDownload(url: String, key: String, sender: String?) {
        status = "正在接收文件…"
        let from = sender?.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sshchat-media", isDirectory: true)
                var media = try await SecureDownload.fetch(pageURL: url, key: key, outDir: dir)
                media.sender = from?.isEmpty == false ? from : nil
                status = "已接收: \(media.name)"
                appendMedia(media, autoOpen: media.isImage || media.isVideo || media.isAudio)
            } catch {
                status = "收文件失败"
                appendText("[*] 收文件失败: \(error.localizedDescription)")
            }
        }
    }

    private func applyRoomFromServer(_ line: String) {
        if let rooms = ChatLineParsers.parseRoomsList(line) {
            SendTargetStore.rememberRooms(rooms)
            knownRooms = SendTargetStore.loadKnownRooms()
        }
        guard let room = ChatLineParsers.parseActiveRoom(line) else { return }
        if pendingUpload != nil {
            cancelUploadWait()
            pendingUpload = nil
            status = "已切换房间，取消待发文件"
        }
        SendTargetStore.saveCurrentRoom(room)
        knownRooms = SendTargetStore.loadKnownRooms()
        if case .currentRoom = sendTarget {
            sendTarget = .currentRoom(room)
            SendTargetStore.saveTarget(sendTarget)
        }
    }

    private func appendPm(from: String, body: String) {
        trimEntriesIfNeeded()
        entries.append(.pm(id: UUID(), from: from, body: body, time: ChatLineParsers.extractDisplayTime("")))
    }

    private func appendText(_ line: String) {
        trimEntriesIfNeeded()
        let kind = ChatLineParsers.classifyForDisplay(line, myName: username)
        if case .boardLine(let t) = kind {
            if libraryReader.feedLine(t) {
                libraryVisible = libraryReader.visible
                return
            }
            if newsPanel.feedLine(t) {
                newsVisible = newsPanel.visible
                return
            }
            gameBoard.myName = username.trimmingCharacters(in: .whitespacesAndNewlines)
            gameBoard.feedLine(t)
            if case .board(_, let existing) = entries.last {
                entries[entries.count - 1] = .board(id: UUID(), text: existing + "\n" + t)
                return
            }
            entries.append(.board(id: UUID(), text: t))
            return
        }
        switch kind {
        case .bubble(let mine, let room, let sender, let body, let time):
            entries.append(.bubble(id: UUID(), mine: mine, room: room, sender: sender, body: body, time: time))
        case .boardLine:
            break
        case .system(let t):
            entries.append(.system(id: UUID(), t))
        }
    }

    private func trimEntriesIfNeeded() {
        if entries.count > 2000 {
            entries.removeFirst(entries.count - 1500)
        }
    }

    private func appendMedia(_ media: DownloadedMedia, autoOpen: Bool) {
        entries.append(.media(media))
        if autoOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                if FileManager.default.fileExists(atPath: media.url.path) {
                    self?.previewMedia = media
                }
            }
        }
    }

    static func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}

/// Guest / Agent duration pickers — kept out of ContentView.body so Swift can type-check.
private struct GuestAgentInviteDialogs: ViewModifier {
    @ObservedObject var model: ChatViewModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(L("guest.title"), isPresented: $model.showGuestMenu, titleVisibility: .visible) {
                Button(L("guest.m5")) { model.sendGuest(minutes: 5) }
                Button(L("guest.m10")) { model.sendGuest(minutes: 10) }
                Button(L("guest.m15")) { model.sendGuest(minutes: 15) }
                Button(L("guest.m30")) { model.sendGuest(minutes: 30) }
                Button(L("guest.m60")) { model.sendGuest(minutes: 60) }
                Button(L("common.custom")) {
                    Task {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        model.openGuestCustom()
                    }
                }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("guest.message"))
            }
            .alert(L("guest.custom_title"), isPresented: $model.showGuestCustom) {
                TextField(L("guest.minutes_hint"), text: $model.guestMinutesDraft)
                    .keyboardType(.numberPad)
                Button(L("common.generate")) { model.sendGuestCustom() }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("guest.message"))
            }
            .confirmationDialog(L("agent.title"), isPresented: $model.showAgentMenu, titleVisibility: .visible) {
                Button(L("guest.m5")) { model.sendAgent(minutes: 5) }
                Button(L("guest.m10")) { model.sendAgent(minutes: 10) }
                Button(L("guest.m15")) { model.sendAgent(minutes: 15) }
                Button(L("guest.m30")) { model.sendAgent(minutes: 30) }
                Button(L("guest.m60")) { model.sendAgent(minutes: 60) }
                Button(L("common.custom")) {
                    Task {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        model.openAgentCustom()
                    }
                }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("agent.message"))
            }
            .alert(L("guest.custom_title"), isPresented: $model.showAgentCustom) {
                TextField(L("guest.minutes_hint"), text: $model.agentMinutesDraft)
                    .keyboardType(.numberPad)
                Button(L("common.ok")) { model.sendAgentCustom() }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("agent.message"))
            }
            .alert("Agent 密码", isPresented: $model.showAgentPassword) {
                SecureField("agent/config.json 中的密码", text: $model.agentPasswordDraft)
                Button("生成") { model.confirmAgentPassword() }
                Button("取消", role: .cancel) {
                    model.agentPasswordDraft = ""
                }
            } message: {
                Text("创建需服务器配置的密码；错误次数过多会锁死")
            }
    }
}

private struct WebInvitePresentations: ViewModifier {
    @ObservedObject var model: ChatViewModel

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: canvasInvite) { invite in
                WebInviteView(
                    title: invite.title,
                    url: invite.url,
                    key: invite.key,
                    startsMaximized: true,
                    allowLandscape: invite.allowLandscape,
                    isClock: invite.isClock
                )
            }
            .fullScreenCover(item: musicInvite) { invite in
                MusicPlayerView(
                    pageURL: invite.url,
                    key: invite.key,
                    onMinimize: { model.webInvite = nil },
                    onClose: { model.webInvite = nil },
                    onWebFallback: {
                        let url = invite.url
                        let key = invite.key
                        model.webInvite = nil
                        DispatchQueue.main.async {
                            model.webInvite = ChatViewModel.WebInvitePayload(
                                title: L("web.title.music"),
                                url: url,
                                key: key,
                                isMusic: false
                            )
                        }
                    }
                )
            }
            .sheet(item: otherInvite) { invite in
                WebInviteView(title: invite.title, url: invite.url, key: invite.key)
            }
    }

    private var canvasInvite: Binding<ChatViewModel.WebInvitePayload?> {
        Binding(
            get: { model.webInvite.flatMap { $0.isCanvas ? $0 : nil } },
            set: { model.webInvite = $0 }
        )
    }

    private var musicInvite: Binding<ChatViewModel.WebInvitePayload?> {
        Binding(
            get: { model.webInvite.flatMap { $0.isMusic ? $0 : nil } },
            set: { model.webInvite = $0 }
        )
    }

    private var otherInvite: Binding<ChatViewModel.WebInvitePayload?> {
        Binding(
            get: { model.webInvite.flatMap { ($0.isCanvas || $0.isMusic) ? nil : $0 } },
            set: { model.webInvite = $0 }
        )
    }
}

struct ContentView: View {
    @StateObject private var model = ChatViewModel()
    @FocusState private var draftFocused: Bool
    @State private var showDisconnectConfirm = false
    @State private var showPlusPanel = false
    /// gameBoard is a nested ObservableObject, so ContentView never re-renders on its changes;
    /// mirror `maximized` here to drive the fullscreen cover.
    @State private var boardFullscreen = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = model.localeVersion
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 0) {
                if !model.connected {
                    loginPanel
                }
                if model.connected {
                    sendTargetRow
                }
                Text(model.status)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(white: 0.4))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                Text(L("status.chat_hint"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(white: 0.53))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)

                chatLog
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.gamePanelVisible {
                    GamePanelView(model: model.gameBoard)
                }

                MusicMiniBar {
                    if let url = MusicPlayback.shared.pageURLString {
                        model.webInvite = ChatViewModel.WebInvitePayload(
                            title: L("web.title.music"),
                            url: url,
                            key: MusicPlayback.shared.key,
                            isMusic: true
                        )
                    }
                }
                suggestRow
                composerSection
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.white)
        // Chat chrome is light WeChat-style; without this, Dark Mode makes
        // TextField text and plus-panel SF Symbols render white-on-white.
        .preferredColorScheme(.light)
        .fullScreenCover(isPresented: $boardFullscreen, onDismiss: {
            model.gameBoard.maximized = false
        }) {
            GamePanelFullscreenView(model: model.gameBoard)
        }
        .fullScreenCover(isPresented: $model.libraryVisible, onDismiss: {
            model.libraryReader.hide()
        }) {
            LibraryReaderView(model: model.libraryReader)
        }
        // Nested ObservableObject inside fullScreenCover did not refresh the news
        // list (blank overlay). Keep the panel in ContentView's tree like GamePanel.
        .overlay {
            if model.newsVisible {
                NewsPanelView(model: model.newsPanel, localeVersion: model.localeVersion)
            }
        }
        .onReceive(model.libraryReader.$visible) { show in
            if model.libraryVisible != show {
                model.libraryVisible = show
            }
        }
        .onReceive(model.newsPanel.$visible) { show in
            if model.newsVisible != show {
                model.newsVisible = show
            }
        }
        .onReceive(model.gameBoard.$maximized) { max in
            if boardFullscreen != max { boardFullscreen = max }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.handleBecameActive()
            }
        }
        .alert(L("disconnect.title"), isPresented: $showDisconnectConfirm) {
            Button(L("disconnect.confirm"), role: .destructive) { model.disconnect() }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("disconnect.message"))
        }
        .confirmationDialog(L("media.pick_title"), isPresented: $model.showPhotoMenu, titleVisibility: .visible) {
            Button(L("media.take_photo")) { model.launchCameraPhoto() }
            Button(L("media.pick_gallery")) { model.launchPhotoLibrary() }
            Button(L("media.record_video")) { model.launchCameraVideo() }
            Button(L("common.cancel"), role: .cancel) {}
        }
        .modifier(GuestAgentInviteDialogs(model: model))
        .confirmationDialog(L("poll.title"), isPresented: $model.showPollMenu, titleVisibility: .visible) {
            Button(L("poll.start")) { model.startPollCreate() }
            Button(L("poll.view")) { model.viewCurrentPoll() }
            Button(L("poll.close"), role: .destructive) { model.closeCurrentPoll() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $model.showPollEditor) {
            NavigationStack {
                Form {
                    Section("问题") {
                        TextField("今晚吃啥", text: $model.pollQuestion)
                    }
                    Section("选项（至少 2 个）") {
                        ForEach($model.pollOptions) { $opt in
                            HStack {
                                TextField("选项", text: $opt.text)
                                if model.pollOptions.count > 2 {
                                    Button {
                                        model.removePollOption(id: opt.id)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if model.pollOptions.count < 8 {
                            Button("添加选项") { model.addPollOption() }
                        }
                    }
                }
                .navigationTitle(L("poll.new_title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { model.showPollEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("发起") { model.submitPoll() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .preferredColorScheme(.light)
        }
        .sheet(isPresented: $model.showPadEditor) {
            NavigationStack {
                TextEditor(text: $model.padEditorText)
                    .font(.system(size: 15, design: .monospaced))
                    .padding(8)
                    .navigationTitle(L("pad.title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.cancel")) { model.showPadEditor = false }
                        }
                        ToolbarItem(placement: .bottomBar) {
                            Button(L("common.clear"), role: .destructive) { model.clearPadFromEditor() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("common.save")) { model.savePadEditor() }
                                .fontWeight(.semibold)
                        }
                    }
            }
            .preferredColorScheme(.light)
            .id(model.localeVersion)
        }
        .sheet(isPresented: $model.showCameraPhoto) {
            CameraPicker(mode: .photo, onPicked: { url in
                model.showCameraPhoto = false
                model.handlePickedMedia(url)
            }, onCancel: {
                model.showCameraPhoto = false
                model.mediaPickerOpen = false
            })
            .ignoresSafeArea()
        }
        .sheet(isPresented: $model.showCameraVideo) {
            CameraPicker(mode: .video, onPicked: { url in
                model.showCameraVideo = false
                model.handlePickedMedia(url)
            }, onCancel: {
                model.showCameraVideo = false
                model.mediaPickerOpen = false
            })
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $model.showPhotoLibrary, selection: $model.photoItem, matching: .images)
        .onChange(of: model.photoItem) { _, _ in model.handlePhotoItem() }
        .fileImporter(isPresented: $model.showFileImporter, allowedContentTypes: [.item, .plainText, .data], allowsMultipleSelection: false) { result in
            switch model.fileImportKind {
            case .media:
                model.mediaPickerOpen = false
                if case .success(let urls) = result, let url = urls.first {
                    model.handlePickedFile(url)
                }
            case .identity:
                if case .success(let urls) = result, let url = urls.first {
                    model.importKey(from: url)
                }
            }
        }
        .modifier(WebInvitePresentations(model: model))
        .sheet(item: $model.previewMedia) { media in
            MediaPreviewView(media: media)
        }
        .sheet(isPresented: $model.showSendTargetPicker) {
            SendTargetPickerView(model: model)
        }
        .onReceive(model.gameBoard.$toast) { msg in
            guard let msg else { return }
            model.toast = msg
            model.gameBoard.toast = nil
        }
        .onReceive(model.gameBoard.$visible) { show in
            if model.gamePanelVisible != show {
                model.gamePanelVisible = show
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.footnote)
                    .padding(10)
                    .background(.black.opacity(0.8))
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.bottom, 24)
                    .id(toast)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            if model.toast == toast { model.toast = nil }
                        }
                    }
            }
        }
        .overlay {
            if model.recording {
                voiceRecordingOverlay
            }
        }
    }

    private var voiceRecordingOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "mic.fill")
                .font(.system(size: 48))
                .foregroundStyle(.red)
            Text(L("status.recording"))
                .font(.system(size: 24, weight: .semibold))
            Text(L("action.voice_release_hint"))
                .font(.system(size: 17))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 36)
        .padding(.vertical, 28)
        .background(.black.opacity(0.82))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("SSHChat")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button(model.langToggleLabel) {
                    model.toggleUiLocale()
                }
                .foregroundStyle(.white)
                .fontWeight(.semibold)
                .accessibilityLabel(
                    UiLocale.current == .zh ? L("lang.switch_to_en") : L("lang.switch_to_zh")
                )
                Button("A-") { model.bumpFont(-1) }
                    .foregroundStyle(.white)
                    .fontWeight(.bold)
                Button("A+") { model.bumpFont(1) }
                    .foregroundStyle(.white)
                    .fontWeight(.bold)
            }
            Text(model.serverDisplay)
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 0.78, green: 0.90, blue: 0.79))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0.106, green: 0.369, blue: 0.125))
    }

    private var loginPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.keyHint)
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.25))
            Text(model.keys.publicOpenSshLine)
                .font(.system(size: 11, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.94))
                .textSelection(.enabled)
            Button(L("login.copy_pubkey")) { model.copyPubkey() }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
            Button(L("login.restore_key")) { model.openKeyImporter() }
                .frame(maxWidth: .infinity)
            TextField(L("login.host"), text: $model.sshHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .foregroundStyle(Color(white: 0.12))
                .textFieldStyle(.roundedBorder)
            TextField(L("login.port"), text: $model.sshPort)
                .keyboardType(.numberPad)
                .foregroundStyle(Color(white: 0.12))
                .textFieldStyle(.roundedBorder)
            TextField(L("login.username"), text: $model.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Color(white: 0.12))
                .textFieldStyle(.roundedBorder)
            Button {
                model.connect()
            } label: {
                HStack {
                    Spacer()
                    if model.busy { ProgressView() } else { Text(L("login.connect")).fontWeight(.semibold) }
                    Spacer()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)
        }
    }

    private var chatLog: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.entries) { entry in
                        chatRow(entry)
                            .id(entry.id)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(red: 0.929, green: 0.929, blue: 0.929))
            .onChange(of: model.entries.count) { _, _ in
                scrollToEnd(proxy)
            }
            .onChange(of: model.entries.last?.id) { _, _ in
                scrollToEnd(proxy)
            }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        if let last = model.entries.last?.id {
            DispatchQueue.main.async {
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func chatRow(_ entry: ChatEntry) -> some View {
        switch entry {
        case .bubble(_, let mine, let room, let sender, let body, let time):
            bubbleRow(
                mine: mine,
                caption: bubbleCaption(room: room, sender: sender, mine: mine),
                body: body,
                time: time
            )
        case .pm(_, let from, let body, let time):
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("私聊 · \(from)")
                            .font(.system(size: max(10, model.chatFont - 1), weight: .semibold))
                            .foregroundStyle(Color(red: 0.082, green: 0.396, blue: 0.753))
                        Text(body)
                            .font(.system(size: model.chatFont))
                            .foregroundStyle(Color(white: 0.13))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Text("点按回复")
                            .font(.system(size: max(10, model.chatFont - 1)))
                            .foregroundStyle(Color(red: 0.043, green: 0.341, blue: 0.816))
                            .underline()
                            .onTapGesture { model.replyToPm(from) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.89, green: 0.95, blue: 0.99))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: UIScreen.main.bounds.width * 0.72, alignment: .leading)
                    Spacer(minLength: 36)
                }
                Text(time)
                    .font(.system(size: max(9, model.chatFont - 3)))
                    .foregroundStyle(Color(white: 0.55))
                    .padding(.leading, 4)
            }
            .padding(.vertical, 3)
        case .system(_, let line):
            Text(verbatim: line)
                .font(.system(size: max(10, model.chatFont - 1)))
                .foregroundStyle(Color(white: 0.45))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .padding(.horizontal, 4)
        case .board(_, let text):
            // Plain monospace like pre-bubble terminal — no rounded "bubble" chrome.
            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: text)
                    .font(.system(size: model.chatFont, design: .monospaced))
                    .foregroundStyle(Color(white: 0.15))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
        case .media(let media):
            mediaCard(media)
        }
    }

    private func bubbleCaption(room: String?, sender: String, mine: Bool) -> String? {
        if mine { return nil }
        if let room, !room.isEmpty { return "#\(room) · \(sender)" }
        return sender
    }

    private func bubbleRow(mine: Bool, caption: String?, body: String, time: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if mine { Spacer(minLength: 36) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if let caption {
                    Text(caption)
                        .font(.system(size: max(10, model.chatFont - 2)))
                        .foregroundStyle(Color(white: 0.45))
                }
                Text(verbatim: body)
                    .font(.system(size: model.chatFont))
                    .foregroundStyle(Color(white: 0.12))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(mine ? Color(red: 0.584, green: 0.925, blue: 0.412) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(time)
                    .font(.system(size: max(9, model.chatFont - 3)))
                    .foregroundStyle(Color(white: 0.55))
                    .padding(.horizontal, 4)
            }
            .frame(maxWidth: UIScreen.main.bounds.width * 0.72, alignment: mine ? .trailing : .leading)
            if !mine { Spacer(minLength: 36) }
        }
        .padding(.vertical, 3)
    }

    private func mediaCard(_ media: DownloadedMedia) -> some View {
        let size = (try? FileManager.default.attributesOfItem(atPath: media.url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let kind = MediaMime.kindLabel(mime: media.mime, name: media.name)
        let action: String = {
            if media.isAudio { return "点按播放" }
            if media.isVideo { return "点按播放" }
            if media.isImage { return "点按再次查看" }
            return "点按打开"
        }()
        let headline: String = {
            var s = ""
            if let who = media.sender, !who.isEmpty { s += "来自 \(who) · " }
            s += "[\(kind)] \(media.name) (\(ChatViewModel.formatSize(size)))"
            return s
        }()
        return Button {
            model.previewMedia = media
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(.system(size: model.chatFont, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.106, green: 0.369, blue: 0.125))
                if media.isImage, let ui = UIImage(contentsOfFile: media.url.path) {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 160)
                }
                Text(action)
                    .font(.system(size: max(10, model.chatFont - 1)))
                    .foregroundStyle(Color(red: 0.043, green: 0.341, blue: 0.816))
                    .underline()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.91, green: 0.96, blue: 0.91))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: UIScreen.main.bounds.width * 0.78, alignment: .leading)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }

    private var suggestRow: some View {
        Group {
            if !model.suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.suggestions, id: \.self) { item in
                            Button(item) { model.applySuggestion(item) }
                                .font(.system(size: 11))
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var sendTargetRow: some View {
        HStack(spacing: 8) {
            Text(L("send_to.label"))
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.33))
            Button {
                model.showSendTargetPicker = true
            } label: {
                Text(model.sendTarget.localizedLabel)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(!model.connected)
        }
        .padding(.top, 4)
    }

    private var composerSection: some View {
        VStack(spacing: 8) {
            if showPlusPanel {
                plusPanel
            }
            HStack(spacing: 8) {
                Button {
                    draftFocused = false
                    showPlusPanel.toggle()
                } label: {
                    Image(systemName: showPlusPanel ? "xmark" : "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(white: 0.2))
                        .frame(width: 40, height: 40)
                        .background(Color(white: 0.92))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.connected)
                .opacity(model.connected ? 1 : 0.35)

                TextField(L("draft.hint"), text: $model.draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Color(white: 0.12))
                    .tint(Color(red: 0.106, green: 0.369, blue: 0.125))
                    .padding(.leading, 12)
                    .padding(.trailing, model.draft.isEmpty ? 12 : 32)
                    .padding(.vertical, 10)
                    .background(Color(white: 0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(alignment: .trailing) {
                        if !model.draft.isEmpty {
                            Button {
                                model.draft = ""
                                model.refreshSuggestions()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color(white: 0.55))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 4)
                            .accessibilityLabel(L("draft.clear"))
                        }
                    }
                    .focused($draftFocused)
                    .disabled(!model.connected)
                    .onChange(of: model.draft) { _, _ in model.scheduleSuggestions() }
                    .onSubmit { model.send() }
                    .onChange(of: draftFocused) { _, focused in
                        if focused { showPlusPanel = false }
                    }
                    .onKeyPress(.tab) {
                        guard model.draft.hasPrefix("/") else { return .ignored }
                        model.applyTab()
                        return .handled
                    }

                Button {
                    model.insertSlash()
                } label: {
                    Text("/")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color(white: 0.2))
                        .frame(width: 40, height: 40)
                        .background(Color(white: 0.92))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.connected)
                .opacity(model.connected ? 1 : 0.35)

                Button("Tab") { model.applyTab() }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(white: 0.2))
                    .frame(width: 40, height: 40)
                    .disabled(!model.connected)

                Button(L("action.send")) {
                    showPlusPanel = false
                    model.send()
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(model.connected ? Color(red: 0.106, green: 0.369, blue: 0.125) : Color(white: 0.8))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .disabled(!model.connected)
            }
            .padding(.top, 6)
        }
    }

    private var plusPanel: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 14) {
            VStack(spacing: 6) {
                PushToTalkButton(
                    active: model.recording,
                    enabled: model.connected,
                    onPressBegan: { model.voicePressBegan() },
                    onPressEnded: { send in model.voicePressEnded(send: send) }
                )
                .frame(width: 56, height: 56)
                Text(L("action.voice"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(white: 0.35))
            }
            plusCell(title: L("action.photo"), system: "camera.fill") {
                showPlusPanel = false
                model.openPhotoMenu()
            }
            plusCell(title: L("action.file"), system: "folder.fill") {
                showPlusPanel = false
                model.pickAndSendFile()
            }
            plusCell(title: L("action.canvas"), system: "paintbrush.fill") {
                showPlusPanel = false
                model.startCanvas()
            }
            plusCell(title: L("action.piano"), system: "pianokeys") {
                showPlusPanel = false
                model.startPiano()
            }
            plusCell(title: L("action.clock"), system: "timer") {
                showPlusPanel = false
                model.startClock()
            }
            plusCell(title: L("action.board"), system: "checkerboard.rectangle") {
                showPlusPanel = false
                model.toggleGamePanel()
            }
            plusCell(title: L("action.pad"), system: "note.text") {
                showPlusPanel = false
                model.startPadEdit()
            }
            plusCell(title: L("action.guest"), system: "link") {
                showPlusPanel = false
                model.startGuest()
            }
            plusCell(title: L("action.agent"), system: "cpu") {
                showPlusPanel = false
                model.startAgent()
            }
            plusCell(title: L("action.poll"), system: "checklist") {
                showPlusPanel = false
                model.openPollMenu()
            }
            plusCell(title: L("action.library"), system: "books.vertical.fill") {
                showPlusPanel = false
                model.openLibrary()
            }
            plusCell(title: L("action.news"), system: "newspaper.fill") {
                showPlusPanel = false
                model.openNews()
            }
            plusCell(title: L("action.music"), system: "music.note") {
                showPlusPanel = false
                model.startMusic()
            }
            plusCell(title: L("action.help"), system: "questionmark.circle.fill") {
                showPlusPanel = false
                model.openHelp()
            }
            plusCell(title: L("action.clear"), system: "trash.fill", alwaysEnabled: true) {
                showPlusPanel = false
                model.clearScreen(announce: true)
            }
            plusCell(title: L("action.disconnect"), system: "phone.down.fill") {
                showPlusPanel = false
                showDisconnectConfirm = true
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .background(Color(white: 0.96))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.top, 6)
    }

    private func plusCell(
        title: String,
        system: String,
        alwaysEnabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let enabled = alwaysEnabled || model.connected
        return VStack(spacing: 6) {
            Button(action: action) {
                Image(systemName: system)
                    .font(.system(size: 22, weight: .regular))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(Color(white: 0.18))
                    .frame(width: 56, height: 56)
                    .background(Color(white: 0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color(white: 0.86), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Color(white: 0.35))
        }
    }
}


#Preview {
    ContentView()
}
