"""mame_mock.lua の振る舞いを、MAME の Lua エンジンのソースから読み取った仕様と照合する。

ROM には小さな合成のバイト列を使い、実際の ROM がなくても実行できる。
"""
from __future__ import annotations

import unittest

from lupa import lua54

from mock_runtime import BOTH, MOCK_DIR, MockMame, load_api

FAKE_ROM = bytes(range(256)) * 16  # $000〜$FFF
SPACE = 'manager.machine.devices[":maincpu"].spaces["program"]'


class MockTestCase(unittest.TestCase):
    strict = True

    def setUp(self):
        self.mock = MockMame(rom=FAKE_ROM, strict=self.strict).__enter__()
        self.lua = self.mock.lua
        self.ctl = self.mock.ctl
        self.lua.execute(f"space = {SPACE}")

    def tearDown(self):
        self.mock.__exit__(None, None, None)

    def run_lua(self, code: str):
        return self.lua.execute(code)

    def taps(self, mode: str, start: int, end: int, name: str = "t"):
        """tap の呼び出しを (offset, data, mask) の列として集める。"""
        self.run_lua(f"""
			calls_{name} = {{}}
			tap_{name} = space:install_{mode}_tap({start}, {end}, "{name}", function(offset, data, mask)
				table.insert(calls_{name}, {{ offset, data, mask }})
			end)""")
        return lambda: [tuple(c.values()) for c in self.lua.globals()[f"calls_{name}"].values()]


class ApiCatalogTest(MockTestCase):
    def test_unknown_member_fails(self):
        with self.assertRaisesRegex(lua54.LuaError, "MAME の screen_dev に draw_circle はない"):
            self.run_lua('manager.machine.screens:at(1):draw_circle(0, 0, 1)')

    def test_member_of_one_version_fails(self):
        # machine.phase は 0.289 で追加され、0.260 にはない
        with self.assertRaisesRegex(lua54.LuaError, "machine.phase は 0289 にしかない"):
            self.run_lua("local _ = manager.machine.phase")

    def test_method_needs_colon(self):
        with self.assertRaisesRegex(lua54.LuaError, "':' で呼んでいない"):
            self.run_lua("space.read_u8(0)")

    def test_emu_functions_use_dot(self):
        self.assertEqual(self.lua.eval("emu.romname()"), "rbff2h")

    def test_base_class_members_are_inherited(self):
        api = load_api()
        self.assertEqual(api["screen_dev"]["tag"], BOTH)  # device の tag
        self.assertEqual(api["emu"]["register_start"], "0260")


class BusTest(MockTestCase):
    def test_byte_write_masks(self):
        calls = self.taps("write", 0x100400, 0x100401)
        self.run_lua("space:write_u8(0x100400, 0x12) space:write_u8(0x100401, 0x34)")
        self.assertEqual(calls(), [(0x100400, 0x1200, 0xFF00), (0x100400, 0x0034, 0x00FF)])
        self.assertEqual(self.ctl.peek(0x100400, 2), 0x1234)

    def test_long_write_splits_high_word_first(self):
        calls = self.taps("write", 0x100400, 0x100403)
        self.run_lua("space:write_u32(0x100400, 0x11223344)")
        self.assertEqual(calls(), [(0x100400, 0x1122, 0xFFFF), (0x100402, 0x3344, 0xFFFF)])

    def test_unaligned_word_read(self):
        self.ctl.poke(0x100400, 4, 0x11223344)
        calls = self.taps("read", 0x100400, 0x100403)
        self.assertEqual(self.lua.eval("space:read_u16(0x100401)"), 0x2233)
        self.assertEqual(calls(), [(0x100400, 0x1122, 0x00FF), (0x100402, 0x3344, 0xFF00)])

    def test_tap_return_value_replaces_data(self):
        self.run_lua("""space:install_read_tap(0x100400, 0x100401, "r", function(offset, data, mask) return 0xBEEF end)
			space:install_write_tap(0x100402, 0x100403, "w", function(offset, data, mask) return data + 1 end)
			space:write_u16(0x100402, 0x1000)""")
        self.assertEqual(self.lua.eval("space:read_u16(0x100400)"), 0xBEEF)
        self.assertEqual(self.ctl.peek(0x100402, 2), 0x1001)

    def test_tap_order(self):
        # 書き込みは新しい tap から、読み出しは古い tap から呼ぶ
        self.run_lua("""order = {}
			for _, name in ipairs({ "old", "new" }) do
				space:install_write_tap(0x100400, 0x100401, name, function() table.insert(order, "w" .. name) end)
				space:install_read_tap(0x100400, 0x100401, name, function() table.insert(order, "r" .. name) end)
			end
			space:write_u16(0x100400, 0) space:read_u16(0x100400)""")
        self.assertEqual(list(self.lua.globals().order.values()), ["wnew", "wold", "rold", "rnew"])

    def test_reinstall_makes_tap_newest(self):
        self.run_lua("""order = {}
			local old = space:install_write_tap(0x100400, 0x100401, "old", function() table.insert(order, "old") end)
			space:install_write_tap(0x100400, 0x100401, "new", function() table.insert(order, "new") end)
			old:reinstall()
			space:write_u16(0x100400, 0)""")
        self.assertEqual(list(self.lua.globals().order.values()), ["old", "new"])

    def test_remove_and_reinstall(self):
        calls = self.taps("write", 0x100400, 0x100401)
        self.run_lua("tap_t:remove() space:write_u8(0x100400, 1) tap_t:reinstall() space:write_u8(0x100400, 2)")
        self.assertEqual(calls(), [(0x100400, 0x0200, 0xFF00)])

    def test_rom_ignores_normal_write(self):
        self.run_lua("space:write_u8(0x10, 0xAA) space:write_direct_u8(0x11, 0xBB)")
        self.assertEqual(self.lua.eval("space:read_u8(0x10)"), 0x10)
        self.assertEqual(self.lua.eval("space:read_direct_u16(0x10)"), 0x10BB)

    def test_work_ram_mirror(self):
        self.run_lua("space:write_u8(0x110400, 0x5A)")
        self.assertEqual(self.ctl.peek(0x100400), 0x5A)

    def test_signed_read(self):
        self.ctl.poke(0x100400, 2, 0xFFFE)
        self.assertEqual(self.lua.eval("space:read_i16(0x100400)"), -2)

    def test_non_integer_address_fails(self):
        with self.assertRaisesRegex(lua54.LuaError, "bad argument #2 to 'write_u8'"):
            self.run_lua("space:write_u8(nil, 1)")

    def test_extra_argument_to_read_is_recorded(self):
        self.run_lua("local _ = space:read_u16(0x100400, 21)")
        self.assertTrue(any("read_u16 に余分な引数" in k for k in self.ctl.suspicious.keys()))

    def test_cpu_write_sets_curpc(self):
        self.run_lua("""pcs = {}
			local cpu = manager.machine.devices[":maincpu"]
			space:install_write_tap(0x100400, 0x100401, "pc", function() table.insert(pcs, cpu.state["CURPC"].value) end)""")
        self.ctl.cpu_write(0x4114, 0x100400, 1, 0)
        self.assertEqual(list(self.lua.globals().pcs.values()), [0x4114])


