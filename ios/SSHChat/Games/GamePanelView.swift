import SwiftUI
import Combine

/// 折叠式游戏 UI：解析 [*] 文本 → 棋盘/手牌 → 点击发 /game move。
@MainActor
final class GameBoardModel: ObservableObject {
    @Published var visible = false
    @Published var maximized = false
    @Published var snapshot: GameSnapshot?
    @Published var selected: (Int, Int)?
    @Published var highlights: Set<String> = []
    @Published var statusText = L("game.empty_short")
    @Published var msgText = ""
    @Published var selectedHand: String?
    @Published var selectedTarget: String?
    @Published var battleshipOrientH = true
    @Published var toast: String?
    @Published var undoAskMessage: String?
    @Published var undoAskPresented = false
    @Published var resultText = ""

    struct PendingChessPromotion {
        let fromSq: String
        let toSq: String
        let isWhite: Bool
    }
    @Published var pendingPromotion: PendingChessPromotion?

    var myName = ""
    var onSend: ((String) -> Void)?
    private var undoAskShowing = false

    private var buffer: [String] = []
    private var optimisticBase: GameSnapshot?
    /// True after a fresh board header arrives while a local move is waiting for the server.
    private var optimisticSawBoard = false
    private var pendingStone: (Int, Int)?
    private var battleshipShipIdx = 0
    private var junqiPieceIdx = 0

    private let battleshipShips: [(String, Int)] = [
        ("carrier", 5), ("battleship", 4), ("cruiser", 3), ("submarine", 3), ("destroyer", 2),
    ]
    private let junqiPieces = [
        "flag", "commander", "army", "division", "division",
        "brigade", "brigade", "regiment", "regiment",
        "battalion", "battalion", "company", "company", "company",
        "platoon", "platoon", "platoon", "engineer", "engineer", "engineer",
        "mine", "mine", "mine", "bomb", "bomb",
    ]

    func setVisible(_ show: Bool) {
        visible = show
        if !show { maximized = false }
        if show {
            send("/game show")
        }
    }

    func toggleMaximized() {
        maximized.toggle()
    }

    func toggle() {
        setVisible(!visible)
    }

    func clear() {
        buffer.removeAll()
        snapshot = nil
        selected = nil
        pendingStone = nil
        selectedHand = nil
        selectedTarget = nil
        highlights.removeAll()
        maximized = false
        statusText = L("game.empty_short")
        msgText = ""
        undoAskShowing = false
        undoAskPresented = false
        undoAskMessage = nil
        resultText = ""
        pendingPromotion = nil
        optimisticBase = nil
        optimisticSawBoard = false
    }

    func feedLine(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        // /game end removes the room game; show lobby so a new game can be started.
        if t.contains("结束了本房的对局") {
            clear()
            statusText = t
            return
        }
        maybeUndoAsk(t)
        if Self.isResultLine(t) { resultText = t }
        if let head = GameParser.detectHeader(t), !head.1.lowercased().contains("ended"), !head.1.contains("结束") {
            resultText = ""
        }
        if buffer.count >= 240 {
            buffer.removeFirst(min(40, buffer.count))
        }
        buffer.append(t)
        if optimisticBase != nil, BoardMove.rejected(t) {
            rollbackOptimistic()
            return
        }
        if optimisticBase != nil, GameParser.detectHeader(t) != nil {
            optimisticSawBoard = true
        }
        guard let parsed = GameParser.parseLatest(lines: buffer, myName: myName) else { return }
        // Keep the local move until the server sends a new board. An unchanged
        // re-dump means the move was rejected, even if the refusal text was missed.
        if optimisticBase != nil {
            if !optimisticSawBoard { return }
            optimisticBase = nil
            optimisticSawBoard = false
        }
        snapshot = parsed
        if parsed.isEnded, resultText.isEmpty,
           let hit = (parsed.messages + parsed.info + parsed.hints).first(where: { Self.isResultLine($0) }) {
            resultText = hit
        }
        if visible {
            refreshSelection()
            updateStatus(parsed)
        } else if GameParser.detectHeader(t) != nil {
            statusText = L("game.board_title", ["name": parsed.kind.title])
        }
    }

