package chat.ssh.sshchat.games

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.AttributeSet
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import chat.ssh.sshchat.UiStrings
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

/**
 * 折叠式游戏 UI：解析 [*] 文本 → 棋盘/手牌 → 点击发 /game move。
 */
class GamePanel @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : LinearLayout(context, attrs) {

    var onSend: ((String) -> Unit)? = null
    var onMaximizeChanged: ((Boolean) -> Unit)? = null
    var myName: String = ""

    private val buffer = ArrayDeque<String>(256)
    private var snap: GameSnapshot? = null
    private var visible = false
    private var maximized = false

    private var fromCell: Pair<Int, Int>? = null
    private var pendingStone: Pair<Int, Int>? = null
    private var selectedHand: String? = null
    private var selectedTarget: String? = null
    private var battleshipOrientH = true
    private var battleshipShipIdx = 0
    private var junqiPieceIdx = 0
    private var undoAskShowing = false
    private var resultText = ""

    private val titleBar: TextView
    private val statusLine: TextView
    private val resultLine: TextView
    private val body: LinearLayout
    private val actions: LinearLayout
    private val boardView: BoardView
    private val board2View: BoardView
    private val board2Label: TextView
    private val handRow: LinearLayout
    private val seatArea: LinearLayout
    private val msgLine: TextView
    private val collapseBtn: TextView
    private val maximizeBtn: TextView
    private var boardLayoutParams: LayoutParams
    private var bodyLayoutParams: LayoutParams

    private val padL = dp(8)
    private val padT = dp(6)
    private val padR = dp(8)
    private val padB = dp(6)
    private var insetTop = 0
    private var insetBottom = 0

    private val battleshipShips = listOf(
        "carrier" to 5, "battleship" to 4, "cruiser" to 3, "submarine" to 3, "destroyer" to 2,
    )
    private val junqiPieces = listOf(
        "flag", "commander", "army", "division", "division",
        "brigade", "brigade", "regiment", "regiment",
        "battalion", "battalion", "company", "company", "company",
        "platoon", "platoon", "platoon", "engineer", "engineer", "engineer",
        "mine", "mine", "mine", "bomb", "bomb",
    )

