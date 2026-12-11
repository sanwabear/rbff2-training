-- rbff2training/rec/recorder.lua の記録をモックで再生する。
--
-- new(ctl, data) は記録を読み、開始時のワーク RAM をモックに書き込む。
-- apply_frame は1フレーム分のアクセスを記録の順にバスへ流し、入力レジスタをフレームの終わりの値にする。
-- check は、記録したワーク RAM のチェックサムとモックのワーク RAM を照合する。
-- 読み出しのアクセスでは、モックが CPU に返す値と記録した値を照合する。

local MAGIC = "RBREC1"
local SUPPORTED_VERSION = 1
local RAM_BASE = 0x100000
local WORD_BYTES = 4
local EVENT_WRITE, EVENT_READ, EVENT_FRAME = 1, 2, 3
local IO_PORTS = { 0x300000, 0x340000, 0x380000 }

local M = {}

M.new = function(ctl, data)
	if data:sub(1, #MAGIC) ~= MAGIC then error("記録ファイルではない", 2) end
	local version, ram_size, reg_count, pos = string.unpack("<I2I4B", data, #MAGIC + 1)
	if version ~= SUPPORTED_VERSION then error("記録の版 " .. version .. " に対応していない", 2) end
	local reg_names = {}
	for i = 1, reg_count do reg_names[i], pos = string.unpack("s1", data, pos) end
	local reg_format = "<" .. string.rep("I4", reg_count)
	ctl.load_ram(data:sub(pos, pos + ram_size - 1))
	pos = pos + ram_size

	local replay = { frames = 0, total_frames = 0, read_mismatches = 0, checksum_mismatches = 0, first_mismatch_frame = nil }
	local reg_bytes = 4 * reg_count
	local scan = pos
	while scan <= #data do
		local kind = string.unpack("B", data, scan)
		if kind == EVENT_FRAME then
			replay.total_frames = replay.total_frames + 1
			scan = scan + string.packsize("<BI4BBBI4") + reg_bytes
		else
			local with_regs = string.unpack("B", data, scan + string.packsize("<BI4I4I2I2"))
			scan = scan + string.packsize("<BI4I4I2I2B") + with_regs * reg_bytes
		end
	end
	local expected_checksum

	local set_regs = function()
		local values = table.pack(string.unpack(reg_format, data, pos))
		pos = values[values.n]
		for i, name in ipairs(reg_names) do ctl.set_reg(name, values[i]) end
	end

	-- 1フレーム分を流す。記録の終わりに達していたら false を返す。
	replay.apply_frame = function()
		while pos <= #data do
			local kind = string.unpack("B", data, pos)
			if kind == EVENT_FRAME then
				local _, frame, io1, io2, io3, checksum, next_pos = string.unpack("<BI4BBBI4", data, pos)
				pos = next_pos
				set_regs()
				for i, value in ipairs({ io1, io2, io3 }) do ctl.poke(IO_PORTS[i], 1, value) end
				replay.frames, expected_checksum = frame, checksum
				return true
			end
			local _, pc, offset, value, mask, with_regs, next_pos = string.unpack("<BI4I4I2I2B", data, pos)
			pos = next_pos
			if with_regs == 1 then set_regs() end
			if kind == EVENT_WRITE then
				ctl.cpu_bus_write(pc, offset, value, mask)
			elseif kind == EVENT_READ then
				if (ctl.cpu_bus_read(pc, offset, mask) & mask) ~= (value & mask) then
					replay.read_mismatches = replay.read_mismatches + 1
				end
			else
				error(string.format("記録の %d バイト目の種類 %d が不正", pos, kind))
			end
		end
		return false
	end

	replay.check = function()
		local sum = 0
		for addr = RAM_BASE, RAM_BASE + ram_size - 1, WORD_BYTES do sum = (sum + ctl.peek(addr, WORD_BYTES)) & 0xFFFFFFFF end
		if sum ~= expected_checksum then
			replay.checksum_mismatches = replay.checksum_mismatches + 1
			replay.first_mismatch_frame = replay.first_mismatch_frame or replay.frames
		end
	end

	return replay
end

return M
