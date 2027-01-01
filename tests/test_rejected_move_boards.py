"""Rejected moves and pending undo must not redraw the opponent's board."""

from __future__ import annotations

import unittest

import games
import server


class Conn:
    def __init__(self) -> None:
        self.out: list[str] = []

    def send(self, payload) -> None:
        self.sendall(payload)

    def sendall(self, payload) -> None:
        self.out.append(payload.decode("utf-8") if isinstance(payload, bytes) else str(payload))


class RejectedMoveBoardTests(unittest.TestCase):
    def setUp(self) -> None:
        self.room = "__reject_move_boards__"
        self.black = Conn()
        self.white = Conn()
        self.saved = {
            "clients": dict(server.clients),
            "rooms": {key: set(value) for key, value in server.rooms.items()},
            "owners": dict(server.room_owners),
            "games": dict(server.room_games),
        }
        server.clients.clear()
        server.rooms.clear()
        server.room_owners.clear()
        server.room_games.clear()
        for conn, name in ((self.black, "black"), (self.white, "white")):
            server.clients[conn] = {
                "name": name,
                "rooms": {self.room},
                "current_room": self.room,
                "locale": "zh",
            }
        server.rooms[self.room] = {self.black, self.white}
        server.room_owners[self.room] = self.black
        self.hooks = {
            "persist": server._persist_after_game_change,
            "sync": server._federation_sync_game,
            "end": server._federation_notify_game_end,
            "nudge": server._nudge_game_bots_locked,
            "touch": games.touch_session,
        }
        server._persist_after_game_change = lambda: None
        server._federation_sync_game = lambda _room: None
        server._federation_notify_game_end = lambda _room: None
        server._nudge_game_bots_locked = lambda _game: []
        games.touch_session = lambda _game: None

    def tearDown(self) -> None:
        server._persist_after_game_change = self.hooks["persist"]
        server._federation_sync_game = self.hooks["sync"]
        server._federation_notify_game_end = self.hooks["end"]
        server._nudge_game_bots_locked = self.hooks["nudge"]
        games.touch_session = self.hooks["touch"]
        server.clients.clear()
        server.clients.update(self.saved["clients"])
        server.rooms.clear()
        server.rooms.update(self.saved["rooms"])
        server.room_owners.clear()
        server.room_owners.update(self.saved["owners"])
        server.room_games.clear()
        server.room_games.update(self.saved["games"])

    def _cmd(self, conn: Conn, name: str, payload: str) -> None:
        conn.out.clear()
        server._handle_game(conn, name, self.room, payload)

    def _boards(self, conn: Conn) -> int:
        return sum(1 for line in conn.out if "gomoku 对局" in line)

    def test_out_of_turn_click_does_not_redraw_opponent(self) -> None:
        self._cmd(self.black, "black", "/game new gomoku")
        self._cmd(self.white, "white", "/game join")
        self._cmd(self.black, "black", "/game move 8 8")
        self.white.out.clear()
        self.black.out.clear()
        self._cmd(self.black, "black", "/game move 9 9")
        self.assertTrue(any("不是你的回合" in line for line in self.black.out))
        self.assertEqual(self._boards(self.white), 0)
        self.assertEqual(self._boards(self.black), 0)

    def test_undo_request_does_not_redraw_opponent(self) -> None:
        self._cmd(self.black, "black", "/game new gomoku")
        self._cmd(self.white, "white", "/game join")
        self._cmd(self.black, "black", "/game move 8 8")
        self.white.out.clear()
        self._cmd(self.black, "black", "/game undo")
        self.assertTrue(any("请求悔棋" in line for line in self.white.out))
        self.assertEqual(self._boards(self.white), 0)

    def test_resign_board_includes_winner(self) -> None:
        self._cmd(self.black, "black", "/game new gomoku")
        self._cmd(self.white, "white", "/game join")
        self.white.out.clear()
        self._cmd(self.black, "black", "/game resign")
        board_at = next(i for i, line in enumerate(self.white.out) if "gomoku 对局" in line)
        after = "\n".join(self.white.out[board_at:])
        self.assertIn("认负", after)
        self.assertIn("白胜", after)

    def test_accepted_undo_still_redraws(self) -> None:
        self._cmd(self.black, "black", "/game new gomoku")
        self._cmd(self.white, "white", "/game join")
        self._cmd(self.black, "black", "/game move 8 8")
        self._cmd(self.black, "black", "/game undo")
        self.white.out.clear()
        self._cmd(self.white, "white", "/game undo accept")
        self.assertGreater(self._boards(self.white), 0)


if __name__ == "__main__":
    unittest.main()
