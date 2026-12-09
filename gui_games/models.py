"""Shared game board models for the Tk GamePanel (aligned with Android GameParser)."""

from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum


class GameKind(str, Enum):
    XIANGQI = "xiangqi"
    CHESS = "chess"
    GO = "go"
    GOMOKU = "gomoku"
    REVERSI = "reversi"
    DOUSHOU = "doushou"
    DARKCHESS = "darkchess"

    @property
    def title_zh(self) -> str:
        return {
            GameKind.XIANGQI: "中国象棋",
            GameKind.CHESS: "国际象棋",
            GameKind.GO: "围棋",
            GameKind.GOMOKU: "五子棋",
            GameKind.REVERSI: "黑白棋",
            GameKind.DOUSHOU: "斗兽棋",
            GameKind.DARKCHESS: "暗棋",
        }[self]

    @property
    def title_en(self) -> str:
        return {
            GameKind.XIANGQI: "Xiangqi",
            GameKind.CHESS: "Chess",
            GameKind.GO: "Go",
            GameKind.GOMOKU: "Gomoku",
            GameKind.REVERSI: "Reversi",
            GameKind.DOUSHOU: "Jungle",
            GameKind.DARKCHESS: "Dark Chess",
        }[self]


@dataclass
class Board:
    """row 0 = first board row in the server text dump."""

    rows: int
    cols: int
    cells: list[str]
    last: set[int] = field(default_factory=set)
    row_labels: list[int] = field(default_factory=list)
    col_labels: list[str] = field(default_factory=list)

    def at(self, r: int, c: int) -> str:
        return self.cells[r * self.cols + c]

    def is_last(self, r: int, c: int) -> bool:
        return (r * self.cols + c) in self.last


@dataclass
class GameSnapshot:
    kind: GameKind
    state: str
    header: str
    board: Board | None = None
    flipped: bool = False
    players: dict[str, str] = field(default_factory=dict)
    turn_side: str | None = None
    turn_name: str | None = None
    info: list[str] = field(default_factory=list)
    messages: list[str] = field(default_factory=list)

    @property
    def is_playing(self) -> bool:
        s = self.state.lower()
        return s in {"playing", "night", "day"} or "进行" in s or "in progress" in s

    @property
    def is_waiting(self) -> bool:
        s = self.state.lower()
        return s == "waiting" or "等待开始" in s or "waiting to start" in s

    @property
    def is_ended(self) -> bool:
        s = self.state.lower()
        return s == "ended" or "结束" in s
