--MIT License
--
--Copyright (c) 2019- @ym2601 (https://github.com/sanwabear)
--
--Permission is hereby granted, free of charge, to any person obtaining a copy
--of this software and associated documentation files (the "Software"), to deal
--in the Software without restriction, including without limitation the rights
--to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
--copies of the Software, and to permit persons to whom the Software is
--furnished to do so, subject to the following conditions:
--
--The above copyright notice and this permission notice shall be included in all
--copies or substantial portions of the Software.
--
--THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
--IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
--FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
--AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
--LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
--OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
--SOFTWARE.

-- ワーク RAM への CPU のアクセスを記録する。MAME の -autoboot_script で読み込む。
--
-- 対戦が始まり、プラグインが tap を仕掛け終えたら記録を始め、指定のフレーム数で止める。
-- 記録するのは、開始時のワーク RAM、CPU のワーク RAM への書き込みすべてと、プラグインが読み出しの tap を
-- 仕掛けた範囲への CPU の読み出しである。プラグインの tap の範囲へのアクセスでは、プラグインが参照するレジスタも記録する。
-- フレームの終わりには、入力レジスタ、レジスタ、ワーク RAM のチェックサムを記録する。
-- 形式は tools/mame_mock/replay.lua の読み込みと対になる。
--
-- 環境変数:
--   RBFF2_REC_FRAMES  記録するフレーム数（既定 600）
--   RBFF2_REC_DIR     記録ファイルを置くディレクトリ（既定 MAME のカレントディレクトリの rec）

local ram          = require("rbff2training/ram")

local MAGIC        = "RBREC1"
local VERSION      = 1
local RAM_BASE     = ram.link_base
local RAM_SIZE     = 0x10000
local WORD_BYTES   = 4
local DEFAULT_FRAMES = 600
local DEFAULT_DIR  = "rec"
-- プラグインが mem.rg で参照するレジスタ
local REGS         = { "A0", "A4", "A6", "D0", "D1", "D2", "D7" }
-- 入力レジスタ（REG_P1CNT、REG_P2CNT、REG_STATUS_B）
local IO_PORTS     = { 0x300000, 0x340000, 0x380000 }
local IN_MATCH_PHASE = 0x44 -- ram.game.round_phase の対戦中
local IN_GAME_MODE = 0x02   -- ram.bios.user_mode のゲーム中
local EVENT_WRITE, EVENT_READ, EVENT_FRAME = 1, 2, 3
local MEM_MODULE   = "rbff2training/mem"

local machine      = manager.machine
local cpu          = machine.devices[":maincpu"]
local space        = cpu.spaces["program"]
local frames_limit = tonumber(os.getenv("RBFF2_REC_FRAMES")) or DEFAULT_FRAMES
local out_dir      = os.getenv("RBFF2_REC_DIR") or DEFAULT_DIR

local state        = { file = nil, frame = 0, taps = {}, buffer = {}, write_words = {}, read_ranges = {} }

local regs = function()
	local values = {}
	for i, name in ipairs(REGS) do values[i] = cpu.state[name].value & 0xFFFFFFFF end
	return string.pack("<" .. string.rep("I4", #REGS), table.unpack(values))
end

-- プラグイン（Lua）が起こしたアクセスかどうか。CPU が起こしたアクセスでは tap より下に Lua の段がない。
-- モック（mame_mock.lua）の上で動かすときは、モックの段を CPU の側として扱う。
local lua_originated = function()
	local level = 3
	while true do
		local info = debug.getinfo(level, "S")
		if not info then return false end
		if info.what == "Lua" and not info.short_src:find("mame_mock%.lua$") then return true end
		level = level + 1
	end
end

-- プラグインが仕掛けた tap を mem モジュールの holder から集める。
local plugin_taps = function()
	local mem = package.loaded[MEM_MODULE]
	if not mem or not mem.load_memory_tap then return nil end
	local i = 1
	while true do
		local name, value = debug.getupvalue(mem.load_memory_tap, i)
		if not name then return nil end
		if name == "holder" then return value and value.taps end
		i = i + 1
	end
end

-- 書き込みの tap はワードの集合に、読み出しの tap は重ならない連続範囲にまとめる。
-- 同じワードに記録用の tap を二つ仕掛けると、1回のアクセスが2件として記録されるためである。
local learn_ranges = function(taps)
	local read_words = {}
	for name, tap in pairs(taps) do
		local words = name:find("^wp") and state.write_words or name:find("^rp") and read_words
		if words then
			for addr = tap.addrstart & ~1, tap.addrend, 2 do words[addr] = true end
		end
	end
	local sorted = {}
	for addr in pairs(read_words) do table.insert(sorted, addr) end
	table.sort(sorted)
	for _, addr in ipairs(sorted) do
		local last = state.read_ranges[#state.read_ranges]
		if last and last[2] + 1 == addr then
			last[2] = addr + 1
		else
			table.insert(state.read_ranges, { addr, addr + 1 })
		end
	end
end

local on_write = function(offset, data, mask)
	if lua_originated() then return end
	local with_regs = state.write_words[offset] and 1 or 0
	table.insert(state.buffer, string.pack("<BI4I4I2I2B", EVENT_WRITE, cpu.state["CURPC"].value, offset, data, mask, with_regs))
	if with_regs == 1 then table.insert(state.buffer, regs()) end
end

local on_read = function(offset, data, mask)
	if lua_originated() then return end
	table.insert(state.buffer, string.pack("<BI4I4I2I2B", EVENT_READ, cpu.state["CURPC"].value, offset, data, mask, 1))
	table.insert(state.buffer, regs())
end

local ram_checksum = function()
	local sum = 0
	for addr = RAM_BASE, RAM_BASE + RAM_SIZE - 1, WORD_BYTES do sum = (sum + space:read_direct_u32(addr)) & 0xFFFFFFFF end
	return sum
end

local start = function(taps)
	learn_ranges(taps)
	local lfs = require("lfs")
	lfs.mkdir(out_dir)
	local path = string.format("%s/%s_%s.rbrec", out_dir, emu.romname(), os.date("%Y%m%d_%H%M%S"))
	state.file = assert(io.open(path, "wb"))
	local snapshot = {}
	for i = 0, RAM_SIZE - 1 do snapshot[i + 1] = string.char(space:read_direct_u8(RAM_BASE + i)) end
	state.file:write(MAGIC, string.pack("<I2I4B", VERSION, RAM_SIZE, #REGS))
	for _, name in ipairs(REGS) do state.file:write(string.pack("s1", name)) end
	state.file:write(table.concat(snapshot))
	table.insert(state.taps, space:install_write_tap(RAM_BASE, RAM_BASE + RAM_SIZE - 1, "rbff2rec_w", on_write))
	for i, range in ipairs(state.read_ranges) do
		table.insert(state.taps, space:install_read_tap(range[1], range[2], "rbff2rec_r" .. i, on_read))
	end
	emu.print_info(string.format("[rbff2rec] 記録開始 %s（%d フレーム）", path, frames_limit))
end

local stop = function()
	for _, tap in ipairs(state.taps) do tap:remove() end
	state.file:close()
	state.file = nil
	emu.print_info(string.format("[rbff2rec] 記録終了 %d フレーム", state.frame))
end

local in_match = function()
	return space:read_u8(ram.game.round_phase) == IN_MATCH_PHASE and space:read_u8(ram.bios.user_mode) == IN_GAME_MODE
end

emu.register_frame_done(function()
	if state.done then return end
	if not state.file then
		local taps = plugin_taps()
		if taps and next(taps) and in_match() then start(taps) end
		return
	end
	state.frame = state.frame + 1
	local io = {}
	for i, port in ipairs(IO_PORTS) do io[i] = space:read_u8(port) end
	table.insert(state.buffer, string.pack("<BI4BBBI4", EVENT_FRAME, state.frame, io[1], io[2], io[3], ram_checksum()))
	table.insert(state.buffer, regs())
	state.file:write(table.concat(state.buffer))
	state.buffer = {}
	if state.frame >= frames_limit then
		stop()
		state.done = true
		return
	end
	-- 記録用の tap を最も新しい tap にし、プラグインが値を書き換える前の CPU の値を受け取る
	for _, tap in ipairs(state.taps) do tap:reinstall() end
end)
