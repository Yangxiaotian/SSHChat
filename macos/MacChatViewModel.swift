import AppKit
import Foundation
import SwiftUI

enum MacChatEntry: Identifiable, Equatable {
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

private struct ClientBundleConfig: Decodable {
    let host: String?
    let ssh_port: Int?
    let bundle_mode: Bool?
}

@MainActor
final class MacChatViewModel: ObservableObject {
    @Published var username = ""
    @Published var password = ""
    @Published var usePasswordAuth = false
    @Published var sshHost = ""
    @Published var sshPort = ""
    @Published var draft = ""
    @Published var entries: [MacChatEntry] = []
    @Published var status = L("status.disconnected")
    @Published var connected = false
    @Published var busy = false
    @Published var keys: DeviceKeyStore.Keys
    @Published var chatFont: CGFloat = 13.5
    @Published var suggestions: [String] = []
    @Published var toast: String?
    @Published var sendTarget: SendTarget = .currentRoom("default")
    @Published var currentRoom: String = "default"
    @Published var onlineUsers: [String] = []
    @Published var knownRooms: [String] = SendTargetStore.loadKnownRooms()
    @Published var gamePanelVisible = false
    @Published var showConnectionSheet = false
    @Published var showJoinRoomAlert = false
    @Published var joinRoomDraft = ""
    @Published var previewImageMedia: DownloadedMedia?
    @Published private(set) var localeVersion = 0

    // Mobile-parity feature sheets / dialogs
    @Published var showPadEditor = false
    @Published var padEditorText = ""
    @Published var showGuestSheet = false
    @Published var guestMinutesDraft = "15"
    @Published var showAgentSheet = false
    @Published var agentMinutesDraft = "15"
    @Published var agentPasswordDraft = ""
    @Published var showPollEditor = false
    @Published var pollQuestion = ""
    @Published var pollOptions: [PollOptionDraft] = [PollOptionDraft(), PollOptionDraft()]

    struct PollOptionDraft: Identifiable, Equatable {
        let id = UUID()
        var text = ""
    }

    let gameBoard = GameBoardModel()

    private let session = SSHSession()
    private var pendingUpload: URL?
    private var uploadWaitTask: Task<Void, Never>?
    private var pendingPadEdit = false
    private var padEditWaitTask: Task<Void, Never>?
    private var pendingFileMeta = SecureInvite.FileMeta()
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
    private let chatLineRe = try! NSRegularExpression(
        pattern: #"^(?:\[(\d{1,2}:\d{2}(?::\d{2})?)]\s*)?\[#([^\]]+)]\s+([^:：]+)[:：]\s*(.*)$"#
    )
    private let pmLineRe = try! NSRegularExpression(
        pattern: #"^(?:\[(\d{1,2}:\d{2}(?::\d{2})?)]\s*)?\[(?:私聊|PM|悄悄话)[^\]]*]\s*(.+)$"#,
        options: [.caseInsensitive]
    )
    private let joinRoomZhRe = try! NSRegularExpression(
        pattern: #"(?:当前房间|已切换到房间|已加入房间|Current room|Switched to room|Joined room)[:：\s]*#?([A-Za-z0-9_\-\p{Han}]+)"#,
        options: [.caseInsensitive]
    )

    private static let chatFontKey = "macos.chat_font_pt"
    private static let authModeKey = "macos.use_password_auth"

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
        } else {
            username = NSUserName()
        }
        usePasswordAuth = UserDefaults.standard.bool(forKey: Self.authModeKey)

        let savedHost = UserDefaults.standard.string(forKey: "sshchat.host")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedPort = UserDefaults.standard.integer(forKey: "sshchat.port")
        if let savedHost, !savedHost.isEmpty, (1...65535).contains(savedPort) {
            sshHost = savedHost
            sshPort = String(savedPort)
        } else if let bundled = Self.loadBundledConfig(), let h = bundled.host, !h.isEmpty {
            sshHost = h
            sshPort = String(bundled.ssh_port ?? 22)
        } else {
            sshHost = AppConfig.sshHost
            sshPort = String(AppConfig.sshPort)
        }

        let savedFont = UserDefaults.standard.double(forKey: Self.chatFontKey)
        if savedFont >= 10 && savedFont <= 26 {
            chatFont = CGFloat(savedFont)
        }

        currentRoom = SendTargetStore.loadCurrentRoom()
        sendTarget = .currentRoom(currentRoom)

