import unittest

from games import create_game
from tests.test_new_games_common import DummyConn


class ReversiGameTests(unittest.TestCase):
    def setUp(self):
        self.black = DummyConn("black")
        self.white = DummyConn("white")
        self.game = create_game("reversi", self.black, "black")
        self.game.try_join(self.white, "white")

    def test_opening_flips_bracketed_piece_and_changes_turn(self):
        self.assertEqual(self.game.try_move(self.black, "3 4")[0], [])
        self.assertEqual(self.game.board[2][3], 1)
        self.assertEqual(self.game.board[3][3], 1)
        self.assertEqual(self.game.turn, 2)

    def test_occupied_or_non_flipping_move_is_rejected_without_mutation(self):
        before = [row[:] for row in self.game.board]
        error, _, _ = self.game.try_move(self.black, "4 4")
        self.assertTrue(error)
        self.assertEqual(self.game.board, before)

    def test_two_consecutive_passes_end_as_score_result(self):
        self.game.board = [[1] * 8 for _ in range(8)]
        self.game.turn = 1
        _, _, first_done = self.game.try_move(self.black, "pass")
        self.assertFalse(first_done)
        _, _, second_done = self.game.try_move(self.white, "pass")
        self.assertTrue(second_done)

    def test_show_marks_last_move_for_both_players(self):
        self.assertEqual(self.game.try_move(self.black, "3 4")[0], [])
        black_view = "\n".join(self.game.show(self.black))
        white_view = "\n".join(self.game.show(self.white))
        guest_view = "\n".join(self.game.show())
        self.assertIn("(#)", black_view)
        self.assertIn("(#)", white_view)
        self.assertIn("(#)", guest_view)
        self.assertIn("上一步：(3, 4)", black_view)

    def test_show_marks_white_last_with_parens(self):
        self.assertEqual(self.game.try_move(self.black, "3 4")[0], [])
        self.assertEqual(self.game.try_move(self.white, "3 3")[0], [])
        view = "\n".join(self.game.show(self.black))
        self.assertIn("(o)", view)
        self.assertIn("上一步：(3, 3)", view)

    def test_column_header_aligns_above_stones(self):
        from games import _reversi_render

        board = [[0] * 8 for _ in range(8)]
        board[0][0] = 1
        board[0][7] = 2
        hdr, row1, *_ = _reversi_render(board)
        # Digits and stone glyphs share the same columns within each 3-wide cell.
        for col in range(8):
            digit_i = 3 + col * 3 + 1  # rightmost char of "{i:>2} "
            stone_i = 3 + col * 3 + 1
            self.assertEqual(hdr[digit_i], str(col + 1))
            self.assertIn(row1[stone_i], "#o.")


if __name__ == "__main__":
    unittest.main()
