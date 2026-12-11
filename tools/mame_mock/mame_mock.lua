-- MAME の Lua API（emu、manager）を MAME なしで再現するモック。
--
-- メンバの有無は API カタログ（gen_api_catalog.py の出力）で判定し、カタログにない名前や
-- 片方の版にしかない名前を参照したら、その場でエラーにする。
-- 68000 の program 空間は P1 ROM とワーク RAM で構成し、16ビットのバスとして tap を呼ぶ。
-- 画面への描画命令はフレームごとに記録する。

local M = {}

-- NEOGEO の program 空間の構成。
local ROM_END      = 0x100000
local RAM_BASE     = 0x100000
local RAM_MIRROR   = 0x200000 -- $100000〜$1FFFFF は 64KB のワーク RAM の繰り返し
local RAM_MASK     = 0xFFFF
local ADDR_MASK    = 0xFFFFFF
local BUS_BYTES    = 2
-- 入力レジスタ（REG_P1CNT、REG_P2CNT、REG_STATUS_B）は負論理であり、何も押していないときは $FF を読む。
local IO_IDLE = { [0x300000] = 0xFF, [0x340000] = 0xFF, [0x380000] = 0xFF }
-- NEOGEO の表示領域。
local SCREEN_WIDTH, SCREEN_HEIGHT = 320, 224
-- UI フォントの寸法は MAME の実測値ではなく、描画命令の比較に使う固定値である。
local UI_LINE_PX, UI_CHAR_PX = 8, 4
local M68K_REGISTERS = { "PC", "CURPC", "SR", "SP", "USP", "SSP", "IR" }
for i = 0, 7 do
	table.insert(M68K_REGISTERS, "D" .. i)
	table.insert(M68K_REGISTERS, "A" .. i)
end
-- NEOGEO のジョイスティック（neogeo_joy_ac）の入力ポート。
local JOY_DIRECTIONS = { "Up", "Down", "Left", "Right", "A", "B", "C", "D" }
local START_FIELDS   = { "1 Player Start", "2 Players Start" }

local PROPERTY = {}
local prop = function(get, set) return setmetatable({ get = get, set = set }, PROPERTY) end

