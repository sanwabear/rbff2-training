"""filter 付きの tap について、filter に入っていない同じ番地へのアクセスを ROM から列挙する。

filter は特定の処理だけを狙って PC を絞るため、列挙した命令の多くは意図して除いたものである。
本ツールは判断の材料として一覧を表示するだけであり、終了コードは ROM がないときだけ1になる。
命令の範囲は code_reach.py の再帰降下で求め、起点には Lua ソースの PC を使う。
"""
from __future__ import annotations

import argparse
import os
import sys
from collections import Counter, defaultdict
from pathlib import Path

from code_reach import CodeReach
from lua_refs import (FilterRef, LuaFile, extract_filters, extract_ignore_a5_pcs, extract_pc_compares,
                      extract_rom_writes, load_ram_names)
from m68k_refs import READ, WRITE, AbsTarget, Decoder, StructTarget
from rom_image import load_p1, rom_zip_path

REPO_ROOT = Path(__file__).resolve().parents[2]
LUA_DIR_ENV = "RBFF2_LUA_DIR"
DEFAULT_LUA_DIR = REPO_ROOT / "rbff2training"
RAM_FILE = "ram.lua"
BITS_PER_BYTE = 8
OBJECT_BASE = "a4"  # オブジェクト構造体の基底レジスタ。ほかのレジスタ経由は別の構造体のことが多い
ABS_BASE = "abs"


def _byte_keys(target, width: int) -> list[tuple[str, int]]:
    if isinstance(target, StructTarget):
        return [("struct", target.offset + i) for i in range(width)]
    return [("abs", a + i) for a in target.addrs for i in range(width)]


class AccessIndex:
    """到達した命令のメモリアクセスを、(種類, バイト, 向き) から PC を引けるようにする。"""

    def __init__(self, reach: CodeReach, decoder: Decoder):
        self.text: dict[int, str] = {}
        self.bases: dict[int, set[str]] = defaultdict(set)
        self._index: dict[tuple[str, int, str], set[int]] = defaultdict(set)
        for pc in reach.code:
            insn = decoder.decode(pc)
            if insn is None:
                continue
            self.text[pc] = insn.text
            for ref in insn.mem_refs:
                self.bases[pc].add(ref.base or ABS_BASE)
                for mode in ref.modes:
                    for b in range(ref.start, ref.start + insn.access_size):
                        self._index[(ref.kind, b, mode)].add(pc)

    def accessing(self, target, width: int, mode: str) -> set[int]:
        return set().union(*(self._index.get((kind, b, mode), set()) for kind, b in _byte_keys(target, width)))


def _seeds(files: list[LuaFile], filters: list[FilterRef]) -> tuple[set[int], set[int]]:
    pcs = {r.pc for r in filters}
    for lua in files:
        pcs |= {r.pc for r in extract_ignore_a5_pcs(lua)} | {r.pc for r in extract_pc_compares(lua)}
    hints = {w.addr for lua in files for w in extract_rom_writes(lua)}
    return pcs, hints


def _base_of(index: AccessIndex, pc: int) -> str:
    bases = index.bases[pc]
    for preferred in (OBJECT_BASE, ABS_BASE):
        if preferred in bases:
            return preferred
    return min(bases)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--all", action="store_true", help="A4 と絶対番地以外の基底レジスタ経由の命令も一覧に出す")
    args = parser.parse_args()
    image = load_p1(rom_zip_path(REPO_ROOT))
    if image is None:
        print(f"ROM がない: {rom_zip_path(REPO_ROOT)}")
        return 1
    lua_dir = Path(os.environ.get(LUA_DIR_ENV, DEFAULT_LUA_DIR))
    files = [LuaFile(path) for path in sorted(lua_dir.glob("*.lua"))]
    ram_file = next((lua for lua in files if lua.name == RAM_FILE), None)
    ram_names = load_ram_names(ram_file) if ram_file else {}
    filters = [r for lua in files for r in extract_filters(lua, ram_names)[0]]
    seeds, hints = _seeds(files, filters)
    reach = CodeReach(image.program).explore(sorted(seeds), sorted(hints))
    index = AccessIndex(reach, Decoder(image.program))
    print(f"到達した命令: {len(reach.code)}")

    groups: dict[tuple, set[int]] = defaultdict(set)
    for r in filters:
        groups[(r.file, r.line, r.addr_expr, r.target, r.kind)].add(r.pc)
    skipped, total_extra = 0, 0
    for (file, line, addr_expr, target, kind), pcs in sorted(groups.items(), key=lambda g: (g[0][0], g[0][1])):
        if target is None or kind is None:
            skipped += 1
            continue
        mode = WRITE if kind.startswith("w") else READ
        width = int(kind[2:]) // BITS_PER_BYTE
        extra = sorted(index.accessing(target, width, mode) - pcs)
        by_base = Counter(_base_of(index, pc) for pc in extra)
        shown = [pc for pc in extra if args.all or _base_of(index, pc) in (OBJECT_BASE, ABS_BASE)]
        total_extra += len(extra)
        breakdown = "、".join(f"{b} {n}" for b, n in sorted(by_base.items()))
        print(f"{file}:{line} {kind} {target.describe()}（{addr_expr}） filter {len(pcs)} 件、"
              f"filter 外 {len(extra)} 件（{breakdown or 'なし'}）")
        for pc in shown:
            print(f"    ${pc:06X} {index.text[pc]}")
    print(f"[集計] tap {len(groups) - skipped} 件、filter 外の命令 {total_extra} 件、番地か種類を決められず省略 {skipped} 件")
    return 0


if __name__ == "__main__":
    sys.exit(main())
