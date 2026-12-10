"""P1 ROM を zip から読み込む。ROM のバイト列はメモリ上でだけ扱い、ファイルへ書き出さない。"""
from __future__ import annotations

import os
import zipfile
from dataclasses import dataclass
from pathlib import Path

ROM_ZIP_ENV = "RBFF2_ROM_ZIP"
DEFAULT_ROM_ZIP = Path("game") / "rbff2h.zip"
P1_MEMBER = "240-pg1.p1"
P1_SIZE = 0x100000


@dataclass(frozen=True)
class RomImage:
    """raw はダンプのまま（16ビット単位でバイトスワップ済み）、program は 68000 から見た並び。"""

    raw: bytes
    program: bytes

    def read_be(self, addr: int, size: int) -> int:
        return int.from_bytes(self.program[addr:addr + size], "big")


def rom_zip_path(repo_root: Path) -> Path:
    configured = os.environ.get(ROM_ZIP_ENV)
    return Path(configured) if configured else repo_root / DEFAULT_ROM_ZIP


def swap16(data: bytes) -> bytes:
    swapped = bytearray(len(data))
    swapped[0::2] = data[1::2]
    swapped[1::2] = data[0::2]
    return bytes(swapped)


def load_p1(zip_path: Path) -> RomImage | None:
    """zip がなければ None を返す。zip があるのに中身が不正なら例外を送出する。"""
    if not zip_path.is_file():
        return None
    with zipfile.ZipFile(zip_path) as archive:
        try:
            raw = archive.read(P1_MEMBER)
        except KeyError as exc:
            raise ValueError(f"{zip_path} に {P1_MEMBER} がない") from exc
    if len(raw) != P1_SIZE:
        raise ValueError(f"{P1_MEMBER} のサイズが {len(raw)} バイトであり、{P1_SIZE} バイトではない")
    return RomImage(raw=raw, program=swap16(raw))
