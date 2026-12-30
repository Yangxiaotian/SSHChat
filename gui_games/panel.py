"""Collapsible Tk game board panel: parse [*] feed → canvas + quick actions."""

from __future__ import annotations

import tkinter as tk
from collections import deque
from dataclasses import dataclass, field
from tkinter import messagebox, ttk
from typing import Callable

from .board_canvas import BoardCanvas, style_for_kind
from .models import GameKind, GameSnapshot
from .parser import detect_header, parse_latest


@dataclass
class _RoomState:
    buffer: deque[str] = field(default_factory=lambda: deque(maxlen=240))
    snap: GameSnapshot | None = None

_UI = {
    "board": "棋盘",
    "empty": "暂无对局 — 点下方开一局，或 /game list",
    "show": "看盘",
    "join": "入座",
    "seats": "座位",
    "list": "列表",
    "resign": "认输",
    "draw": "求和",
    "draw_accept": "同意和",
    "undo": "悔棋",
    "undo_accept": "同意悔棋",
    "undo_reject": "拒绝悔棋",
    "pass": "停一手",
    "end": "结束",
    "collapse": "收起",
    "expand": "展开",
    "lobby_hint": "选择游戏开局",
    "ended": "对局已结束",
    "occupied": "该点已有子",
    "ended_toast": "对局已结束",
    "undo_sent": "已发起悔棋",
    "undo_ask_title": "悔棋请求",
    "undo_ask_msg": "对方请求悔棋，是否同意？",
    "confirm_end_title": "结束对局",
    "confirm_end_msg": "确定结束本房对局？",
    "confirm_ok": "确定",
    "confirm_cancel": "取消",
    "promote_title": "兵升变 — 选择变子",
    "promote_queen": "后 (Q)",
    "promote_rook": "车 (R)",
    "promote_bishop": "象 (B)",
    "promote_knight": "马 (N)",
}

_LOBBY_KINDS = (
    GameKind.XIANGQI,
    GameKind.CHESS,
    GameKind.GO,
    GameKind.GOMOKU,
    GameKind.REVERSI,
    GameKind.DOUSHOU,
    GameKind.DARKCHESS,
)

_UNDO_KINDS = {
    GameKind.XIANGQI,
    GameKind.CHESS,
    GameKind.GO,
    GameKind.GOMOKU,
    GameKind.DOUSHOU,
}

_END_RE = "结束了本房的对局"
_UNDO_SELF = (
    "已向 .+ 发起悔棋",
    "Undo request sent",
    "你已发起悔棋",
    "You requested undo",
)
_UNDO_DONE = (
    "同意悔棋",
    "拒绝了?.+悔棋",
    "取消了悔棋",
    "accepted undo",
    "rejected .+undo",
    "cancelled the undo",
    "悔棋成功",
)
_UNDO_ASK = ("请求悔棋", "requests undo")