    private func maybeUndoAsk(_ t: String) {
        let selfAsk = t.range(of: #"已向 .+ 发起悔棋|Undo request sent|你已发起悔棋|You requested undo"#, options: [.regularExpression, .caseInsensitive]) != nil
        let done = t.range(of: #"同意悔棋|拒绝了?.+悔棋|取消了悔棋|accepted undo|rejected .+undo|cancelled the undo|悔棋成功"#, options: [.regularExpression, .caseInsensitive]) != nil
        let ask = t.range(of: #"请求悔棋|requests undo"#, options: [.regularExpression, .caseInsensitive]) != nil
        if done || selfAsk {
            undoAskShowing = false
            undoAskPresented = false
            undoAskMessage = nil
            return
        }
        guard ask, !selfAsk, !undoAskShowing else { return }
        undoAskShowing = true
        undoAskMessage = t
        undoAskPresented = true
        if !visible { setVisible(true) }
    }

    func respondUndo(accept: Bool) {
        undoAskShowing = false
        undoAskPresented = false
        undoAskMessage = nil
        send(accept ? "/game undo accept" : "/game undo reject")
        if accept {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.send("/game show")
            }
        }
    }

    static func supportsUndo(_ kind: GameKind) -> Bool {
        switch kind {
        case .xiangqi, .chess, .go, .gomoku, .doushou: return true
        default: return false
        }
    }

    private func refreshSelection() {
        selected = nil
        pendingStone = nil
        highlights.removeAll()
        if let s = snapshot, s.kind == .reversi, let b = s.board {
            for r in 0..<b.rows {
                for c in 0..<b.cols where b.at(r, c).isEmpty {
                    highlights.insert("\(r),\(c)")
                }
            }
        }
        updateStatus(snapshot)
    }

    private func updateStatus(_ s: GameSnapshot?) {
        guard let s else {
            statusText = L("game.empty")
            msgText = ""
            return
        }
        statusText = buildStatus(s)
        msgText = s.messages.joined(separator: " · ").ifEmpty {
            s.info.joined(separator: " · ").ifEmpty { s.hints.joined(separator: " · ") }
        }
    }

    private func buildStatus(_ s: GameSnapshot) -> String {
        if s.isEnded {
            var parts: [String] = [L("game.ended_title", ["name": s.kind.title])]
            let result = resultText.isEmpty
                ? (s.messages.first ?? s.info.first ?? s.hints.first ?? "")
                : resultText
            if !result.isEmpty {
                parts.append(result)
            }
            parts.append(L("game.new_below"))
            return parts.joined(separator: "  ·  ")
        }
        var parts: [String] = [L("game.kind_state", ["name": s.kind.title, "state": s.state])]
        let seats = s.players.map { "\(sideLabel($0.key))\($0.value)" }.joined(separator: "  ")
        if !seats.isEmpty { parts.append(seats) }
        if let n = s.turnName { parts.append(L("game.turn", ["name": n])) }
        else if let side = s.turnSide {
            parts.append(L("game.turn", ["name": String(sideLabel(side).dropLast())]))
        }
        if let pot = s.fields["pot"] { parts.append(L("game.pot", ["n": pot])) }
        if let stage = s.fields["stage"] { parts.append(stage) }
        if let role = s.fields["role"] { parts.append(L("game.role", ["name": role])) }
        if let round = s.fields["round"] { parts.append(L("game.round", ["n": round])) }
        return parts.joined(separator: "  ·  ")
    }

    private func sideLabel(_ side: String) -> String {
        switch side {
        case "red": return L("game.red")
        case "black": return L("game.black")
        case "white": return L("game.white")
        case "blue": return L("game.blue")
        case "p1": return "P1:"
        case "p2": return "P2:"
        default: return "\(side):"
        }
    }

    func boardStyle(for kind: GameKind) -> BoardStyle {
        switch kind {
        case .xiangqi: return .xiangqi
        case .chess: return .chess
        case .go, .gomoku, .reversi: return .stones
        case .junqi: return .junqi
        case .battleship: return .ship
        case .doushou: return .doushou
        default: return .grid
        }
    }

    // MARK: - taps

    func onBoardTap(r: Int, c: Int, primary: Bool) {
        guard let s = snapshot else { return }
        if s.isEnded {
            toast = L("game.ended_toast")
            return
        }
        if !myTurn(s) {
            toast = L("game.not_your_turn")
            return
        }
        switch s.kind {
        case .go, .gomoku, .reversi: tapStone(s, r, c)
        case .chess: tapChess(s, r, c)
        case .xiangqi, .doushou, .junqi, .darkchess: tapMovePiece(s, r, c)
        case .battleship: tapBattleship(s, r, c, primary: primary)
        default: break
        }
    }

    private func tapStone(_ s: GameSnapshot, _ r: Int, _ c: Int) {
        guard let b = s.board else { return }
        if !b.at(r, c).isEmpty && s.kind != .reversi {
            toast = L("game.occupied")
            return
        }
        let srv = displayToServer(s, r, c)
        pendingStone = nil
        selected = nil
        sendMove("\(srv.0) \(srv.1)")
    }

    private func tapChess(_ s: GameSnapshot, _ r: Int, _ c: Int) {
        guard let b = s.board else { return }
        let files = b.colLabels.isEmpty ? ["a", "b", "c", "d", "e", "f", "g", "h"] : b.colLabels
        let ranks = b.rowLabels.isEmpty ? Array((1...8).reversed()) : b.rowLabels
        guard r < ranks.count, c < files.count else { return }
        let sq = "\(files[c])\(ranks[r])"
        let tok = b.at(r, c)
        if let from = selected {
            if from.0 == r && from.1 == c {
                selected = nil
                return
            }
            if sameSidePiece(s, b.at(from.0, from.1), tok) {
                selected = (r, c)
                return
            }
            let fromSq = "\(files[from.1])\(ranks[from.0])"
            let piece = b.at(from.0, from.1)
            let fromRank = ranks[from.0]
            let toRank = ranks[r]
            selected = nil
            let isWhitePromo = piece == "♙" && fromRank == 7 && toRank == 8 && abs(from.1 - c) <= 1
            let isBlackPromo = piece == "♟" && fromRank == 2 && toRank == 1 && abs(from.1 - c) <= 1
            if isWhitePromo || isBlackPromo {
                pendingPromotion = PendingChessPromotion(fromSq: fromSq, toSq: sq, isWhite: isWhitePromo)
            } else {
                sendMove("\(fromSq)\(sq)")
            }
        } else {
            guard canSelectPiece(s, tok) else { return }
            selected = (r, c)
        }
    }

    func choosePromotion(_ code: String) {
        guard let promo = pendingPromotion else { return }
        pendingPromotion = nil
        sendMove("\(promo.fromSq)\(promo.toSq)\(code)")
    }

    private func tapMovePiece(_ s: GameSnapshot, _ r: Int, _ c: Int) {
        guard let b = s.board else { return }
        let srv = displayToServer(s, r, c)
        if s.kind == .darkchess {
            let tok = b.at(r, c)
            if selected == nil {
                if tok == "?" {
                    sendMove("flip \(srv.0) \(srv.1)")
                    return
                }
                guard canSelectPiece(s, tok) else { return }
                selected = (r, c)
                return
            }
            let fr = selected!.0, fc = selected!.1
            if fr == r && fc == c {
                selected = nil
                return
            }
            if sameSidePiece(s, b.at(fr, fc), tok) {
                selected = (r, c)
                return
            }
            let fromSrv = displayToServer(s, fr, fc)
            selected = nil
            sendMove("move \(fromSrv.0) \(fromSrv.1) \(srv.0) \(srv.1)")
            return
        }
        if s.isSetup && s.kind == .junqi {
            guard junqiPieceIdx < junqiPieces.count else { return }
            sendMove("setup \(junqiPieces[junqiPieceIdx]) \(srv.0) \(srv.1)")
            junqiPieceIdx = min(junqiPieceIdx + 1, junqiPieces.count - 1)
            return
        }
        if selected == nil {
            guard canSelectPiece(s, b.at(r, c)) else { return }
            selected = (r, c)
        } else {
            let fr = selected!.0, fc = selected!.1
            if fr == r && fc == c {
                selected = nil
                return
            }
            if sameSidePiece(s, b.at(fr, fc), b.at(r, c)) {
                selected = (r, c)
                return
            }
            let fromSrv = displayToServer(s, fr, fc)
            selected = nil
            switch s.kind {
            case .xiangqi:
                sendMove("coord \(fromSrv.0) \(fromSrv.1) \(srv.0) \(srv.1)")
            case .junqi:
                sendMove("move \(fromSrv.0) \(fromSrv.1) \(srv.0) \(srv.1)")
            default:
                sendMove("\(fromSrv.0) \(fromSrv.1) \(srv.0) \(srv.1)")
            }
        }
    }

    static func isResultLine(_ line: String) -> Bool {
        line.range(
            of: #"对局结束|获胜|认负|认输|和棋|wins?\b|resign|game over|\bdraw\b|离开 —"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private func myTurn(_ s: GameSnapshot) -> Bool {
        guard s.isPlaying, let turn = s.turnName, !turn.isEmpty, !myName.isEmpty else { return true }
        return samePlayer(turn, myName)
    }

    private func samePlayer(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let cut = CharacterSet(charactersIn: " (（")
        let aa = a.components(separatedBy: cut).first ?? a
        let bb = b.components(separatedBy: cut).first ?? b
        return !aa.isEmpty && aa == bb
    }

    private func mySide(_ s: GameSnapshot) -> String? {
        guard !myName.isEmpty else { return nil }
        if s.kind == .darkchess {
            if samePlayer(s.players["p1"] ?? "", myName), let side = s.players["p1side"], !side.isEmpty { return side }
            if samePlayer(s.players["p2"] ?? "", myName), let side = s.players["p2side"], !side.isEmpty { return side }
        }
        for side in ["red", "black", "white", "blue"] {
            if samePlayer(s.players[side] ?? "", myName) { return side }
        }
        if let turnName = s.turnName, samePlayer(turnName, myName) { return s.turnSide }
        if s.flipped {
            switch s.kind {
            case .chess: return "black"
            case .xiangqi, .doushou: return "black"
            default: break
            }
        }
        return nil
    }

    private func pieceCamp(_ s: GameSnapshot, _ tok: String) -> String? {
        guard !tok.isEmpty, tok != "?" else { return nil }
        if s.kind == .chess {
            if "♔♕♖♗♘♙".contains(tok) { return "white" }
            if "♚♛♜♝♞♟".contains(tok) { return "black" }
            return nil
        }
        if tok.hasPrefix("r") { return "r" }
        if tok.hasPrefix("b") { return "b" }
        return nil
    }

    private func canSelectPiece(_ s: GameSnapshot, _ tok: String) -> Bool {
        guard let camp = pieceCamp(s, tok) else { return false }
        guard let side = mySide(s) else { return true }
        switch side {
        case "white": return camp == "white"
        case "red": return camp == "r"
        case "black": return camp == "black" || camp == "b"
        case "blue": return camp == "b"
        default: return false
        }
    }

    private func sameSidePiece(_ s: GameSnapshot, _ a: String, _ b: String) -> Bool {
        guard let left = pieceCamp(s, a), let right = pieceCamp(s, b) else { return false }
        return left == right
    }

    private func tapBattleship(_ s: GameSnapshot, _ r: Int, _ c: Int, primary: Bool) {
        let row = r + 1, col = c + 1
        if s.isSetup {
            guard primary else { toast = L("game.place_own"); return }
            guard battleshipShipIdx < battleshipShips.count else {
                toast = L("game.ships_ready")
                return
            }
            let ship = battleshipShips[battleshipShipIdx].0
            let ori = battleshipOrientH ? "h" : "v"
            sendMove("place \(ship) \(row) \(col) \(ori)")
            battleshipShipIdx = min(battleshipShipIdx + 1, battleshipShips.count)
            return
        }
        if s.isPlaying {
            guard !primary else { toast = L("game.fire_enemy_short"); return }
            sendMove("fire \(row) \(col)")
        }
    }

    private func displayToServer(_ s: GameSnapshot, _ r: Int, _ c: Int) -> (Int, Int) {
        guard let b = s.board else { return (r + 1, c + 1) }
        if s.kind == .xiangqi {
            let rr = s.flipped ? b.rows - r : r + 1
            let cc = s.flipped ? b.cols - c : c + 1
            return (rr, cc)
        }
        let row = (r < b.rowLabels.count) ? b.rowLabels[r] : r + 1
        let col: Int = {
            if c < b.colLabels.count { return Int(b.colLabels[c]) ?? (c + 1) }
            return c + 1
        }()
        return (row, col)
    }

    // MARK: - actions

    func sendMove(_ payload: String) {
        if let s = snapshot, !myTurn(s) {
            toast = L("game.not_your_turn")
            return
        }
        #if os(macOS)
        if optimisticBase != nil { return }
        if let snap = snapshot, let next = BoardMove.apply(snap, payload: payload, myName: myName) {
            optimisticBase = snap
            optimisticSawBoard = false
            snapshot = next
            refreshSelection()
            updateStatus(next)
        }
        #endif
        send("/game move \(payload)")
    }

    func rollbackOptimisticSend() {
        rollbackOptimistic()
    }

    private func rollbackOptimistic() {
        guard let base = optimisticBase else { return }
        optimisticBase = nil
        optimisticSawBoard = false
        snapshot = base
        refreshSelection()
        updateStatus(base)
    }
    func send(_ cmd: String) { onSend?(cmd) }

    func autoPlaceBattleship() {
        ["place carrier 1 1 h", "place battleship 3 1 h", "place cruiser 5 1 h",
         "place submarine 7 1 h", "place destroyer 9 1 h"].forEach { sendMove($0) }
        battleshipShipIdx = battleshipShips.count
        toast = L("game.placed_ready")
    }

    func autoSetupJunqi() {
        let pieces = [
            "commander", "flag", "army", "division", "division",
            "bomb", "bomb", "brigade", "brigade", "regiment",
            "regiment", "battalion", "battalion", "company", "company",
            "mine", "mine", "mine", "company", "platoon",
            "platoon", "platoon", "engineer", "engineer", "engineer",
        ]
        var i = 0
        for row in 1...5 {
            for col in 1...5 {
                guard i < pieces.count else { return }
                sendMove("setup \(pieces[i]) \(row) \(col)")
                i += 1
            }
        }
        toast = L("game.deployed")
    }

    func afterSgs() {
        selectedHand = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.send("/game show")
        }
    }

    func afterWolf() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.send("/game show")
        }
    }
}

