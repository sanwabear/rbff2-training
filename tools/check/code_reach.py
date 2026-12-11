"""P1 ROM の中で、命令として到達できる範囲を再帰降下で求める。

起点は、例外ベクタ、ヘッダのジャンプ命令、呼び出し側が渡す PC（Lua ソースの filter など）である。
分岐、サブルーチン呼び出し、PC 相対のジャンプ表をたどり、そのあと次の三つの方法で起点を足して繰り返す。

- ワーク RAM に書き込まれるコードのポインタ（move.l #即値,RAM と lea 番地(pc),An → RAM）
- ROM 全域から拾ったポインタのうち、直前が復帰命令で終わっている番地
- 復帰や無条件分岐の直後の番地

足した起点は試しにたどり、デコードできない命令や既存の命令との重なりに当たったら取り消す。
ROM のバイト列はメモリ上でだけ扱い、結果のファイルを書き出さない。
"""
from __future__ import annotations

import re
import struct
from collections.abc import Iterable

from capstone import CS_ARCH_M68K, CS_MODE_M68K_000, Cs

MAX_INSN_BYTES = 12
CODE_LIMIT = 0x80000  # $80000 以降はデータ領域
MIN_CODE_ADDR = 0x200
MAX_ROUNDS = 12
LONG_TABLE_LIMIT = 256
WORD_TABLE_LIMIT = 128
WORD_TABLE_BACK = 0x4000  # 語の相対表の飛び先は、表より前にこの範囲まで許す
QUICK_STEPS = 6
POINTER_QUICK_STEPS = 8
HINT_BACK = 0x80  # パッチ位置を含む入口を、手前のこの範囲で探す
BIOS_START, BIOS_END = 0xC00000, 0xD00000
BIOS_TABLE_END = 0xC20000
VECTOR_START, VECTOR_END = 0x08, 0x80
DEFAULT_RTE = 0x186
HEADER_JUMPS = (0x122, 0x128, 0x12E, 0x134)
JMP_ABS_L = b"\x4e\xf9"
BRA_OPCODE = 0x60
TERMINATORS = (b"\x4e\x75", b"\x4e\x73", b"\x4e\x77")  # rts、rte、rtr
EMPTY_WORDS = (b"\x00\x00", b"\xff\xff")
RAM_DESTINATIONS = ("(a5)", "$10")

RX_ABS = re.compile(r"^\$([0-9a-f]+)\.[lw]$")
RX_PCD = re.compile(r"^\$([0-9a-f]+)\(pc\)$")
RX_PCX = re.compile(r"\$([0-9a-f]+)\(pc, ?(d\d)\.([wl])\)")
RX_TARGET = re.compile(r"\$([0-9a-f]+)$")
RX_MOVE_IMM = re.compile(r"^#\$([0-9a-f]+), ?(.*)$")
RX_LEA_PC = re.compile(r"^\$([0-9a-f]+)\(pc\), ?(a\d)$")

COND = {"eq", "ne", "cc", "cs", "hi", "ls", "pl", "mi", "ge", "lt", "gt", "le", "vc", "vs", "hs", "lo", "f", "t"}
NOT_BRANCH = {"bset", "bclr", "btst", "bchg", "bfchg", "bfclr", "bfexts", "bfextu", "bfffo", "bfins", "bfset", "bftst", "bkpt"}


def _is_cond_branch(m: str) -> bool:
    if m in NOT_BRANCH or not m.startswith("b") or m in ("bra", "bsr"):
        return False
    return m[1:] in COND


def _is_dbcc(m: str) -> bool:
    return m.startswith("db") and (m[2:] in COND or m in ("dbra", "dbf"))


