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


# メモリオペランドを読むか書くかの区別。最後のオペランド以外は読むだけである。
READ_ONLY = frozenset(("cmp", "cmpa", "cmpi", "cmpm", "tst", "btst", "chk"))
WRITE_LAST = frozenset(("move", "movea", "moveq", "clr", "movem")) | frozenset(
    "s" + cc for cc in ("t", "f", "hi", "ls", "cc", "cs", "ne", "eq", "vc", "vs", "pl", "mi", "ge", "lt", "gt", "le"))
NO_DATA_ACCESS = frozenset(("lea", "pea", "jmp", "jsr"))
# ビット操作はメモリに対して1バイトだけ読み書きする。capstone は .l の幅を返すことがある。
BIT_OPS = frozenset(("btst", "bset", "bclr", "bchg"))
BIT_OP_MEMORY_SIZE = 1
READ, WRITE = "read", "write"


@dataclass(frozen=True)
class MemRef:
    """メモリオペランド一つ。struct は構造体の基底レジスタ経由、abs は絶対番地と A5 相対。"""

    kind: str  # "struct" または "abs"
    start: int  # struct はオフセット、abs は番地
    modes: frozenset[str]  # READ と WRITE の組み合わせ
    base: str = ""  # struct の基底レジスタ（a4 など）


@dataclass(frozen=True)
class Insn:
    text: str
    access_size: int
    mem_refs: tuple[MemRef, ...]

    def references(self, target: Target, mode: str | None = None) -> bool:
        """メモリオペランドのいずれかが、アクセス幅の範囲に target を含めば真を返す。

        mode に READ か WRITE を渡すと、その向きのアクセスに限る。
        """
        if isinstance(target, StructTarget):
            kind, wanted = "struct", (target.offset,)
        else:
            kind, wanted = "abs", target.addrs
        return any(ref.kind == kind and (mode is None or mode in ref.modes)
                   and ref.start <= w < ref.start + self.access_size
                   for ref in self.mem_refs for w in wanted)


def _operand_modes(mnemonic: str, index: int, operands) -> frozenset[str]:
    base = mnemonic.split(".")[0]
    if base in NO_DATA_ACCESS:
        return frozenset()
    if base in READ_ONLY or index < len(operands) - 1:
        # movem のレジスタリストが前にあれば、後ろのメモリは書き込み先である
        if base == "movem" and operands[0].type == M.M68K_OP_REG_BITS and index == len(operands) - 1:
            return frozenset((WRITE,))
        return frozenset((READ,))
    if base == "movem":
        return frozenset((READ,)) if operands[-1].type == M.M68K_OP_REG_BITS else frozenset((WRITE,))
    if base in WRITE_LAST:
        return frozenset((WRITE,))
    return frozenset((READ, WRITE))


def _memory_operands(mnemonic: str, operands) -> tuple[MemRef, ...]:
    refs: list[MemRef] = []
    for index, op in enumerate(operands):
        modes = _operand_modes(mnemonic, index, operands)
        if op.address_mode in ABSOLUTE_MODES:
            refs.append(MemRef("abs", op.imm & ADDRESS_MASK, modes))
        elif op.address_mode == M.M68K_AM_REGI_ADDR_DISP:
            # capstone の disp は符号付き16ビットで返る。
            if op.mem.base_reg == M.M68K_REG_A5:
                refs.append(MemRef("abs", (A5_BASE + op.mem.disp) & ADDRESS_MASK, modes))
            elif op.mem.base_reg in STRUCT_BASE_REGS:
                refs.append(MemRef("struct", op.mem.disp, modes, f"a{op.mem.base_reg - M.M68K_REG_A0}"))
    return tuple(refs)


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
        mem_refs = _memory_operands(raw.mnemonic, raw.operands)
        return Insn(
            text=f"{raw.mnemonic} {raw.op_str}".strip(),
            access_size=(BIT_OP_MEMORY_SIZE if raw.mnemonic.split(".")[0] in BIT_OPS
                         else raw.op_size.size or DEFAULT_ACCESS_SIZE),
            mem_refs=mem_refs,
        )
