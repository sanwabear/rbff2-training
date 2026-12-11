"""m68k_refs の読み書きの判定と、code_reach の再帰降下を、合成の命令列で確かめる。"""
from __future__ import annotations

import unittest

from code_reach import CodeReach
from m68k_refs import READ, WRITE, AbsTarget, Decoder, StructTarget

# 命令のバイト列（68000 から見た並び）
MOVE_IMM_TO_A4 = bytes.fromhex("197C00FF00B1")  # move.b #$ff, $b1(a4)
ADD_TO_A1 = bytes.fromhex("D1290002")  # add.b d0, $2(a1)
TST_A4 = bytes.fromhex("4A2C0010")  # tst.b $10(a4)
BTST_A5 = bytes.fromhex("082D0007F765")  # btst #7, -$89b(a5)
MOVE_FROM_A1 = bytes.fromhex("10290002")  # move.b $2(a1), d0
LEA_A4 = bytes.fromhex("41EC0010")  # lea $10(a4), a0
CLR_A4 = bytes.fromhex("422C00B1")  # clr.b $b1(a4)
NOP, RTS = bytes.fromhex("4E71"), bytes.fromhex("4E75")


def modes(code: bytes, target) -> tuple[bool, bool]:
    insn = Decoder(code).decode(0)
    return insn.references(target, READ), insn.references(target, WRITE)


class AccessModeTest(unittest.TestCase):
    def test_move_writes_destination(self):
        self.assertEqual(modes(MOVE_IMM_TO_A4, StructTarget(0xB1)), (False, True))

    def test_add_reads_and_writes_destination(self):
        self.assertEqual(modes(ADD_TO_A1, StructTarget(0x02)), (True, True))

    def test_tst_only_reads(self):
        self.assertEqual(modes(TST_A4, StructTarget(0x10)), (True, False))

    def test_source_is_read(self):
        self.assertEqual(modes(MOVE_FROM_A1, StructTarget(0x02)), (True, False))

    def test_clr_writes(self):
        self.assertEqual(modes(CLR_A4, StructTarget(0xB1)), (False, True))

    def test_lea_does_not_access(self):
        self.assertEqual(modes(LEA_A4, StructTarget(0x10)), (False, False))

    def test_bit_operation_touches_one_byte(self):
        insn = Decoder(BTST_A5).decode(0)
        self.assertEqual(insn.access_size, 1)
        self.assertTrue(insn.references(AbsTarget((0x107765,)), READ))
        self.assertFalse(insn.references(AbsTarget((0x107766,)), READ))

    def test_base_register_is_recorded(self):
        self.assertEqual(Decoder(ADD_TO_A1).decode(0).mem_refs[0].base, "a1")


class CodeReachTest(unittest.TestCase):
    ROM_SIZE = 0x400
    VECTOR = 0x0C
    ENTRY = 0x200

    def rom(self) -> bytearray:
        rom = bytearray(self.ROM_SIZE)
        rom[self.VECTOR:self.VECTOR + 4] = self.ENTRY.to_bytes(4, "big")
        return rom

    def test_follows_subroutine_call(self):
        rom = self.rom()
        # $200: bsr.b $206 / rts / (データ) / $206: nop / rts
        rom[0x200:0x208] = bytes.fromhex("6104") + RTS + bytes.fromhex("FFFF") + NOP
        rom[0x208:0x20A] = RTS
        reach = CodeReach(bytes(rom)).explore(())
        self.assertEqual(sorted(reach.code), [0x200, 0x202, 0x206, 0x208])
        self.assertFalse(reach.covers(0x204))

    def test_script_pc_is_a_seed(self):
        rom = self.rom()
        rom[0x200:0x202] = RTS
        rom[0x300:0x304] = NOP + RTS
        reach = CodeReach(bytes(rom)).explore((0x300,))
        self.assertIn(0x302, reach.code)


if __name__ == "__main__":
    unittest.main()
