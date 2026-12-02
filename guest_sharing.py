"""One-shot guest chat links for users without an SSH key.

The first real page open burns the URL and starts the timer. Refresh is a
new GET, so it fails immediately. A WebSocket ticket lives only in that
first page, so a dropped socket on the same tab can reconnect until time
runs out; a reload cannot.
"""

from __future__ import annotations

import secrets
import threading
import time
from dataclasses import dataclass, field
from typing import Optional

DEFAULT_MINUTES = 5
MIN_MINUTES = 1
MAX_MINUTES = 60  # ponytail: hard cap; longer = longer live-room leak
CHAT_TTL_SEC = DEFAULT_MINUTES * 60
UNUSED_TTL_SEC = 30 * 60
MAX_ACTIVE_PER_CREATOR = 5
MAX_MSG_CHARS = 500
# Agent web prompts need more room than guest chat one-liners.
AGENT_MAX_MSG_CHARS = 8000
# Guest page image uploads (jpeg/png/gif/webp); keep small for short-lived links.
MAX_IMAGE_BYTES = 8 * 1024 * 1024
IMAGE_EXTS = (".jpg", ".jpeg", ".png", ".gif", ".webp")
# Guest push-to-talk voice notes (webm/ogg/m4a/wav/mp3); shorter than images.
MAX_VOICE_BYTES = 4 * 1024 * 1024
AUDIO_EXTS = (".webm", ".weba", ".ogg", ".oga", ".wav", ".mp3", ".m4a", ".aac", ".mp4")
# Optional display remark shown as `~gxxxxxx (备注)` — not an identity nick.
MAX_REMARK_CHARS = 16


def looks_like_image(data: bytes, filename: str = "") -> bool:
    """True if bytes look like a common image (magic) or filename ends with one."""
    if not data:
        return False
    if data[:3] == b"\xff\xd8\xff":
        return True
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return True
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return True
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return True
    name = (filename or "").lower()
    return any(name.endswith(ext) for ext in IMAGE_EXTS)


