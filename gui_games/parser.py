"""Parse [*] game board dumps into GameSnapshot (port of Android GameParser for 6 kinds)."""

from __future__ import annotations

import re
from typing import Iterable

from .models import Board, GameKind, GameSnapshot

_ROW_LINE = re.compile(r"^\s*(\d{1,2})\s(.*)$")
_PLAYER_TAG = re.compile(r"(红|黑|白|蓝|Red|Black|White|Blue)[：:]\s*([^\s（(]+)")
_NUMBERED_PLAYER = re.compile(r"(?:玩家|Player )([12])[：:]\s*([^\s（(]+)")
_SIDE_WORDS = {
    "红": "red",
    "红方": "red",
    "Red": "red",
    "黑": "black",
    "黑方": "black",
    "Black": "black",
    "白": "white",
    "白方": "white",
    "White": "white",
    "蓝": "blue",
    "Blue": "blue",
}
_TURN_PATTERNS = [
    re.compile(r"轮到\s*(红方|黑方|白方)\s*([^\s（(]+)"),
    re.compile(r"^(Red|Black|White)\s+(\S+)\s+(?:to move|行棋)"),
    re.compile(r"^Turn:\s*(Black|White)\s+(\S+)"),
    re.compile(r"^Turn:\s*()([^\s(]+)"),
    re.compile(r"轮到\s*#\d+\s*()(\S+)\s*的回合"),
    re.compile(r"当前回合[：:]\s*#\d+\s*()(\S+)"),
    re.compile(r"轮到[：:]\s*()([^\s（(，,]+)"),
    re.compile(r"当前轮到[：:]\s*()(\S+)"),
]
_STONE_LAST_COORD = re.compile(r"^(?:上一步|Last move)[：:]\s*\((\d+)\s*,\s*(\d+)\)")
_LAST_MOVE_LINE = re.compile(r"^(上一步|Last move)[：:].*")
_KOMI_LINE = re.compile(r"^(贴目|Komi)[：:].*")
_SCORE_LINE = re.compile(r"^(Score|比分)[：:].*")

