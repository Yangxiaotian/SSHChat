import SwiftUI

struct SendTargetPickerView: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var roomDraft = ""
    @State private var showRoomPrompt = false
    @State private var userDraft = ""
    @State private var showUserPrompt = false

    var body: some View {
        let _ = model.localeVersion
        NavigationStack {
            List {
                Section(L("send_to.section_room")) {
                    Button {
                        model.setSendTarget(.currentRoom(SendTargetStore.loadCurrentRoom()))
                        dismiss()
                    } label: {
                        Text(L("send_to.current_room", ["room": SendTargetStore.loadCurrentRoom()]))
                    }
                    Button(L("send_to.pick_room")) { showRoomPrompt = true }
                    Button(L("send_to.pick_user_offline")) { showUserPrompt = true }
                }
                if !userChoices.isEmpty {
                    Section(L("send_to.section_pm")) {
                        ForEach(userChoices, id: \.self) { nick in
                            Button(L("send_to.pm", ["nick": nick])) {
                                model.setSendTarget(.user(nick))
                                dismiss()
                            }
                        }
                    }
                }
                Section {
                    Button(L("send_to.refresh_users")) {
                        model.refreshOnlineUsers()
                    }
                }
            }
            .navigationTitle(L("send_to.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.close")) { dismiss() }
                }
            }
            .alert(L("send_to.room_title"), isPresented: $showRoomPrompt) {
                TextField(L("send_to.room_hint"), text: $roomDraft)
                Button(L("common.ok")) {
                    let r = roomDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "#", with: "")
                    if !r.isEmpty {
                        model.setSendTarget(.namedRoom(r))
                        dismiss()
                    }
                }
                Button(L("common.cancel"), role: .cancel) {}
            }
            .alert(L("send_to.user_title"), isPresented: $showUserPrompt) {
                TextField(L("send_to.user_nick_hint"), text: $userDraft)
                Button(L("common.ok")) {
                    let n = userDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty {
                        model.setSendTarget(.user(n))
                        dismiss()
                    }
                }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(L("send_to.user_offline_msg"))
            }
        }
    }

    private var userChoices: [String] {
        let me = model.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var out: [String] = []
        func add(_ nick: String) {
            let n = nick.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, n.lowercased() != me else { return }
            let key = n.lowercased()
            guard seen.insert(key).inserted else { return }
            out.append(n)
        }
        model.onlineUsers.forEach { add($0) }
        SendTargetStore.loadRecentUsers().forEach { add($0) }
        return out
    }
}
