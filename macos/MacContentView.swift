import AppKit
import SwiftUI

struct MacContentView: View {
    @ObservedObject var vm: MacChatViewModel
    @ObservedObject var gameBoard: GameBoardModel
    @FocusState private var inputFocused: Bool

    init(vm: MacChatViewModel) {
        self.vm = vm
        self.gameBoard = vm.gameBoard
    }

    var body: some View {
        let _ = vm.localeVersion
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 310)
        } detail: {
            detailPane
        }
        .sheet(isPresented: $vm.showConnectionSheet) {
            ConnectionSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showPadEditor) {
            PadEditorSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showGuestSheet) {
            GuestInviteSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showAgentSheet) {
            AgentInviteSheet(vm: vm)
        }
        .sheet(isPresented: $vm.showPollEditor) {
            PollEditorSheet(vm: vm)
        }
        .onChange(of: gameBoard.visible) { _, visible in
            if vm.gamePanelVisible != visible {
                vm.gamePanelVisible = visible
            }
        }
        .sheet(item: $vm.previewImageMedia) { media in
            ImageLightboxView(media: media)
        }
        .alert("加入 / 切换房间", isPresented: $vm.showJoinRoomAlert) {
            TextField("房间名（如 lobby）", text: $vm.joinRoomDraft)
            Button("确定") {
                vm.switchRoom(vm.joinRoomDraft)
                vm.joinRoomDraft = ""
            }
            Button("取消", role: .cancel) { vm.joinRoomDraft = "" }
        }
        .overlay(alignment: .top) {
            if let toast = vm.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .onAppear {
            if !vm.connected {
                vm.showConnectionSheet = true
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.connected ? Color.green : (vm.busy ? Color.orange : Color.gray))
                            .frame(width: 8, height: 8)
                        Text(vm.connected ? "已连接" : vm.status)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    Text("\(vm.username) @ \(vm.serverDisplay)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if vm.connected {
                            Button("断开") { vm.disconnect() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        } else {
                            Button(vm.busy ? "连接中…" : "连接") {
                                vm.showConnectionSheet = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.busy)
                        }
                        Button("设置") { vm.showConnectionSheet = true }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                ForEach(vm.knownRooms, id: \.self) { room in
                    Button {
                        vm.switchRoom(room)
                    } label: {
                        HStack {
                            Image(systemName: "number")
                                .foregroundStyle(.secondary)
                            Text(room)
                                .fontWeight(room == vm.currentRoom ? .semibold : .regular)
                            Spacer()
                            if room == vm.currentRoom {
                                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
                HStack(spacing: 12) {
                    Button {
                        vm.showJoinRoomAlert = true
                    } label: {
                        Label("加入房间…", systemImage: "plus.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)

                    Spacer()

                    Button {
                        vm.refreshRoomsAndNames()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("刷新房间和在线成员")
                }
            } header: {
                Text("房间 (\(vm.knownRooms.count))")
            }

            Section {
                if vm.onlineUsers.isEmpty {
                    Text("暂无成员，点刷新获取")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.onlineUsers, id: \.self) { user in
                        Button {
                            vm.selectPM(user)
                            inputFocused = true
                        } label: {
                            HStack {
                                Image(systemName: "person.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                                Text(user)
                                Spacer()
                                if case .user(let u) = vm.sendTarget, u == user {
                                    Text("私聊中")
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("当前房在线 (\(vm.onlineUsers.count))")
            }

            Section("功能") {
                sidebarButton(vm.gamePanelVisible ? "收起棋盘" : L("action.board"), system: "checkerboard.rectangle") {
                    vm.toggleGamePanel()
                }
                sidebarButton(L("action.file"), system: "folder.fill") {
                    vm.pickAndUploadFile()
                }
                sidebarButton(L("action.canvas"), system: "paintbrush.fill") {
                    vm.startCanvas()
                }
                sidebarButton(L("action.piano"), system: "pianokeys") {
                    vm.startPiano()
                }
                sidebarButton(L("action.clock"), system: "timer") {
                    vm.startClock()
                }
                sidebarButton(L("action.pad"), system: "note.text") {
                    vm.startPadEdit()
                }
                sidebarButton(L("action.guest"), system: "link") {
                    vm.showGuestSheet = true
                }
                sidebarButton(L("action.agent"), system: "cpu") {
                    vm.showAgentSheet = true
                }
                Menu {
                    Button(L("poll.start")) { vm.openPollEditor() }
                    Button(L("poll.view")) { vm.viewCurrentPoll() }
                    Button(L("poll.close"), role: .destructive) { vm.closeCurrentPoll() }
                } label: {
                    Label(L("action.poll"), systemImage: "checklist")
                }
                .menuStyle(.borderlessButton)

                sidebarButton(L("action.library"), system: "books.vertical.fill") {
                    vm.openLibrary()
                }
                sidebarButton(L("action.news"), system: "newspaper.fill") {
                    vm.openNews()
                }
                sidebarButton(L("action.music"), system: "music.note") {
                    vm.startMusic()
                }
                sidebarButton(L("action.help"), system: "questionmark.circle.fill") {
                    vm.openHelp()
                }
            }

            Section("偏好") {
                sidebarButton("复制 SSH 公钥", system: "key") {
                    vm.copyPublicKey()
                }
                sidebarButton(UiLocale.current == .zh ? "切换为 English" : "Switch to 中文", system: "globe") {
                    vm.toggleLocale()
                }
                sidebarButton(L("action.clear"), system: "trash") {
                    vm.clearScreen()
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarButton(_ title: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: system)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail Pane

    private var detailPane: some View {
        VStack(spacing: 0) {
            if vm.gamePanelVisible && gameBoard.maximized {
                GamePanelView(model: gameBoard, fullscreen: true, fillHeight: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if vm.gamePanelVisible {
                    VSplitView {
                        GamePanelView(model: gameBoard, fullscreen: false, fillHeight: true)
                            .padding(8)
                            .frame(minHeight: 200, idealHeight: 380, maxHeight: .infinity)

                        chatScrollView
                            .frame(minHeight: 140, maxHeight: .infinity)
                    }
                } else {
                    chatScrollView
                }

                Divider()

                if !vm.suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(vm.suggestions, id: \.self) { item in
                                Button(item) {
                                    vm.applySuggestion(item)
                                    inputFocused = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    Divider()
                }

                inputBar
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 6) {
                    Text("#\(vm.currentRoom)")
                        .font(.headline)
                    if case .user(let u) = vm.sendTarget {
                        Text("→ 私聊 \(u)")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { vm.toggleGamePanel() } label: {
                    Label(L("action.board"), systemImage: vm.gamePanelVisible ? "checkerboard.rectangle" : "square.grid.3x3")
                }
                .help("展开/收起游戏棋盘 (⌘G)")

                Button { vm.pickAndUploadFile() } label: {
                    Label(L("action.file"), systemImage: "paperclip")
                }
                .help("发送文件")

                Button { vm.startCanvas() } label: {
                    Label(L("action.canvas"), systemImage: "paintbrush.fill")
                }
                .help("共享画板")

                Button { vm.startPiano() } label: {
                    Label(L("action.piano"), systemImage: "pianokeys")
                }
                .help("房间钢琴")

                Button { vm.startClock() } label: {
                    Label(L("action.clock"), systemImage: "timer")
                }
                .help("棋钟")

                Button { vm.startPadEdit() } label: {
                    Label(L("action.pad"), systemImage: "note.text")
                }
                .help("共享便签")

                Menu {
                    Button { vm.showGuestSheet = true } label: {
                        Label(L("action.guest"), systemImage: "link")
                    }
                    Button { vm.showAgentSheet = true } label: {
                        Label(L("action.agent"), systemImage: "cpu")
                    }
                    Divider()
                    Button { vm.openPollEditor() } label: {
                        Label(L("poll.start"), systemImage: "checklist")
                    }
                    Button { vm.viewCurrentPoll() } label: {
                        Label(L("poll.view"), systemImage: "list.bullet")
                    }
                    Button(role: .destructive) { vm.closeCurrentPoll() } label: {
                        Label(L("poll.close"), systemImage: "xmark.circle")
                    }
                    Divider()
                    Button { vm.openLibrary() } label: {
                        Label(L("action.library"), systemImage: "books.vertical.fill")
                    }
                    Button { vm.openNews() } label: {
                        Label(L("action.news"), systemImage: "newspaper.fill")
                    }
                    Button { vm.startMusic() } label: {
                        Label(L("action.music"), systemImage: "music.note")
                    }
                    Button { vm.openHelp() } label: {
                        Label(L("action.help"), systemImage: "questionmark.circle.fill")
                    }
                } label: {
                    Label("更多功能", systemImage: "ellipsis.circle")
                }
                .help("访客/代理/投票/书库/新闻/音乐")

                Button { vm.clearScreen() } label: {
                    Label(L("action.clear"), systemImage: "trash")
                }
                .help("清空消息 (⌘L)")
            }
        }
    }

    private var chatScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(vm.entries) { entry in
                        entryRow(entry)
                            .id(entry.id)
                    }
                }
                .padding(14)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: vm.entries.count) { _, _ in
                if let last = vm.entries.last?.id {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: MacChatEntry) -> some View {
        switch entry {
        case .bubble(_, let mine, let room, let sender, let body, let time):
            HStack {
                if mine { Spacer(minLength: 80) }
                VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(sender)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(mine ? Color.accentColor : Color.primary)
                        if let room, room != vm.currentRoom {
                            Text("#\(room)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(time)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(body)
                        .font(.system(size: vm.chatFont))
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            mine ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                }
                if !mine { Spacer(minLength: 80) }
            }

        case .pm(_, let from, let body, let time):
            HStack(alignment: .top, spacing: 8) {
                Text("[\(from)]")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.purple)
                Text(body)
                    .font(.system(size: vm.chatFont))
                    .textSelection(.enabled)
                Spacer()
                Text(time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

        case .system(_, let text):
            Text(text)
                .font(.system(size: max(11, vm.chatFont - 1.5), design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .board(_, let text):
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

        case .media(let media):
            mediaRow(media)
        }
    }

    private func mediaRow(_ media: DownloadedMedia) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sender = media.sender, !sender.isEmpty {
                Text("\(sender) 发送了\(MediaMime.kindLabel(mime: media.mime, name: media.name))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if media.isImage, let img = NSImage(contentsOf: media.url) {
                Button {
                    vm.previewImageMedia = media
                } label: {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 320, maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                Image(systemName: media.isImage ? "photo" : "doc.fill")
                    .foregroundStyle(Color.accentColor)
                Text(media.name)
                    .font(.callout)
                    .lineLimit(1)
                Button("打开") {
                    NSWorkspace.shared.open(media.url)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([media.url])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button("当前房间 #\(vm.currentRoom)") {
                    vm.sendTarget = .currentRoom(vm.currentRoom)
                }
                if !vm.onlineUsers.isEmpty {
                    Divider()
                    ForEach(vm.onlineUsers, id: \.self) { u in
                        Button("私聊 \(u)") {
                            vm.sendTarget = .user(u)
                        }
                    }
                }
            } label: {
                Text(targetChipText)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            TextField("输入消息或 /命令（回车发送）…", text: Binding(
                get: { vm.draft },
                set: { vm.updateDraft($0) }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: vm.chatFont))
            .focused($inputFocused)
            .onSubmit {
                vm.sendDraft()
            }

            Button {
                vm.pickAndUploadFile()
            } label: {
                Image(systemName: "paperclip")
            }
            .buttonStyle(.bordered)
            .help("发送文件")

            Button("发送") {
                vm.sendDraft()
            }
            .buttonStyle(.borderedProminent)
            .disabled(!vm.connected || vm.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var targetChipText: String {
        switch vm.sendTarget {
        case .currentRoom(let r): return "#\(r)"
        case .namedRoom(let r): return "#\(r)"
        case .user(let u): return "@\(u)"
        }
    }
}

// MARK: - Sheets

private struct ConnectionSheet: View {
    @ObservedObject var vm: MacChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接到 SSHChat 服务器")
                .font(.title3.weight(.semibold))

            Form {
                TextField("服务器地址", text: $vm.sshHost)
                TextField("SSH 端口", text: $vm.sshPort)
                TextField("用户名", text: $vm.username)

                Picker("认证方式", selection: $vm.usePasswordAuth) {
                    Text("Ed25519 密钥（免密）").tag(false)
                    Text("SSH 密码").tag(true)
                }
                .pickerStyle(.segmented)

                if vm.usePasswordAuth {
                    SecureField("SSH 密码", text: $vm.password)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(vm.keys.publicOpenSshLine)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        HStack {
                            Button("复制公钥") { vm.copyPublicKey() }
                            Button("导入备份密钥…") { vm.importIdentityBackup() }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(vm.busy ? "连接中…" : "连接") {
                    vm.connect()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(vm.busy)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct PadEditorSheet: View {
    @ObservedObject var vm: MacChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("房间共享便签 (#\(vm.currentRoom))")
                .font(.title3.weight(.semibold))
            TextEditor(text: $vm.padEditorText)
                .font(.system(size: 13, design: .monospaced))
                .frame(minHeight: 260)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Button("清空", role: .destructive) { vm.clearPad() }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { vm.savePadEditor() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 380)
    }
}

private struct GuestInviteSheet: View {
    @ObservedObject var vm: MacChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("生成临时访客链接 (/guest)")
                .font(.title3.weight(.semibold))
            HStack(spacing: 8) {
                ForEach([5, 15, 30, 60], id: \.self) { m in
                    Button("\(m) 分钟") { vm.sendGuestInvite(minutes: m) }
                        .buttonStyle(.bordered)
                }
            }
            HStack {
                TextField("自定义分钟数", text: $vm.guestMinutesDraft)
                    .textFieldStyle(.roundedBorder)
                Button("生成") {
                    let m = Int(vm.guestMinutesDraft.trimmingCharacters(in: .whitespaces)) ?? 15
                    vm.sendGuestInvite(minutes: m)
                }
                .buttonStyle(.borderedProminent)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct AgentInviteSheet: View {
    @ObservedObject var vm: MacChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("生成 AI 代理链接 (/agent)")
                .font(.title3.weight(.semibold))
            Form {
                SecureField("访问密码", text: $vm.agentPasswordDraft)
                TextField("有效分钟数（如 15）", text: $vm.agentMinutesDraft)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("生成") { vm.sendAgentInvite() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private struct PollEditorSheet: View {
    @ObservedObject var vm: MacChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("发起投票 (/poll new)")
                .font(.title3.weight(.semibold))
            Form {
                Section("问题") {
                    TextField("例如：今晚吃什么？", text: $vm.pollQuestion)
                }
                Section("选项（至少 2 个）") {
                    ForEach($vm.pollOptions) { $opt in
                        HStack {
                            TextField("选项内容", text: $opt.text)
                            if vm.pollOptions.count > 2 {
                                Button {
                                    vm.removePollOption(id: opt.id)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if vm.pollOptions.count < 8 {
                        Button("添加选项") { vm.addPollOption() }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("发起") { vm.submitPoll() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, height: 420)
    }
}

private struct ImageLightboxView: View {
    let media: DownloadedMedia
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(media.name).font(.headline)
                Spacer()
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([media.url])
                }
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if let img = NSImage(contentsOf: media.url) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 900, maxHeight: 680)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 420)
    }
}