    init {
        orientation = VERTICAL
        visibility = GONE
        setBackgroundColor(Color.parseColor("#FAFAFA"))
        applyChromePadding()

        val header = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(44)
        }
        titleBar = TextView(context).apply {
            text = UiStrings.t("game.board")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.parseColor("#1B5E20"))
            layoutParams = LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)
        }
        maximizeBtn = TextView(context).apply {
            text = UiStrings.t("common.maximize")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.parseColor("#1B5E20"))
            setPadding(dp(12), dp(10), dp(12), dp(10))
            minHeight = dp(44)
            // 全屏时顶部易被刘海/手势吃掉点击；加大命中区
            setOnClickListener { setMaximized(!maximized) }
        }
        collapseBtn = TextView(context).apply {
            text = UiStrings.t("game.collapse")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(Color.parseColor("#1B5E20"))
            setPadding(dp(8), dp(4), dp(8), dp(4))
            setOnClickListener { setPanelVisible(false) }
        }
        header.addView(titleBar)
        header.addView(maximizeBtn)
        header.addView(collapseBtn)
        addView(header)

        // 全屏沉浸时系统栏隐藏，需用 IgnoringVisibility 才能给「还原」留出刘海区。
        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            if (maximized) {
                val bars = insets.getInsetsIgnoringVisibility(
                    WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout(),
                )
                insetTop = bars.top
                insetBottom = bars.bottom
            } else {
                insetTop = 0
                insetBottom = 0
            }
            applyChromePadding()
            insets
        }

        statusLine = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(Color.parseColor("#616161"))
            setPadding(0, dp(2), 0, dp(4))
        }
        addView(statusLine)
        resultLine = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.parseColor("#7A2E00"))
            setBackgroundColor(Color.parseColor("#FFF3CD"))
            setPadding(dp(8), dp(8), dp(8), dp(8))
            visibility = GONE
        }
        addView(resultLine)

        body = LinearLayout(context).apply { orientation = VERTICAL }
        boardView = BoardView(context)
        boardLayoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT)
        boardView.layoutParams = boardLayoutParams
        board2Label = TextView(context).apply {
            text = UiStrings.t("game.enemy_sea")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(Color.parseColor("#757575"))
            visibility = GONE
        }
        board2View = BoardView(context).apply { visibility = GONE }
        seatArea = LinearLayout(context).apply { orientation = VERTICAL }
        handRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        msgLine = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(Color.parseColor("#757575"))
            setPadding(0, dp(2), 0, dp(2))
        }
        actions = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        body.addView(seatArea)
        body.addView(boardView)
        body.addView(board2Label)
        body.addView(board2View)
        body.addView(HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(handRow)
        })
        body.addView(msgLine)
        body.addView(HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(actions)
            setPadding(0, dp(4), 0, 0)
        })

        bodyLayoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT)
        body.layoutParams = bodyLayoutParams
        addView(body)

        boardView.onCellTap = { r, c -> onBoardTap(r, c, primary = true) }
        board2View.onCellTap = { r, c -> onBoardTap(r, c, primary = false) }
    }

    fun applyLocale() {
        collapseBtn.text = UiStrings.t("game.collapse")
        maximizeBtn.text = if (maximized) UiStrings.t("common.restore") else UiStrings.t("common.maximize")
        boardView.invalidate()
        board2View.invalidate()
        refresh()
    }

    fun setPanelVisible(show: Boolean) {
        visible = show
        visibility = if (show) VISIBLE else GONE
        if (!show && maximized) {
            setMaximized(false)
        }
        if (show) {
            send("/game show")
            refresh()
        }
    }

    fun isPanelVisible(): Boolean = visible
    fun isMaximized(): Boolean = maximized

    fun setMaximized(max: Boolean) {
        if (maximized == max) return
        maximized = max
        maximizeBtn.text = if (max) UiStrings.t("common.restore") else UiStrings.t("common.maximize")
        collapseBtn.visibility = if (max) GONE else VISIBLE
        // 全屏时尽量吃满可用高度；内嵌时仍限制比例以免挤爆聊天。
        boardView.maxHeightFraction = if (max) 1.0f else 0.48f
        board2View.maxHeightFraction = if (max) 0.45f else 0.48f
        if (max) {
            bodyLayoutParams.height = 0
            bodyLayoutParams.weight = 1f
            boardLayoutParams.height = 0
            boardLayoutParams.weight = 1f
            setBackgroundColor(Color.WHITE)
            elevation = dp(8).toFloat()
        } else {
            bodyLayoutParams.height = LayoutParams.WRAP_CONTENT
            bodyLayoutParams.weight = 0f
            boardLayoutParams.height = LayoutParams.WRAP_CONTENT
            boardLayoutParams.weight = 0f
            insetTop = 0
            insetBottom = 0
            setBackgroundColor(Color.parseColor("#FAFAFA"))
            elevation = dp(2).toFloat()
        }
        applyChromePadding()
        body.layoutParams = bodyLayoutParams
        boardView.layoutParams = boardLayoutParams
        requestLayout()
        // 先通知宿主换父布局，再申请 insets（全屏时父级已是 root）。
        onMaximizeChanged?.invoke(max)
        if (max) {
            ViewCompat.requestApplyInsets(this)
        }
    }

    private fun applyChromePadding() {
        setPadding(padL, padT + insetTop, padR, padB + insetBottom)
    }

    fun clear() {
        buffer.clear()
        snap = null
        fromCell = null
        pendingStone = null
        selectedHand = null
        selectedTarget = null
        refresh()
    }

    /** 喂入一条已去掉 [*] 前缀的游戏行。 */
    fun feedLine(text: String) {
        val t = text.trimEnd()
        if (t.isEmpty()) return
        // /game end removes the room game; show lobby so a new game can be started.
        if (t.contains("结束了本房的对局")) {
            clear()
            return
        }
        maybeUndoAsk(t)
        if (isResultLine(t)) resultText = t
        GameParser.detectHeader(t)?.let { head ->
            if (!head.second.contains("ended", ignoreCase = true) && !head.second.contains("结束")) {
                resultText = ""
            }
        }
        if (buffer.size >= 240) {
            repeat(40) { if (buffer.isNotEmpty()) buffer.removeFirst() }
        }
        buffer.addLast(t)
        val parsed = GameParser.parseLatest(buffer.toList(), myName) ?: return
        snap = parsed
        if (parsed.isEnded && resultText.isEmpty()) {
            resultText = (parsed.messages + parsed.info + parsed.hints).firstOrNull { isResultLine(it) }.orEmpty()
        }
        if (visible) refresh()
        else if (GameParser.detectHeader(t) != null) {
            // 有新对局时提示标题，但不自动弹出
            titleBar.text = UiStrings.t("game.board_title", "name" to parsed.kind.title)
        }
    }

    private fun refresh() {
        val s = snap
        if (s == null) {
            titleBar.text = UiStrings.t("game.board")
            statusLine.text = UiStrings.t("game.empty")
            resultLine.visibility = GONE
            resultText = ""
            boardView.board = null
            board2View.visibility = GONE
            board2Label.visibility = GONE
            handRow.removeAllViews()
            seatArea.removeAllViews()
            actions.removeAllViews()
            msgLine.text = ""
            addLobbyActions()
            return
        }
        titleBar.text = UiStrings.t("game.kind_state", "name" to s.kind.title, "state" to s.state)
        statusLine.text = buildStatus(s)
        if (s.isEnded) {
            resultLine.text = resultText.ifBlank { UiStrings.t("game.ended") }
            resultLine.visibility = VISIBLE
        } else {
            resultLine.visibility = GONE
        }
        msgLine.text = s.messages.joinToString(" · ").ifEmpty {
            s.info.joinToString(" · ").ifEmpty { s.hints.joinToString(" · ") }
        }
        fromCell = null
        pendingStone = null
        boardView.selected = null
        boardView.highlights = emptySet()

        when (s.kind) {
            GameKind.XIANGQI, GameKind.DOUSHOU, GameKind.DARKCHESS, GameKind.JUNQI,
            GameKind.CHESS, GameKind.GO, GameKind.GOMOKU, GameKind.REVERSI, GameKind.BATTLESHIP,
            -> renderBoardGame(s)
            GameKind.HOLDEM, GameKind.ZJH -> renderPoker(s)
            GameKind.NIUTOU -> renderNiutou(s)
            GameKind.MAHJONG -> renderMahjong(s)
            GameKind.SANGUO -> renderSanguo(s)
            GameKind.WEREWOLF -> renderWerewolf(s)
        }
    }

    private fun isResultLine(line: String): Boolean =
        Regex("""对局结束|获胜|认负|认输|和棋|wins?\b|resign|game over|\bdraw\b|离开 —""", RegexOption.IGNORE_CASE)
            .containsMatchIn(line)

    private fun buildStatus(s: GameSnapshot): String = buildString {
        if (s.isEnded) {
            append(UiStrings.t("game.ended"))
            val result = s.messages.firstOrNull()
                ?: s.info.firstOrNull()
                ?: s.hints.firstOrNull()
            if (!result.isNullOrBlank()) append("  ·  ").append(result)
            append("  ·  ").append(UiStrings.t("game.new_below"))
            return@buildString
        }
        val seats = s.players.entries.joinToString("  ") { "${sideLabel(it.key)}${it.value}" }
        if (seats.isNotEmpty()) append(seats)
        if (s.turnName != null) {
            if (isNotEmpty()) append("  ·  ")
            append(UiStrings.t("game.turn", "name" to s.turnName))
        } else if (s.turnSide != null) {
            if (isNotEmpty()) append("  ·  ")
            append(UiStrings.t("game.turn", "name" to sideLabel(s.turnSide).trimEnd(':')))
        }
        s.fields["pot"]?.let { if (isNotEmpty()) append("  ·  "); append(UiStrings.t("game.pot", "n" to it)) }
        s.fields["stage"]?.let { if (isNotEmpty()) append("  ·  "); append(it) }
        s.fields["role"]?.let { if (isNotEmpty()) append("  ·  "); append(UiStrings.t("game.role", "name" to it)) }
        s.fields["round"]?.let { if (isNotEmpty()) append("  ·  "); append(UiStrings.t("game.round", "n" to it)) }
    }

    private fun sideLabel(side: String): String = when (side) {
        "red" -> UiStrings.t("game.red")
        "black" -> UiStrings.t("game.black")
        "white" -> UiStrings.t("game.white")
        "blue" -> UiStrings.t("game.blue")
        "p1" -> "P1:"
        "p2" -> "P2:"
        else -> "$side:"
    }

    // ---------- board games ----------

    private fun renderBoardGame(s: GameSnapshot) {
        seatArea.removeAllViews()
        handRow.removeAllViews()
        actions.removeAllViews()
        boardView.visibility = VISIBLE
        boardView.squares = s.kind == GameKind.REVERSI
        boardView.style = when (s.kind) {
            GameKind.XIANGQI -> BoardView.Style.XIANGQI
            GameKind.CHESS -> BoardView.Style.CHESS
            GameKind.GO, GameKind.GOMOKU, GameKind.REVERSI -> BoardView.Style.STONES
            GameKind.JUNQI -> BoardView.Style.JUNQI
            GameKind.BATTLESHIP -> BoardView.Style.SHIP
            GameKind.DOUSHOU -> BoardView.Style.DOUSHOU
            else -> BoardView.Style.GRID
        }
        boardView.board = s.board
        if (s.kind == GameKind.BATTLESHIP && s.board2 != null) {
            board2Label.visibility = VISIBLE
            board2Label.text = if (s.isSetup) UiStrings.t("game.enemy_place_phase") else UiStrings.t("game.enemy_fire")
            board2View.visibility = VISIBLE
            board2View.style = BoardView.Style.SHIP
            board2View.board = s.board2
        } else {
            board2Label.visibility = GONE
            board2View.visibility = GONE
            board2View.board = null
        }
        if (s.kind == GameKind.REVERSI && s.board != null) {
            boardView.highlights = legalReversi(s.board)
        }
        addCommonActions(s)
        when {
            s.isWaiting || s.state == "waiting" -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
            }
            s.isSetup && s.kind == GameKind.BATTLESHIP -> {
                actions.addView(GameUi.btn(context, if (battleshipOrientH) UiStrings.t("game.orient_h") else UiStrings.t("game.orient_v")) {
                    battleshipOrientH = !battleshipOrientH
                    refresh()
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.auto_place")) { autoPlaceBattleship() })
                actions.addView(GameUi.btn(context, UiStrings.t("game.ready")) { sendMove("ready") })
                statusLine.text = (statusLine.text?.toString().orEmpty()) +
                    "  ·  " + UiStrings.t(
                        "game.place_hint",
                        "ship" to (battleshipShips.getOrNull(battleshipShipIdx)?.first ?: UiStrings.t("game.done")),
                    )
            }
            s.isSetup && s.kind == GameKind.JUNQI -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.auto_deploy")) { autoSetupJunqi() })
                actions.addView(GameUi.btn(context, UiStrings.t("game.ready")) { sendMove("ready") })
            }
        }
        requestLayout()
    }

    private fun onBoardTap(r: Int, c: Int, primary: Boolean) {
        val s = snap ?: return
        if (s.isEnded) {
            toast(UiStrings.t("game.ended_toast"))
            return
        }
        when (s.kind) {
            GameKind.GO, GameKind.GOMOKU, GameKind.REVERSI -> tapStone(s, r, c)
            GameKind.CHESS -> tapChess(s, r, c)
            GameKind.XIANGQI, GameKind.DOUSHOU, GameKind.JUNQI, GameKind.DARKCHESS -> tapMovePiece(s, r, c)
            GameKind.BATTLESHIP -> tapBattleship(s, r, c, primary)
            else -> {}
        }
    }

    private fun tapStone(s: GameSnapshot, r: Int, c: Int) {
        val b = s.board ?: return
        if (b.at(r, c).isNotEmpty() && s.kind != GameKind.REVERSI) {
            toast(UiStrings.t("game.occupied"))
            return
        }
        val srv = displayToServer(s, r, c)
        pendingStone = null
        boardView.selected = null
        sendMove("${srv.first} ${srv.second}")
    }

    private fun tapChess(s: GameSnapshot, r: Int, c: Int) {
        val b = s.board ?: return
        val files = b.colLabels.ifEmpty { listOf("a", "b", "c", "d", "e", "f", "g", "h") }
        val ranks = b.rowLabels.ifEmpty { (8 downTo 1).toList() }
        if (r !in ranks.indices || c !in files.indices) return
        val sq = "${files[c]}${ranks[r]}"
        val tok = b.at(r, c)
        val from = fromCell
        if (from == null) {
            if (!canSelectPiece(s, tok)) return
            fromCell = r to c
            boardView.selected = r to c
        } else {
            val fr = from.first
            val fc = from.second
            if (fr == r && fc == c) {
                fromCell = null
                boardView.selected = null
                return
            }
            if (sameSidePiece(s, b.at(fr, fc), tok)) {
                fromCell = r to c
                boardView.selected = r to c
                return
            }
            val fromSq = "${files[fc]}${ranks[fr]}"
            val piece = b.at(fr, fc)
            val fromRank = ranks[fr]
            val toRank = ranks[r]
            fromCell = null
            boardView.selected = null
            val isWhitePromo = piece == "♙" && fromRank == 7 && toRank == 8 && kotlin.math.abs(fc - c) <= 1
            val isBlackPromo = piece == "♟" && fromRank == 2 && toRank == 1 && kotlin.math.abs(fc - c) <= 1
            if (isWhitePromo || isBlackPromo) {
                showChessPromotionDialog(fromSq, sq, isWhitePromo)
            } else {
                sendMove("$fromSq$sq")
            }
        }
    }

    private fun showChessPromotionDialog(fromSq: String, toSq: String, isWhite: Boolean) {
        val codes = arrayOf("q", "r", "b", "n")
        val labels = if (isWhite) {
            arrayOf(
                "♕ ${UiStrings.t("game.promote_queen")}",
                "♖ ${UiStrings.t("game.promote_rook")}",
                "♗ ${UiStrings.t("game.promote_bishop")}",
                "♘ ${UiStrings.t("game.promote_knight")}",
            )
        } else {
            arrayOf(
                "♛ ${UiStrings.t("game.promote_queen")}",
                "♜ ${UiStrings.t("game.promote_rook")}",
                "♝ ${UiStrings.t("game.promote_bishop")}",
                "♞ ${UiStrings.t("game.promote_knight")}",
            )
        }
        android.app.AlertDialog.Builder(context)
            .setTitle(UiStrings.t("game.promote_title"))
            .setItems(labels) { _, which ->
                sendMove("$fromSq$toSq${codes[which]}")
            }
            .setNegativeButton(UiStrings.t("common.cancel"), null)
            .show()
    }

    private fun tapMovePiece(s: GameSnapshot, r: Int, c: Int) {
        val b = s.board ?: return
        val srv = displayToServer(s, r, c)
        if (s.kind == GameKind.DARKCHESS) {
            val tok = b.at(r, c)
            if (fromCell == null) {
                if (tok == "?") {
                    sendMove("flip ${srv.first} ${srv.second}")
                    return
                }
                if (!canSelectPiece(s, tok)) return
                fromCell = r to c
                boardView.selected = r to c
                return
            }
            val fr = fromCell!!.first
            val fc = fromCell!!.second
            if (fr == r && fc == c) {
                fromCell = null
                boardView.selected = null
                return
            }
            if (sameSidePiece(s, b.at(fr, fc), tok)) {
                fromCell = r to c
                boardView.selected = r to c
                return
            }
            val fromSrv = displayToServer(s, fr, fc)
            fromCell = null
            boardView.selected = null
            sendMove("move ${fromSrv.first} ${fromSrv.second} ${srv.first} ${srv.second}")
            return
        }
        if (s.isSetup && s.kind == GameKind.JUNQI) {
            val piece = junqiPieces.getOrNull(junqiPieceIdx) ?: return
            sendMove("setup $piece ${srv.first} ${srv.second}")
            junqiPieceIdx = (junqiPieceIdx + 1).coerceAtMost(junqiPieces.lastIndex)
            return
        }
        if (fromCell == null) {
            if (!canSelectPiece(s, b.at(r, c))) return
            fromCell = r to c
            boardView.selected = r to c
        } else {
            val fr = fromCell!!.first
            val fc = fromCell!!.second
            if (fr == r && fc == c) {
                fromCell = null
                boardView.selected = null
                return
            }
            if (sameSidePiece(s, b.at(fr, fc), b.at(r, c))) {
                fromCell = r to c
                boardView.selected = r to c
                return
            }
            val fromSrv = displayToServer(s, fr, fc)
            fromCell = null
            boardView.selected = null
            when (s.kind) {
                GameKind.XIANGQI -> sendMove("coord ${fromSrv.first} ${fromSrv.second} ${srv.first} ${srv.second}")
                GameKind.JUNQI -> sendMove("move ${fromSrv.first} ${fromSrv.second} ${srv.first} ${srv.second}")
                else -> sendMove("${fromSrv.first} ${fromSrv.second} ${srv.first} ${srv.second}")
            }
        }
    }

    private fun samePlayer(a: String, b: String): Boolean {
        if (a.isEmpty() || b.isEmpty()) return false
        if (a == b) return true
        return a.split(' ', '(', '（').first() == b.split(' ', '(', '（').first()
    }

    private fun mySide(s: GameSnapshot): String? {
        if (myName.isEmpty()) return null
        if (s.kind == GameKind.DARKCHESS) {
            if (samePlayer(s.players["p1"].orEmpty(), myName)) s.players["p1side"]?.takeIf { it.isNotEmpty() }?.let { return it }
            if (samePlayer(s.players["p2"].orEmpty(), myName)) s.players["p2side"]?.takeIf { it.isNotEmpty() }?.let { return it }
        }
        for (side in listOf("red", "black", "white", "blue")) {
            if (samePlayer(s.players[side].orEmpty(), myName)) return side
        }
        if (s.turnName != null && samePlayer(s.turnName, myName)) return s.turnSide
        if (s.flipped && s.kind in setOf(GameKind.CHESS, GameKind.XIANGQI, GameKind.DOUSHOU)) return "black"
        return null
    }

    private fun pieceCamp(s: GameSnapshot, tok: String): String? {
        if (tok.isEmpty() || tok == "?") return null
        if (s.kind == GameKind.CHESS) {
            if (tok in "♔♕♖♗♘♙") return "white"
            if (tok in "♚♛♜♝♞♟") return "black"
            return null
        }
        if (tok.startsWith("r")) return "r"
        if (tok.startsWith("b")) return "b"
        return null
    }

    private fun canSelectPiece(s: GameSnapshot, tok: String): Boolean {
        val camp = pieceCamp(s, tok) ?: return false
        val side = mySide(s) ?: return true
        return when (side) {
            "white" -> camp == "white"
            "red" -> camp == "r"
            "black" -> camp == "black" || camp == "b"
            "blue" -> camp == "b"
            else -> false
        }
    }

    private fun sameSidePiece(s: GameSnapshot, a: String, b: String): Boolean {
        val left = pieceCamp(s, a) ?: return false
        val right = pieceCamp(s, b) ?: return false
        return left == right
    }

    private fun tapBattleship(s: GameSnapshot, r: Int, c: Int, primary: Boolean) {
        val row = r + 1
        val col = c + 1
        if (s.isSetup) {
            if (!primary) {
                toast(UiStrings.t("game.place_own"))
                return
            }
            val ship = battleshipShips.getOrNull(battleshipShipIdx) ?: run {
                toast(UiStrings.t("game.ships_ready"))
                return
            }
            val ori = if (battleshipOrientH) "h" else "v"
            sendMove("place ${ship.first} $row $col $ori")
            battleshipShipIdx = (battleshipShipIdx + 1).coerceAtMost(battleshipShips.size)
            return
        }
        if (s.isPlaying) {
            if (primary) {
                toast(UiStrings.t("game.fire_enemy"))
                return
            }
            sendMove("fire $row $col")
        }
    }

    /** 显示坐标 → 服务端 1-based（翻转棋盘用 rowLabels/colLabels）。 */
    private fun displayToServer(s: GameSnapshot, r: Int, c: Int): Pair<Int, Int> {
        val b = s.board ?: return (r + 1) to (c + 1)
        val row = if (b.rowLabels.isNotEmpty() && r < b.rowLabels.size) b.rowLabels[r] else r + 1
        val col = if (b.colLabels.isNotEmpty() && c < b.colLabels.size) {
            b.colLabels[c].toIntOrNull() ?: (c + 1)
        } else {
            c + 1
        }
        // 象棋没有 rowLabels；翻转时显示行 0 = 服务端行 10
        if (s.kind == GameKind.XIANGQI) {
            val rr = if (s.flipped) b.rows - r else r + 1
            val cc = if (s.flipped) b.cols - c else c + 1
            return rr to cc
        }
        if (s.kind == GameKind.DOUSHOU && b.rowLabels.isNotEmpty()) {
            return row to col
        }
        return row to col
    }

    private fun legalReversi(b: Board): Set<Pair<Int, Int>> {
        val out = mutableSetOf<Pair<Int, Int>>()
        // 简化：空点都标出来，合法着由服务端校验
        for (r in 0 until b.rows) for (c in 0 until b.cols) {
            if (b.at(r, c).isEmpty()) out += r to c
        }
        return out
    }

    private fun autoPlaceBattleship() {
        // 与测试 place_standard 一致
        listOf(
            "place carrier 1 1 h",
            "place battleship 3 1 h",
            "place cruiser 5 1 h",
            "place submarine 7 1 h",
            "place destroyer 9 1 h",
        ).forEach { sendMove(it) }
        battleshipShipIdx = battleshipShips.size
        toast(UiStrings.t("game.placed_ready"))
    }

    private fun autoSetupJunqi() {
        // 简化：按测试 place_side 思路，红方 1-5 行填满（具体合法性由服务端校验）
        toast(UiStrings.t("game.junqi_hint"))
        // 让用户先 /game show 看清，再逐个 setup 太慢；发一批固定序列
        val pieces = listOf(
            "commander", "flag", "army", "division", "division",
            "bomb", "bomb", "brigade", "brigade", "regiment",
            "regiment", "battalion", "battalion", "company", "company",
            "mine", "mine", "mine", "company", "platoon",
            "platoon", "platoon", "engineer", "engineer", "engineer",
        )
        var i = 0
        for (row in 1..5) {
            for (col in 1..5) {
                if (i >= pieces.size) break
                sendMove("setup ${pieces[i]} $row $col")
                i++
            }
        }
    }

    // ---------- poker ----------

    private fun renderPoker(s: GameSnapshot) {
        boardView.visibility = GONE
        board2View.visibility = GONE
        board2Label.visibility = GONE
        seatArea.removeAllViews()
        seatArea.addView(GameUi.seatBar(context, s.seats))
        handRow.removeAllViews()
        if (s.community.isNotEmpty()) {
            handRow.addView(GameUi.label(context, UiStrings.t("game.public") + " ", true))
            s.community.forEach { handRow.addView(GameUi.pokerCard(context, it)) }
            handRow.addView(TextView(context).apply { text = "  " })
        }
        handRow.addView(GameUi.label(context, UiStrings.t("game.hand") + " ", true))
        if (s.fields["concealed"] == "1") {
            // 炸金花闷牌：显示三张牌背
            repeat(3) { handRow.addView(GameUi.pokerBack(context)) }
        } else if (s.hand.isNotEmpty()) {
            s.hand.forEach { handRow.addView(GameUi.pokerCard(context, it)) }
        }
        actions.removeAllViews()
        addCommonActions(s)
        if (s.isWaiting) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.start")) { sendMove("start") })
            actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
        }
        if (s.isPlaying || s.isWaiting.not()) {
            // 看牌仅炸金花需要（闷牌→明牌）；德州发牌即可见底牌
            if (s.kind == GameKind.ZJH) {
                actions.addView(GameUi.btn(context, UiStrings.t("game.look")) { sendMove("look") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.follow")) { sendMove("follow") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.raise")) { promptAmount("raise") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.compare")) { promptCompare() })
            } else {
                actions.addView(GameUi.btn(context, UiStrings.t("game.check_pass")) { sendMove("check") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.follow")) { sendMove("call") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.raise")) { promptAmount("raise") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.all_in")) { sendMove("allin") })
            }
            actions.addView(GameUi.btn(context, UiStrings.t("game.fold")) { sendMove("fold") })
        }
    }

    private fun promptAmount(verb: String) {
        val input = EditText(context).apply {
            hint = UiStrings.t("game.amount")
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        android.app.AlertDialog.Builder(context)
            .setTitle(if (verb == "raise") UiStrings.t("game.raise") else verb)
            .setView(input)
            .setPositiveButton(UiStrings.t("common.ok")) { _, _ ->
                val n = input.text?.toString()?.trim().orEmpty()
                if (n.isNotEmpty()) sendMove("$verb $n")
            }
            .setNegativeButton(UiStrings.t("common.cancel"), null)
            .show()
    }

    private fun promptCompare() {
        val seats = snap?.seats?.filter { it.name != myName && it.alive } ?: emptyList()
        if (seats.isEmpty()) {
            toast(UiStrings.t("game.no_compare"))
            return
        }
        val names = seats.map { it.name }.toTypedArray()
        android.app.AlertDialog.Builder(context)
            .setTitle(UiStrings.t("game.compare_target"))
            .setItems(names) { _, which -> sendMove("compare ${names[which]}") }
            .setNegativeButton(UiStrings.t("common.cancel"), null)
            .show()
    }

    // ---------- niutou ----------

    private fun renderNiutou(s: GameSnapshot) {
        boardView.visibility = GONE
        board2View.visibility = GONE
        board2Label.visibility = GONE
        seatArea.removeAllViews()
        seatArea.addView(GameUi.seatBar(context, s.seats))
        // 四行
        for ((i, row) in s.rows.withIndex()) {
            val line = GameUi.row(context)
            line.addView(GameUi.label(context, UiStrings.t("game.row", "n" to (i + 1)) + " ", true))
            row.first.forEach { n -> line.addView(GameUi.ntwCard(context, n)) }
            line.addView(GameUi.label(context, " 🐂${row.second}", true))
            seatArea.addView(line)
        }
        handRow.removeAllViews()
        val mustRow = s.fields["mustRow"] == "1"
        if (mustRow) {
            handRow.addView(GameUi.label(context, UiStrings.t("game.must_row")))
            for (i in 1..4) {
                handRow.addView(GameUi.btn(context, UiStrings.t("game.row", "n" to i)) { sendMove("row $i") })
            }
        } else {
            s.hand.forEach { h ->
                val n = h.toIntOrNull() ?: return@forEach
                handRow.addView(GameUi.ntwCard(context, n, selected = selectedHand == h) {
                    selectedHand = h
                    sendMove("pick $h")
                })
            }
        }
        actions.removeAllViews()
        addCommonActions(s)
        if (s.isWaiting) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.start")) { sendMove("start") })
            actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
        }
    }

    // ---------- mahjong ----------

    private fun renderMahjong(s: GameSnapshot) {
        boardView.visibility = GONE
        board2View.visibility = GONE
        board2Label.visibility = GONE
        seatArea.removeAllViews()
        seatArea.addView(GameUi.seatBar(context, s.seats))
        if (s.community.isNotEmpty()) {
            val disc = GameUi.row(context)
            disc.addView(GameUi.label(context, UiStrings.t("game.discard") + " ", true))
            s.community.takeLast(8).forEach { disc.addView(GameUi.mahjongTile(context, it)) }
            seatArea.addView(disc)
        }
        s.fields["melds"]?.let {
            seatArea.addView(GameUi.label(context, UiStrings.t("game.meld", "n" to it), true))
        }
        handRow.removeAllViews()
        s.hand.forEach { t ->
            handRow.addView(GameUi.mahjongTile(context, t, selected = selectedHand == t) {
                selectedHand = t
                refresh()
            })
        }
        actions.removeAllViews()
        addCommonActions(s)
        if (s.isWaiting) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.start")) { sendMove("start") })
            actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
        }
        when (s.fields["canAct"]) {
            "turn" -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.play"), enabled = selectedHand != null) {
                    selectedHand?.let { sendMove("discard $it"); selectedHand = null }
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.gang")) {
                    sendMove(if (selectedHand != null) "gang $selectedHand" else "gang")
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.hu")) { sendMove("hu") })
            }
            "claim" -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.peng")) { sendMove("peng") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.gang")) { sendMove("gang") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.hu")) { sendMove("hu") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.skip")) { sendMove("pass") })
                actions.addView(GameUi.btn(context, UiStrings.t("game.chi")) { promptChi() })
            }
        }
    }

    private fun promptChi() {
        val input = EditText(context).apply {
            hint = UiStrings.t("game.chi_hint")
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        android.app.AlertDialog.Builder(context)
            .setTitle(UiStrings.t("game.chi_title"))
            .setView(input)
            .setPositiveButton(UiStrings.t("game.chi")) { _, _ ->
                val t = input.text?.toString()?.trim().orEmpty()
                if (t.isNotEmpty()) sendMove("chi $t")
            }
            .setNegativeButton(UiStrings.t("common.cancel"), null)
            .show()
    }

    // ---------- sanguo ----------

    private fun renderSanguo(s: GameSnapshot) {
        boardView.visibility = GONE
        board2View.visibility = GONE
        board2Label.visibility = GONE
        seatArea.removeAllViews()
        seatArea.addView(GameUi.seatBar(context, s.seats))
        if (s.hints.isNotEmpty()) {
            seatArea.addView(GameUi.label(context, s.hints.joinToString("\n"), true))
        }
        handRow.removeAllViews()
        s.hand.forEach { card ->
            handRow.addView(GameUi.pokerCard(context, card, selected = selectedHand == card) {
                selectedHand = if (selectedHand == card) null else card
                refresh()
            })
        }
        // 目标选择
        val targets = GameUi.row(context)
        targets.addView(GameUi.label(context, UiStrings.t("game.target"), true))
        s.seats.filter { it.name != myName && it.alive }.forEach { seat ->
            targets.addView(GameUi.chip(context, seat.name, selected = selectedTarget == seat.name) {
                selectedTarget = seat.name
                refresh()
            })
        }
        seatArea.addView(targets)

        actions.removeAllViews()
        addCommonActions(s)
        if (s.isWaiting) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.start")) { sendMove("开始"); send("/game show") })
            actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
        }
        if (s.isPlaying) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.kill"), enabled = selectedTarget != null) {
                val card = selectedHand
                sendMove(if (card != null) "杀 $selectedTarget $card" else "杀 $selectedTarget")
                afterSgs()
            })
            actions.addView(GameUi.btn(context, UiStrings.t("game.dodge")) { sendMove("闪"); afterSgs() })
            actions.addView(GameUi.btn(context, UiStrings.t("game.peach")) { sendMove("桃"); afterSgs() })
            actions.addView(GameUi.btn(context, UiStrings.t("game.duel"), enabled = selectedTarget != null) {
                sendMove("决斗 $selectedTarget"); afterSgs()
            })
            actions.addView(GameUi.btn(context, UiStrings.t("game.skip")) { sendMove("过"); afterSgs() })
            actions.addView(GameUi.btn(context, UiStrings.t("game.generals")) { sendMove("武将") })
        }
    }

    private fun afterSgs() {
        selectedHand = null
        // 三国杀不自动推棋盘，主动刷新
        body.postDelayed({ send("/game show") }, 300)
    }

    // ---------- werewolf ----------

    private fun renderWerewolf(s: GameSnapshot) {
        boardView.visibility = GONE
        board2View.visibility = GONE
        board2Label.visibility = GONE
        seatArea.removeAllViews()
        seatArea.addView(GameUi.seatBar(context, s.seats))
        handRow.removeAllViews()
        s.seats.forEach { seat ->
            handRow.addView(GameUi.chip(context, seat.name, selected = selectedTarget == seat.name) {
                selectedTarget = seat.name
                refresh()
            })
        }
        actions.removeAllViews()
        addCommonActions(s)
        if (s.isWaiting) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.start")) { sendMove("start"); afterWolf() })
            actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
        }
        when (s.state.lowercase()) {
            "night" -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.knife"), enabled = selectedTarget != null) {
                    sendMove("kill $selectedTarget"); afterWolf()
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.check"), enabled = selectedTarget != null) {
                    sendMove("check $selectedTarget"); afterWolf()
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.save")) { sendMove("save"); afterWolf() })
                actions.addView(GameUi.btn(context, UiStrings.t("game.poison"), enabled = selectedTarget != null) {
                    sendMove("poison $selectedTarget"); afterWolf()
                })
                actions.addView(GameUi.btn(context, UiStrings.t("game.skip")) { sendMove("pass"); afterWolf() })
            }
            "day" -> {
                actions.addView(GameUi.btn(context, UiStrings.t("game.vote"), enabled = selectedTarget != null) {
                    sendMove("vote $selectedTarget"); afterWolf()
                })
            }
        }
    }

    private fun afterWolf() {
        body.postDelayed({ send("/game show") }, 300)
    }

    // ---------- common ----------

    private fun addCommonActions(s: GameSnapshot) {
        actions.addView(GameUi.btn(context, UiStrings.t("game.refresh")) { send("/game show") })
        actions.addView(GameUi.btn(context, UiStrings.t("game.seats")) { send("/game seats") })
        if (s.isPlaying) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.resign")) {
                confirmDanger(UiStrings.t("game.confirm_resign_title"), UiStrings.t("game.confirm_resign_msg"), "/game resign")
            })
            if (supportsUndo(s.kind)) {
                actions.addView(GameUi.btn(context, UiStrings.t("game.undo")) {
                    send("/game undo")
                    toast(UiStrings.t("game.undo_sent"))
                })
            }
        }
        if (!s.isEnded) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.end")) {
                confirmDanger(UiStrings.t("game.confirm_end_title"), UiStrings.t("game.confirm_end_msg"), "/game end")
            })
        }
        if (s.kind == GameKind.GO && s.isPlaying) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.pass")) { sendMove("pass") })
        }
        if (s.kind == GameKind.REVERSI && s.isPlaying) {
            actions.addView(GameUi.btn(context, UiStrings.t("game.pass")) { sendMove("pass") })
        }
        if (s.isEnded) addNewGameActions()
    }

    private fun supportsUndo(kind: GameKind): Boolean = when (kind) {
        GameKind.XIANGQI, GameKind.CHESS, GameKind.GO, GameKind.GOMOKU, GameKind.DOUSHOU -> true
        else -> false
    }

    private fun maybeUndoAsk(t: String) {
        val self = Regex("""已向 .+ 发起悔棋|Undo request sent|你已发起悔棋|You requested undo""", RegexOption.IGNORE_CASE)
        val done = Regex("""同意悔棋|拒绝了?.+悔棋|取消了悔棋|accepted undo|rejected .+undo|cancelled the undo|悔棋成功""", RegexOption.IGNORE_CASE)
        val ask = Regex("""请求悔棋|requests undo""", RegexOption.IGNORE_CASE)
        if (done.containsMatchIn(t) || self.containsMatchIn(t)) {
            undoAskShowing = false
            return
        }
        if (!ask.containsMatchIn(t) || self.containsMatchIn(t)) return
        if (undoAskShowing) return
        undoAskShowing = true
        if (!visible) setPanelVisible(true)
        android.app.AlertDialog.Builder(context)
            .setTitle(UiStrings.t("game.undo_ask_title"))
            .setMessage(t.ifBlank { UiStrings.t("game.undo_ask_msg") })
            .setPositiveButton(UiStrings.t("game.undo_accept")) { _, _ ->
                undoAskShowing = false
                send("/game undo accept")
                body.postDelayed({ send("/game show") }, 350)
            }
            .setNegativeButton(UiStrings.t("game.undo_reject")) { _, _ ->
                undoAskShowing = false
                send("/game undo reject")
            }
            .setOnCancelListener { undoAskShowing = false }
            .show()
    }

    private fun addNewGameActions() {
        val games = listOf(
            "xiangqi", "chess", "go", "gomoku", "doushou", "junqi", "darkchess", "reversi",
            "battleship", "holdem", "zjh", "niutou", "mahjong", "sanguo", "werewolf",
        )
        games.forEach { id ->
            actions.addView(GameUi.btn(context, UiStrings.t("game.chip.$id")) { send("/game new $id") })
        }
    }

    private fun addLobbyActions() {
        actions.removeAllViews()
        addNewGameActions()
        actions.addView(GameUi.btn(context, UiStrings.t("game.list")) { send("/game list") })
        actions.addView(GameUi.btn(context, UiStrings.t("game.join")) { send("/game join") })
    }

    private fun confirmDanger(title: String, message: String, command: String) {
        android.app.AlertDialog.Builder(context)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(UiStrings.t("common.ok")) { _, _ -> send(command) }
            .setNegativeButton(UiStrings.t("common.cancel"), null)
            .show()
    }

    private fun sendMove(payload: String) {
        send("/game move $payload")
    }

    private fun send(cmd: String) {
        onSend?.invoke(cmd)
    }

    private fun toast(msg: String) {
        Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()
    }

    private fun dp(v: Int): Int = GameUi.dp(context, v)
}
