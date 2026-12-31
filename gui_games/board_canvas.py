"""Tk Canvas board renderer for stone / xiangqi / chess / doushou boards."""

from __future__ import annotations

import math
import tkinter as tk
from typing import Callable

from .models import Board, GameKind

Style = str  # "stones" | "reversi" | "xiangqi" | "chess" | "doushou" | "darkchess"


def style_for_kind(kind: GameKind) -> Style:
    if kind in (GameKind.GO, GameKind.GOMOKU):
        return "stones"
    if kind == GameKind.REVERSI:
        return "reversi"
    if kind == GameKind.XIANGQI:
        return "xiangqi"
    if kind == GameKind.CHESS:
        return "chess"
    if kind == GameKind.DARKCHESS:
        return "darkchess"
    return "doushou"


class BoardCanvas(tk.Frame):
    def __init__(self, master: tk.Misc, **kwargs) -> None:
        super().__init__(master, **kwargs)
        self.canvas = tk.Canvas(self, bg="#f5f0e6", highlightthickness=0)
        self.canvas.pack(fill=tk.BOTH, expand=True)
        self.canvas.bind("<Configure>", self._on_configure)
        self.canvas.bind("<Button-1>", self._on_click)

        self.board: Board | None = None
        self.style: Style = "stones"
        self.selected: tuple[int, int] | None = None
        self.on_cell_tap: Callable[[int, int], None] | None = None

        self._cell = 24.0
        self._ox = 0.0
        self._oy = 0.0

    def set_board(
        self,
        board: Board | None,
        *,
        style: Style,
        selected: tuple[int, int] | None = None,
    ) -> None:
        self.board = board
        self.style = style
        self.selected = selected
        self.redraw()

    def _on_configure(self, _event=None) -> None:
        self.redraw()

    def redraw(self) -> None:
        c = self.canvas
        c.delete("all")
        b = self.board
        if b is None or b.rows <= 0 or b.cols <= 0:
            return
        w = max(c.winfo_width(), 40)
        h = max(c.winfo_height(), 40)
        pad = 8.0
        if self.style == "xiangqi" and b.cols > 1 and b.rows > 1:
            m = 0.55
            self._cell = min(
                (w - pad * 2) / (b.cols - 1 + m * 2),
                (h - pad * 2) / (b.rows - 1 + m * 2),
            )
            self._ox = (w - self._cell * (b.cols - 1)) / 2
            self._oy = (h - self._cell * (b.rows - 1)) / 2
        else:
            self._cell = min((w - pad * 2) / b.cols, (h - pad * 2) / b.rows)
            self._ox = (w - self._cell * b.cols) / 2
            self._oy = (h - self._cell * b.rows) / 2

        if self.style == "xiangqi":
            self._draw_xiangqi(b)
        elif self.style == "stones":
            self._draw_stones(b)
        elif self.style == "reversi":
            self._draw_stones(b, squares=True)
        elif self.style == "chess":
            self._draw_chess(b)
        elif self.style == "darkchess":
            self._draw_darkchess(b)
        else:
            self._draw_doushou(b)

        if self.selected is not None:
            r, col = self.selected
            if 0 <= r < b.rows and 0 <= col < b.cols:
                self._draw_selection(b, r, col)

    def _draw_selection(self, b: Board, r: int, c: int) -> None:
        cell = self._cell
        if self.style == "xiangqi":
            cx = self._ox + c * cell
            cy = self._oy + r * cell
            self.canvas.create_oval(
                cx - cell * 0.42,
                cy - cell * 0.42,
                cx + cell * 0.42,
                cy + cell * 0.42,
                outline="#4CAF50",
                width=3,
            )
        else:
            color = "#1B5E20" if self.style == "chess" else "#4CAF50"
            x0 = self._ox + c * cell
            y0 = self._oy + r * cell
            self.canvas.create_rectangle(
                x0 + 1, y0 + 1, x0 + cell - 1, y0 + cell - 1, outline=color, width=3
            )

    def _draw_xiangqi(self, b: Board) -> None:
        cell = self._cell
        ox, oy = self._ox, self._oy
        margin = cell * 0.55
        self.canvas.create_rectangle(
            ox - margin,
            oy - margin,
            ox + (b.cols - 1) * cell + margin,
            oy + (b.rows - 1) * cell + margin,
            fill="#DEB887",
            outline="",
        )
        for r in range(b.rows):
            y = oy + r * cell
            w = 2.5 if r in (0, b.rows - 1) else 1.5
            self.canvas.create_line(ox, y, ox + (b.cols - 1) * cell, y, fill="#5D4037", width=w)
        for c in range(b.cols):
            x = ox + c * cell
            w = 2.5 if c in (0, b.cols - 1) else 1.5
            if c in (0, b.cols - 1) or b.rows < 10:
                self.canvas.create_line(x, oy, x, oy + (b.rows - 1) * cell, fill="#5D4037", width=w)
            else:
                self.canvas.create_line(x, oy, x, oy + 4 * cell, fill="#5D4037", width=w)
                self.canvas.create_line(
                    x, oy + 5 * cell, x, oy + (b.rows - 1) * cell, fill="#5D4037", width=w
                )
        if b.rows >= 10 and b.cols >= 9:
            for x0, y0, x1, y1 in (
                (3, 0, 5, 2),
                (5, 0, 3, 2),
                (3, 7, 5, 9),
                (5, 7, 3, 9),
            ):
                self.canvas.create_line(
                    ox + x0 * cell, oy + y0 * cell, ox + x1 * cell, oy + y1 * cell, fill="#5D4037"
                )
            marks = [
                (2, 1),
                (2, 7),
                (7, 1),
                (7, 7),
                (3, 0),
                (3, 2),
                (3, 4),
                (3, 6),
                (3, 8),
                (6, 0),
                (6, 2),
                (6, 4),
                (6, 6),
                (6, 8),
            ]
            for r, c in marks:
                self._xiangqi_corner_mark(ox + c * cell, oy + r * cell)
            mid_y = oy + 4.5 * cell
            fs = max(10, int(cell * 0.42))
            self.canvas.create_text(
                ox + 2 * cell, mid_y, text="楚 河", fill="#5D4037", font=("Helvetica", fs, "bold")
            )
            self.canvas.create_text(
                ox + 6 * cell, mid_y, text="汉 界", fill="#5D4037", font=("Helvetica", fs, "bold")
            )

        piece_r = cell * 0.38
        fs = max(10, int(cell * 0.48))
        for r in range(b.rows):
            for c in range(b.cols):
                tok = b.at(r, c)
                if not tok:
                    continue
                cx = ox + c * cell
                cy = oy + r * cell
                red = tok.startswith("r")
                fill = "#FFF8E1" if red else "#212121"
                outline = "#C62828" if red else "#FAFAFA"
                self.canvas.create_oval(
                    cx - piece_r,
                    cy - piece_r,
                    cx + piece_r,
                    cy + piece_r,
                    fill=fill,
                    outline=outline,
                    width=2,
                )
                self.canvas.create_text(
                    cx,
                    cy,
                    text=tok[1:],
                    fill="#C62828" if red else "#FFFFFF",
                    font=("Helvetica", fs, "bold"),
                )
                if b.is_last(r, c):
                    ring = piece_r + 3
                    self.canvas.create_oval(
                        cx - ring,
                        cy - ring,
                        cx + ring,
                        cy + ring,
                        outline="#1B5E20",
                        width=max(2.5, cell * 0.08),
                    )

    def _xiangqi_corner_mark(self, cx: float, cy: float) -> None:
        s = self._cell * 0.14
        g = self._cell * 0.08
        col = "#5D4037"
        segs = (
            (cx - g - s, cy - g, cx - g, cy - g),
            (cx - g, cy - g - s, cx - g, cy - g),
            (cx + g, cy - g, cx + g + s, cy - g),
            (cx + g, cy - g - s, cx + g, cy - g),
            (cx - g - s, cy + g, cx - g, cy + g),
            (cx - g, cy + g, cx - g, cy + g + s),
            (cx + g, cy + g, cx + g + s, cy + g),
            (cx + g, cy + g, cx + g, cy + g + s),
        )
        for x0, y0, x1, y1 in segs:
            self.canvas.create_line(x0, y0, x1, y1, fill=col)

    def _draw_stones(self, b: Board, squares: bool = False) -> None:
        cell = self._cell
        ox, oy = self._ox, self._oy
        self.canvas.create_rectangle(
            ox, oy, ox + b.cols * cell, oy + b.rows * cell, fill="#C4A574", outline=""
        )
        if squares:
            for r in range(b.rows + 1):
                y = oy + r * cell
                self.canvas.create_line(ox, y, ox + b.cols * cell, y, fill="#5D4037")
            for c in range(b.cols + 1):
                x = ox + c * cell
                self.canvas.create_line(x, oy, x, oy + b.rows * cell, fill="#5D4037")
        else:
            for r in range(b.rows):
                y = oy + (r + 0.5) * cell
                self.canvas.create_line(
                    ox + 0.5 * cell, y, ox + (b.cols - 0.5) * cell, y, fill="#5D4037"
                )
            for c in range(b.cols):
                x = ox + (c + 0.5) * cell
                self.canvas.create_line(
                    x, oy + 0.5 * cell, x, oy + (b.rows - 0.5) * cell, fill="#5D4037"
                )
            stars = {19: (3, 9, 15), 15: (3, 7, 11), 9: (2, 4, 6)}.get(b.rows, ())
            for r in stars:
                for c in stars:
                    cx = ox + (c + 0.5) * cell
                    cy = oy + (r + 0.5) * cell
                    rad = cell * 0.08
                    self.canvas.create_oval(
                        cx - rad, cy - rad, cx + rad, cy + rad, fill="#3E2723", outline=""
                    )
        stone_r = cell * 0.42
        for r in range(b.rows):
            for c in range(b.cols):
                tok = b.at(r, c)
                if not tok:
                    continue
                cx = ox + (c + 0.5) * cell
                cy = oy + (r + 0.5) * cell
                fill = "#111111" if tok == "B" else "#FFFFFF"
                outline = "" if tok == "B" else "#666666"
                self.canvas.create_oval(
                    cx - stone_r,
                    cy - stone_r,
                    cx + stone_r,
                    cy + stone_r,
                    fill=fill,
                    outline=outline or fill,
                    width=1.5 if tok == "W" else 0,
                )
                if b.is_last(r, c):
                    self._stone_last_ticks(ox + c * cell, oy + r * cell, cell)

    def _stone_last_ticks(self, left: float, top: float, cell: float) -> None:
        """Dark corner ticks on the wood only (not on the stone face)."""
        s = cell * 0.14
        g = cell * 0.06
        col = "#3E2723"
        w = max(2.0, cell * 0.06)
        corners = (
            (left + g, top + g, 1, 1),
            (left + cell - g, top + g, -1, 1),
            (left + g, top + cell - g, 1, -1),
            (left + cell - g, top + cell - g, -1, -1),
        )
        for x, y, sx, sy in corners:
            self.canvas.create_line(x, y, x + sx * s, y, fill=col, width=w)
            self.canvas.create_line(x, y, x, y + sy * s, fill=col, width=w)

    def _draw_chess(self, b: Board) -> None:
        cell = self._cell
        ox, oy = self._ox, self._oy
        light, dark = "#ECEBE2", "#50AB67"
        fs = max(12, int(cell * 0.72))
        for r in range(b.rows):
            for c in range(b.cols):
                x0 = ox + c * cell
                y0 = oy + r * cell
                fill = light if (r + c) % 2 == 0 else dark
                self.canvas.create_rectangle(x0, y0, x0 + cell, y0 + cell, fill=fill, outline="")
                if b.is_last(r, c):
                    self.canvas.create_rectangle(
                        x0, y0, x0 + cell, y0 + cell, fill="#A5D6A7", outline="", stipple="gray50"
                    )
                tok = b.at(r, c)
                if tok:
                    self.canvas.create_text(
                        x0 + cell * 0.5,
                        y0 + cell * 0.5,
                        text=tok,
                        fill="#111111",
                        font=("Helvetica", fs),
                    )
        self.canvas.create_rectangle(
            ox,
            oy,
            ox + b.cols * cell,
            oy + b.rows * cell,
            outline="#3D6B4F",
            width=max(3, int(cell * 0.08)),
        )

    def _draw_darkchess(self, b: Board) -> None:
        """4×8 grid: face-down ?, face-up r将/b卒, empty."""
        cell = self._cell
        ox, oy = self._ox, self._oy
        self.canvas.create_rectangle(
            ox, oy, ox + b.cols * cell, oy + b.rows * cell, fill="#DEB887", outline=""
        )
        for r in range(b.rows + 1):
            self.canvas.create_line(
                ox, oy + r * cell, ox + b.cols * cell, oy + r * cell, fill="#5D4037"
            )
        for c in range(b.cols + 1):
            self.canvas.create_line(
                ox + c * cell, oy, ox + c * cell, oy + b.rows * cell, fill="#5D4037"
            )
        fs = max(10, int(cell * 0.5))
        for r in range(b.rows):
            for c in range(b.cols):
                tok = b.at(r, c)
                if not tok:
                    continue
                cx = ox + (c + 0.5) * cell
                cy = oy + (r + 0.5) * cell
                rad = cell * 0.4
                if tok == "?":
                    self.canvas.create_oval(
                        cx - rad,
                        cy - rad,
                        cx + rad,
                        cy + rad,
                        fill="#9E9E9E",
                        outline="",
                    )
                    self.canvas.create_text(
                        cx, cy, text="?", fill="#FFFFFF", font=("Helvetica", fs, "bold")
                    )
                elif tok.startswith("r") or tok.startswith("b"):
                    red = tok.startswith("r")
                    self.canvas.create_oval(
                        cx - rad,
                        cy - rad,
                        cx + rad,
                        cy + rad,
                        fill="#FFF8E1" if red else "#212121",
                        outline="#C62828" if red else "#FAFAFA",
                        width=2,
                    )
                    self.canvas.create_text(
                        cx,
                        cy,
                        text=tok[1:],
                        fill="#C62828" if red else "#FFFFFF",
                        font=("Helvetica", fs, "bold"),
                    )
                if b.is_last(r, c):
                    self.canvas.create_oval(
                        cx - cell * 0.42,
                        cy - cell * 0.42,
                        cx + cell * 0.42,
                        cy + cell * 0.42,
                        outline="#FF5722",
                        width=3,
                    )

    @staticmethod
    def _doushou_terrain(abs_row: int, abs_col: int) -> str:
        if abs_row == 0 and abs_col == 3:
            return "黑穴"
        if abs_row == 8 and abs_col == 3:
            return "红穴"
        if abs_row == 0 and abs_col in (2, 4):
            return "黑陷"
        if abs_row == 1 and abs_col == 3:
            return "黑陷"
        if abs_row == 8 and abs_col in (2, 4):
            return "红陷"
        if abs_row == 7 and abs_col == 3:
            return "红陷"
        if abs_row in (3, 4, 5) and abs_col in (1, 2, 4, 5):
            return "河"
        return ""

    def _draw_doushou(self, b: Board) -> None:
        cell = self._cell
        ox, oy = self._ox, self._oy
        self.canvas.create_rectangle(
            ox, oy, ox + b.cols * cell, oy + b.rows * cell, fill="#DEBE8A", outline=""
        )
        fs_piece = max(10, int(cell * 0.42))
        fs_terr = max(8, int(cell * 0.28))
        for r in range(b.rows):
            for c in range(b.cols):
                abs_r = b.row_labels[r] - 1 if r < len(b.row_labels) else r
                abs_c = (
                    int(b.col_labels[c]) - 1
                    if c < len(b.col_labels) and b.col_labels[c].isdigit()
                    else c
                )
                tok = b.at(r, c)
                terrain = tok if tok in {"河", "红穴", "黑穴", "红陷", "黑陷"} else self._doushou_terrain(
                    abs_r, abs_c
                )
                left = ox + c * cell
                top = oy + r * cell
                if terrain == "河":
                    bg = "#81D4FA"
                elif terrain.endswith("穴"):
                    bg = "#FFE082"
                elif terrain.endswith("陷"):
                    bg = "#EF9A9A"
                else:
                    bg = "#E8C992"
                self.canvas.create_rectangle(
                    left + 1, top + 1, left + cell - 1, top + cell - 1, fill=bg, outline="#8D6E63"
                )
                cx = left + cell / 2
                cy = top + cell / 2
                if tok.startswith("r") or tok.startswith("b"):
                    red = tok.startswith("r")
                    rad = cell * 0.36
                    self.canvas.create_oval(
                        cx - rad,
                        cy - rad,
                        cx + rad,
                        cy + rad,
                        fill="#FFF8E1" if red else "#212121",
                        outline="",
                    )
                    self.canvas.create_text(
                        cx,
                        cy,
                        text=tok[1:],
                        fill="#C62828" if red else "#FFFFFF",
                        font=("Helvetica", fs_piece, "bold"),
                    )
                elif terrain:
                    self.canvas.create_text(
                        cx, cy, text=terrain, fill="#5D4037", font=("Helvetica", fs_terr)
                    )
                if b.is_last(r, c):
                    self.canvas.create_oval(
                        cx - cell * 0.4,
                        cy - cell * 0.4,
                        cx + cell * 0.4,
                        cy + cell * 0.4,
                        outline="#FF5722",
                        width=3,
                    )

    def _on_click(self, event) -> None:
        b = self.board
        if b is None or self._cell <= 0 or self.on_cell_tap is None:
            return
        if self.style == "xiangqi":
            r = int(round((event.y - self._oy) / self._cell))
            c = int(round((event.x - self._ox) / self._cell))
        else:
            r = int(math.floor((event.y - self._oy) / self._cell))
            c = int(math.floor((event.x - self._ox) / self._cell))
        if 0 <= r < b.rows and 0 <= c < b.cols:
            self.on_cell_tap(r, c)
