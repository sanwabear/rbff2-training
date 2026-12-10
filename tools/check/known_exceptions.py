"""静的には番地を確かめられない組の例外表。

キーは (PC, 対象の番地) である。例外を足すときは、命令の内容と、番地を確かめられない理由を書く。
"""
from __future__ import annotations

from m68k_refs import AbsTarget, Target

_ROM_TABLE_READ = "movea.l (a0,d7.w),a0。ROM の表を添字で読む。読む番地は実行時に決まる"
_KEY_STRUCT = "A0 はキー入力の構造体（1P $1041AE、2P $1041B2）を指す。A0 の値は実行時に決まる"

KNOWN_EXCEPTIONS: dict[tuple[int, Target], str] = {
    (0x0263AC, AbsTarget((0x1041B0, 0x1041B4))): f"move.b $2(a0),d6。$2(a0) が on1f になる。{_KEY_STRUCT}",
    (0x026390, AbsTarget((0x1041AF, 0x1041B3))): f"move.b $1(a0),d6。$1(a0) が on5f になる。{_KEY_STRUCT}",
    **{(0x05B1B6, AbsTarget((addr,))): _ROM_TABLE_READ for addr in (0x05B1DE, 0x05B1E2, 0x05B1E6, 0x05B1EA)},
}
