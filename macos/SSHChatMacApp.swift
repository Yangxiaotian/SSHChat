import AppKit
import SwiftUI

@main
struct SSHChatMacApp: App {
    @StateObject private var vm = MacChatViewModel()

    var body: some Scene {
        WindowGroup("SSHChat") {
            MacContentView(vm: vm)
                .frame(minWidth: 780, minHeight: 540)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("SSHChat") {
                if vm.connected {
                    Button(L("btn.disconnect")) {
                        vm.disconnect()
                    }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                } else {
                    Button(L("btn.connect")) {
                        vm.connect()
                    }
                    .keyboardShortcut("k", modifiers: [.command])
                }
                Divider()
                Button(vm.gamePanelVisible ? L("game.collapse") : L("game.board")) {
                    vm.toggleGamePanel()
                }
                .keyboardShortcut("g", modifiers: [.command])
                Button(L("btn.clear")) {
                    vm.clearScreen()
                }
                .keyboardShortcut("l", modifiers: [.command])
                Divider()
                Button("A+") {
                    vm.adjustFont(delta: 1)
                }
                .keyboardShortcut("+", modifiers: [.command])
                Button("A-") {
                    vm.adjustFont(delta: -1)
                }
                .keyboardShortcut("-", modifiers: [.command])
            }
        }
    }
}
