"""Fireflower 形式のパッチファイル（.pat）を読む。

番地はダンプ上の位置である。util.lua の fixaddr が適用時に偶数番地と奇数番地を入れ替えるため、
変更前のバイトはダンプのまま（RomImage.raw）と比べる。
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

PAT_LINE = re.compile(r"^\s*([0-9A-Fa-f]+):\s+([0-9A-Fa-f]{2})\s+([0-9A-Fa-f]{2})\s*$")


@dataclass(frozen=True)
class PatEntry:
    path: Path
    line: int
    addr: int
    before: int
    after: int


@dataclass(frozen=True)
class PatParseError:
    path: Path
    line: int
    text: str


def parse_pat(path: Path) -> tuple[list[PatEntry], list[PatParseError]]:
    entries: list[PatEntry] = []
    errors: list[PatParseError] = []
    for line_no, text in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not text.strip():
            continue
        match = PAT_LINE.match(text)
        if match is None:
            errors.append(PatParseError(path, line_no, text))
            continue
        addr, before, after = (int(group, 16) for group in match.groups())
        entries.append(PatEntry(path, line_no, addr, before, after))
    return entries, errors
