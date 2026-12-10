"""68000 の命令をデコードし、命令が特定の番地を参照するかを判定する。"""
from __future__ import annotations

from dataclasses import dataclass

from capstone import CS_ARCH_M68K, CS_MODE_M68K_000, Cs
from capstone import m68k as M

# ゲームは lea $108000.l,a5 で A5 を固定する。d16(a5) の実効アドレスは A5_BASE + d16 である。
A5_BASE = 0x108000
ADDRESS_MASK = 0xFFFFFF
MAX_INSN_BYTES = 10
# capstone が幅を返さない命令（jsr など）は、1バイトの参照として扱う。
DEFAULT_ACCESS_SIZE = 1
# 構造体の基底に使われうるアドレスレジスタ。A5 はワーク RAM 固定、A7 はスタックのため除く。
STRUCT_BASE_REGS = frozenset(M.M68K_REG_A0 + i for i in (0, 1, 2, 3, 4, 6))
ABSOLUTE_MODES = frozenset((M.M68K_AM_ABSOLUTE_DATA_SHORT, M.M68K_AM_ABSOLUTE_DATA_LONG))


@dataclass(frozen=True)
class StructTarget:
    """プレイヤー構造体（1P $100400、2P $100500）の先頭からのオフセット。"""

    offset: int

    def describe(self) -> str:
        return f"obj+${self.offset:02X}"


@dataclass(frozen=True)
class AbsTarget:
    """絶対番地。1P と 2P で番地が違う場合は複数持つ。"""

    addrs: tuple[int, ...]

    def describe(self) -> str:
        return "/".join(f"${a:06X}" for a in self.addrs)


Target = StructTarget | AbsTarget


@dataclass(frozen=True)
class Insn:
    text: str
    struct_offsets: tuple[int, ...]  # 構造体の基底レジスタ経由で参照するオフセット
    abs_addrs: tuple[int, ...]  # 絶対番地と A5 相対で参照する番地
    access_size: int

    def references(self, target: Target) -> bool:
        """メモリオペランドのいずれかが、アクセス幅の範囲に target を含めば真を返す。"""
        if isinstance(target, StructTarget):
            starts, wanted = self.struct_offsets, (target.offset,)
        else:
            starts, wanted = self.abs_addrs, target.addrs
        return any(start <= w < start + self.access_size for start in starts for w in wanted)


def _memory_operands(operands) -> tuple[tuple[int, ...], tuple[int, ...]]:
    struct_offsets: list[int] = []
    abs_addrs: list[int] = []
    for op in operands:
        if op.address_mode in ABSOLUTE_MODES:
            abs_addrs.append(op.imm & ADDRESS_MASK)
        elif op.address_mode == M.M68K_AM_REGI_ADDR_DISP:
            # capstone の disp は符号付き16ビットで返る。
            if op.mem.base_reg == M.M68K_REG_A5:
                abs_addrs.append((A5_BASE + op.mem.disp) & ADDRESS_MASK)
            elif op.mem.base_reg in STRUCT_BASE_REGS:
                struct_offsets.append(op.mem.disp)
    return tuple(struct_offsets), tuple(abs_addrs)


class Decoder:
    def __init__(self, program: bytes):
        self._program = program
        self._md = Cs(CS_ARCH_M68K, CS_MODE_M68K_000)
        self._md.detail = True

    def decode(self, pc: int) -> Insn | None:
        """命令として読めない位置（奇数番地、未定義命令、ROM の範囲外）では None を返す。"""
        if pc % 2 or not 0 <= pc < len(self._program):
            return None
        raw = next(self._md.disasm(self._program[pc:pc + MAX_INSN_BYTES], pc), None)
        # capstone は未定義のワードを dc.w として返すため、不正な命令として扱う。
        if raw is None or raw.mnemonic.startswith("dc."):
            return None
        struct_offsets, abs_addrs = _memory_operands(raw.operands)
        return Insn(
            text=f"{raw.mnemonic} {raw.op_str}".strip(),
            struct_offsets=struct_offsets,
            abs_addrs=abs_addrs,
            access_size=raw.op_size.size or DEFAULT_ACCESS_SIZE,
        )
