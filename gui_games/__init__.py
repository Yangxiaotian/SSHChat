"""Tk GUI board games package (parser + canvas + panel)."""

from .panel import GamePanel
from .parser import detect_header, parse_latest

__all__ = ["GamePanel", "detect_header", "parse_latest"]