class ErrorHandlingTest(MockTestCase):
    strict = False

    def test_callback_error_is_logged_and_frame_continues(self):
        self.run_lua("""emu.register_frame_done(function() error("boom") end)
			emu.register_frame_done(function() done = true end)""")
        self.mock.step()
        self.assertTrue(self.lua.globals().done)
        self.assertEqual(tuple(list(self.ctl.logs.values())[-1].values()), ("lua_error", "frame_done", "boom"))


class FrameTest(MockTestCase):
    def test_draw_commands_are_recorded_per_frame(self):
        self.run_lua("""local scr = manager.machine.screens:at(1)
			emu.register_frame_done(function() scr:draw_box(0, 0, scr:frame_number(), 1, 0, 0) end)""")
        self.mock.step(2)
        self.assertEqual(tuple(self.ctl.frames[2][1].values())[:4], ("box", 0, 0, 2))


class DeterministicPairsTest(unittest.TestCase):
    def keys(self, reverse: bool) -> list:
        lua = lua54.LuaRuntime()
        lua.globals().package.path = f"{MOCK_DIR}/?.lua"
        lua.eval("(require('deterministic'))")(reverse)
        return list(lua.eval("""(function()
			local t, out = { "a", "b", "c", z = 1, y = 2, [10] = 3 }, {}
			for k in pairs(t) do out[#out + 1] = tostring(k) end
			return out end)()""").values())

    def test_sequence_first_then_sorted(self):
        self.assertEqual(self.keys(False), ["1", "2", "3", "10", "y", "z"])

    def test_reverse_keeps_sequence_first(self):
        self.assertEqual(self.keys(True), ["1", "2", "3", "z", "y", "10"])

    def test_reverse_by_call_site(self):
        lua = lua54.LuaRuntime()
        lua.globals().package.path = f"{MOCK_DIR}/?.lua"
        lua.eval("(require('deterministic'))")(lua.eval("function(site) return site:match(':(%d+)$') == '2' end"))
        orders = lua.execute("""local t = { a = 1, b = 2 }
			local first = function() for k in pairs(t) do return k end end
			local x = first()
			local y = (function() for k in pairs(t) do return k end end)()
			return x .. y""")
        self.assertEqual(orders, "ba")



class StaticApiCheckTest(unittest.TestCase):
    def failures(self, code: str) -> list[str]:
        from luaparser import ast

        from check_mame_api import static_failures
        return static_failures("x.lua", ast.parse(code), load_api())

    def test_member_of_both_versions_passes(self):
        self.assertEqual(self.failures("emu.register_frame_done(f) local m = manager.machine"), [])

    def test_removed_emu_function_fails(self):
        self.assertEqual(self.failures("emu.register_start(f)"), ["x.lua: emu.register_start は 0260 にしかない"])

    def test_unknown_emu_member_fails(self):
        self.assertEqual(self.failures("emu.no_such_function()"), ["x.lua: emu.no_such_function は MAME にない"])

    def test_method_of_one_version_fails(self):
        self.assertEqual(self.failures("field:set_sensitivity(1)"), ["x.lua: メソッド set_sensitivity は 0289 の MAME にしかない"])


class OverrideProbeTest(unittest.TestCase):
    def test_records_overwritten_key(self):
        lua = lua54.LuaRuntime()
        lua.globals().package.path = f"{MOCK_DIR}/?.lua"
        records = lua.eval("""(function()
			local ut, records = { hash_add_all = function(t1, t2) for k, v in pairs(t2) do t1[k] = v end return t1 end }, {}
			require("override_probe")(ut, records)
			local same = function() end
			local t = ut.hash_add_all({ [0x69] = function() end, [0x10] = same }, { [0x10] = same })
			ut.hash_add_all(t, { [0x69] = function() end, [0x6A] = 1 })
			return records end)()""")
        lines = list(records.values())
        self.assertEqual(len(lines), 1)
        self.assertRegex(lines[0], r"key=0x69 old=\[string .*\]:\d+ new=")


if __name__ == "__main__":
    unittest.main()
