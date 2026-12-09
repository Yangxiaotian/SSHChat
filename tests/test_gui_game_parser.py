"""Parser tests for Tk gui_games (sample [*] board dumps)."""

from __future__ import annotations

import unittest

from gui_games.models import GameKind
from gui_games.parser import detect_header, parse_latest


class GuiGameParserTest(unittest.TestCase):
    def test_xiangqi_parses_ten_by_nine(self) -> None:
        lines = """
xiangqi 对局（playing）  红：alice   黑：bob
   1   2   3   4   5   6   7   8   9     ← 黑方 1～9
  图例：+红  -黑  !上一步  ·空  （请用等宽字体）
   -车 -马 -象 -士 -将 -士 -象 *   -车 
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   ·   -炮 ·   ·   ·   ·   !马 -炮 ·   
   -卒 ·   -卒 ·   -卒 ·   -卒 ·   -卒 
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
               楚河汉界
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   +兵 ·   +兵 ·   +兵 ·   +兵 ·   +兵 
   ·   +炮 ·   ·   +炮 ·   ·   ·   ·   
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   +车 +马 +相 +仕 +帅 +仕 +相 +马 +车 
   九  八  七  六  五  四  三  二  一    ← 红方纵线 九…一（右为一）
  上一步：马8进7
轮到 红方 alice 走子
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual(GameKind.XIANGQI, snap.kind)
        self.assertEqual(10, snap.board.rows)
        self.assertEqual(9, snap.board.cols)
        self.assertEqual("alice", snap.turn_name)
        self.assertTrue(any(c == "r帅" for c in snap.board.cells))
        self.assertTrue(any(c == "b将" for c in snap.board.cells))
        self.assertEqual("b马", snap.board.at(2, 6))
        self.assertTrue(snap.board.is_last(2, 6))

    def test_xiangqi_last_move_keeps_side_prefix(self) -> None:
        lines = """
xiangqi 对局（playing）  红：alice   黑：bob
   1   2   3   4   5   6   7   8   9
  -车 -马 -象 -士 -将 -士 -象 -马 -车 
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   ·   -炮 ·   ·   ·   ·   ·   -炮 ·   
   -卒 ·   -卒 ·   -卒 ·   -卒 ·   -卒 
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   +兵 ·   +兵 ·   +兵 ·   +兵 ·   +兵 
   ·   +炮 ·   ·   ·   ·   !-马 +炮 ·   
   ·   ·   ·   ·   ·   ·   ·   ·   ·   
   +车 +马 +相 +仕 +帅 +仕 +相 +马 +车 
轮到 红方 alice 走子
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual("b马", snap.board.at(7, 6))
        self.assertTrue(snap.board.is_last(7, 6))
        self.assertTrue(snap.board.at(7, 6).startswith("b"))

    def test_gomoku_parses_fifteen(self) -> None:
        lines = """
gomoku 对局（playing）  黑：alice   白：bob
    1  2  3  4  5  6  7  8  9 10 11 12 13 14 15 
 1  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 2  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 3  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 4  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 5  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 6  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 7  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
 8  .  .  .  .  .  .  .  # (o) .  .  .  .  .  . 
 9  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
10  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
11  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
12  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
13  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
14  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
15  .  .  .  .  .  .  .  .  .  .  .  .  .  .  . 
    1  2  3  4  5  6  7  8  9 10 11 12 13 14 15 
  上一步：(8, 9)
轮到 黑方 alice 落子
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual(GameKind.GOMOKU, snap.kind)
        self.assertEqual(15, snap.board.rows)
        self.assertEqual("B", snap.board.at(7, 7))
        self.assertEqual("W", snap.board.at(7, 8))
        self.assertTrue(snap.board.is_last(7, 8))

    def test_doushou_keeps_terrain(self) -> None:
        lines = """
doushou 对局（playing）  红：alice   黑：bob
斗兽棋棋盘（7列×9行，+红 -黑，!上一步）
     1   2   3   4   5   6   7  
 1  -狮  ·   黑陷  黑穴  黑陷  ·   -虎 
 2  ·   -狗  ·   黑陷  ·   -猫  ·  
 3  -鼠  ·   -豹  ·   -狼  ·   -象 
 4  ·   河   河   ·   河   河   ·  
 5  ·   河   河   ·   河   河   ·  
 6  ·   河   河   ·   河   河   ·  
 7  +象  ·   +狼  ·   +豹  ·   +鼠 
 8  ·   +猫  ·   红陷  ·   +狗  ·  
 9  +虎  ·   红陷  红穴  红陷  ·   +狮 