def image_ext_for(data: bytes, filename: str = "") -> str:
    """Pick a safe extension from magic bytes, else from filename, else .img."""
    if data[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return ".gif"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    name = (filename or "").lower()
    for ext in IMAGE_EXTS:
        if name.endswith(ext):
            return ext
    return ".img"


def looks_like_audio(data: bytes, filename: str = "") -> bool:
    """True if bytes look like a common audio container or filename ends with one."""
    if not data:
        return False
    # EBML / WebM (MediaRecorder audio/webm)
    if data[:4] == b"\x1a\x45\xdf\xa3":
        return True
    # Ogg (Opus/Vorbis)
    if data[:4] == b"OggS":
        return True
    # WAV
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WAVE":
        return True
    # MP3 frame sync or ID3
    if data[:3] == b"ID3" or (len(data) >= 2 and data[0] == 0xFF and (data[1] & 0xE0) == 0xE0):
        return True
    # MP4 / M4A / AAC-in-MP4: ....ftyp
    if len(data) >= 12 and data[4:8] == b"ftyp":
        return True
    name = (filename or "").lower()
    return any(name.endswith(ext) for ext in AUDIO_EXTS)


def audio_ext_for(data: bytes, filename: str = "") -> str:
    """Pick a safe audio extension from magic bytes, else filename, else .webm."""
    if data[:4] == b"\x1a\x45\xdf\xa3":
        return ".webm"
    if data[:4] == b"OggS":
        return ".ogg"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WAVE":
        return ".wav"
    if data[:3] == b"ID3" or (
        len(data) >= 2 and data[0] == 0xFF and (data[1] & 0xE0) == 0xE0
    ):
        return ".mp3"
    if len(data) >= 12 and data[4:8] == b"ftyp":
        brand = data[8:12]
        if brand in (b"M4A ", b"M4B ", b"mp42", b"isom", b"iso2", b"mp41"):
            return ".m4a"
        return ".m4a"
    name = (filename or "").lower()
    for ext in AUDIO_EXTS:
        if name.endswith(ext):
            return ".m4a" if ext == ".mp4" else ext
    return ".webm"
# `~` is not allowed in Linux usernames (admin-add-user.sh), so this can never
# collide with a pubkey account. The rest is random — guests do not pick a nick.
_NICK_ALPHABET = "abcdefghijkmnpqrstuvwxyz23456789"


def random_guest_nick() -> str:
    body = "".join(secrets.choice(_NICK_ALPHABET) for _ in range(6))
    return "~g" + body


def is_guest_nick(name: str) -> bool:
    return (name or "").startswith("~g")


def sanitize_remark(raw: str) -> str:
    """Optional human label for guests. Never becomes the login nick."""
    text = (raw or "").replace("\x00", "")
    text = " ".join(text.split()).strip()
    if not text:
        return ""
    low = text.lower()
    if low.startswith("~") or low.startswith("/"):
        return ""
    for ch in ("[", "]", "(", ")", "{", "}", "|", "/", "\\", "@"):
        text = text.replace(ch, " ")
    text = " ".join(text.split()).strip()
    if not text:
        return ""
    if len(text) > MAX_REMARK_CHARS:
        text = text[:MAX_REMARK_CHARS].rstrip()
    return text


def display_nick(nick: str, remark: str = "") -> str:
    """Chat label: `~gabc123` or `~gabc123 (小明)`."""
    base = (nick or "").strip() or "?"
    note = sanitize_remark(remark)
    if note:
        return f"{base} ({note})"
    return base


# Guests may play via the web UI, which sends /game. Not /game end/on/off.
GUEST_GAME_SUBS = frozenset(
    {
        "help",
        "list",
        "show",
        "seats",
        "join",
        "move",
        "new",
        "resign",
        "draw",
        "undo",
    }
)


def guest_allowed_slash(payload: str) -> bool:
    """True if a guest may send this line (chat, or a playable /game subcommand)."""
    raw = (payload or "").strip()
    if not raw.startswith("/"):
        return True
    parts = raw.split(None, 1)
    if not parts or parts[0].lower() != "/game":
        return False
    rest = parts[1].strip() if len(parts) > 1 else ""
    if not rest:
        return True
    sub = rest.split(None, 1)[0].lower()
    if sub in {"求和"}:
        sub = "draw"
    if sub in {"悔棋"}:
        sub = "undo"
    return sub in GUEST_GAME_SUBS


def parse_minutes(arg: str) -> tuple[Optional[int], str]:
    """Parse `/guest 10`. Returns (minutes, '') or (None, 'usage'|'range')."""
    raw = (arg or "").strip()
    if not raw.isdigit():
        return None, "usage"
    n = int(raw)
    if n < MIN_MINUTES or n > MAX_MINUTES:
        return None, "range"
    return n, ""


def format_remaining(sec: float) -> str:
    """Format leftover seconds as m:ss (or h:mm:ss when >= 1h)."""
    s = max(0, int(sec))
    h, rem = divmod(s, 3600)
    m, r = divmod(rem, 60)
    if h:
        return f"{h}:{m:02d}:{r:02d}"
    return f"{m}:{r:02d}"


# /guest ttl · /agent ttl (and short aliases)
TTL_SUBCOMMANDS = frozenset(
    {"ttl", "left", "remain", "remaining", "剩余", "时间"}
)


@dataclass
class GuestLink:
    token: str
    creator: str
    room: str
    created_at: float
    unused_expires_at: float
    opened_at: float = 0.0
    chat_expires_at: float = 0.0
    ws_ticket: str = ""
    nick: str = ""
    remark: str = ""
    locale: str = "en"
    minutes: int = DEFAULT_MINUTES
    closed: bool = False
    conn: object = None
    kick_started: bool = False
    # "guest" = human invite; "agent" = web chat bridged to local Cursor agent
    kind: str = "guest"
    agent_session: str = ""
    agent_busy: bool = False
    # Latest guest text while a turn is running (overwrite; chat wants newest intent)
    agent_pending: str = ""
    # /tmp/sshchat-agent/<room>/ — set when /agent mints the link
    agent_workspace: str = ""
    # Runtime primary --workspace for agent CLI (/agent cwd); empty = use agent_workspace
    agent_cwd: str = ""
    # ask (default, read-only) | full (restricted shell/write after /agent allow)
    agent_mode: str = "ask"
    agent_full_allowed: bool = False
    # Last private reply text for /agent share
    agent_last_reply: str = ""


@dataclass(eq=False)
class GuestConn:
    """Duck-typed socket: chat bytes become WebSocket JSON text frames.

    eq=False keeps identity hashing so it can live in server.clients / rooms.
    """

    sock: object = None
    closed: bool = False
    _timeout: Optional[float] = None
    lock: threading.Lock = field(default_factory=threading.Lock)

    def attach_sock(self, sock) -> None:
        with self.lock:
            self.sock = sock

    def gettimeout(self):
        return self._timeout

    def settimeout(self, value) -> None:
        self._timeout = value

    def sendall(self, data: bytes) -> None:
        if not data:
            return
        text = data.decode("utf-8", errors="replace")
        if not self.send_json({"t": "line", "s": text}):
            raise OSError("guest disconnected")

    def send(self, data: bytes) -> None:
        self.sendall(data)

    def send_json(self, obj: dict) -> bool:
        if self.closed:
            return False
        try:
            import json

            import piano_ws
        except Exception:
            return False
        raw = piano_ws.encode_frame(
            json.dumps(obj, ensure_ascii=False).encode("utf-8")
        )
        try:
            with self.lock:
                if self.closed or self.sock is None:
                    return False
                self.sock.sendall(raw)
            return True
        except OSError:
            self.closed = True
            return False

    def close(self) -> None:
        with self.lock:
            if self.closed:
                sock = None
            else:
                self.closed = True
                sock = self.sock
                self.sock = None
        if sock is None:
            return
        try:
            import struct

            import piano_ws

            sock.sendall(
                piano_ws.encode_frame(
                    struct.pack("!H", 1000), opcode=piano_ws.OP_CLOSE
                )
            )
        except OSError:
            pass
        try:
            sock.close()
        except OSError:
            pass


class GuestStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.links: dict[str, GuestLink] = {}

    def create(
        self,
        creator: str,
        room: str,
        minutes: int = DEFAULT_MINUTES,
        *,
        kind: str = "guest",
    ) -> Optional[GuestLink]:
        now = time.time()
        kind = "agent" if kind == "agent" else "guest"
        with self._lock:
            self._purge_locked(now)
            active = [
                link
                for link in self.links.values()
                if link.creator == creator
                and link.room == room
                and not link.closed
            ]
            if len(active) >= MAX_ACTIVE_PER_CREATOR:
                return None
            token = secrets.token_urlsafe(24)
            mins = max(MIN_MINUTES, min(MAX_MINUTES, int(minutes)))
            link = GuestLink(
                token=token,
                creator=creator,
                room=room,
                created_at=now,
                unused_expires_at=now + UNUSED_TTL_SEC,
                minutes=mins,
                kind=kind,
            )
            self.links[token] = link
            return link

    def get(self, token: str) -> Optional[GuestLink]:
        with self._lock:
            self._purge_locked(time.time())
            link = self.links.get(token)
            if link is None or link.closed:
                return None
            return link

    def open_once(self, token: str) -> tuple[Optional[GuestLink], str]:
        """First join burns the URL and starts the 5-minute window.

        A later join or a page refresh (GET after this) is ``used``.
        """
        now = time.time()
        with self._lock:
            self._purge_locked(now)
            link = self.links.get(token)
            if link is None or link.closed:
                return None, "gone"
            if link.opened_at:
                return None, "used"
            if now >= link.unused_expires_at:
                link.closed = True
                self.links.pop(token, None)
                return None, "expired"
            link.opened_at = now
            link.chat_expires_at = now + link.minutes * 60
            link.ws_ticket = secrets.token_urlsafe(16)
            link.nick = random_guest_nick()
            return link, ""

    def ws_ok(self, token: str, ticket: str) -> tuple[Optional[GuestLink], str]:
        now = time.time()
        with self._lock:
            self._purge_locked(now)
            link = self.links.get(token)
            if link is None or link.closed:
                return None, "gone"
            if not link.opened_at or not link.ws_ticket:
                return None, "gone"
            try:
                same = secrets.compare_digest(ticket or "", link.ws_ticket)
            except (TypeError, ValueError):
                same = False
            if not same:
                return None, "used"
            if now >= link.chat_expires_at:
                link.closed = True
                return None, "expired"
            return link, ""

    def remaining(self, link: GuestLink, now: Optional[float] = None) -> float:
        now = time.time() if now is None else now
        if not link.opened_at:
            return max(0.0, link.unused_expires_at - now)
        return max(0.0, link.chat_expires_at - now)

    def list_for_creator(
        self, creator: str, room: str, *, kind: Optional[str] = None
    ) -> list[GuestLink]:
        """Live (non-closed, non-purged) links for creator in room, oldest first."""
        now = time.time()
        out: list[GuestLink] = []
        with self._lock:
            self._purge_locked(now)
            for link in self.links.values():
                if (
                    link.creator == creator
                    and link.room == room
                    and not link.closed
                    and (kind is None or link.kind == kind)
                ):
                    out.append(link)
        out.sort(key=lambda L: L.created_at)
        return out

    def close_for_creator(
        self, creator: str, room: str, *, kind: Optional[str] = None
    ) -> list[GuestLink]:
        closed: list[GuestLink] = []
        with self._lock:
            for link in self.links.values():
                if (
                    link.creator == creator
                    and link.room == room
                    and not link.closed
                    and (kind is None or link.kind == kind)
                ):
                    link.closed = True
                    closed.append(link)
        return closed

    def close_token(self, token: str) -> Optional[GuestLink]:
        with self._lock:
            link = self.links.get(token)
            if link is None or link.closed:
                return None
            link.closed = True
            return link

    def find_live_agent(self, room: str) -> Optional[GuestLink]:
        """Newest non-expired agent link in this room (for @bot routing).

        Bot is live as soon as /agent mints the link — no need to open the URL.
        Unopened links expire at unused_expires_at; opened ones at chat_expires_at.
        """
        now = time.time()
        best: Optional[GuestLink] = None

        def _rank(link: GuestLink) -> float:
            return link.opened_at or link.created_at

        with self._lock:
            self._purge_locked(now)
            for link in self.links.values():
                if link.kind != "agent" or link.closed or link.room != room:
                    continue
                if link.opened_at:
                    if link.chat_expires_at and now >= link.chat_expires_at:
                        continue
                elif now >= link.unused_expires_at:
                    continue
                if best is None or _rank(link) >= _rank(best):
                    best = link
        return best

    def cleanup_expired(self) -> None:
        with self._lock:
            self._purge_locked(time.time())

    def _purge_locked(self, now: float) -> None:
        dead = []
        for token, link in self.links.items():
            if link.closed:
                dead.append(token)
                continue
            if not link.opened_at and now >= link.unused_expires_at:
                link.closed = True
                dead.append(token)
            elif link.opened_at and now >= link.chat_expires_at:
                link.closed = True
                dead.append(token)
        for token in dead:
            self.links.pop(token, None)


guest_store = GuestStore()