        gameBoard.onSend = { [weak self] cmd in
            self?.sendRaw(cmd)
        }
        gameBoard.myName = username
    }

    private static func loadBundledConfig() -> ClientBundleConfig? {
        guard let url = Bundle.main.url(forResource: "client-bundle", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(ClientBundleConfig.self, from: data)
        else { return nil }
        return cfg
    }

    // MARK: - Connection

    func connect() {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            showToast(L("toast.need_username"))
            return
        }
        let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalHost = host.isEmpty ? AppConfig.defaultHost : host
        guard let finalPort = AppConfig.parsePort(sshPort) else {
            showToast(L("toast.bad_port"))
            return
        }
        let pw = usePasswordAuth ? password : nil
        if usePasswordAuth && (pw?.isEmpty ?? true) {
            showToast("请输入 SSH 密码或切换为 Ed25519 密钥登录")
            return
        }

        UserDefaults.standard.set(user, forKey: "sshchat.username")
        UserDefaults.standard.set(usePasswordAuth, forKey: Self.authModeKey)
        AppConfig.saveServer(host: finalHost, port: finalPort)
        sshHost = finalHost
        sshPort = String(finalPort)
        gameBoard.myName = user

        reconnectTask?.cancel()
        reconnectTask = nil
        userDisconnectRequested = false
        wantSession = true
        busy = true
        status = L("status.connecting", ["host": "\(finalHost):\(finalPort)"])

        let seed = keys.privateSeed
        Task {
            do {
                try await session.connect(
                    host: finalHost,
                    port: finalPort,
                    username: user,
                    privateSeed: seed,
                    password: pw,
                    onLine: { [weak self] line, bell in
                        self?.handleLine(line, serverBell: bell)
                    },
                    onStatus: { [weak self] s in
                        Task { @MainActor in self?.status = s }
                    },
                    onDisconnect: { [weak self] reason in
                        Task { @MainActor in self?.handleDisconnect(reason: reason) }
                    }
                )
                connected = true
                busy = false
                reconnectAttempt = 0
                showConnectionSheet = false
                status = "\(finalHost):\(finalPort)"
                appendSystem("已连接到 \(finalHost):\(finalPort)（\(user)）")
                try? await Task.sleep(nanoseconds: 500_000_000)
                if connected {
                    refreshRoomsAndNames()
                }
            } catch {
                connected = false
                busy = false
                status = L("status.disconnected")
                appendSystem("连接失败：\(error.localizedDescription)")
                showToast(error.localizedDescription)
            }
        }
    }

    func disconnect() {
        userDisconnectRequested = true
        wantSession = false
        reconnectTask?.cancel()
        reconnectTask = nil
        busy = false
        connected = false
        status = L("status.disconnected")
        onlineUsers = []
        gameBoard.clear()
        gamePanelVisible = false
        Task { await session.disconnect() }
        appendSystem("已断开连接")
    }

    private func handleDisconnect(reason: String?) {
        connected = false
        busy = false
        if userDisconnectRequested || !wantSession {
            status = L("status.disconnected")
            return
        }
        if let reason, !reason.isEmpty {
            appendSystem("连接中断：\(reason)")
        }
        reconnectAttempt += 1
        let delay = min(15, reconnectAttempt * 3)
        status = "断线重连中 (\(delay)s)…"
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled, wantSession, !userDisconnectRequested else { return }
            connect()
        }
    }

    // MARK: - Sending & Input

    func updateDraft(_ text: String) {
        draft = text
        if text.hasPrefix("/") {
            suggestions = Array(CommandCompletions.completions(text, rooms: knownRooms, users: onlineUsers).prefix(8))
        } else {
            suggestions = []
        }
    }

    func applySuggestion(_ suggestion: String) {
        draft = suggestion + (suggestion.contains(" ") ? "" : " ")
        updateDraft(draft)
    }

    func sendDraft() {
        let raw = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        guard connected else {
            showToast("尚未连接到服务器")
            return
        }
        let now = Date()
        if raw == lastSendText && now.timeIntervalSince(lastSendAt) < 0.35 {
            return
        }
        lastSendAt = now
        lastSendText = raw

        if raw.hasPrefix("/") {
            CommandUsage.record(raw)
        }
        let outbound = SendTarget.outboundText(target: sendTarget, draft: raw)
        draft = ""
        suggestions = []
        sendRaw(outbound)
    }

    func sendRaw(_ text: String) {
        guard connected else {
            if text.hasPrefix("/game move") {
                gameBoard.rollbackOptimisticSend()
            }
            return
        }
        Task {
            do {
                try await session.send(text)
            } catch {
                appendSystem("发送失败：\(error.localizedDescription)")
                if text.hasPrefix("/game move") {
                    gameBoard.rollbackOptimisticSend()
                }
            }
        }
    }

    func switchRoom(_ room: String) {
        let cleaned = room.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "*#"))
        guard !cleaned.isEmpty else { return }
        currentRoom = cleaned
        sendTarget = .currentRoom(cleaned)
        SendTargetStore.saveCurrentRoom(cleaned)
        knownRooms = SendTargetStore.loadKnownRooms()
        gameBoard.clear()
        if connected {
            sendRaw("/join \(cleaned)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.connected else { return }
                self.sendRaw("/names")
                if self.gamePanelVisible {
                    self.sendRaw("/game show")
                }
            }
        }
    }

    func selectPM(_ user: String) {
        let cleaned = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix("#") else { return }
        sendTarget = .user(cleaned)
    }

    func refreshRoomsAndNames() {
        guard connected else { return }
        sendRaw("/rooms")
        sendRaw("/names")
    }

    // MARK: - Mobile-parity Feature Actions

    func toggleGamePanel() {
        gamePanelVisible.toggle()
        gameBoard.setVisible(gamePanelVisible)
    }

    func startCanvas() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/canvas")
        sendRaw("/canvas")
    }

    func startPiano() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/piano")
        sendRaw("/piano")
    }

    func startClock() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/clock")
        sendRaw("/clock")
    }

    func startMusic() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/music play")
        sendRaw("/music play")
    }

    func openLibrary() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/library")
        sendRaw("/library")
    }

    func openNews() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/news")
        sendRaw("/news")
    }

    func openHelp() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/help")
        sendRaw("/help")
    }

    func startPadEdit() {
        guard connected else { showToast("请先连接服务器"); return }
        pendingPadEdit = true
        padEditWaitTask?.cancel()
        padEditWaitTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled && pendingPadEdit {
                pendingPadEdit = false
                padEditorText = ""
                showPadEditor = true
            }
        }
        sendRaw("/pad dump")
    }

    func savePadEditor() {
        guard connected else { return }
        let b64 = Self.encodeURLSafeBase64(Data(padEditorText.utf8))
        sendRaw("/pad load \(b64)")
        showPadEditor = false
        showToast("已保存共享便签")
    }

    func clearPad() {
        guard connected else { return }
        sendRaw("/pad clear")
        padEditorText = ""
        showPadEditor = false
        showToast("已清空共享便签")
    }

    func sendGuestInvite(minutes: Int) {
        guard connected else { showToast("请先连接服务器"); return }
        let m = max(1, min(1440, minutes))
        CommandUsage.record("/guest")
        sendRaw("/guest \(m)")
        showGuestSheet = false
    }

    func sendAgentInvite() {
        guard connected else { showToast("请先连接服务器"); return }
        let pw = agentPasswordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pw.isEmpty else {
            showToast("请输入临时访问密码")
            return
        }
        let m = max(1, min(1440, Int(agentMinutesDraft.trimmingCharacters(in: .whitespaces)) ?? 15))
        CommandUsage.record("/agent")
        sendRaw("/agent \(pw) \(m)")
        agentPasswordDraft = ""
        showAgentSheet = false
    }

    func viewCurrentPoll() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/poll")
        sendRaw("/poll")
    }

    func closeCurrentPoll() {
        guard connected else { showToast("请先连接服务器"); return }
        CommandUsage.record("/poll close")
        sendRaw("/poll close")
    }

    func openPollEditor() {
        guard connected else { showToast("请先连接服务器"); return }
        pollQuestion = ""
        pollOptions = [PollOptionDraft(), PollOptionDraft()]
        showPollEditor = true
    }

    func addPollOption() {
        if pollOptions.count < 8 {
            pollOptions.append(PollOptionDraft())
        }
    }

    func removePollOption(id: UUID) {
        if pollOptions.count > 2 {
            pollOptions.removeAll { $0.id == id }
        }
    }

    func submitPoll() {
        let q = pollQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let opts = pollOptions.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !q.isEmpty, opts.count >= 2 else {
            showToast("请填写问题和至少 2 个选项")
            return
        }
        let body = ([q] + opts).joined(separator: " | ")
        CommandUsage.record("/poll new")
        sendRaw("/poll new \(body)")
        showPollEditor = false
    }

    func clearScreen() {
        entries.removeAll()
        if connected {
            sendRaw("/clear")
        }
    }

    func adjustFont(delta: CGFloat) {
        chatFont = min(24, max(10, chatFont + delta))
        UserDefaults.standard.set(Double(chatFont), forKey: Self.chatFontKey)
    }

    func toggleLocale() {
        let next = UiLocale.toggle()
        localeVersion += 1
        if connected {
            sendRaw("/lang \(next.code)")
        }
    }

    func copyPublicKey() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(keys.publicOpenSshLine, forType: .string)
        showToast("已复制 Ed25519 公钥")
    }

    func importIdentityBackup() {
        let panel = NSOpenPanel()
        panel.title = "选择 SSHChat 密钥备份文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            keys = try DeviceKeyStore.importFromData(data)
            showToast("已导入密钥备份")
        } catch {
            showToast("导入失败：\(error.localizedDescription)")
        }
    }

    func pickAndUploadFile() {
        guard connected else {
            showToast("请先连接服务器")
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择要发送的文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pendingUpload = url
        uploadWaitTask?.cancel()
        uploadWaitTask = Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if !Task.isCancelled && pendingUpload == url {
                pendingUpload = nil
                appendSystem("等待上传通道超时，请重试。")
            }
        }
        sendRaw(sendTarget.sendfileCommand)
        appendSystem("正在申请上传：\(url.lastPathComponent)…")
    }

    // MARK: - Incoming Line Parsing

    private func handleLine(_ raw: String, serverBell: Bool) {
        if PtyNoise.shouldDrop(raw) { return }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }

        if screenCleared.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
            entries.removeAll()
            return
        }

        if serverBell && !NSApp.isActive {
            NSSound.beep()
        }

        // Pad dump response
        if let b64 = ChatLineParsers.parsePadDump(line) {
            guard pendingPadEdit else { return }
            pendingPadEdit = false
            padEditWaitTask?.cancel()
            padEditWaitTask = nil
            if b64.isEmpty {
                padEditorText = ""
            } else if let data = Self.decodeURLSafeBase64(b64),
                      let text = String(data: data, encoding: .utf8) {
                padEditorText = text
            } else {
                padEditorText = ""
            }
            showPadEditor = true
            return
        }

        // Check SecureInvite gui-open
        if let open = SecureInvite.parseGuiOpen(line) {
            handleGuiOpen(open)
            return
        }
        SecureInvite.absorbFileMeta(line, into: &pendingFileMeta)

        // Check guest / clock URL auto-copy
        if let guestUrl = SecureInvite.parseGuestUrl(line) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(guestUrl, forType: .string)
            showToast("已自动复制访客链接")
        }

        // Standard server room/names parsers (from ios/Shared/SendTarget.swift)
        if let active = ChatLineParsers.parseActiveRoom(line) {
            applyActiveRoom(active)
        }
        if let rooms = ChatLineParsers.parseRoomsList(line) {
            SendTargetStore.rememberRooms(rooms)
            knownRooms = SendTargetStore.loadKnownRooms()
        }
        if let names = ChatLineParsers.parseNames(line) {
            // Only keep real usernames (never #room tokens)
            onlineUsers = names.members.filter { !$0.hasPrefix("#") && !$0.hasPrefix("*#") }
            SendTargetStore.rememberRooms([names.room])
            knownRooms = SendTargetStore.loadKnownRooms()
            applyActiveRoom(names.room)
        }
        if let pm = ChatLineParsers.parsePm(line) {
            SendTargetStore.rememberRecent(pm.from)
            appendEntry(.pm(id: UUID(), from: pm.from, body: pm.body, time: currentTimeString()))
            if !NSApp.isActive { NSSound.beep() }
            return
        }

        // [*] system / game / room lines
        if let starRange = line.range(of: "[*]") {
            let body = String(line[starRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            handleSystemBody(body)
            return
        }

        // [#room] sender: msg
        if let m = chatLineRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
            let time = m.range(at: 1).location != NSNotFound ? String(line[Range(m.range(at: 1), in: line)!]) : currentTimeString()
            let room = String(line[Range(m.range(at: 2), in: line)!])
            let sender = String(line[Range(m.range(at: 3), in: line)!]).trimmingCharacters(in: .whitespaces)
            let body = String(line[Range(m.range(at: 4), in: line)!])
            if !knownRooms.contains(where: { $0.caseInsensitiveCompare(room) == .orderedSame }) {
                SendTargetStore.rememberRooms([room])
                knownRooms = SendTargetStore.loadKnownRooms()
            }
            let mine = sender.caseInsensitiveCompare(username.trimmingCharacters(in: .whitespaces)) == .orderedSame
            appendEntry(.bubble(id: UUID(), mine: mine, room: room, sender: sender, body: body, time: time))
            return
        }

        // [私聊] / [PM]
        if let m = pmLineRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
            let time = m.range(at: 1).location != NSNotFound ? String(line[Range(m.range(at: 1), in: line)!]) : currentTimeString()
            let body = String(line[Range(m.range(at: 2), in: line)!])
            appendEntry(.pm(id: UUID(), from: "私聊", body: body, time: time))
            if !NSApp.isActive { NSSound.beep() }
            return
        }

        appendSystem(line)
    }

    private func applyActiveRoom(_ room: String) {
        let cleaned = room.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "*#"))
        guard !cleaned.isEmpty else { return }
        currentRoom = cleaned
        if case .currentRoom = sendTarget {
            sendTarget = .currentRoom(cleaned)
        }
        SendTargetStore.saveCurrentRoom(cleaned)
        knownRooms = SendTargetStore.loadKnownRooms()
    }

    private func handleSystemBody(_ body: String) {
        // Track Chinese room switch notices as well
        if let m = joinRoomZhRe.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
           let r = Range(m.range(at: 1), in: body)
        {
            applyActiveRoom(String(body[r]))
        }

        // Also catch Chinese room list line e.g. "房间列表：#default, *#chess"
        if body.hasPrefix("房间") || body.hasPrefix("Rooms") {
            let re = try? NSRegularExpression(pattern: #"\*?#([A-Za-z0-9_\-\p{Han}]{1,32})"#)
            let matches = re?.matches(in: body, range: NSRange(body.startIndex..., in: body)) ?? []
            let rooms = matches.compactMap { m -> String? in
                guard let r = Range(m.range(at: 1), in: body) else { return nil }
                return String(body[r])
            }
            if !rooms.isEmpty {
                SendTargetStore.rememberRooms(rooms)
                knownRooms = SendTargetStore.loadKnownRooms()
            }
        }

        // Feed into GameBoardModel
        let prevVisible = gameBoard.visible
        gameBoard.feedLine(body)
        if gameBoard.visible && !prevVisible {
            gamePanelVisible = true
        }

        if gamePanelVisible && isBoardArtLine(body) {
            return
        }

        appendSystem(body)
    }

    private func isBoardArtLine(_ s: String) -> Bool {
        if s.contains("楚 河") || s.contains("汉 界") || s.contains("┼") || s.contains("─") || s.contains("│") {
            return true
        }
        if s.range(of: #"^\s*[1-9]\s+[♔♕♖♗♘♙♚♛♜♝♞♟·\(\)\s]+$"#, options: .regularExpression) != nil {
            return true
        }
        if s.range(of: #"^\s*[a-h](?:\s+[a-h]){7}\s*$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private func handleGuiOpen(_ open: SecureInvite.Open) {
        switch open.kind {
        case .upload:
            if let fileURL = pendingUpload {
                pendingUpload = nil
                uploadWaitTask?.cancel()
                uploadWaitTask = nil
                Task {
                    do {
                        let remote = try await SecureUpload.upload(url: open.url, key: open.key, fileURL: fileURL)
                        appendSystem("上传成功：\(remote)")
                    } catch {
                        appendSystem("上传失败：\(error.localizedDescription)")
                    }
                }
            } else if let u = URL(string: open.url) {
                NSWorkspace.shared.open(u)
            }
        case .download:
            let meta = pendingFileMeta
            pendingFileMeta.reset()
            Task {
                do {
                    let outDir = FileManager.default.temporaryDirectory.appendingPathComponent("SSHChatDownloads", isDirectory: true)
                    var media = try await SecureDownload.fetch(pageURL: open.url, key: open.key, outDir: outDir)
                    media.sender = meta.sender
                    appendEntry(.media(media))
                } catch {
                    appendSystem("文件下载失败：\(error.localizedDescription)")
                }
            }
        case .canvas, .piano, .clock, .music:
            if let u = URL(string: open.url) {
                NSWorkspace.shared.open(u)
                appendSystem("已在浏览器打开：\(open.url)")
            }
        }
    }

    private func appendEntry(_ entry: MacChatEntry) {
        entries.append(entry)
        if entries.count > 600 {
            entries.removeFirst(entries.count - 600)
        }
    }

    private func appendSystem(_ text: String) {
        appendEntry(.system(id: UUID(), text))
    }

    private func currentTimeString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if toast == message {
                toast = nil
            }
        }
    }

    private static func encodeURLSafeBase64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decodeURLSafeBase64(_ raw: String) -> Data? {
        var s = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem != 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: s)
    }
}
