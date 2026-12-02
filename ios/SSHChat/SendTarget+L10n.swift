import Foundation

extension SendTarget {
    /// Bilingual label for the main iOS app send-to control.
    var localizedLabel: String {
        switch self {
        case .currentRoom(let room):
            return L("send_to.current_room", ["room": room])
        case .user(let nick):
            return L("send_to.pm", ["nick": nick])
        case .namedRoom(let room):
            return L("send_to.named_room", ["room": room])
        }
    }
}