_HEADERS: list[tuple[GameKind, re.Pattern[str]]] = [
    (GameKind.XIANGQI, re.compile(r"^xiangqi (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.CHESS, re.compile(r"^chess (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.GO, re.compile(r"^go (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.GOMOKU, re.compile(r"^gomoku (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.DOUSHOU, re.compile(r"^doushou (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.DARKCHESS, re.compile(r"^darkchess (?:对局)?[（(]([^）)]*)[）)]")),
    (GameKind.REVERSI, re.compile(r"^reversi game [（(]([^）)]*)[）)]")),
]

# !-+车 / !+马 keep side; legacy !马 still accepted.
_XQ_TOKEN = re.compile(r"!?[+\-][^\s·*+\-!]|![帅仕相马兵将士象卒车炮]|·|\*")
_XQ_RED_ONLY = set("帅仕相兵")
_XQ_BLACK_ONLY = set("将士象卒")
_CHESS_TOKEN = re.compile(r"\((.)\)|([♔♕♖♗♘♙♚♛♜♝♞♟·])")
_CHESS_FILES = re.compile(r"^\s*([a-h])(?:\s+[a-h]){7}\s*$")
_STONE_TOKEN = re.compile(r"\(([.#o])\)|!?([.#o])")
_DS_TOKEN = re.compile(r"!?[+\-][^\s·!]|!|黑陷|黑穴|红陷|红穴|河|·|bT|bD|rT|rD|RV")
_DS_LETTERS = {
    "R": "鼠",
    "C": "猫",
    "D": "狗",
    "W": "狼",
    "P": "豹",
    "T": "虎",
    "L": "狮",
    "E": "象",
}
_DS_COL_HEADER = re.compile(r"^\s*([1-7])(?:\s+[1-7]){6}\s*$")
_DARK_TOKEN = re.compile(r"!?(?:[+\-][^\s!+\-?.]|\?|\.)")
_DARK_LETTERS = {
    "G": "将",
    "A": "士",
    "E": "象",
    "R": "车",
    "H": "马",
    "C": "炮",
    "S": "卒",
}
_DARK_SIDES = re.compile(r"(?:阵营|Sides)[：:]\s*P1\s*(\S+)\s+P2\s*(\S+)")


def _xq_char(letter: str, red: bool) -> str:
    mapping = {
        "R": "车",
        "H": "马",
        "N": "马",
        "E": "相" if red else "象",
        "B": "相" if red else "象",
        "A": "仕" if red else "士",
        "G": "帅" if red else "将",
        "K": "帅" if red else "将",
        "C": "炮",
        "S": "兵" if red else "卒",
        "P": "兵" if red else "卒",
    }
    return mapping.get(letter, letter)


def detect_header(line: str) -> tuple[GameKind, str] | None:
    t = line.strip()
    if not t:
        return None
    for kind, rx in _HEADERS:
        m = rx.match(t)
        if m:
            return kind, (m.group(1) or "").strip()
    return None


def parse_latest(lines: Iterable[str], my_name: str = "") -> GameSnapshot | None:
    del my_name  # reserved for future seat/hand views
    seq = list(lines)
    idx = -1
    head: tuple[GameKind, str] | None = None
    for i in range(len(seq) - 1, -1, -1):
        h = detect_header(seq[i])
        if h is None:
            continue
        idx = i
        head = h
        break
    if head is None:
        return None
    try:
        return parse_block(head[0], head[1], seq[idx:])
    except Exception:
        return None


def parse_block(kind: GameKind, state: str, block: list[str]) -> GameSnapshot | None:
    if kind == GameKind.XIANGQI:
        return _parse_xiangqi(state, block)
    if kind == GameKind.CHESS:
        return _parse_chess(state, block)
    if kind in (GameKind.GO, GameKind.GOMOKU):
        return _parse_stones(kind, state, block)
    if kind == GameKind.REVERSI:
        return _parse_reversi(state, block)
    if kind == GameKind.DOUSHOU:
        return _parse_doushou(state, block)
    if kind == GameKind.DARKCHESS:
        return _parse_darkchess(state, block)
    return None


def _header_players(header: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for m in _PLAYER_TAG.finditer(header):
        side = _SIDE_WORDS.get(m.group(1))
        if not side:
            continue
        name = m.group(2)
        if name not in {"empty", "空"}:
            out.setdefault(side, name)
    for m in _NUMBERED_PLAYER.finditer(header):
        out.setdefault(f"p{m.group(1)}", m.group(2))
    return out


def _find_turn(lines: list[str]) -> tuple[str | None, str | None]:
    for i in range(len(lines) - 1, -1, -1):
        t = lines[i].strip()
        for p in _TURN_PATTERNS:
            m = p.search(t)
            if m is None:
                continue
            side_raw = m.group(1) or ""
            name = m.group(2) or None
            if name == "":
                name = None
            return _SIDE_WORDS.get(side_raw), name
    return None, None


def _last_line_matching(lines: list[str], rx: re.Pattern[str]) -> re.Match[str] | None:
    for i in range(len(lines) - 1, -1, -1):
        m = rx.match(lines[i].strip())
        if m:
            return m
    return None


def _messages_after(block: list[str], last_used: int) -> list[str]:
    return [t.strip() for t in block[last_used + 1 :] if t.strip()][-4:]


def _last_turn_index(block: list[str], fallback: int) -> int:
    best = fallback
    for i in range(fallback + 1, len(block)):
        t = block[i].strip()
        if (
            any(p.search(t) for p in _TURN_PATTERNS)
            or t.startswith("上一步")
            or t.startswith("Last move")
            or t.startswith("图例")
            or t.startswith("Legend")
            or t.startswith("  ")
            or not t
            or block[i].startswith(" ")
        ):
            best = i
        else:
            break
    return best


def _collect_rows(
    block: list[str],
    cols: int,
    max_rows: int,
    token: re.Pattern[str],
    *,
    numbered: bool = True,
    token_count: int | None = None,
) -> tuple[list[list[str]], list[int], int]:
    want = token_count if token_count is not None else cols
    rows: list[list[str]] = []
    labels: list[int] = []
    last_idx = 0
    for i, raw in enumerate(block):
        if i == 0 or len(rows) >= max_rows:
            continue
        label = 0
        if numbered:
            m = _ROW_LINE.match(raw)
            if not m:
                continue
            label = int(m.group(1))
            rest = m.group(2)
        else:
            rest = raw
        flat = [m.group(0) for m in token.finditer(rest)]
        if len(flat) != want:
            continue
        rows.append(flat)
        labels.append(label)
        last_idx = i
    return rows, labels, last_idx


def _parse_xiangqi(state: str, block: list[str]) -> GameSnapshot | None:
    rows, _labels, last_idx = _collect_rows(block, 9, 10, _XQ_TOKEN, numbered=False)
    if len(rows) != 10:
        return None
    flipped = any("己方在下方" in ln or "you are at the bottom" in ln for ln in block) or (
        bool(block[1:]) and block[1].strip().startswith("一")
    )
    turn_side, turn_name = _find_turn(block)
    mover_red = True if turn_side is None else (turn_side != "red")
    cells: list[str] = []
    last: set[int] = set()
    for r, toks in enumerate(rows):
        for c, tok in enumerate(toks):
            i = r * 9 + c
            if tok == "·":
                cells.append("")
                continue
            if tok == "*":
                cells.append("")
                last.add(i)
                continue
            body = tok
            if body.startswith("!"):
                last.add(i)
                body = body[1:]
            if not body:
                cells.append("")
                continue
            if body[0] in "+-":
                if len(body) < 2:
                    cells.append("")
                    continue
                red = body[0] == "+"
                sym = body[1]
            else:
                sym = body[0]
                if sym in _XQ_RED_ONLY:
                    red = True
                elif sym in _XQ_BLACK_ONLY:
                    red = False
                else:
                    red = mover_red
            ch = _xq_char(sym, red) if "A" <= sym <= "Z" else sym
            cells.append(("r" if red else "b") + ch)
    info_m = _last_line_matching(block, _LAST_MOVE_LINE)
    info = [info_m.group(0)] if info_m else []
    return GameSnapshot(
        kind=GameKind.XIANGQI,
        state=state,
        header=block[0].strip(),
        board=Board(10, 9, cells, last),
        flipped=flipped,
        players=_header_players(block[0]),
        turn_side=turn_side,
        turn_name=turn_name,
        info=info,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )


def _parse_chess(state: str, block: list[str]) -> GameSnapshot | None:
    rows: list[list[tuple[str, bool]]] = []
    ranks: list[int] = []
    files: list[str] = []
    last_idx = 0
    for i, raw in enumerate(block):
        if i == 0:
            continue
        if not files and _CHESS_FILES.match(raw):
            files = raw.strip().split()
            continue
        if len(rows) >= 8:
            continue
        m = _ROW_LINE.match(raw)
        if not m:
            continue
        toks: list[tuple[str, bool]] = []
        for cm in _CHESS_TOKEN.finditer(m.group(2)):
            if cm.group(1):
                toks.append((cm.group(1), True))
            else:
                toks.append((cm.group(2), False))
        if len(toks) != 8:
            continue
        rows.append(toks)
        ranks.append(int(m.group(1)))
        last_idx = i
    if len(rows) != 8 or len(files) != 8:
        return None
    cells: list[str] = []
    last: set[int] = set()
    for r, toks in enumerate(rows):
        for c, (sym, hi) in enumerate(toks):
            cells.append("" if sym == "·" else sym)
            if hi:
                last.add(r * 8 + c)
    turn_side, turn_name = _find_turn(block)
    info_m = _last_line_matching(block, _LAST_MOVE_LINE)
    info = [info_m.group(0)] if info_m else []
    return GameSnapshot(
        kind=GameKind.CHESS,
        state=state,
        header=block[0].strip(),
        board=Board(8, 8, cells, last, ranks, files),
        flipped=files[0] == "h",
        players=_header_players(block[0]),
        turn_side=turn_side,
        turn_name=turn_name,
        info=info,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )


def _stone_rows(
    block: list[str], max_rows: int
) -> tuple[list[str], set[int], int, int] | None:
    grid: list[list[tuple[str, bool]]] = []
    last_idx = 0
    for i, raw in enumerate(block):
        if i == 0 or len(grid) >= max_rows:
            continue
        m = _ROW_LINE.match(raw)
        if not m:
            continue
        if int(m.group(1)) != len(grid) + 1:
            continue
        toks: list[tuple[str, bool]] = []
        for sm in _STONE_TOKEN.finditer(m.group(2)):
            if sm.group(1):
                toks.append((sm.group(1), True))
            else:
                toks.append((sm.group(2), sm.group(0).startswith("!")))
        if len(toks) < 5:
            continue
        if grid and len(toks) != len(grid[0]):
            continue
        grid.append(toks)
        last_idx = i
    if not grid or len(grid) != len(grid[0]):
        return None
    size = len(grid)
    cells: list[str] = []
    last: set[int] = set()
    for r, toks in enumerate(grid):
        for c, (s, hi) in enumerate(toks):
            if s == "#":
                cells.append("B")
            elif s == "o":
                cells.append("W")
            else:
                cells.append("")
            if hi:
                last.add(r * size + c)
    return cells, last, size, last_idx


def _last_from_coord_line(block: list[str], size: int, last: set[int]) -> None:
    if last:
        return
    m = _last_line_matching(block, _STONE_LAST_COORD)
    if not m:
        return
    try:
        r = int(m.group(1)) - 1
        c = int(m.group(2)) - 1
    except ValueError:
        return
    if 0 <= r < size and 0 <= c < size:
        last.add(r * size + c)


def _parse_stones(kind: GameKind, state: str, block: list[str]) -> GameSnapshot | None:
    parsed = _stone_rows(block, 19)
    if parsed is None:
        return None
    cells, last, size, last_idx = parsed
    _last_from_coord_line(block, size, last)
    turn_side, turn_name = _find_turn(block)
    info: list[str] = []
    for rx in (_KOMI_LINE, _LAST_MOVE_LINE):
        m = _last_line_matching(block, rx)
        if m:
            info.append(m.group(0))
    return GameSnapshot(
        kind=kind,
        state=state,
        header=block[0].strip(),
        board=Board(size, size, cells, last),
        players=_header_players(block[0]),
        turn_side=turn_side,
        turn_name=turn_name,
        info=info,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )


def _parse_reversi(state: str, block: list[str]) -> GameSnapshot | None:
    parsed = _stone_rows(block, 8)
    if parsed is None:
        return None
    cells, last, size, last_idx = parsed
    _last_from_coord_line(block, size, last)
    turn_side, turn_name = _find_turn(block)
    info: list[str] = []
    for rx in (_SCORE_LINE, _LAST_MOVE_LINE):
        m = _last_line_matching(block, rx)
        if m:
            info.append(m.group(0))
    return GameSnapshot(
        kind=GameKind.REVERSI,
        state=state,
        header=block[0].strip(),
        board=Board(size, size, cells, last),
        players=_header_players(block[0]),
        turn_side=turn_side,
        turn_name=turn_name,
        info=info,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )


def _parse_doushou(state: str, block: list[str]) -> GameSnapshot | None:
    rows, labels, last_idx = _collect_rows(block, 7, 9, _DS_TOKEN)
    if len(rows) != 9:
        return None
    col_labels: list[str] = []
    for ln in block:
        if _DS_COL_HEADER.match(ln):
            col_labels = ln.strip().split()
            break
    if not col_labels:
        col_labels = [str(i) for i in range(1, 8)]
    cells: list[str] = []
    last: set[int] = set()
    for r, toks in enumerate(rows):
        for c, raw in enumerate(toks):
            tok = raw
            if tok.startswith("!"):
                last.add(r * 7 + c)
                tok = tok[1:]
            if len(tok) == 2 and tok[0] in "+-":
                cells.append(("r" if tok[0] == "+" else "b") + _DS_LETTERS.get(tok[1], tok[1]))
            elif tok in {".", "·", "*"}:
                cells.append("")
            elif tok == "RV":
                cells.append("河")
            elif tok == "rD":
                cells.append("红穴")
            elif tok == "bD":
                cells.append("黑穴")
            elif tok == "rT":
                cells.append("红陷")
            elif tok == "bT":
                cells.append("黑陷")
            elif tok in {"河", "红穴", "黑穴", "红陷", "黑陷"}:
                cells.append(tok)
            else:
                cells.append("")
    turn_side, turn_name = _find_turn(block)
    return GameSnapshot(
        kind=GameKind.DOUSHOU,
        state=state,
        header=block[0].strip(),
        board=Board(9, 7, cells, last, labels, col_labels),
        flipped=bool(labels) and labels[0] == 9,
        players=_header_players(block[0]),
        turn_side=turn_side,
        turn_name=turn_name,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )


def _dark_side_word(raw: str) -> str:
    t = raw.lower()
    if raw.startswith("红") or t.startswith("red"):
        return "red"
    if raw.startswith("黑") or t.startswith("black"):
        return "black"
    return ""


def _parse_darkchess(state: str, block: list[str]) -> GameSnapshot | None:
    rows, _labels, last_idx = _collect_rows(block, 8, 4, _DARK_TOKEN)
    if len(rows) != 4:
        return None
    cells: list[str] = []
    last: set[int] = set()
    for r, toks in enumerate(rows):
        for c, raw in enumerate(toks):
            tok = raw
            if tok.startswith("!"):
                last.add(r * 8 + c)
                tok = tok[1:]
            if tok == "?":
                cells.append("?")
            elif tok == ".":
                cells.append("")
            elif len(tok) >= 2 and tok[0] in "+-":
                sym = _DARK_LETTERS.get(tok[1], tok[1])
                cells.append(("r" if tok[0] == "+" else "b") + sym)
            else:
                cells.append("")
    players = dict(_header_players(block[0]))
    sides = _last_line_matching(block, _DARK_SIDES)
    if sides:
        players["p1side"] = _dark_side_word(sides.group(1))
        players["p2side"] = _dark_side_word(sides.group(2))
    turn_side, turn_name = _find_turn(block)
    info_m = _last_line_matching(block, _LAST_MOVE_LINE)
    info = [info_m.group(0)] if info_m else []
    return GameSnapshot(
        kind=GameKind.DARKCHESS,
        state=state,
        header=block[0].strip(),
        board=Board(4, 8, cells, last),
        players=players,
        turn_side=turn_side,
        turn_name=turn_name,
        info=info,
        messages=_messages_after(block, _last_turn_index(block, last_idx)),
    )