private extension String {
    func ifEmpty(_ alt: () -> String) -> String { isEmpty ? alt() : self }
}

// MARK: - View

struct GamePanelView: View {
    @ObservedObject var model: GameBoardModel
    var fullscreen: Bool = false
    var fillHeight: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var confirmResign = false
    @State private var confirmEnd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.snapshot.map { L("game.kind_state", ["name": $0.kind.title, "state": $0.state]) } ?? L("game.board"))
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Color(red: 0.106, green: 0.369, blue: 0.125))
                Spacer()
                Button(fullscreen ? L("common.restore") : L("common.maximize")) {
                    if fullscreen {
                        model.maximized = false
                        #if !os(macOS)
                        dismiss()
                        #endif
                    } else {
                        model.maximized = true
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Color(red: 0.106, green: 0.369, blue: 0.125))
                .frame(minWidth: 56, minHeight: 44)
                .contentShape(Rectangle())
                if !fullscreen {
                    Button(L("game.collapse")) { model.setVisible(false) }
                        .font(.caption)
                        .foregroundColor(Color(red: 0.106, green: 0.369, blue: 0.125))
                }
            }
            Text(model.statusText)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(2)
            if model.snapshot?.isEnded == true {
                Text(model.resultText.isEmpty ? L("game.ended") : model.resultText)
                    .font(.headline)
                    .foregroundColor(Color(red: 0.45, green: 0.16, blue: 0.05))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(red: 1, green: 0.95, blue: 0.80))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            if let s = model.snapshot {
                content(s)
            } else {
                lobbyActions
            }
            if !model.msgText.isEmpty {
                Text(model.msgText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(fullscreen ? 12 : 8)
        .frame(maxWidth: .infinity, maxHeight: (fullscreen || fillHeight) ? .infinity : nil, alignment: .top)
        .background(fullscreen ? Color.white : Color(white: 0.98))
        .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 10))
        .overlay(
            RoundedRectangle(cornerRadius: fullscreen ? 0 : 10)
                .stroke(fullscreen ? Color.clear : Color(white: 0.9), lineWidth: 1)
        )
        .alert(L("game.confirm_resign_title"), isPresented: $confirmResign) {
            Button(L("game.resign"), role: .destructive) { model.send("/game resign") }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("game.confirm_resign_msg"))
        }
        .alert(L("game.confirm_end_title"), isPresented: $confirmEnd) {
            Button(L("game.end"), role: .destructive) { model.send("/game end") }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("game.confirm_end_msg"))
        }
        .confirmationDialog(
            L("game.promote_title"),
            isPresented: Binding(
                get: { model.pendingPromotion != nil },
                set: { if !$0 { model.pendingPromotion = nil } }
            ),
            titleVisibility: .visible
        ) {
            let isWhite = model.pendingPromotion?.isWhite ?? true
            Button("\(isWhite ? "♕" : "♛") \(L("game.promote_queen"))") { model.choosePromotion("q") }
            Button("\(isWhite ? "♖" : "♜") \(L("game.promote_rook"))") { model.choosePromotion("r") }
            Button("\(isWhite ? "♗" : "♝") \(L("game.promote_bishop"))") { model.choosePromotion("b") }
            Button("\(isWhite ? "♘" : "♞") \(L("game.promote_knight"))") { model.choosePromotion("n") }
            Button(L("common.cancel"), role: .cancel) { model.pendingPromotion = nil }
        }
    }

    @ViewBuilder
    private func content(_ s: GameSnapshot) -> some View {
        switch s.kind {
        case .xiangqi, .chess, .go, .gomoku, .doushou, .junqi, .darkchess, .reversi, .battleship:
            boardGame(s)
        case .holdem, .zjh:
            poker(s)
        case .niutou:
            niutou(s)
        case .mahjong:
            mahjong(s)
        case .sanguo:
            sanguo(s)
        case .werewolf:
            werewolf(s)
        }
    }

    // MARK: board

    private func boardGame(_ s: GameSnapshot) -> some View {
        let big = fullscreen || fillHeight
        return VStack(alignment: .leading, spacing: 6) {
            if model.undoAskPresented {
                undoAskBar
            }
            BoardCanvasView(
                board: s.board,
                style: model.boardStyle(for: s.kind),
                selected: model.selected,
                highlights: model.highlights,
                expanded: big,
                squares: s.kind == .reversi,
                onTap: { r, c in model.onBoardTap(r: r, c: c, primary: true) }
            )
            .frame(maxWidth: .infinity, maxHeight: big ? .infinity : 280)
            .layoutPriority(1)
            if s.kind == .battleship, let b2 = s.board2 {
                Text(s.isSetup ? L("game.enemy_place_phase") : L("game.enemy_fire"))
                    .font(.caption2).foregroundColor(.secondary)
                BoardCanvasView(
                    board: b2,
                    style: .ship,
                    selected: nil,
                    highlights: [],
                    expanded: big,
                    onTap: { r, c in model.onBoardTap(r: r, c: c, primary: false) }
                )
                .frame(maxWidth: .infinity, maxHeight: big ? 160 : 160)
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.join")) { model.send("/game join") }
                }
                if s.isSetup && s.kind == .battleship {
                    chip(model.battleshipOrientH ? L("game.orient_h") : L("game.orient_v")) {
                        model.battleshipOrientH.toggle()
                    }
                    chip(L("game.auto_place")) { model.autoPlaceBattleship() }
                    chip(L("game.ready")) { model.sendMove("ready") }
                }
                if s.isSetup && s.kind == .junqi {
                    chip(L("game.auto_deploy")) { model.autoSetupJunqi() }
                    chip(L("game.ready")) { model.sendMove("ready") }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: big ? .infinity : nil, alignment: .top)
    }

    private var undoAskBar: some View {
        HStack(spacing: 8) {
            Text(model.undoAskMessage ?? L("game.undo_ask_msg"))
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(L("game.undo_accept")) { model.respondUndo(accept: true) }
                .font(.caption.weight(.semibold))
            Button(L("game.undo_reject")) { model.respondUndo(accept: false) }
                .font(.caption.weight(.semibold))
                .foregroundColor(.red)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(red: 1, green: 0.973, blue: 0.882))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: poker

    private func poker(_ s: GameSnapshot) -> some View {
        let concealed = s.fields["concealed"] == "1"
        return VStack(alignment: .leading, spacing: 6) {
            if !s.seats.isEmpty { seatBar(s.seats) }
            if !s.community.isEmpty {
                Text(L("game.community")).font(.caption2)
                pokerCardRow(s.community)
            }
            Text(concealed ? L("game.hand_hidden") : L("game.hand")).font(.caption.weight(.semibold))
            if concealed {
                pokerBackRow(count: 3)
            } else if !s.hand.isEmpty {
                pokerCardRow(s.hand)
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.start")) { model.sendMove("start") }
                    chip(L("game.join")) { model.send("/game join") }
                }
                if s.isPlaying {
                    if s.kind == .zjh {
                        chip(L("game.look")) { model.sendMove("look") }
                        chip(L("game.follow")) { model.sendMove("follow") }
                        chip(L("game.raise")) { model.sendMove("raise") }
                        chip(L("game.compare")) {
                            if let t = model.selectedTarget { model.sendMove("compare \(t)") }
                            else { model.toast = L("game.pick_target_first") }
                        }
                    } else {
                        chip(L("game.check_pass")) { model.sendMove("check") }
                        chip(L("game.follow")) { model.sendMove("call") }
                        chip(L("game.raise")) { model.sendMove("raise") }
                        chip(L("game.all_in")) { model.sendMove("allin") }
                    }
                    chip(L("game.fold")) { model.sendMove("fold") }
                }
            }
        }
    }

    private func pokerCardRow(_ cards: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, c in
                    let red = c.contains("红") || c.contains("方") || c.contains("♥") || c.contains("♦")
                    Text(c)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(red ? Color(red: 0.78, green: 0.16, blue: 0.16) : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                        .background(Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.45), lineWidth: 1))
                        .cornerRadius(6)
                        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                }
            }
        }
    }

    private func pokerBackRow(count: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { _ in
                Text("🂠")
                    .font(.system(size: 18))
                    .foregroundColor(Color(red: 0.91, green: 0.92, blue: 0.96))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(Color(red: 0.10, green: 0.14, blue: 0.49))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(red: 0.22, green: 0.29, blue: 0.67), lineWidth: 1))
                    .cornerRadius(6)
            }
        }
    }

    private func niutou(_ s: GameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.seats.isEmpty { seatBar(s.seats) }
            if !s.hand.isEmpty {
                Text(L("game.hand")).font(.caption.weight(.semibold))
                cardRow(s.hand, selectable: true)
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.start")) { model.sendMove("start") }
                    chip(L("game.join")) { model.send("/game join") }
                }
                if s.isPlaying {
                    chip(L("game.play")) {
                        if let h = model.selectedHand { model.sendMove("pick \(h)"); model.selectedHand = nil }
                        else { model.toast = L("game.pick_hand_first") }
                    }
                    ForEach(1...4, id: \.self) { row in
                        chip(L("game.pick_row", ["n": "\(row)"])) { model.sendMove("row \(row)") }
                    }
                }
            }
        }
    }

    // MARK: mahjong

    private func mahjong(_ s: GameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.seats.isEmpty { seatBar(s.seats) }
            if !s.community.isEmpty {
                Text(L("game.discard")).font(.caption2)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(s.community.suffix(8).enumerated()), id: \.offset) { _, t in
                            Text(t).font(.caption2.monospaced()).padding(4)
                                .background(Color.gray.opacity(0.15)).cornerRadius(4)
                        }
                    }
                }
            }
            if let melds = s.fields["melds"] {
                Text(L("game.meld", ["n": melds])).font(.caption2).foregroundColor(.secondary)
            }
            if !s.hand.isEmpty {
                Text(L("game.hand")).font(.caption.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(s.hand.enumerated()), id: \.offset) { _, t in
                            Button {
                                model.selectedHand = model.selectedHand == t ? nil : t
                            } label: {
                                Text(t)
                                    .font(.caption.weight(.bold).monospaced())
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                                    .background(model.selectedHand == t ? Color.green.opacity(0.25) : Color.white)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(
                                        model.selectedHand == t ? Color.green : Color.gray.opacity(0.35)))
                                    .cornerRadius(6)
                            }
                        }
                    }
                }
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.start")) { model.sendMove("start") }
                    chip(L("game.join")) { model.send("/game join") }
                }
                switch s.fields["canAct"] {
                case "turn":
                    chip(L("game.play")) {
                        if let h = model.selectedHand { model.sendMove("discard \(h)"); model.selectedHand = nil }
                        else { model.toast = L("game.pick_hand_first") }
                    }
                    chip(L("game.gang")) {
                        if let h = model.selectedHand { model.sendMove("gang \(h)") }
                        else { model.sendMove("gang") }
                    }
                    chip(L("game.hu")) { model.sendMove("hu") }
                case "claim":
                    chip(L("game.peng")) { model.sendMove("peng") }
                    chip(L("game.gang")) { model.sendMove("gang") }
                    chip(L("game.hu")) { model.sendMove("hu") }
                    chip(L("game.skip")) { model.sendMove("pass") }
                default: EmptyView()
                }
            }
        }
    }

    // MARK: sanguo

    private func sanguo(_ s: GameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.seats.isEmpty { seatBar(s.seats) }
            if !s.hints.isEmpty {
                Text(s.hints.joined(separator: "\n"))
                    .font(.caption2).foregroundColor(.secondary).lineLimit(4)
            }
            if !s.hand.isEmpty {
                Text(L("game.hand")).font(.caption.weight(.semibold))
                cardRow(s.hand, selectable: true)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Text(L("game.target")).font(.caption2)
                    ForEach(s.seats.filter { $0.name != model.myName && $0.alive }) { seat in
                        chip(seat.name, selected: model.selectedTarget == seat.name) {
                            model.selectedTarget = seat.name
                        }
                    }
                }
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.start")) { model.sendMove("开始"); model.send("/game show") }
                    chip(L("game.join")) { model.send("/game join") }
                }
                if s.isPlaying {
                    chip(L("game.kill")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        if let c = model.selectedHand { model.sendMove("杀 \(t) \(c)") }
                        else { model.sendMove("杀 \(t)") }
                        model.afterSgs()
                    }
                    chip(L("game.dodge")) { model.sendMove("闪"); model.afterSgs() }
                    chip(L("game.peach")) { model.sendMove("桃"); model.afterSgs() }
                    chip(L("game.duel")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        model.sendMove("决斗 \(t)"); model.afterSgs()
                    }
                    chip(L("game.skip")) { model.sendMove("过"); model.afterSgs() }
                    chip(L("game.generals")) { model.sendMove("武将") }
                }
            }
        }
    }

    // MARK: werewolf

    private func werewolf(_ s: GameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !s.seats.isEmpty { seatBar(s.seats) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(s.seats) { seat in
                        chip(seat.name, selected: model.selectedTarget == seat.name) {
                            model.selectedTarget = seat.name
                        }
                    }
                }
            }
            actionScroll {
                commonActions(s)
                if s.isWaiting {
                    chip(L("game.start")) { model.sendMove("start"); model.afterWolf() }
                    chip(L("game.join")) { model.send("/game join") }
                }
                switch s.state.lowercased() {
                case "night":
                    chip(L("game.knife")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        model.sendMove("kill \(t)"); model.afterWolf()
                    }
                    chip(L("game.check")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        model.sendMove("check \(t)"); model.afterWolf()
                    }
                    chip(L("game.save")) { model.sendMove("save"); model.afterWolf() }
                    chip(L("game.poison")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        model.sendMove("poison \(t)"); model.afterWolf()
                    }
                    chip(L("game.skip")) { model.sendMove("pass"); model.afterWolf() }
                case "day":
                    chip(L("game.vote")) {
                        guard let t = model.selectedTarget else { model.toast = L("game.pick_target_first"); return }
                        model.sendMove("vote \(t)"); model.afterWolf()
                    }
                default: EmptyView()
                }
            }
        }
    }

    // MARK: lobby

    private var newGameList: [(String, String)] {
        [
            "xiangqi", "chess", "go", "gomoku", "doushou", "junqi", "darkchess", "reversi",
            "battleship", "holdem", "zjh", "niutou", "mahjong", "sanguo", "werewolf",
        ].map { id in (id, L("game.chip.\(id)")) }
    }

    private var lobbyActions: some View {
        actionScroll {
            ForEach(newGameList, id: \.0) { id, label in
                chip(label) { model.send("/game new \(id)") }
            }
            chip(L("game.list")) { model.send("/game list") }
            chip(L("game.join")) { model.send("/game join") }
        }
    }

    // MARK: helpers

    @ViewBuilder
    private func commonActions(_ s: GameSnapshot) -> some View {
        chip(L("game.refresh")) { model.send("/game show") }
        chip(L("game.seats")) { model.send("/game seats") }
        if s.isPlaying {
            chip(L("game.resign")) { confirmResign = true }
            if GameBoardModel.supportsUndo(s.kind) {
                chip(L("game.undo")) {
                    model.send("/game undo")
                    model.toast = L("game.undo_sent")
                }
            }
        }
        if !s.isEnded { chip(L("game.end")) { confirmEnd = true } }
        if s.isEnded {
            ForEach(newGameList, id: \.0) { id, label in
                chip(label) { model.send("/game new \(id)") }
            }
        }
        if (s.kind == .go || s.kind == .reversi) && s.isPlaying {
            chip(L("game.pass")) { model.sendMove("pass") }
        }
    }

    private func seatBar(_ seats: [Seat]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(seats) { seat in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(seat.index).\(seat.name)")
                            .font(.caption2.weight(seat.active ? .bold : .regular))
                            .foregroundColor(seat.alive ? (seat.active ? .green : .primary) : .red)
                        if !seat.detail.isEmpty {
                            Text(seat.detail).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    .padding(4)
                    .background(seat.active ? Color.green.opacity(0.12) : Color.clear)
                    .cornerRadius(4)
                }
            }
        }
    }

    private func cardRow(_ cards: [String], selectable: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, c in
                    Button {
                        guard selectable else { return }
                        model.selectedHand = model.selectedHand == c ? nil : c
                    } label: {
                        Text(c)
                            .font(.caption.monospaced())
                            .padding(6)
                            .background(model.selectedHand == c ? Color.green.opacity(0.25) : Color.white)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.4)))
                            .cornerRadius(4)
                    }
                    .disabled(!selectable)
                }
            }
        }
    }

    private func actionScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content() }
        }
    }

    private func chip(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(selected ? .green : .primary)
    }
}

/// 真正全屏棋盘：盖住聊天；限制在安全区内，避免棋盘+按钮超出屏幕。
struct GamePanelFullscreenView: View {
    @ObservedObject var model: GameBoardModel

    var body: some View {
        GeometryReader { geo in
            GamePanelView(model: model, fullscreen: true)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .background(Color.white.ignoresSafeArea())
        .preferredColorScheme(.light)
    }
}