-- api[型][メンバ] = "both" | 片方の版の名前。基底型のメンバは展開済みで渡す。
M.new = function(opts)
	local api, rom, usage = opts.api, opts.rom, {}
	local ctl = { frames = {}, logs = {}, errors = {}, violations = {}, suspicious = {}, menus = {}, requests = {}, unmapped = {}, mkdirs = {} }
	-- MAME はコンソールへの出力をバイト列のまま出す。プラグインは一部の出力を Shift_JIS に変換するため、
	-- UTF-8 として読めない文字列は 0x80 以上の各バイトを \xNN で表して記録する
	local console_text = function(s)
		if type(s) ~= "string" or utf8.len(s) then return s end
		return (s:gsub("[\x80-\xFF]", function(c) return string.format("\\x%02X", c:byte()) end))
	end
	ctl.console_text = console_text

	-- MAME はコールバックのエラーを表示して処理を続ける。strict が偽ならモックも同じく記録して続ける。
	-- ログにはファイル名と行番号を除いたメッセージを残し、版の間で比べられるようにする。
	local protect = function(where, fn, ...)
		if opts.strict then return fn(...) end
		local result = table.pack(xpcall(fn, debug.traceback, ...))
		if result[1] then return table.unpack(result, 2, result.n) end
		local message = tostring(result[2])
		table.insert(ctl.errors, { where = where, message = message })
		table.insert(ctl.logs, { "lua_error", where, (message:match("^[^\n]*"):gsub("^[^:]+:%d+: ", "")) })
		return nil
	end
	local callbacks = { periodic = {}, frame_done = {}, reset = {}, stop = {}, pause = {} }

	local check_member = function(type_name, key)
		local members = api[type_name] or error("mame_mock: 型 " .. type_name .. " がカタログにない", 3)
		local where = members[key]
		local violation
		if where == nil then
			violation = string.format("MAME の %s に %s はない", type_name, tostring(key))
		elseif where ~= "both" then
			violation = string.format("MAME の %s.%s は %s にしかない", type_name, key, where)
		end
		if violation then
			table.insert(ctl.violations, violation)
			error(violation, 3)
		end
		local name = type_name .. "." .. key
		usage[name] = (usage[name] or 0) + 1
	end

	-- 型付きのオブジェクト。メソッドは ':' で呼ばないとエラーにする（sol2 と同じ）。
	-- namespace が真なら emu のような関数の表として扱い、'.' で呼ぶ。
	local object = function(type_name, impl, namespace)
		local proxy = {}
		local methods = {}
		return setmetatable(proxy, {
			__name = type_name,
			__index = function(_, key)
				check_member(type_name, key)
				local v = impl[key]
				if v == nil then error(string.format("mame_mock: %s.%s は未実装", type_name, key), 2) end
				if getmetatable(v) == PROPERTY then return v.get() end
				if namespace or type(v) ~= "function" then return v end
				methods[key] = methods[key] or function(self, ...)
					if self ~= proxy then error(string.format("%s.%s を ':' で呼んでいない", type_name, key), 2) end
					return v(...)
				end
				return methods[key]
			end,
			__newindex = function(_, key, value)
				check_member(type_name, key)
				local v = impl[key]
				if getmetatable(v) ~= PROPERTY or not v.set then error(string.format("MAME の %s.%s には代入できない", type_name, key), 2) end
				v.set(value)
			end,
		})
	end

	-- タグで引け、at(添字) と pairs が使えるコレクション（devices、screens、ports）。
	local collection = function(keys, items)
		local by_key = {}
		for i, key in ipairs(keys) do by_key[key] = items[i] end
		local mt = {
			__index = function(_, key)
				if key == "at" then return function(_, i) return items[i] end end
				return by_key[key]
			end,
			__len = function() return #items end,
			__pairs = function()
				local i = 0
				return function()
					i = i + 1
					if keys[i] then return keys[i], items[i] end
				end
			end,
		}
		return setmetatable({}, mt)
	end

	-- program 空間のバイト単位の読み書き。
	local ram, rom_patch, other = {}, {}, {}
	for addr, value in pairs(IO_IDLE) do other[addr] = value end
	local normalize = function(addr)
		addr = addr & ADDR_MASK
		if addr >= RAM_BASE and addr < RAM_MIRROR then return RAM_BASE | (addr & RAM_MASK) end
		return addr
	end
	local peek = function(addr)
		addr = normalize(addr)
		if addr < ROM_END then return rom_patch[addr] or rom:byte(addr + 1) or 0 end
		if addr < RAM_MIRROR then return ram[addr - RAM_BASE] or 0 end
		ctl.unmapped[addr] = (ctl.unmapped[addr] or 0) + 1
		return other[addr] or 0
	end
	local poke = function(addr, value, direct)
		addr = normalize(addr)
		if addr < ROM_END then
			if direct then rom_patch[addr] = value end -- ROM への通常の書き込みは捨てる
		elseif addr < RAM_MIRROR then
			ram[addr - RAM_BASE] = value
		else
			other[addr] = value
		end
	end

	-- 16ビットのバス。tap は MAME の passthrough と同じく、読み出しは古い順、書き込みは新しい順に呼ぶ。
	local taps = { read = {}, write = {} }
	local tap_value = function(tap, result, data)
		if result == nil then return data end
		local n = math.tointeger(result)
		if n == nil then error(string.format("tap %s が整数でない値 %s を返した", tap.name, tostring(result)), 0) end
		return n & 0xFFFF
	end
	local apply_taps = function(list, first, last, step, offset, data, mask)
		for i = first, last, step do
			local tap = list[i]
			if tap.installed and offset <= tap.stop and offset + 1 >= tap.start then
				data = tap_value(tap, protect("tap " .. tap.name, tap.callback, offset, data, mask), data)
			end
		end
		return data
	end
	local bus_read = function(offset, mask)
		local data = (peek(offset) << 8) | peek(offset + 1)
		local list = taps.read
		return apply_taps(list, 1, #list, 1, offset, data, mask)
	end
	local bus_write = function(offset, data, mask)
		local list = taps.write
		data = apply_taps(list, #list, 1, -1, offset, data, mask)
		if mask & 0xFF00 ~= 0 then poke(offset, (data >> 8) & 0xFF) end
		if mask & 0x00FF ~= 0 then poke(offset + 1, data & 0xFF) end
	end
	-- size バイトの読み書きを、低い番地のワードから順にバスへ分ける（ビッグエンディアン）。
	local each_word = function(addr, size, fn)
		local first, last = addr & ~1, addr + size - 1
		for offset = first, last, BUS_BYTES do
			local mask = 0
			if offset >= addr and offset <= last then mask = mask | 0xFF00 end
			if offset + 1 >= addr and offset + 1 <= last then mask = mask | 0x00FF end
			fn(offset, mask)
		end
	end
	local read_bytes = function(addr, size)
		local value = 0
		each_word(addr, size, function(offset, mask)
			local data = bus_read(offset, mask)
			if mask & 0xFF00 ~= 0 then value = (value << 8) | (data >> 8) end
			if mask & 0x00FF ~= 0 then value = (value << 8) | (data & 0xFF) end
		end)
		return value
	end
	local write_bytes = function(addr, size, value)
		each_word(addr, size, function(offset, mask)
			local data = 0
			if mask & 0xFF00 ~= 0 then data = data | (((value >> ((addr + size - 1 - offset) * 8)) & 0xFF) << 8) end
			if mask & 0x00FF ~= 0 then data = data | ((value >> ((addr + size - 2 - offset) * 8)) & 0xFF) end
			bus_write(offset, data, mask)
		end)
	end
	local signed = function(value, size)
		local bits = size * 8
		return value >= (1 << (bits - 1)) and value - (1 << bits) or value
	end

	local cpu_state = {}
	local state_entries, state_keys = {}, {}
	for i, reg in ipairs(M68K_REGISTERS) do
		cpu_state[reg] = 0
		state_keys[i] = reg
		state_entries[i] = object("state_entry", {
			value = prop(function() return cpu_state[reg] end, function(v) cpu_state[reg] = v end),
			symbol = reg,
		})
	end

	-- モックの外で最も近い呼び出し元の「ファイル名:行番号」。末尾呼び出しで段数が変わるため、段をたどって探す。
	local caller_location = function()
		local level = 2
		while true do
			local info = debug.getinfo(level, "Sl")
			if info == nil then return "?" end
			if info.currentline > 0 and not info.short_src:find("mame_mock%.lua$") then
				return string.format("%s:%d", info.short_src:match("[^/]+$"), info.currentline)
			end
			level = level + 1
		end
	end
	-- sol2 と同じく、整数にできない引数はエラーにする。
	local integer_arg = function(fname, index, v)
		local n = type(v) == "number" and math.tointeger(v) or nil
		if n == nil then
			error(string.format("%s: bad argument #%d to '%s' (number expected, got %s)", caller_location(), index, fname, type(v)), 0)
		end
		return n
	end
	local space_impl = { name = "program" }
	local install_tap = function(mode, start, stop, name, callback)
		local tap = { start = start & ~1, stop = stop | 1, name = name, callback = callback, installed = true }
		table.insert(taps[mode], tap)
		-- MAME の reinstall は外してから仕掛け直すため、仕掛け直した tap が最も新しくなる
		local reinstall = function()
			for i, t in ipairs(taps[mode]) do
				if t == tap then table.remove(taps[mode], i) break end
			end
			table.insert(taps[mode], tap)
			tap.installed = true
		end
		return object("mempassthrough", {
			reinstall = reinstall,
			remove = function() tap.installed = false end,
			addrstart = start, addrend = stop, name = name,
		})
	end
	space_impl.install_read_tap = function(start, stop, name, cb) return install_tap("read", start, stop, name, cb) end
	space_impl.install_write_tap = function(start, stop, name, cb) return install_tap("write", start, stop, name, cb) end
	local direct_read = function(addr, size)
		local value = 0
		for i = 0, size - 1 do value = (value << 8) | peek(addr + i) end
		return value
	end
	local direct_write = function(addr, size, v)
		for i = size - 1, 0, -1 do
			poke(addr + i, v & 0xFF, true)
			v = v >> 8
		end
	end
	local define_access = function(fname, access)
		space_impl[fname] = function(addr, v)
			addr = integer_arg(fname, 2, addr)
			if fname:find("^write") then
				v = integer_arg(fname, 3, v)
			elseif v ~= nil then
				-- sol2 は余分な引数を無視する。書き込みのつもりで読み出し関数を呼んだ疑いとして記録する
				ctl.suspicious[caller_location() .. " " .. fname .. " に余分な引数"] = true
			end
			return access(addr, v)
		end
	end
	for _, size in ipairs({ 1, 2, 4 }) do
		local bits = size * 8
		define_access("read_u" .. bits, function(addr) return read_bytes(addr, size) end)
		define_access("read_i" .. bits, function(addr) return signed(read_bytes(addr, size), size) end)
		define_access("read_direct_u" .. bits, function(addr) return direct_read(addr, size) end)
		define_access("read_direct_i" .. bits, function(addr) return signed(direct_read(addr, size), size) end)
		for _, sign in ipairs({ "u", "i" }) do
			define_access("write_" .. sign .. bits, function(addr, v) write_bytes(addr, size, v) end)
			define_access("write_direct_" .. sign .. bits, function(addr, v) direct_write(addr, size, v) end)
		end
	end
	local program = object("addr_space", space_impl)

	local cpu = object("device", {
		tag = ":maincpu",
		spaces = prop(function() return { program = program } end),
		state = prop(function() return collection(state_keys, state_entries) end),
	})

	local frame_number, current = 0, {}
	ctl.frames[0] = current -- 最初の step より前の描画命令
	-- trace_draw が真なら、描画命令の末尾に呼び出し元の「ファイル名:行番号」を付ける（原因の調査用）。
	local record = function(...)
		local cmd = table.pack(...)
		if opts.trace_draw then
			cmd.n = cmd.n + 1
			cmd[cmd.n] = caller_location()
		end
		table.insert(current, cmd)
	end
	local screen = object("screen_dev", {
		tag = ":screen",
		width = SCREEN_WIDTH,
		height = SCREEN_HEIGHT,
		xscale = 1.0,
		yscale = 1.0,
		frame_number = function() return frame_number end,
		draw_box = function(...) record("box", ...) end,
		draw_line = function(...) record("line", ...) end,
		draw_text = function(...) record("text", ...) end,
		snapshot = function(...) record("snapshot", ...) end,
	})

	local make_port = function(tag, names)
		local fields = {}
		for _, name in ipairs(names) do
			fields[name] = object("ioport_field", {
				name = name,
				set_value = function(v) table.insert(ctl.requests, { "set_value", tag, name, v }) end,
			})
		end
		return object("ioport_port", { tag = tag, fields = prop(function() return fields end) })
	end
	local port_tags, ports = {}, {}
	for p = 1, 2 do
		local names = {}
		for i, dir in ipairs(JOY_DIRECTIONS) do names[i] = string.format("P%d %s", p, dir) end
		table.insert(port_tags, ":edge:joy:JOY" .. p)
		table.insert(ports, make_port(":edge:joy:JOY" .. p, names))
	end
	table.insert(port_tags, ":edge:joy:START")
	table.insert(ports, make_port(":edge:joy:START", START_FIELDS))

	local paused = false
	local machine = object("machine", {
		paused = prop(function() return paused end),
		devices = prop(function() return collection({ ":maincpu", ":screen" }, { cpu, screen }) end),
		screens = prop(function() return collection({ ":screen" }, { screen }) end),
		video = object("video", { speed_percent = 1.0 }),
		ioport = object("ioport", { ports = prop(function() return collection(port_tags, ports) end) }),
		soft_reset = function() table.insert(ctl.requests, { "soft_reset" }) end,
		hard_reset = function() table.insert(ctl.requests, { "hard_reset" }) end,
		logerror = function(s) table.insert(ctl.logs, { "logerror", console_text(s) }) end,
	})

	local options = object("emu_options", {
		entries = prop(function() return { homepath = object("core_options_entry", { value = function() return opts.homepath end }) } end),
	})
	local ui = object("ui", {
		line_height = UI_LINE_PX / SCREEN_HEIGHT,
		get_string_width = function(s) return utf8.len(s) * UI_CHAR_PX / SCREEN_WIDTH end,
	})
	local manager = object("manager", { machine = machine, options = options, ui = ui })

	local subscribe = function(list)
		return function(cb)
			table.insert(list, cb)
			return object("notifier_subscription", {})
		end
	end
	local print_to = function(kind) return function(s) table.insert(ctl.logs, { kind, console_text(s) }) end end
	local emu = object("emu", {
		romname = function() return opts.romname end,
		subst_env = function(s) return s end,
		lang_translate = function(a, b) return b or a end,
		print_error = print_to("error"),
		print_warning = print_to("warning"),
		print_info = print_to("info"),
		register_periodic = function(cb) table.insert(callbacks.periodic, cb) end,
		register_frame_done = function(cb) table.insert(callbacks.frame_done, cb) end,
		register_menu = function(cb, populate, name) table.insert(ctl.menus, { cb = cb, populate = populate, name = name }) end,
		add_machine_reset_notifier = subscribe(callbacks.reset),
		add_machine_stop_notifier = subscribe(callbacks.stop),
		add_machine_pause_notifier = subscribe(callbacks.pause),
	}, true)

	local call_all = function(list, where) for _, cb in ipairs(list) do protect(where, cb) end end

	-- 制御用の関数。テストから呼ぶ。
	ctl.emu, ctl.manager = emu, manager
	ctl.usage = usage
	ctl.reset = function() call_all(callbacks.reset, "reset") end
	ctl.stop = function() call_all(callbacks.stop, "stop") end
	ctl.set_paused = function(v)
		paused = v
		if v then call_all(callbacks.pause, "pause") end
	end
	ctl.set_reg = function(name, v)
		if cpu_state[name] == nil then error("mame_mock: レジスタ " .. name .. " はない", 2) end
		cpu_state[name] = v
	end
	-- CPU の命令によるアクセス。CURPC を pc にしてからバスへ流し、tap を呼ぶ。
	ctl.cpu_read = function(pc, addr, size)
		cpu_state.CURPC, cpu_state.PC = pc, pc
		return read_bytes(addr, size)
	end
	ctl.cpu_write = function(pc, addr, size, value)
		cpu_state.CURPC, cpu_state.PC = pc, pc
		write_bytes(addr, size, value)
	end
	-- 16ビットのバスへの1回のアクセス。記録の再生に使う。
	ctl.cpu_bus_write = function(pc, offset, data, mask)
		cpu_state.CURPC, cpu_state.PC = pc, pc
		bus_write(offset, data, mask)
	end
	ctl.cpu_bus_read = function(pc, offset, mask)
		cpu_state.CURPC, cpu_state.PC = pc, pc
		return bus_read(offset, mask)
	end
	-- tap を通さずにメモリを読み書きする（初期状態の設定と検証用）。
	ctl.peek = function(addr, size) return direct_read(addr, size or 1) end
	ctl.poke = direct_write
	-- プラグインが書き換えた ROM とワーク RAM の内容（番地 → 値）を返す。
	ctl.memory_state = function() return rom_patch, ram end
	ctl.load_ram = function(bytes)
		for i = 1, #bytes do ram[i - 1] = bytes:byte(i) end
	end
	-- 1フレーム進める。on_cpu(frame) で CPU のアクセスを再現し、periodic、frame_done の順に呼ぶ。
	ctl.step = function(on_cpu)
		frame_number = frame_number + 1
		current = {}
		ctl.frames[frame_number] = current
		if on_cpu then on_cpu(frame_number) end
		call_all(callbacks.periodic, "periodic")
		call_all(callbacks.frame_done, "frame_done")
		return current
	end
	return ctl
end

return M