图例：红穴/黑穴=兽穴；红陷/黑陷=陷阱；河=河流。坐标为 行 列（全局，左上仍为 1,1）。
轮到 红方 alice 行棋
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual(GameKind.DOUSHOU, snap.kind)
        self.assertEqual(9, snap.board.rows)
        self.assertEqual(7, snap.board.cols)
        self.assertEqual("黑穴", snap.board.at(0, 3))
        self.assertEqual("黑陷", snap.board.at(0, 2))
        self.assertEqual("河", snap.board.at(3, 1))
        self.assertEqual("红穴", snap.board.at(8, 3))
        self.assertEqual("红陷", snap.board.at(8, 2))
        self.assertEqual("b狮", snap.board.at(0, 0))
        self.assertEqual("r鼠", snap.board.at(6, 6))

    def test_darkchess_parses_four_by_eight(self) -> None:
        lines = """
darkchess 对局（playing）  玩家1：alice  玩家2：bob
阵营：P1 红  P2 黑
暗棋棋盘（4×8，+红 -黑，汉字子名，?未翻，.空，!上一步）
      1   2   3   4   5   6   7   8
 1  +将   ?   ?   ?   ?   ?   ?   ?
 2    ?   ?   .   !-卒 ?   ?   ?   ?
 3    ?   ?   ?   ?   ?   ?   ?   ?
 4    ?   ?   ?   ?   ?   ?   ?   ?
图例：+红 -黑 将士象车马炮卒；?未翻开 .空位；!上一步相关格；坐标为 行 列（1 起算）。
轮到：alice（玩家1）
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual(GameKind.DARKCHESS, snap.kind)
        self.assertEqual(4, snap.board.rows)
        self.assertEqual(8, snap.board.cols)
        self.assertEqual("r将", snap.board.at(0, 0))
        self.assertEqual("?", snap.board.at(0, 1))
        self.assertEqual("", snap.board.at(1, 2))
        self.assertEqual("b卒", snap.board.at(1, 3))
        self.assertTrue(snap.board.is_last(1, 3))
        self.assertEqual("red", snap.players.get("p1side"))
        self.assertEqual("black", snap.players.get("p2side"))
        self.assertEqual("alice", snap.turn_name)

    def test_detect_headers(self) -> None:
        h = detect_header("xiangqi 对局（playing）")
        self.assertIsNotNone(h)
        assert h is not None
        self.assertEqual(GameKind.XIANGQI, h[0])
        h = detect_header("gomoku 对局（playing）")
        self.assertIsNotNone(h)
        assert h is not None
        self.assertEqual(GameKind.GOMOKU, h[0])
        h = detect_header("reversi game (playing)")
        self.assertIsNotNone(h)
        assert h is not None
        self.assertEqual(GameKind.REVERSI, h[0])
        h = detect_header("darkchess 对局（playing）")
        self.assertIsNotNone(h)
        assert h is not None
        self.assertEqual(GameKind.DARKCHESS, h[0])
        self.assertIsNone(detect_header("德州扑克 状态：进行中"))

    def test_chess_parses_eight(self) -> None:
        lines = """
chess 对局（playing）  白：alice   黑：bob
  a b c d e f g h
8 ♜ ♞ ♝ ♛ ♚ ♝ ♞ ♜
7 ♟ ♟ ♟ ♟ ♟ ♟ ♟ ♟
6 · · · · · · · ·
5 · · · · · · · ·
4 · · · · · · · ·
3 · · · · · · · ·
2 ♙ ♙ ♙ ♙ ♙ ♙ ♙ ♙
1 ♖ ♘ ♗ ♕ ♔ ♗ ♘ ♖
  a b c d e f g h
轮到 白方 alice 行棋
""".strip().splitlines()
        snap = parse_latest(lines, "alice")
        self.assertIsNotNone(snap)
        assert snap is not None and snap.board is not None
        self.assertEqual(GameKind.CHESS, snap.kind)
        self.assertEqual(8, snap.board.rows)
        self.assertEqual("♔", snap.board.at(7, 4))
        self.assertEqual("♚", snap.board.at(0, 4))
        self.assertEqual("alice", snap.turn_name)


if __name__ == "__main__":
    unittest.main()