class GamePanel(ttk.Frame):
    """Top-of-chat board workbench for the Tk client."""

    def __init__(
        self,
        master: tk.Misc,
        *,
        on_send: Callable[[str], None] | None = None,
        on_visibility: Callable[[bool], None] | None = None,
        **kwargs,
    ) -> None:
        super().__init__(master, **kwargs)
        self.on_send = on_send
        self.on_visibility = on_visibility
        self.my_name = ""

        self._rooms: dict[str, _RoomState] = {}
        self._active_room = "default"
        self._snap: GameSnapshot | None = None
        self._visible = False
        self._from_cell: tuple[int, int] | None = None
        self._undo_ask_showing = False
        self._pane_height = 280

        header = ttk.Frame(self)
        header.pack(fill=tk.X, padx=4, pady=(4, 0))
        self._title = ttk.Label(header, text=_UI["board"], font=("", 11, "bold"))
        self._title.pack(side=tk.LEFT)
        self._collapse_btn = ttk.Button(header, text=_UI["collapse"], width=6, command=self.toggle)
        self._collapse_btn.pack(side=tk.RIGHT)

        self._status = ttk.Label(self, text=_UI["empty"], foreground="#555")
        self._status.pack(fill=tk.X, padx=6, pady=(2, 0))

        self._undo_bar = ttk.Frame(self)
        self._undo_msg = ttk.Label(self._undo_bar, text="")
        self._undo_msg.pack(side=tk.LEFT, padx=(4, 8))
        ttk.Button(
            self._undo_bar, text=_UI["undo_accept"], command=lambda: self._reply_undo("accept")
        ).pack(side=tk.LEFT, padx=2)
        ttk.Button(
            self._undo_bar, text=_UI["undo_reject"], command=lambda: self._reply_undo("reject")
        ).pack(side=tk.LEFT, padx=2)

        body = ttk.Frame(self)
        body.pack(fill=tk.BOTH, expand=True, padx=4, pady=4)
        self._board = BoardCanvas(body, height=200)
        self._board.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self._board.on_cell_tap = self._on_board_tap

        side = ttk.Frame(body)
        side.pack(side=tk.RIGHT, fill=tk.Y, padx=(6, 0))
        self._msg = ttk.Label(side, text="", wraplength=160, foreground="#444")
        self._msg.pack(anchor="w")
        self._actions = ttk.Frame(side)
        self._actions.pack(fill=tk.X, pady=(6, 0))

        self._set_visible(False, notify=False)
        self._refresh()

    # ----- public API -----

    def is_visible(self) -> bool:
        return self._visible

    def set_visible(self, show: bool) -> None:
        self._set_visible(show)

    def toggle(self) -> None:
        self._set_visible(not self._visible)

    def preferred_height(self) -> int:
        return self._pane_height if self._visible else 28

    def clear(self) -> None:
        """Clear all rooms (disconnect) or call clear_room for one room."""
        self._rooms.clear()
        self._snap = None
        self._from_cell = None
        self._hide_undo_bar()
        self._refresh()

    def clear_room(self, room: str | None = None) -> None:
        room = (room or self._active_room).strip() or "default"
        self._rooms.pop(room, None)
        if room == self._active_room:
            self._snap = None
            self._from_cell = None
            self._hide_undo_bar()
            self._refresh()

    def set_active_room(self, room: str) -> None:
        """Switch the visible board to another chat room's game state."""
        room = (room or "default").strip() or "default"
        if room == self._active_room:
            self._apply_active_snap(expand_if_board=False)
            return
        self._active_room = room
        self._from_cell = None
        self._hide_undo_bar()
        self._apply_active_snap(expand_if_board=True)

    def feed_line(self, text: str, *, room: str | None = None) -> None:
        """Feed one line with [*] prefix already stripped into a room's buffer."""
        t = text.rstrip("\n")
        if not t.strip():
            return
        room = (room or self._active_room).strip() or "default"
        st = self._rooms.setdefault(room, _RoomState())
        if _END_RE in t:
            st.buffer.clear()
            st.snap = None
            if room == self._active_room:
                self._snap = None
                self._from_cell = None
                self._hide_undo_bar()
                self._refresh()
            return
        if room == self._active_room:
            self._maybe_undo_ask(t)
        st.buffer.append(t)
        header = detect_header(t)
        parsed = parse_latest(list(st.buffer), self.my_name)
        if parsed is None:
            if room == self._active_room and header is not None:
                self._title.configure(text=f"{_UI['board']} · {header[0].title_zh}")
            return
        st.snap = parsed
        if room != self._active_room:
            return
        self._snap = parsed
        # Expand once we have a drawable board (header alone is not enough).
        if not self._visible and (header is not None or parsed.board is not None):
            self._set_visible(True)
            return
        if self._visible:
            self._refresh()
        else:
            self._title.configure(text=f"{_UI['board']} · {parsed.kind.title_zh}")

    def _apply_active_snap(self, *, expand_if_board: bool) -> None:
        st = self._rooms.get(self._active_room)
        self._snap = st.snap if st else None
        if self._snap is not None and self._snap.board is not None and expand_if_board:
            if not self._visible:
                self._set_visible(True)
                return
        self._refresh()

    # ----- internals -----

    def _set_visible(self, show: bool, *, notify: bool = True) -> None:
        self._visible = show
        self._collapse_btn.configure(text=_UI["collapse"] if show else _UI["expand"])
        if show:
            self._status.pack(fill=tk.X, padx=6, pady=(2, 0))
            self._board.master.pack(fill=tk.BOTH, expand=True, padx=4, pady=4)
            self._refresh()
        else:
            self._status.pack_forget()
            self._board.master.pack_forget()
            self._hide_undo_bar()
        if notify and self.on_visibility:
            self.on_visibility(show)

    def _send(self, cmd: str) -> None:
        if self.on_send:
            self.on_send(cmd)

    def _send_move(self, payload: str) -> None:
        self._send(f"/game move {payload}")

    def _btn(self, parent: tk.Misc, label: str, cmd: str | Callable[[], None]) -> None:
        if isinstance(cmd, str):
            action: Callable[[], None] = lambda c=cmd: self._send(c)
        else:
            action = cmd
        ttk.Button(parent, text=label, command=action).pack(fill=tk.X, pady=1)

    def _clear_actions(self) -> None:
        for child in self._actions.winfo_children():
            child.destroy()

    def _refresh(self) -> None:
        s = self._snap
        self._from_cell = None
        if s is None:
            self._title.configure(text=_UI["board"])
            self._status.configure(text=_UI["empty"])
            self._msg.configure(text="")
            self._board.set_board(None, style="stones", selected=None)
            self._clear_actions()
            self._add_lobby_actions()
            return

        self._title.configure(text=f"{s.kind.title_zh} · {s.state}")
        self._status.configure(text=self._build_status(s))
        bits = s.messages or s.info
        self._msg.configure(text=" · ".join(bits))
        self._board.set_board(s.board, style=style_for_kind(s.kind), selected=None)
        self._clear_actions()
        self._add_game_actions(s)

    def _build_status(self, s: GameSnapshot) -> str:
        parts: list[str] = []
        if s.is_ended:
            parts.append(_UI["ended"])
        elif s.turn_name:
            side = s.turn_side or ""
            parts.append(f"轮到 {side} {s.turn_name}".strip())
        if s.players:
            seats = " / ".join(f"{k}:{v}" for k, v in s.players.items())
            parts.append(seats)
        return " · ".join(parts) if parts else s.header

    def _add_lobby_actions(self) -> None:
        ttk.Label(self._actions, text=_UI["lobby_hint"]).pack(anchor="w")
        for kind in _LOBBY_KINDS:
            self._btn(self._actions, kind.title_zh, f"/game new {kind.value}")
        self._btn(self._actions, _UI["list"], "/game list")
        self._btn(self._actions, _UI["join"], "/game join")

    def _add_game_actions(self, s: GameSnapshot) -> None:
        self._btn(self._actions, _UI["show"], "/game show")
        self._btn(self._actions, _UI["join"], "/game join")
        self._btn(self._actions, _UI["seats"], "/game seats")
        if s.kind in _UNDO_KINDS and s.is_playing:
            self._btn(self._actions, _UI["undo"], self._request_undo)
            self._btn(self._actions, _UI["undo_accept"], "/game undo accept")
        if s.is_playing:
            self._btn(self._actions, _UI["draw"], "/game draw")
            self._btn(self._actions, _UI["draw_accept"], "/game draw accept")
            self._btn(self._actions, _UI["resign"], "/game resign")
        if s.kind in (GameKind.GO, GameKind.REVERSI) and s.is_playing:
            self._btn(self._actions, _UI["pass"], lambda: self._send_move("pass"))
        if not s.is_ended:
            self._btn(self._actions, _UI["end"], self._confirm_end)
        if s.is_ended:
            self._add_lobby_actions()

    def _request_undo(self) -> None:
        self._send("/game undo")

    def _confirm_end(self) -> None:
        if messagebox.askyesno(_UI["confirm_end_title"], _UI["confirm_end_msg"], parent=self):
            self._send("/game end")

    def _hide_undo_bar(self) -> None:
        self._undo_ask_showing = False
        try:
            self._undo_bar.pack_forget()
        except tk.TclError:
            pass

    def _show_undo_bar(self, text: str) -> None:
        self._undo_ask_showing = True
        self._undo_msg.configure(text=text or _UI["undo_ask_msg"])
        self._undo_bar.pack(fill=tk.X, padx=6, pady=2, after=self._status)
        if not self._visible:
            self._set_visible(True)

    def _reply_undo(self, action: str) -> None:
        self._hide_undo_bar()
        self._send(f"/game undo {action}")
        if action == "accept":
            self.after(350, lambda: self._send("/game show"))

    def _maybe_undo_ask(self, t: str) -> None:
        import re

        if any(re.search(p, t, re.I) for p in _UNDO_DONE) or any(
            re.search(p, t, re.I) for p in _UNDO_SELF
        ):
            self._hide_undo_bar()
            return
        if not any(re.search(p, t, re.I) for p in _UNDO_ASK):
            return
        if any(re.search(p, t, re.I) for p in _UNDO_SELF):
            return
        if self._undo_ask_showing:
            return
        self._show_undo_bar(t)

    def _display_to_server(self, s: GameSnapshot, r: int, c: int) -> tuple[int, int]:
        b = s.board
        if b is None:
            return r + 1, c + 1
        row = b.row_labels[r] if r < len(b.row_labels) else r + 1
        if c < len(b.col_labels):
            try:
                col = int(b.col_labels[c])
            except ValueError:
                col = c + 1
        else:
            col = c + 1
        if s.kind == GameKind.XIANGQI:
            rr = b.rows - r if s.flipped else r + 1
            cc = b.cols - c if s.flipped else c + 1
            return rr, cc
        if s.kind == GameKind.DOUSHOU and b.row_labels:
            return row, col
        return row, col

    def _on_board_tap(self, r: int, c: int) -> None:
        s = self._snap
        if s is None or s.board is None:
            return
        if s.is_ended:
            return
        if s.kind in (GameKind.GO, GameKind.GOMOKU, GameKind.REVERSI):
            self._tap_stone(s, r, c)
        elif s.kind == GameKind.CHESS:
            self._tap_chess(s, r, c)
        elif s.kind == GameKind.DARKCHESS:
            self._tap_darkchess(s, r, c)
        elif s.kind in (GameKind.XIANGQI, GameKind.DOUSHOU):
            self._tap_move_piece(s, r, c)

    def _tap_stone(self, s: GameSnapshot, r: int, c: int) -> None:
        b = s.board
        assert b is not None
        if b.at(r, c) and s.kind != GameKind.REVERSI:
            return
        srv = self._display_to_server(s, r, c)
        self._board.set_board(b, style=style_for_kind(s.kind), selected=None)
        self._send_move(f"{srv[0]} {srv[1]}")

    def _tap_chess(self, s: GameSnapshot, r: int, c: int) -> None:
        b = s.board
        assert b is not None
        files = b.col_labels or list("abcdefgh")
        ranks = b.row_labels or list(range(8, 0, -1))
        if r >= len(ranks) or c >= len(files):
            return
        sq = f"{files[c]}{ranks[r]}"
        tok = b.at(r, c)
        if self._from_cell is None:
            if not self._can_select_piece(s, tok):
                return
            self._from_cell = (r, c)
            self._board.set_board(b, style="chess", selected=(r, c))
            return
        fr, fc = self._from_cell
        if fr == r and fc == c:
            self._from_cell = None
            self._board.set_board(b, style="chess", selected=None)
            return
        if self._same_side_piece(s, b.at(fr, fc), tok):
            self._from_cell = (r, c)
            self._board.set_board(b, style="chess", selected=(r, c))
            return
        from_sq = f"{files[fc]}{ranks[fr]}"
        piece = b.at(fr, fc)
        from_rank = ranks[fr]
        to_rank = ranks[r]
        self._from_cell = None
        self._board.set_board(b, style="chess", selected=None)
        is_white_promo = piece == "♙" and from_rank == 7 and to_rank == 8 and abs(fc - c) <= 1
        is_black_promo = piece == "♟" and from_rank == 2 and to_rank == 1 and abs(fc - c) <= 1
        if is_white_promo or is_black_promo:
            self._prompt_chess_promotion(from_sq, sq, is_white=is_white_promo)
        else:
            self._send_move(f"{from_sq}{sq}")

    def _prompt_chess_promotion(self, from_sq: str, to_sq: str, *, is_white: bool) -> None:
        dlg = tk.Toplevel(self)
        dlg.title(_UI["promote_title"])
        dlg.transient(self.winfo_toplevel())
        dlg.resizable(False, False)

        ttk.Label(dlg, text=_UI["promote_title"], padding=(12, 10, 12, 6)).pack()
        row = ttk.Frame(dlg, padding=(12, 4, 12, 8))
        row.pack()

        choices = (
            ("q", "♕" if is_white else "♛", _UI["promote_queen"]),
            ("r", "♖" if is_white else "♜", _UI["promote_rook"]),
            ("b", "♗" if is_white else "♝", _UI["promote_bishop"]),
            ("n", "♘" if is_white else "♞", _UI["promote_knight"]),
        )

        def _pick(code: str) -> None:
            try:
                dlg.destroy()
            except tk.TclError:
                pass
            self._send_move(f"{from_sq}{to_sq}{code}")

        for code, glyph, label in choices:
            ttk.Button(row, text=f"{glyph} {label}", width=10, command=lambda ch=code: _pick(ch)).pack(
                side=tk.LEFT, padx=4
            )
        ttk.Button(dlg, text=_UI["confirm_cancel"], command=dlg.destroy).pack(pady=(0, 10))
        dlg.grab_set()
        dlg.focus_set()

    def _tap_darkchess(self, s: GameSnapshot, r: int, c: int) -> None:
        """Face-down tap → flip; face-up select → move."""
        b = s.board
        assert b is not None
        srv = self._display_to_server(s, r, c)
        tok = b.at(r, c)
        if self._from_cell is None:
            if tok == "?":
                self._send_move(f"flip {srv[0]} {srv[1]}")
                return
            if not self._can_select_piece(s, tok):
                return
            self._from_cell = (r, c)
            self._board.set_board(b, style="darkchess", selected=(r, c))
            return
        fr, fc = self._from_cell
        if fr == r and fc == c:
            self._from_cell = None
            self._board.set_board(b, style="darkchess", selected=None)
            return
        if self._same_side_piece(s, b.at(fr, fc), tok):
            self._from_cell = (r, c)
            self._board.set_board(b, style="darkchess", selected=(r, c))
            return
        from_srv = self._display_to_server(s, fr, fc)
        self._from_cell = None
        self._board.set_board(b, style="darkchess", selected=None)
        self._send_move(
            f"move {from_srv[0]} {from_srv[1]} {srv[0]} {srv[1]}"
        )

    def _tap_move_piece(self, s: GameSnapshot, r: int, c: int) -> None:
        b = s.board
        assert b is not None
        if self._from_cell is None:
            if not self._can_select_piece(s, b.at(r, c)):
                return
            self._from_cell = (r, c)
            self._board.set_board(b, style=style_for_kind(s.kind), selected=(r, c))
            return
        fr, fc = self._from_cell
        if fr == r and fc == c:
            self._from_cell = None
            self._board.set_board(b, style=style_for_kind(s.kind), selected=None)
            return
        if self._same_side_piece(s, b.at(fr, fc), b.at(r, c)):
            self._from_cell = (r, c)
            self._board.set_board(b, style=style_for_kind(s.kind), selected=(r, c))
            return
        self._from_cell = None
        self._board.set_board(b, style=style_for_kind(s.kind), selected=None)
        from_srv = self._display_to_server(s, fr, fc)
        to_srv = self._display_to_server(s, r, c)
        if s.kind == GameKind.XIANGQI:
            self._send_move(f"coord {from_srv[0]} {from_srv[1]} {to_srv[0]} {to_srv[1]}")
        else:
            self._send_move(f"{from_srv[0]} {from_srv[1]} {to_srv[0]} {to_srv[1]}")

    def _same_player(self, a: str, b: str) -> bool:
        if not a or not b:
            return False
        if a == b:
            return True
        return a.split(" ", 1)[0].split("(", 1)[0].split("（", 1)[0] == b.split(" ", 1)[0].split("(", 1)[0].split("（", 1)[0]

    def _my_side(self, s: GameSnapshot) -> str | None:
        if not self.my_name:
            return None
        if s.kind == GameKind.DARKCHESS:
            if self._same_player(s.players.get("p1", ""), self.my_name) and s.players.get("p1side"):
                return s.players.get("p1side")
            if self._same_player(s.players.get("p2", ""), self.my_name) and s.players.get("p2side"):
                return s.players.get("p2side")
        for side in ("red", "black", "white", "blue"):
            if self._same_player(s.players.get(side, ""), self.my_name):
                return side
        if s.turn_name and self._same_player(s.turn_name, self.my_name):
            return s.turn_side
        if s.flipped and s.kind in (GameKind.CHESS, GameKind.XIANGQI, GameKind.DOUSHOU):
            return "black"
        return None

    def _piece_camp(self, s: GameSnapshot, tok: str) -> str:
        if not tok or tok == "?":
            return ""
        if s.kind == GameKind.CHESS:
            if tok in "♔♕♖♗♘♙":
                return "white"
            if tok in "♚♛♜♝♞♟":
                return "black"
            return ""
        if tok.startswith("r"):
            return "r"
        if tok.startswith("b"):
            return "b"
        return ""

    def _can_select_piece(self, s: GameSnapshot, tok: str) -> bool:
        camp = self._piece_camp(s, tok)
        if not camp:
            return False
        side = self._my_side(s)
        if not side:
            return True
        if side == "white":
            return camp == "white"
        if side == "red":
            return camp == "r"
        if side == "black":
            return camp in ("black", "b")
        if side == "blue":
            return camp == "b"
        return False

    def _same_side_piece(self, s: GameSnapshot, a: str, b: str) -> bool:
        left = self._piece_camp(s, a)
        right = self._piece_camp(s, b)
        return bool(left) and left == right