class CodeReach:
    """program は 68000 から見た並びの ROM。code は 命令の番地 → バイト数 である。"""

    def __init__(self, program: bytes):
        self.rom = program
        self.size = len(program)
        self.code: dict[int, int] = {}
        self._covered = bytearray(self.size)
        self._md = Cs(CS_ARCH_M68K, CS_MODE_M68K_000)
        self._seeds: dict[int, str] = {}
        self._bad: list[tuple[int, str]] = []
        self._work: list[int] = []
        self._journal: tuple[list[int], list[int]] | None = None  # 試しにたどった命令と起点

    # ---- 基本操作
    def _in_rom(self, a: int) -> bool:
        return 0 <= a < self.size

    def _dec(self, a: int):
        if not self._in_rom(a) or a & 1:
            return None
        return next(self._md.disasm(self.rom[a:a + MAX_INSN_BYTES], a), None)

    def _long(self, a: int) -> int:
        return struct.unpack(">I", self.rom[a:a + 4])[0]

    def _sword(self, a: int) -> int:
        return struct.unpack(">h", self.rom[a:a + 2])[0]

    def _plausible(self, v: int) -> bool:
        return v & 1 == 0 and MIN_CODE_ADDR <= v < self.size

    def _quick_valid(self, a: int, steps: int = QUICK_STEPS) -> bool:
        """起点の候補が命令らしく始まるか（steps 個の命令が読め、途中で破綻しないか）。"""
        for _ in range(steps):
            i = self._dec(a)
            if i is None:
                return False
            m = i.mnemonic
            if m.startswith("dc.") or m == "illegal" or (
                    m.startswith("ori") and i.op_str.startswith("#$0,") and self.rom[a:a + 4] == bytes(4)):
                return False
            if m in ("rts", "rte", "rtr", "bra", "jmp"):
                return True
            a += i.size
        return True

    def add_seed(self, a: int, why: str) -> None:
        if a in self.code or a in self._seeds or not self._in_rom(a):
            return
        if a & 1:
            self._bad.append((a, f"odd seed: {why}"))
            return
        self._seeds[a] = why
        if self._journal:
            self._journal[1].append(a)
        self._work.append(a)

    # ---- ジャンプ表
    def _scan_long_table(self, base: int) -> None:
        a, entries = base, []
        while a + 4 <= self.size and len(entries) < LONG_TABLE_LIMIT:
            v = self._long(a)
            if self._plausible(v) and self._quick_valid(v):
                entries.append(v)
            elif BIOS_START <= v < BIOS_TABLE_END and v & 1 == 0:
                entries.append(v)
            else:
                break
            a += 4
        for v in entries:
            self.add_seed(v, f"long table ${base:X}")

    def _scan_word_table(self, base: int) -> None:
        a, entries = base, []
        while a + 2 <= self.size and len(entries) < WORD_TABLE_LIMIT:
            t = base + self._sword(a)
            if not (self._plausible(t) and t > base - WORD_TABLE_BACK and self._quick_valid(t)):
                break
            entries.append(t)
            a += 2
        if len(entries) >= 2:
            for t in entries:
                self.add_seed(t, f"word table ${base:X}")

    def _follow_pc_tables(self, base_m: str, m: str, ops: str) -> None:
        for mt in RX_PCX.finditer(ops):
            table = int(mt.group(1), 16)
            if base_m in ("jmp", "jsr"):
                t = table
                while (j := self._dec(t)) is not None and (j.mnemonic.startswith("bra") or j.mnemonic.startswith("jmp")):
                    self.add_seed(t, f"jump table ${table:X}")
                    t += j.size
            elif base_m == "movea" or (base_m == "move" and ".l" in m):
                self._scan_long_table(table)
            elif base_m in ("move", "movea") and ".w" in m:
                self._scan_word_table(table)

    # ---- たどる
    def _run(self) -> None:
        while self._work:
            a = self._work.pop()
            while a not in self.code and self._in_rom(a):
                i = self._dec(a)
                if (i is None or i.mnemonic.startswith("dc.") or (i.mnemonic == "illegal" and a not in self._seeds)
                        or self.rom[a:a + 2] in EMPTY_WORDS):
                    self._bad.append((a, "undecodable"))
                    break
                if any(self._covered[a:a + i.size]):
                    self._bad.append((a, "overlap"))
                    break
                self.code[a] = i.size
                self._covered[a:a + i.size] = b"\x01" * i.size
                if self._journal:
                    self._journal[0].append(a)
                a = self._step(a, i)
                if a is None:
                    break

    def _step(self, a: int, i) -> int | None:
        """命令 i の次にたどる番地を返す。流れが止まる命令なら None を返す。"""
        m, ops = i.mnemonic, i.op_str
        base_m = m.split(".")[0]
        nxt = a + i.size
        self._follow_pc_tables(base_m, m, ops)
        if base_m in ("rts", "rte", "rtr", "illegal"):
            return None
        if base_m == "bra":
            if ops.startswith("$"):
                self.add_seed(int(ops.lstrip("$"), 16), f"bra ${a:X}")
            return None
        if base_m == "bsr" or _is_cond_branch(base_m) or _is_dbcc(base_m):
            if tm := RX_TARGET.search(ops):
                self.add_seed(int(tm.group(1), 16), f"{base_m} ${a:X}")
            return nxt
        if base_m in ("jmp", "jsr"):
            target = None
            if ma := RX_ABS.match(ops.strip()):
                target = int(ma.group(1), 16)
            elif mp := RX_PCD.match(ops.strip()):
                target = int(mp.group(1), 16)
            if target is not None and not BIOS_START <= target < BIOS_END:
                self.add_seed(target, f"{base_m} ${a:X}")
            return None if base_m == "jmp" else nxt
        return nxt

    def _trial(self, seed: int, why: str) -> bool:
        """起点を試しにたどり、デコードできない命令や重なりに当たったら取り消す。"""
        if seed in self.code or not self._in_rom(seed) or seed & 1:
            return False
        bad_before = len(self._bad)
        self._journal = ([], [])
        self._work.clear()
        self.add_seed(seed, why)
        self._run()
        reached, seeds = self._journal
        self._journal = None
        if len(self._bad) > bad_before or seed not in self.code:
            for a in reached:
                size = self.code.pop(a)
                self._covered[a:a + size] = bytes(size)
            for s in seeds:
                self._seeds.pop(s, None)
            del self._bad[bad_before:]
            self._work.clear()
            return False
        return True

    # ---- 起点を足す三つの方法
    def _ram_pointers(self) -> list[int]:
        found = []
        for a in sorted(self.code):
            i = self._dec(a)
            base_m = i.mnemonic.split(".")[0]
            if base_m == "move" and i.mnemonic.endswith(".l") and (mt := RX_MOVE_IMM.match(i.op_str)):
                v, dst = int(mt.group(1), 16), mt.group(2)
                if self._plausible(v) and any(d in dst for d in RAM_DESTINATIONS) and self._quick_valid(v, POINTER_QUICK_STEPS):
                    found.append(v)
            elif base_m == "lea" and (ml := RX_LEA_PC.match(i.op_str)):
                v, reg = int(ml.group(1), 16), ml.group(2)
                j = self._dec(a + i.size)
                if (j and j.mnemonic.startswith("move") and j.op_str.startswith(reg + ",")
                        and any(d in j.op_str for d in RAM_DESTINATIONS)
                        and self._plausible(v) and self._quick_valid(v, POINTER_QUICK_STEPS)):
                    found.append(v)
        return found

    def _harvest(self) -> None:
        for p in range(0, self.size - 3, 2):
            if self._covered[p]:
                continue
            v = self._long(p)
            if v & 1 or not MIN_CODE_ADDR <= v < CODE_LIMIT or v in self.code or v in self._seeds:
                continue
            if self.rom[v - 2:v] in TERMINATORS:
                self._trial(v, f"harvest ${p:X}")

    def _after_terminators(self) -> None:
        ends = [a for a in sorted(self.code)
                if self.rom[a:a + 2] in TERMINATORS or self.rom[a:a + 2] == JMP_ABS_L or self.rom[a] == BRA_OPCODE]
        for a in ends:
            n = a + self.code[a]
            if n < CODE_LIMIT and n not in self.code and not self._covered[n] and n not in self._seeds:
                self._trial(n, f"after ${a:X}")

    def _resolve_hint(self, p: int) -> None:
        """パッチ位置 p を含むよう、手前の復帰命令の直後から入口を探す。"""
        if self._covered[p]:
            return
        start = max(MIN_CODE_ADDR, p - HINT_BACK) & ~1
        for s in range(start, (p & ~1) + 2, 2):
            if self._covered[s] or not (s == (p & ~1) or self.rom[s - 2:s] in TERMINATORS):
                continue
            if self._trial(s, f"hint ${p:X}") and self._covered[p]:
                return

    def explore(self, seeds: Iterable[int], hints: Iterable[int] = ()) -> "CodeReach":
        for off in range(VECTOR_START, VECTOR_END, 4):
            v = self._long(off)
            if self._plausible(v) and v != DEFAULT_RTE:
                self.add_seed(v, f"vector ${off:X}")
        self.add_seed(DEFAULT_RTE, "default RTE")
        for off in HEADER_JUMPS:
            if self.rom[off:off + 2] == JMP_ABS_L:
                self.add_seed(off, f"header jump ${off:X}")
        for pc in seeds:
            self.add_seed(pc, "script pc")
        self._run()
        for _ in range(MAX_ROUNDS):
            before = len(self.code)
            for v in self._ram_pointers():
                if v not in self.code and v not in self._seeds:
                    self._trial(v, "ram pointer")
            self._harvest()
            self._after_terminators()
            if len(self.code) == before:
                break
        for p in hints:
            self._resolve_hint(p)
        return self

    def covers(self, addr: int) -> bool:
        return 0 <= addr < self.size and bool(self._covered[addr])
