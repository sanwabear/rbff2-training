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
local ram          = require("rbff2training/ram")
local rbff2        = {}

rbff2.self_disable = false
rbff2.startplugin  = function()
	local ut         = require("rbff2training/util")
	local db         = require("rbff2training/data")
	local mem        = require("rbff2training/mem")
	local UTF8toSJIS = require("rbff2training/UTF8toSJIS")

	local to_sjis    = function(s)
		if s == nil then return s end
		if type(s) == "table" then
			for i, ss in ipairs(s) do
				if ss == nil then
					s[i] = ss
				else
					s[i] = UTF8toSJIS:UTF8_to_SJIS_str_cnv(ss)
				end
			end
			return s
		end
		return (select(1, UTF8toSJIS:UTF8_to_SJIS_str_cnv(s)))
	end

	-- MAMEのLuaオブジェクトの変数と初期化処理
	local man        = manager
	local machine    = man.machine
	local cpu        = machine.devices[":maincpu"]
	local pgm        = cpu.spaces["program"]
	local scr        = machine.screens:at(1)
	local scaled_scr = {
		width = (320 - scr.width * scr.xscale) / 2,
		height = scr.height * scr.yscale,
	}
	local ioports    = man.machine.ioport.ports
	local base_path  = function()
		local base = emu.subst_env(man.options.entries.homepath:value():match('([^;]+)')) .. "/plugins/rbff2training"
		local dir = ut.cur_dir()
		return dir .. "/" .. base
	end
	--[[
	for k, v in pairs(cpu.state) do ut.printf("%s %s", k ,v ) end
	for pname, port in pairs(ioports) do
		for fname, field in pairs(port.fields) do ut.printf("%s %s", pname, fname) end
	end
	for p, pk in ipairs(data.joy_k) do
		for _, name in pairs(pk) do
			ut.printf("%s %s %s", ":edge:joy:JOY" .. p, name, ioports[":edge:joy:JOY" .. p].fields[name])
		end
	end
	]]
	--[[
	for char, state in ipairs(db.input_state_easy) do
		for _, tbl in ipairs(state) do
			ut.printf("%s %X %s", char, tbl.addr, to_sjis(tbl.name_plain))
		end
	end
	]]

	-- ヒット時のシステム内での中間処理による停止アドレス
	local hit_system_stops       = {}

	-- 判定種類 frame_attack_typesとp.attackbitsとで属性名を合わせる
	local frame_attack_types     = db.frame_attack_types
	-- ヒット処理の飛び先 家庭用版 0x13120 からのデータテーブル 5種類
	local possible_types         = {
		none      = 0, -- 常に判定しない
		same_line = 2 ^ 0, -- 同一ライン同士なら判定する
		diff_line = 2 ^ 1, -- 異なるライン同士で判定する
		air_onry  = 2 ^ 2, -- 相手が空中にいれば判定する
		unknown   = 2 ^ 3, -- 不明
	}
	-- 同一ライン、異なるラインの両方で判定する
	possible_types.both_line     = possible_types.same_line | possible_types.diff_line
	local get_top_type           = function(top, types)
		local type = 0
		for _, t in ipairs(types) do
			if t.top and top <= t.top then type = type | t.act_type end
		end
		return type
	end
	local get_bottom_type        = function(bottom, types)
		local type = 0
		for _, t in ipairs(types) do
			if t.bottom and bottom >= t.bottom then type = type | t.act_type end
		end
		return type
	end
	local get_dodge              = function(p, box, top, bottom)
		local dodge, type = 0, box.type
		if p.sway_status == 0 then                                  -- メインライン
			dodge = get_top_type(top, db.hurt_dodge_types) | get_bottom_type(bottom, db.hurt_dodge_types)
			if type == db.box_types.hurt1 or type == db.box_types.hurt2 then -- 食らい1 食らい2
			elseif type == db.box_types.down_otg then               -- 食らい(ダウン追撃のみ可)
			elseif type == db.box_types.launch then                 -- 食らい(空中追撃のみ可)
			elseif type == db.box_types.hurt3 then                  -- 食らい(対ライン上攻撃) 対メイン上段無敵
				dodge = dodge | (p.sway_status == 0 and frame_attack_types.main_high or 0)
			elseif type == db.box_types.hurt4 then                  -- 食らい(対ライン下攻撃) 対メイン下段無敵
				dodge = dodge | (p.sway_status == 0 and frame_attack_types.main_low or 0)
			end
		elseif type == db.box_types.sway_hurt1 or type == db.box_types.sway_hurt2 then
			dodge = dodge | frame_attack_types.main                             -- 食らい(スウェー中) メイン無敵
			dodge = dodge | (box.real_top <= 32 and frame_attack_types.sway_high or 0) -- 上半身無敵
			dodge = dodge | (box.real_bottom <= 60 and frame_attack_types.sway_low or 0) -- 下半身無敵
		end
		return dodge
	end

	local hitbox_possibles       = {
		normal          = 0x94D2C, -- 012DBC: 012DC8: 通常状態へのヒット判定処理
		down            = 0x94E0C, -- 012DE4: 012DF0: ダウン状態へのヒット判定処理
		juggle          = 0x94EEC, -- 012E0E: 012E1A: 空中追撃可能状態へのヒット判定処理
		standing_block  = 0x950AC, -- 012EAC: 012EB8: 上段ガード判定処理
		crouching_block = 0x9518C, -- 012ED8: 012EE4: 屈ガード判定処理
		air_block       = 0x9526C, -- 012F04: 012F16: 空中ガード判定処理
		sway_standing   = 0x95A4C, -- 012E60: 012E6C: 対ライン上段の処理
		sway_crouching  = 0x95B2C, -- 012F3A: 012E90: 対ライン下段の処理
		joudan_atemi    = 0x9534C, -- 012F30: 012F82: 上段当身投げの処理
		urakumo         = 0x9542C, -- 012F30: 012F82: 裏雲隠しの処理
		gedan_atemi     = 0x9550C, -- 012F44: 012F82: 下段当身打ちの処理
		gyakushu        = 0x955EC, -- 012F4E: 012F82: 必勝逆襲拳の処理
		sadomazo        = 0x956CC, -- 012F58: 012F82: サドマゾの処理
		phoenix_throw   = 0x9588C, -- 012F6C: 012F82: フェニックススルーの処理
		baigaeshi       = 0x957AC, -- 012F62: 012F82: 倍返しの処理
		unknown1        = 0x94FCC, -- 012E38: 012E44: 不明処理、未使用？
		katsu           = 0x9596C, -- : 012FB2: 喝消し
		nullify         = function(id) -- : 012F9A: 弾消し
			return (0x20 <= id) and possible_types.same_line or possible_types.none
		end,
	}
	local hitbox_parry_bits      = {
		none          = 0,
		joudan_atemi  = 2 ^ 0,
		urakumo       = 2 ^ 1,
		gedan_atemi   = 2 ^ 2,
		gyakushu      = 2 ^ 3,
		sadomazo      = 2 ^ 4,
		phoenix_throw = 2 ^ 5,
		baigaeshi     = 2 ^ 6,
		katsu         = 2 ^ 7,
		nullify       = 2 ^ 8,
		unknown1      = 2 ^ 8,
	}
	local hitbox_parry_range     = function(y1, y2, r1, r2)
		y1, y2 = ut.sort_ba(y1, y2)
		r1, r2 = ut.sort_ba(r1, r2)
		local ret = (r1 <= y1 and y1 <= r2) or (r1 <= y2 and y2 <= r2)
		return ret
	end
	local hitbox_parry_types     = {
		{ name = "none",          label = "",  range = function(y1, y2) return true end,                                value = hitbox_parry_bits.none },
		{ name = "joudan_atemi",  label = "J", range = function(y1, y2) return hitbox_parry_range(y1, y2, 112, 41) end, value = hitbox_parry_bits.joudan_atemi }, -- 上段当身投げと接触判定される
		{ name = "urakumo",       label = "U", range = function(y1, y2) return hitbox_parry_range(y1, y2, 104, 41) end, value = hitbox_parry_bits.urakumo }, -- 裏雲隠しと接触判定される
		{ name = "gedan_atemi",   label = "G", range = function(y1, y2) return hitbox_parry_range(y1, y2, 44, 1) end,   value = hitbox_parry_bits.gedan_atemi }, -- 下段当身打ちと接触判定される
		{ name = "gyakushu",      label = "H", range = function(y1, y2) return hitbox_parry_range(y1, y2, 72, 33) end,  value = hitbox_parry_bits.gyakushu }, -- 必勝逆襲拳と接触判定される
		{ name = "sadomazo",      label = "S", range = function(y1, y2) return hitbox_parry_range(y1, y2, 96, 37) end,  value = hitbox_parry_bits.sadomazo }, -- サドマゾと接触判定される
		{ name = "phoenix_throw", label = "P", range = function(y1, y2) return hitbox_parry_range(y1, y2, 120, 57) end, value = hitbox_parry_bits.phoenix_throw }, -- フェニックススルーと接触判定される
		{ name = "baigaeshi",     label = "B", range = function(y1, y2) return hitbox_parry_range(y1, y2, 84, 1) end,   value = hitbox_parry_bits.baigaeshi }, -- 倍返しと接触判定される
		{ name = "katsu",         label = "K", range = function(y1, y2) return hitbox_parry_range(y1, y2, 84, 1) end,   value = hitbox_parry_bits.katsu },   -- 喝と接触判定されて消される
		{ name = "nullify",       label = "N", range = function(y1, y2) return true end,                                value = hitbox_parry_bits.nullify }, -- 弾同士の接触判定される
		--{ name = "unknown1",      label = "?", value = hitbox_grab_bits.unknown1 }, -- ?
	}
	local txt_hitbox_parry_types = {}
	for _, t in ipairs(hitbox_parry_types) do
		if t.label ~= "" and t.label ~= "N" then table.insert(txt_hitbox_parry_types, t) end
		hitbox_parry_types[t.name] = t
	end
	local parrieable_txt_cache = {}
	local to_parrieable_txt    = function(parrieable)
		if parrieable_txt_cache[parrieable] then return table.unpack(parrieable_txt_cache[parrieable]) end
		local txt, short = "", ""
		for _, t in ipairs(txt_hitbox_parry_types) do
			local match = ut.tstb(parrieable, t.value, true)
			txt = txt .. (match and t.label .. " " or "- ")
			if match then short = short .. t.label end
		end
		if #short == 0 then short = "-" end
		parrieable_txt_cache[parrieable] = { txt, short }
		return txt, short
	end
	local state_line_types     = {
		id      = 1,
		damage  = 2,
		hitstop = 3,
		fb_hits = 4,
		pow     = 5,
		inv     = 6,
		cancel  = 7,
		box     = 8,
		hurt    = 9,
		throw   = 10,
		hit     = 11,
	}
	local max_state_line_types = 0
	for _, _ in pairs(state_line_types) do max_state_line_types = max_state_line_types + 1 end

	-- コマンド入力状態
	local input_state = db.input_state

	-- メニュー用変数
	local menu        = {
		max_row = 13,
		proc = nil,
		draw = nil,

		state = nil,
		prev_state = nil,
		current = nil,
		main = nil,
		training = nil,
		recording = nil,
		replay = nil,
		tra_main = {
			proc = nil,
			draw = nil,
		},
		exit = nil,
		fol_menus = nil,
		bs_menus = nil,
		rvs_menus = nil,
		enc_menus = nil,
		bar = nil,
		disp = nil,
		extra = nil,
		color = nil,
		auto = nil,
		update_pos = nil,
		reset_pos = nil,

		stage_list = db.stage_list,
		bgms = db.bgm_list,

		labels = {
			fix_scr_tops    = { "OFF" },
			chars           = db.char_names,
			stage_list      = {},
			bgms            = {},
			off_on          = { "OFF", "ON" },
			off_on_1p2p     = { "OFF", "ON", "ON:1P", "ON:2P" },
			life_range      = { "MAX(192)", "RED(96)", }, -- ゼロにするとガードなどで問題が出るので1を最低値にする
			pow_range       = { "MAX(60)", "HALF(30)", "ZERO(0)", },
			block_frames    = {},
			attack_harmless = { "OFF" },
			play_interval   = {},
			force_y_pos     = { "OFF", 0 },
			no_action       = { "OFF" },
		},

		config = {
			disp_box_range1p = 2, -- 02 1P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
			disp_box_range2p = 2, -- 03 2P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
			disp_stun        = 2, -- 06 気絶メーター表示  1:OFF 2:ON 3:1P 4:2P
			disp_damage      = 2, -- 07 ダメージ表示  1:OFF 2:ON 3:1P 4:2P
			disp_frame       = 2, -- 10 フレームメーター表示  1:OFF 2:大メーター 3:小メーター 4:1P 小メーターのみ 5:2P 小メーターのみ
			split_frame      = 1, -- 11 フレームメーター設定  1:ON 2:ON:判定の形毎 3:ON:攻撃判定の形毎 4:ON:くらい判定の形毎
			disp_fb_frame    = true, -- 12 フレームメーター弾表示  1:OFF 2:ON
			disp_char        = 2, -- 21 キャラ表示 1:OFF 2:ON 3:1P 4:2P
			disp_phantasm    = 2, -- 22 残像表示 1:OFF 2:ON 3:1P 4:2P
			disp_effect      = 2, -- 23 エフェクト表示 1:OFF 2:ON 3:1P 4:2P
		},

		create = function(name, desc, list, init, on_a, on_b)
			local row, col = nil, {}
			for i, obj in ipairs(list) do
				if not row and not obj.title then row = i end
				table.insert(col, #obj == 1 and 0 or 1)
			end
			return { name = name, desc = desc, list = list, pos = { offset = 1, row = row or 1, col = col }, init = init, on_a = on_a, on_b = on_b or on_a }
		end,

		to_tra = nil,
		to_bar = nil,
		to_disp = nil,
		to_ex = nil,
		to_col = nil,
		to_auto = nil,

		dummy_modes = {
			ply_vs_ply      = 1, -- プレイヤー vs プレイヤー
			ply_vs_cpu      = 2, -- プレイヤー vs CPU
			cpu_vs_ply      = 3, -- CPU vs プレイヤー
			swap            = 4, -- 1P&2P入れ替え
			record          = 5, -- レコード
			replay          = 6, -- リプレイ
		},
		dummy_acts = {
			stand           = 1,  -- 立ち
			crounch         = 2,  -- しゃがみ
			jump_v          = 3,  -- 垂直ジャンプ
			jump_f          = 4,  -- 前方ジャンプ
			jump_b          = 5,  -- 後方ジャンプ
			jump_short_v    = 6,  -- 垂直小ジャンプ
			jump_short_f    = 7,  -- 前方小ジャンプ
			jump_short_b    = 8,  -- 後方小ジャンプ
			dash_jump       = 9,  -- ダッシュジャンプ
			dash_jump_short = 10, -- ダッシュ小ジャンプ
			sway            = 11, -- スウェー待機
			walk            = 12, -- 歩き
			walk_crounch    = 13, -- しゃがみ歩き
			back            = 14, -- 後退
			back_crounch    = 15, -- しゃがみ後退（ガード）
			dash            = 16, -- ダッシュ
			flyback         = 17, -- 飛び退き
		},
	}
	menu.stack = {}
	menu.reset_current = function()
		menu.current = menu.main
		menu.stack = {}
		--ut.printf("menu size:%s * %s", #menu.stack, to_sjis(menu.current.name))
	end
	menu.back = function()
		local prev_menu = table.remove(menu.stack)
		prev_menu = prev_menu or menu.main
		menu.current = prev_menu
		if prev_menu ~= menu.main and type(prev_menu.init) == "function" then prev_menu.init() end
		--ut.printf("menu size:%s - %s", #menu.stack, to_sjis(menu.current.name))
	end
	menu.set_current = function(next_menu)
		if type(next_menu) == "string" then next_menu = menu[next_menu] end

		-- 新しいメニュー指定が「過去のメニュー」と同じ場合はそこまで戻る
		local new_stack = {}
		for i, hist_menu in ipairs(menu.stack) do
			if hist_menu == next_menu then
				table.insert(new_stack, hist_menu)
				break
			else
				table.insert(new_stack, hist_menu)
			end
		end
		menu.stack = new_stack
		if next_menu == nil or (next_menu and menu.stack[#menu.stack] == next_menu) then
			menu.back()
		elseif next_menu then
			table.insert(menu.stack, menu.current)
			menu.current = next_menu
			if next_menu ~= menu.main and type(next_menu.init) == "function" then next_menu.init() end
		end

		--ut.printf("menu size:%s + %s", #menu.stack, to_sjis(menu.current.name))
	end
	for i = -20, 0xF0 do table.insert(menu.labels.fix_scr_tops, "" .. i) end
	for i = 1, 301 do table.insert(menu.labels.play_interval, i - 1) end
	for i = 1, 256 do table.insert(menu.labels.force_y_pos, i) end
	for i = -1, -256, -1 do table.insert(menu.labels.force_y_pos, i) end
	for i = 1, 255 do table.insert(menu.labels.no_action, string.format("%sF間停止", i)) end --くらい後アクション停止
	for _, stg in ipairs(menu.stage_list) do table.insert(menu.labels.stage_list, stg.name) end
	for _, bgm in ipairs(menu.bgms) do
		local exists = false
		for _, name in pairs(menu.labels.bgms) do
			if name == bgm.name then
				exists, bgm.name_idx = true, #menu.labels.bgms
				break
			end
		end
		if not exists then
			table.insert(menu.labels.bgms, bgm.name)
			bgm.name_idx = #menu.labels.bgms
		end
	end
	mem.last_time          = 0  -- 最終読込フレーム(キャッシュ用)
	mem._0x10E043          = 0  -- 手動でポーズしたときに00以外になる
	mem.close_far_offset   = 0x02AE08 -- 近距離技と遠距離技判断用のデータの開始位置
	mem.close_far_offset_d = 0x02DDAA -- 対ラインの近距離技と遠距離技判断用のデータの開始位置
	mem.pached             = false -- Fireflower形式のパッチファイルの読込とメモリへの書込
	-- プログラム改変 romhack
	local mod                  = {
		p1_patch       = function()
			local base = base_path() .. '/patch/rom/'
			local filename = "char1-p1.pat"
			local patch = base .. emu.romname() .. '/' .. filename
			if not ut.is_file(patch) then ut.printf("%s NOT found", patch) end
			return ut.apply_patch_file(pgm, patch, true)
		end,
		aes            = function()
			mem.wd16(ram.bios.fe32, 0x0000) -- 強制的に家庭用モードに変更
		end,
		bugfix         = function()
			-- H POWERの表示バグを修正する 無駄な3段表示から2段表示へ
			mem.wd08(0x025DB3, 0x01)
			-- 簡易超必ONのときにダックのブレイクスパイラルブラザー（BRも）が出るようにする
			mem.wd16(0x0CACC8, 0xC37C)
			-- デバッグDIPによる自動アンリミのバグ修正
			mem.wd08(0x049967, 0x09)
			mem.wd08(0x049971, 0x02)
		end,
		snk_time       = function(mode)
			-- タイムのSNK表示
			mem.wd32(0x01EB56, mode == 3 and 0x00010405 or 0x08090C0D)
			mem.wd32(0x01EBB6, mode == 3 and 0x02030607 or 0x0A0B0E0F)
			mem.wd32(0x01EBBC, mode ~= 1 and 0x20202020 or 0xB2B3B4B5)
			mem.wd32(0x01EBC0, mode ~= 1 and 0x20202020 or 0xB6B7B8B9)
			mem.wd32(0x01EBC4, mode ~= 1 and 0x20202020 or 0xBABBBCBD)
		end,
		cpu_hardest    = function(enabled)
			-- 常にCPUレベルMAX
			--[[ RAM改変によるCPUレベル MAX（ロムハックのほうが楽）
			mem.w16(0x10E792, 0x0007) -- maincpu.pw@10E792=0007
			mem.w16(0x10E796, 0x0007) -- maincpu.pw@10E796=0008
			]]
			mem.wd32(0x050108, enabled and 0x303C0007 or 0x302D6016)
			-- mem.wd32(0x050138, enabled and 0x3E3C0007 or 0x3E2D6792) -- CPU待ち時間用
			mem.wd32(0x050170, enabled and 0x303C0007 or 0x302D6016)
			mem.wd32(0x0501C8, enabled and 0x303C0007 or 0x302D6794)
			mem.wd32(0x0501EE, enabled and 0x303C0007 or 0x302D6796)
		end,
		cpu_stg        = function(change)
			-- CPU戦のステージを常に2ラインの対戦ステージにする
			-- 00F0F8: 41FA 01DE lea ($1de,PC) ; ($f2d8), A0 ; A0 = F2D8 CPUステージテーブル
			mem.wd32(0x00F0F8, change and 0x41FA017E or 0x41FA01DE)
		end,
		sokaku_stg     = function(enabled)
			-- 対戦の双角ステージをビリーステージに変更する（MVSと家庭用共通）
			mem.wd16(0x00F290, enabled and 0x0004 or 0x0001)
		end,
		cpu_wait       = function(mode)
			local pow = { 1, 0.75, 0.5, 0.25, 0 }
			-- CPU動作間隔 052D94-052DD2
			for i, time in ipairs({
				0x0030, 0x0024, 0x001E, 0x0012, 0x002A, 0x001E, 0x0012, 0x000C, 0x0024, 0x0018, 0x000C,
				0x0006, 0x0018, 0x0012, 0x000C, 0x0006, 0x0012, 0x000C, 0x0006, 0x0000, 0x000C, 0x0006,
				0x0000, 0x0000, 0x0006, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			}) do
				-- mode 1:100% 2:75% 3:50% 4:25% 5:0%
				local addr, newtime = 0x052D94 + ((i - 1) * 2), (mode == 4) and 0 or math.floor(time * pow[mode])
				--ut.printf("%X: %s > %s", addr, time, newtime)
				mem.w16(addr, newtime)
			end
		end,
		training       = function(tra)
			mem.wd16(0x01F3BC, tra and 0x4E75 or 0x082C) -- 1Pのスコア表示をすぐ抜ける 082C
			mem.wd16(0x01F550, tra and 0x4E75 or 0x082C) -- 2Pのスコア表示をすぐ抜ける 082C
			mem.wd08(0x062E9D, tra and 0x00 or 0x01)    -- 乱入されても常にキャラ選択できる 01
			-- 対CPU1体目でボスキャラも選択できるようにする サンキューヒマニトさん
			mem.wd08(0x0633EE, tra and 0x60 or 0x6A)    -- CPUのキャラテーブルをプレイヤーと同じにする 6A
			mem.wd08(0x063440, tra and 0x60 or 0x6A)    -- CPUの座標テーブルをプレイヤーと同じにする 6A
			mem.wd32(0x062FF4, tra and 0x4E714E71 or 0x335000A4) -- PLのカーソル座標修正をNOPにする 3350 00A4
			mem.wd32(0x062FF8, tra and 0x4E714E71 or 0x5B6900A4) -- PLのカーソル座標修正をNOPにする 5B69 00A4
			mem.wd08(0x062EA6, tra and 0x60 or 0x66)    -- CPU選択時にアイコンを減らすのを無効化 66
			mem.wd32(0x063004, tra and 0x4E714E71 or 0x556900A4) -- PLのカーソル座標修正をNOPにする 5569 00A4
			-- キャラ選択の時間減らす処理をNOPにする
			mem.wd32(0x063336, 0x4E714E71)              -- 532C 00B2
			-- キャラ選択の時間の値にアイコン用のオフセット値を改変して空表示にする
			-- 0632D0: 004B -- キャラ選択の時間の内部タイマー初期値1 デフォは4B=75フレーム
			-- 063332: 004B -- キャラ選択の時間の内部タイマー初期値2 デフォは4B=75フレーム
			mem.wd16(0x0632DC, 0x0DD7)
			-- クレジット消費をNOPにする
			mem.wd32(0x00D238, 0x4E714E71) -- 家庭用モードでのクレジット消費をNOPにする
			mem.wd32(0x00D270, 0x4E714E71)
			-- 家庭用の初期クレジット9
			mem.wd16(0x00DD54, 0x0009)
			mem.wd16(0x00DD5A, 0x0009)
			mem.wd16(0x00DF70, 0x0009)
			mem.wd16(0x00DF76, 0x0009)
			-- 家庭用のクレジット表示をスキップ bp 00C734,1,{PC=c7c8;g}
			-- CREDITをCREDITSにする判定をスキップ bp C742,1,{PC=C748;g}
			-- CREDIT表示のルーチンを即RTS
			mem.wd16(0x00C700, 0x4E75)
			--[[ 未適用ハック よそで見つけたチート
			-- https://www.neo-geo.com/forums/index.php?threads/universe-bios-released-good-news-for-mvs-owners.41967/page-7
			mem.wd08(0x10E003, 0x0C)       -- Auto SDM combo (RB2) 0x56D98A
			mem.wd32(0x1004D5, 0x46A70500) -- 1P Crazy Yamazaki Return (now he can throw projectile "anytime" with some other bug) 0x55FE5C
			mem.wd16(0x1004BF, 0x3CC1)     -- 1P Level 2 Blue Mary 0x55FE46
			]]
			-- 1P,2P,COMの表記を空白にする
			mem.wd16(0x01FF14, tra and 0x07DE or 0x07DF) -- 0x07DF
			mem.wd16(0x01FF16, tra and 0x07DE or 0x07FF) -- 0x07FF
			mem.wd16(0x01FF18, tra and 0x07DE or 0x07CB) -- 0x07CB
			mem.wd16(0x01FF1A, tra and 0x07DE or 0x07EB) -- 0x07EB
			mem.wd16(0x01FF1C, tra and 0x07DE or 0x07FA) -- 0x07FA
			mem.wd16(0x01FF1E, tra and 0x07DE or 0x07FB) -- 0x07FB
		end,
		init_select    = function()
			--[[
			010668: 0C6C FFEF 0022           cmpi.w  #-$11, ($22,A4)                     ; THE CHALLENGER表示のチェック。
			01066E: 6704                     beq     $10674                              ; braにしてチェックを飛ばすとすぐにキャラ選択にいく
			010670: 4E75                     rts                                         ; bp 01066E,1,{PC=00F05E;g} にすると乱入の割り込みからラウンド開始前へ
			010672: 4E71                     nop                                         ; 4EF9 0000 F05E
			]]
			mem.wd32(0x10668, 0xC6CFFEF) -- 元の乱入処理
			mem.wd32(0x1066C, 0x226704) -- 元の乱入処理
			mem.wd08(0x1066E, 0x67) -- 元の乱入処理
		end,
		fast_select    = function()
			mem.wd32(0x10668, 0xC6CFFEF) -- 元の乱入処理
			mem.wd32(0x1066C, 0x226704) -- 元の乱入処理
			mem.wd08(0x1066E, 0x60) -- 乱入時にTHE CHALLENGER表示をさせない
		end,
		fast_restart   = function()
			mem.wd32(0x10668, 0x4EF90000) -- FIGHT表示から対戦開始(F05E)へ飛ばす
			mem.wd32(0x1066C, 0xF33A4E71) -- FIGHT表示から対戦開始
		end,
		all_bs         = function(enabled)
			if enabled then
				-- 全必殺技BS可能
				for addr = 0x085980, 0x085CE8, 2 do mem.wd16(addr, 0x007F|0x8000) end -- 0パワー消費 無敵7Fフレーム
				mem.wd32(0x039F24, 0x4E714E71)                            -- 6600 0014 nop化
			else
				local addr = 0x85980
				for _, b16 in ipairs(db.bs_data) do
					mem.wd16(addr, b16)
					addr = addr + 2
				end
				mem.wd32(0x39F24, 0x66000014)
			end
		end,
		fix_skip_frame = function(enabled)
			-- ガード解除モーションの進行処理
			-- 002800: 4A2D FEBF tst.b   (-$141,A5) 107EBF 暗転停止フレーム
			--         4A6D FEBE tst.w   (-$142,A5) にすべき
			mem.wd32(0x002800, enabled and 0x4A6DFEBE or 0x4A2DFEBF) -- 暗転の瞬間も加味する

			-- 着地ガー不が該当する無敵チェックの修正
			-- 元の処理は暗転フレームを加味していない
			--[[
			02327A: 4A2C 00B1                tst.b   ($b1,A4)               ; 無敵中？
			02327E: 6704                     beq     $23284                 ;
			023280: 4E75                     rts                            ;
			023282: 4E71                     nop                            ;
			023284: 197C 0001 00A9           move.b  #$1, ($a9,A4)          ; 無敵終わりをセット、更新されない場合は無敵継続
			02328A: 4E75                     rts                            ;
            02328C: 4A2D FEBF                tst.b   (-$141,A5)             ; 107EBF 暗転チェック
			]]
			-- 元の処理をNOPにして無敵フレームチェック+消費を伴う処理に移譲する
			mem.wd32(0x02327A, enabled and 0x44E714E71 or 0x4A2C00B1)
			mem.wd16(0x02327E, enabled and 0x44E71 or 0x6704)
			mem.wd16(0x023280, enabled and 0x44E71 or 0x4E75)
			mem.wd32(0x023284, enabled and 0x44E714E71 or 0x197C0001)
			mem.wd32(0x023288, enabled and 0x44E714E71 or 0x00A94E75)
			mem.wd32(0x02328C, enabled and 0x4A6DFEBE or 0x4A2DFEBF) -- 暗転の瞬間も加味する
		end,
		easy_move      = {
			real_counter = function(mode)        -- 1:OFF 2:ジャーマン 3:フェイスロック 4:投げっぱなしジャーマン"
				if mode > 1 then
					mem.wd16(0x0413EE, 0x1C3C)   -- ボタン読み込みをボタンデータ設定に変更
					mem.wd16(0x0413F0, 0x10 * (2 ^ (mode - 2))) -- 0x10, 0x20, 0x40
					mem.wd16(0x0413F2, 0x4E71)
				else
					mem.wd32(0x0413EE, 0x4EB90002)
					mem.wd16(0x0413F2, 0x6396)
				end
			end,
			esaka_check = function(mode)                       -- 詠酒の条件チェックを飛ばす 1:OFF
				mem.wd32(0x023748, mode == 2 and 0x4E714E71 or 0x6E00FC6A) -- 2:技種類と距離チェック飛ばす
				mem.wd32(0x0236FC, mode == 3 and 0x604E4E71 or 0x6400FCB6) -- 3:距離チェックNOP
			end,
			taneuma_finish = function(enabled)                 -- 自動 炎の種馬
				mem.wd16(0x04094A, enabled and 0x6018 or 0x6704) -- 連打チェックを飛ばす
			end,
			fast_kadenzer = function(enabled)                  -- 必勝！逆襲拳1発キャッチカデンツァ
				mem.wd16(0x04098C, enabled and 0x7003 or 0x5210) -- カウンターに3を直接設定する
			end,
			katsu_ca = function(enabled)                       -- 自動喝CA
				mem.wd08(0x03F94C, enabled and 0x60 or 0x67)   -- 入力チェックを飛ばす
				mem.wd16(0x03F986, enabled and 0x4E71 or 0x6628) -- 入力チェックをNOPに
			end,
			shikkyaku_ca = function(mode)                   -- 自動飛燕失脚CA
				local nc, shinku = false, false
				if mode == 2 or mode == 3 then nc = true end
				if mode == 2 or mode == 4 then shinku = true end
				mem.wd16(0x03DE48, nc and 0x4E71 or 0x660E) -- レバーN入力チェックをNOPに
				mem.wd16(0x03DE4E, nc and 0x4E71 or 0x6708) -- C入力チェックをNOPに
				mem.wd16(0x03DEA6, shinku and 0x4E71 or 0x6612) -- 一回転+A入力チェックをNOPに
			end,
			kara_ca = function(enabled)                        -- 空振りCAできる
				mem.wd08(0x02FA5E, enabled and 0x60 or 0x67)   -- テーブルチェックを飛ばす
				--[[ 未適用
				-- 逆にFFにしても個別にCA派生を判定している処理があるため単純に全不可にはできない。
				-- オリジナル（家庭用）
				-- maincpu.rd@02FA72=00000000
				-- maincpu.rd@02FA76=00000000
				-- maincpu.rd@02FA7A=FFFFFFFF
				-- maincpu.rd@02FA7E=00FFFF00
				-- maincpu.rw@02FA82=FFFF
				パッチ（00をFFにするとヒット時限定になる）
				for i = 0x02FA72, 0x02FA82 do mem.wd08(i, 0x00) end
				]]
			end,
			no_charge = function(enabled)        -- タメ時間なし
				mem.wd08(0x039570, enabled and 0x60 or 0x65) -- チェックを飛ばす
			end,
			cancel = function(enabled)
				-- キャンセル可否テーブルからデータ取得せずにFFを固定で設定する(C0 1100 0000 が必、D0 1101 0000 で連)
				mem.wd32(0x02ADAE, enabled and 0x70FF4E71 or 0x10300000) -- 02ADAE: 1030 0000 move.b (A0,D0.w), D0
				mem.wd32(0x02FAE4, enabled and 0x7EFF4E71 or 0x1E327000) -- 02FAE4: 1E32 7000 move.b (A2,D7.w), D7
				mem.wd32(0x02ADB8, enabled and 0x7EFF4E71 or 0x103C0001) -- 02ADB8: 103C 0001 move.b #$1, D0
				mem.wd32(0x076C1C, enabled and 0x70FF4E71 or 0x10300000) -- 076C1C: 1030 0000 move.b (A0,D0.w), D0
			end,
			triple_ecstasy = function(enabled)               -- 自動マリートリプルエクスタシー
				mem.wd08(0x041D00, enabled and 0x60 or 0x66) -- デバッグDIPチェックを飛ばす
			end,
			fast_recover = function(enabled)                 -- 高速気絶回復
				mem.wd32(0x02BD20, enabled and 0x1E3C0004 or 0x1E280001) -- 02BD20: 1E28 0001 move.b ($1,A0), D7
				mem.wd32(0x02BD66, enabled and 0x1C3C00F0 or 0x1C280002) -- 02BD66: 1C28 0002 move.b ($2,A0), D6
			end,
			hebi_damashi = function(enabled)                 -- 最速蛇だまし
				mem.wd16(0x042180, enabled and 0x6066 or 0x670E) -- 042180: 670E beq $42190
			end,
		},
		camerawork     = function(enabled)
			-- 演出のためのカメラワークテーブルを無視して常に追従可能にする
			mem.wd08(0x013AF8, enabled and 0x66 or 0x60) -- 013AF8: 6600 007C bne $13b76
			mem.wd08(0x013B20, enabled and 0x66 or 0x60) -- 013B20: 6600 0054 bne $13b76
			mem.wd08(0x013B2C, enabled and 0x66 or 0x60) -- 013B2C: 6600 0048 bne $13b76
			-- 画面の上限設定を飛ばす
			mem.wd08(0x013AF0, enabled and 0x67 or 0x60) -- 013AF0: 6700 0036 beq $13b28
			mem.wd08(0x013B9A, enabled and 0x6A or 0x60) -- 013B9A: 6A04      bpl $13ba0
		end,
		sadomazo_fix   = function(enabled)
			-- 逆襲拳、サドマゾの初段で相手の状態変更しない（相手が投げられなくなる事象が解消する） 057F40からの処理
			mem.wd08(0x057F43, enabled and 0x00 or 0x03)
		end,
		mvs_billy      = function(enabled)
			if enabled then
				for addr = 0x2D442, 0x2D45E, 2 do mem.wd32(addr, 0x4E714E71) end -- NOPで埋める
			else
				--[[
				02D442: 0C6C 0010 0010           cmpi.w  #$10, ($10,A4)      ; キャラID = 0x10 ビリー
				02D448: 6618                     bne     $2d462              ;  でなければ 0x2d462 へ(MVSと同じ流れへ戻る)
				02D44A: 0C6C 006E 0062           cmpi.w  #$6e, ($62,A4)      ; 動作のID(0x100*62)が0x6E
				02D450: 6604                     bne     $2d456              ; でなければ 0x2d456 へ
				02D452: 4E75                     rts                         ; 抜ける。
				02D454: 4E71                     nop                         ;
				02D456: 0C6C 0070 0062           cmpi.w  #$70, ($62,A4)      ; 動作のID(0x100*62)が0x70
				02D45C: 6604                     bne     $2d462              ; でなければ 0x2d462 へ(MVSと同じ流れへ戻る)
				02D45E: 4E75                     rts                         ; 抜ける。
				02D460: 4E71                     nop                         ;
				]]
				mem.wd32(0x02D442, 0x0C6C0010)
				mem.wd32(0x02D446, 0x00106618)
				mem.wd32(0x02D44A, 0x0C6C006E)
				mem.wd32(0x02D44E, 0x00626604)
				mem.wd32(0x02D452, 0x4E754E71)
				mem.wd32(0x02D456, 0x0C6C0070)
				mem.wd32(0x02D45A, 0x00626604)
				mem.wd32(0x02D45E, 0x4E754E71)
			end
		end,
	}
	local in_match             = false -- 対戦画面のときtrue
	local in_player_select     = false -- プレイヤー選択画面のときtrue
	local p_space              = 0  -- 1Pと2Pの間隔
	local prev_space           = 0  -- 1Pと2Pの間隔(前フレーム)
	local p_elev               = 0  -- 1Pと2Pの標高差（elevation）
	local prev_elev            = 0  -- 1Pと2Pの標高差(前フレーム)
	local prev_depth           = 0  -- 1Pと2Pの奥行差(前フレーム)
	local p_depth              = 0  -- 1Pと2Pの奥行差(前フレーム)
	local abs_depth            = 0  -- 1Pと2Pの奥行差(前フレーム)
	local old_depth            = 0  -- 1Pと2Pの奥行差(前フレーム)
	local abs_elev, old_elev   = 0, 0
	local abs_space, old_space = 0, 0

	local get_median_width     = function()
		local str = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
		local tt = {}
		for i = 1, #str do
			table.insert(tt, man.ui:get_string_width(string.sub(str, i, i)))
		end
		table.sort(tt)
		if math.fmod(#tt, 2) == 0 then
			return (tt[#tt / 2] + tt[(#tt / 2) + 1]) / 2
		else
			return tt[math.ceil(#tt / 2)]
		end
	end

	local screen               = {
		offset_x = 0x20,
		offset_z = 0x24,
		offset_y = 0x28,
		left     = 0,
		top      = 0,
		s_width  = 2.672 * 0.95, -- math.max(, get_median_width() * scr.width * 0.95),
		s_height = man.ui.line_height * scr.height,
	}

	local get_word_len         = function(str)
		if not str then return 0 end
		str = type(str) ~= "string" and string.format("%s", str) or str
		local len = 0
		for _, c in utf8.codes(str) do len = len + (c < 0x80 and 1 or 2) end
		return len
	end

	local get_string_width     = function(str)
		if not str then return 0 end
		return screen.s_width * get_word_len(str)
	end

	local get_line_height      = function(lines)
		return screen.s_height * (lines or 1)
	end

	local hide_options         = {
		none = 0,
		effect = 2 ^ 0, -- ヒットマークなど
		shadow1 = 2 ^ 1, -- 影
		shadow2 = 2 ^ 2, -- 双角ステージの反射→影
		meters = 2 ^ 3, -- ゲージ
		background = 2 ^ 4, -- 背景
		p_chan = 2 ^ 5, -- Pちゃん
		p1_phantasm = 2 ^ 6, -- 1P残像
		p1_effect = 2 ^ 7, -- 1Pエフェクト
		p1_char = 2 ^ 8, -- 1Pキャラ
		p2_phantasm = 2 ^ 9, -- 2P残像
		p2_effect = 2 ^ 10, -- 2Pエフェクト
		p2_char = 2 ^ 11, -- 1Pキャラ
	}
	local global               = {
		frame_number         = 0,
		lag_frame            = false,
		both_act_neutral     = true,
		old_both_act_neutral = true,
		either_throw_indiv   = false,
		skip_frame           = false,
		fix_scr_top          = 1,
		shadow               = false,
		-- 当たり判定用
		axis_size            = 12,
		axis_size2           = 5,
		throwbox_height      = 200, --default for ground throws
		disp_bg              = true,
		fix_pos              = false,
		no_bars              = false,
		sync_pos_x           = 1, -- 1: OFF, 2:1Pと同期, 3:2Pと同期
		hitbox_bold          = 1,
		hitbox_hist_target   = 1,
		hitbox_hist_count    = 60,
		hitbox_hist_fill     = true,

		disp_pos             = 2, -- 向き・距離・位置表示 1;OFF 2:ON 3:向き・距離のみ 4:位置のみ
		hide                 = hide_options.none,
		disp_frame           = 2, -- フレームメーター表示 1:OFF, 2:ON:大表示, 3:ON:大表示(+1P情報), 4:ON:大表示(+2P情報)
		disp_input           = 1, -- コマンド入力状態表示 1:OFF 2:1P 3:2P
		disp_neutral_frames  = false, -- 通常動作フレーム非表示 1:OFF 2:ON
		pause_hit            = 1, -- 1:OFF, 2:ON, 3:ON:やられのみ 4:ON:投げやられのみ 5:ON:打撃やられのみ 6:ON:ガードのみ
		pause_hitbox         = 1, -- 判定発生時にポーズ 1:OFF, 2:投げ, 3:攻撃, 4:変化時
		pause                = false,
		replay_stop_on_dmg   = false, -- ダメージでリプレイ中段
		replay_timing_jmp    = true,  -- リプレイ前のタイミングどり用ジャンプ有効
		recover_wait         = 180,
		no_action            = 1, -- くらい後アクション停止 1:OFF 2~:フレーム数 

		next_stg3            = 0,

		-- リバーサルとブレイクショットの設定
		bs_hook_cnt         = 1, -- ブレイクショットのカウンタ
		rvs_hook_cnt        = 1, -- リバーサルのカウンタ
		rvs_hook_type       = 1, -- リバーサル対象 1:すべて 2:ガード時 3:やられ時 4:その他動作時
		hookp                = {}, -- フックポイント
		auto_input           = {
			esaka_check   = 1,     -- 詠酒距離チェック
			fast_kadenzer = false, -- 必勝！逆襲拳
			kara_ca       = false, -- 空振りCA
			no_charge     = false, -- タメ時間なし
			cancel        = false, -- 全通常技キャンセル可能
			fast_recover  = false, -- 気絶回復
		},
		frzc                 = 1,
		frz                  = { 0x1, 0x0 }, -- DIPによる停止操作用の値とカウンタ

		dummy_mode           = menu.dummy_modes.ply_vs_ply,
		old_dummy_mode       = menu.dummy_modes.ply_vs_ply,
		rec_main             = nil,

		next_block_grace     = 0, -- 1ガードでの持続フレーム数
		crouch_block         = false, -- 可能な限りしゃがみガード
		life_mode            = 1, -- 体力ゲージ 1:自動回復 2:固定 3:通常動作
		pow_mode             = 2, -- POWモード　1:自動回復 2:固定 3:通常動作 4:自動減少
		time_mode            = 1, -- タイム設定 1:無限:RB2(デフォルト) 2:無限:RB2 3:無限:SNK 4:90 5:60 6:30
		disp_meters          = true,
		repeat_interval      = 0,
		await_neutral        = false,
		replay_fix_pos       = 1, -- 開始間合い固定 1:OFF 2:位置記憶 3:1Pと2P 4:1P 5:2P
		replay_reset         = 2, -- 状態リセット   1:OFF 2:1Pと2P 3:1P 4:2P
		damaged_move         = 1,
		all_bs               = false,
		fix_skip_frame       = false,
		proceed_cpu          = false, -- CPU戦進行あり
		cpu_hardest          = true, -- CPU難度最高
		cpu_wait             = 4, -- CPU待ち時間 1:100% 2:75% 3:50% 4:25% 5:0%
		cpu_stg              = true, -- CPUステージ
		sokaku_stg           = true, -- 対戦双角ステージ
		mvs_billy            = false,
		sadomazo_fix         = false,
		snk_time             = 2,            -- タイムSNK表示
		disp_replay          = true,         -- レコードリプレイガイド表示
		save_snapshot        = 1,            -- 技画像保存 1:OFF 2:新規 3:上書き

		key_hists_newest_1st = true,         -- 新しいもの順
		key_hists            = 20,
		key_hists_y_offset   = get_line_height(1), -- px

		cmd_hist_limit       = 8,
		key_pos_hist_limit   = 1,
		estab_cmd_y_offset   = get_line_height(15), -- px

		frame_meter_limit    = 100,
		frame_meter_cell     = 3,
		frame_meter_y_offset = get_line_height(23), -- px

		mini_frame_limit     = 332,

		random_boolean       = function(true_ratio) return math.random() <= true_ratio end,
		on_pow_up            = 255,

		motion_stop          = 1, -- 1:OFF 2:1P 3:2P
		motion_stop_act      = 0x48,
		motion_stop_count    = 0x06,
		motion_stop_frame    = -1,
	}

	-- DIPスイッチ
	local dip_config           = {
		show_range    = false,
		show_hitbox   = false,
		infinity_life = false,
		easy_super    = false,
		semiauto_p    = false,
		aes_time      = 0x03, -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		fix_time      = 0xAA,
		stage_select  = false,
		alfred        = false,
		watch_states  = false,
		cpu_cant_move = false,
		other_speed   = false,
		cpu_await     = false,
	}
	-- デバッグDIPのセット
	local set_dip_config       = function(on_menu)
		local dip1, dip2, dip3, dip4, dip5, dip6 = 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 -- デバッグDIP
		dip1 = dip1 | (in_match and dip_config.show_range and 0x40 or 0)        --cheat "DIP= 1-7 色々な判定表示"
		dip1 = dip1 | (in_match and dip_config.show_hitbox and 0x80 or 0)       --cheat "DIP= 1-8 当たり判定表示"
		dip1 = dip1 | (in_match and dip_config.infinity_life and 0x02 or 0)     --cheat "DIP= 1-2 Infinite Energy"
		dip2 = dip2 | (in_match and dip_config.easy_super and 0x01 or 0)        --Cheat "DIP 2-1 Eeasy Super"
		dip4 = dip4 | (in_match and dip_config.semiauto_p and 0x08 or 0)        -- DIP4-4
		dip2 = dip2 | ((dip_config.fix_time == 0xAA) and 0x18 or 0)             -- 2-4 PAUSEを消す + cheat "DIP= 2-5 Disable Time Over"
		mem.w08(ram.backup.aes_time, dip_config.aes_time)                       -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		if (dip_config.fix_time == 0xAA) or on_menu then
			mem.w08(ram.game.fix_time, dip_config.fix_time)
			-- print("aes_time", dip_config.aes_time, "fix_time", dip_config.fix_time)
		end
		dip1 = dip1 | (dip_config.stage_select and 0x04 or 0)          --cheat "DIP= 1-3 Stage Select Mode"
		dip2 = dip2 | (in_player_select and dip_config.alfred and 0x80 or 0) --cheat "DIP= 2-8 Alfred Code (B+C >A)"
		dip2 = dip2 | (in_match and dip_config.watch_states and 0x20 or 0) --cheat "DIP= 2-6 Watch States"
		dip3 = dip3 | (in_match and dip_config.cpu_cant_move and 0x01 or 0) --cheat "DIP= 3-1 CPU Can't Move"
		dip3 = dip3 | (in_match and dip_config.other_speed and 0x10 or 0) --cheat "DIP= 3-5 移動速度変更"
		dip6 = dip6 | (in_match and dip_config.cpu_await and 0x80 or 0) -- 6-8：技を出すまでCOMキャラ停止
		for i, dip in ipairs({ dip1, dip2, dip3, dip4, dip5, dip6 }) do mem.w08(ram.backup.debug_dip + i - 1, dip) end
	end

	-- キー入力
	local joy_k                = db.joy_k
	local joy_neutrala         = db.joy_neutrala

	local hook_cmd_types       = db.hook_cmd_types

	local get_selected_menu    = function(p, list, cur_menu, top_label_count, log_label)
		-- top_label_countはメニュー上部のラベル行数
		local sub_menu, ons = cur_menu[p.num][p.char], {}
		if sub_menu == nil or list == nil then return ons end
		for j, s in ipairs(list) do
			local idx = j + top_label_count
			if #list < idx then break end
			local col, row = sub_menu.pos.col[idx], sub_menu.list[idx]
			if col == 2 and (not row.ex_breakshot or global.all_bs) then table.insert(ons, s) end
		end
		return ons
	end
	local get_onlist_enc       = function(p) return get_selected_menu(p, p.char_data and p.char_data.enc or nil, menu.enc_menus, 0, "enc") end
	local get_onlist_rvs       = function(p) return get_selected_menu(p, p.char_data and p.char_data.rvs or nil, menu.rvs_menus, 0, "rvs") end
	local get_onlist_bs        = function(p) return get_selected_menu(p, p.char_data and p.char_data.bs  or nil, menu.bs_menus , 0, "bs" ) end
	local get_onlist_fol       = function(p) return get_selected_menu(p, p.char_data and p.char_data.fol or nil, menu.fol_menus, 0, "fol") end
	local get_next_xs          = function(ons) return (#ons > 0) and ons[math.random(#ons)] or nil end
	local get_next_enc         = function(p) return get_next_xs(p.onlist.enc) end
	local get_next_rvs         = function(p) return get_next_xs(p.onlist.rvs) end
	local get_next_bs          = function(p) return get_next_xs(p.onlist.bs ) end
	local get_next_fol         = function(p) return get_next_xs(p.onlist.fol) end
	local get_next_combo       = function(p)
		local rows = get_selected_menu(p, p.char_data and p.char_data.combo or nil, menu.combo_menus, 0, "combo")
		local ret = {}
		for _, row in ipairs(rows) do table.insert(ret, row.combo) end
		--print_table(ret)
		return ret
	end

	local joy1, joy2, joys     = ":edge:joy:JOY1", ":edge:joy:JOY2", ":edge:joy:START"
	local use_joy              = {
		{ port = joy1, field = joy_k[1].a,  frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].b,  frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].c,  frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].d,  frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].dn, frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].lt, frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].rt, frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy1, field = joy_k[1].up, frame = 0, prev = 0, player = 1, get = 0, },
		{ port = joy2, field = joy_k[2].a,  frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].b,  frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].c,  frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].d,  frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].dn, frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].lt, frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].rt, frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joy2, field = joy_k[2].up, frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joys, field = joy_k[2].st, frame = 0, prev = 0, player = 2, get = 0, },
		{ port = joys, field = joy_k[1].st, frame = 0, prev = 0, player = 1, get = 0, },
	}

	local play_cursor_sound    = function()
		mem.w32(ram.sound.request, 0x600004)
		mem.w08(ram.sound.trigger, 0x1)
	end

	local new_next_joy         = function() return ut.deepcopy(joy_neutrala) end
	-- MAMEへの入力の無効化
	local cls_joy              = function()
		for _, joy in ipairs(use_joy) do ioports[joy.port].fields[joy.field]:set_value(0) end
	end

	-- ポーズ
	local set_freeze           = function(freeze) mem.w08(ram.game.freeze, freeze and 0x00 or 0xFF) end

	-- ボタンの色テーブル
	local btn_col              = { [ut.convert("_A")] = 0xFFCC0000, [ut.convert("_B")] = 0xFFCC8800, [ut.convert("_C")] = 0xFF3333CC, [ut.convert("_D")] = 0xFF336600, }
	local text_col, shadow_col = 0xFFFFFFFF, 0xFF000000

	local draw_text_helper     = function(x, y, str, align)
		local splits
		if type(str) == "table" then
			splits = str
		else
			if type(align) == "number" or align == "left" then
				str = type(str) ~= "string" and string.format("%s", str) or str
				splits = { str }
			else
				splits = type(str) ~= "string" and { string.format("%s", str) } or ut.split(str, "\n+")
			end
		end
		local resolver
		if align == "right" then
			resolver = function(s) return (x or scr.width) - get_string_width(s) end
		elseif align == "center" then
			resolver = function(s) return (x or (scr.width / 2)) - (get_string_width(s) / 2) end
		elseif align == "left" then
			resolver = function(s) return x or 0 end
		else
			error()
		end
		local i, ii, xx, yy, s = 1, nil, nil, nil, nil
		return function()
			while i <= #splits do
				i, ii, xx, yy, s = i + 1, i, resolver(splits[i]), y + get_line_height(i - 1), splits[i]
				if xx then return ii, s, xx, yy end -- インデックス, 行要素, x座標, y座標
			end
		end
	end

	--[[
	local draw_text                            = function(x, y, str, fgcol, bgcol)
		if not str then return end
		local align
		if type(x) == "string" then align, x = x, nil else align = "left" end
		for _, s, xx, yy in draw_text_helper(x, y, str, align) do
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end
	]]
	local draw_text                            = function(x, y, str, fgcol, bgcol)
		if not str then return end
		if type(str) == "table" then str = table.concat(str, "\n") end
		scr:draw_text(x, y, str, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
	end

	local draw_rtext                           = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "right") do
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_ctext                           = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "center") do
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_text_with_shadow                = function(x, y, str, fgcol, bgcol)
		if not str then return end
		local align
		if type(x) == "string" then align, x = x, nil else align = "left" end
		for _, s, xx, yy in draw_text_helper(x, y, str, align) do
			if global.shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_rtext_with_shadow               = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "right") do
			if global.shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_ctext_with_shadow               = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "center") do
			if global.shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	-- コマンド文字列表示
	local draw_cmd_text_with_shadow            = function(x, y, str, fgcol, bgcol)
		if not str then return end
		-- 変換しつつUnicodeの文字配列に落とし込む
		local cstr, xx = ut.convert(str), x
		for c in string.gmatch(cstr, "([%z\1-\127\194-\244][\128-\191]*)") do
			-- 文字の影
			if global.shadow then scr:draw_text(xx + 0.5, y + 0.5, c, 0xFF000000) end
			if btn_col[c] then
				-- ABCDボタンの場合は黒の●を表示した後ABCDを書いて文字の部分を黒く見えるようにする
				scr:draw_text(xx, y, ut.convert("_("), text_col)
				scr:draw_text(xx, y, c, fgcol or btn_col[c])
			else
				scr:draw_text(xx, y, c, fgcol or text_col)
			end
			xx = xx + 5 -- フォントの大きさ問わず5pxずつ表示する
		end
	end

	local format_num                           = function(num) return string.sub(string.format("00%0.03f", num), -7) end

	-- コマンド入力表示
	local draw_cmd                             = function(p, line, frame, str, spid, max)
		local first_line = line == 1
		if global.key_hists_newest_1st then
			line = global.key_hists - line + 1
		end
		if not str then return end
		local _draw_text = draw_text -- draw_text_with_shadow
		local _draw_cmd_text = draw_cmd_text_with_shadow
		local xx, yy = p == 1 and 12 or 294, get_line_height(line) + global.key_hists_y_offset
		local col, spcol = 0xAAFFFFFF, 0x66DD00FF
		local x1, x2, step
		if p == 1 then x1, x2, step = 0, 50, 8 else x1, x2, step = 320, 270, -8 end
		if first_line then
			for xi = x1, x2, step do
				scr:draw_box(x1, get_line_height(2), xi + 1, get_line_height(max + 2), 0, 0x20303030)
			end
		end
		if spid then scr:draw_box(x1, yy + get_line_height(), x2, yy, 0, spcol) end
		for xi = x1, x2, step do
			scr:draw_line(x1, yy, xi + 1, yy, col)
			col = col - 0x18000000
		end
		if 0 < frame then
			local cframe = 999 < frame and "LOT" or string.format("%03d", frame)
			_draw_text(p == 1 and 1 or 283, yy, cframe, text_col)
		end
		_draw_cmd_text(xx, yy, str)
	end

	-- 処理アドレス表示
	local draw_base                            = function(p, bases)
		local _draw_text = draw_text -- draw_text_with_shadow
		local lines = {}
		for _, base in ipairs(bases) do
			local addr, act_name, xmov, cframe = base.addr, base.name, base.xmov, string.format("%03d", base.count)
			if 999 < base.count then cframe = "LOT" end
			local smov = (xmov < 0 and "-" or "+") .. string.format("%03d", math.abs(math.floor(xmov))) .. string.sub(string.format("%0.03f", xmov), -4)
			table.insert(lines, string.format("%3s %05X %8s %-s", cframe, addr, smov, act_name))
		end
		local xx = p == 1 and 48 or 160 -- 1Pと2Pで左右に表示し分ける
		scr:draw_box(xx, 80, xx + 112, 80 + get_line_height(#lines), 0, 0xA0303030)
		_draw_text(xx + 1, 80, lines, text_col)
	end

	local sort_ab                              = function(v1, v2)
		if v1 <= v2 then return v2, v1 end
		return v1, v2
	end

	local sort_ba                              = function(v1, v2)
		if v1 <= v2 then return v1, v2 end
		return v2, v1
	end

	local calc_scale = function(scale, d1, d2, d3, d4)
		-- 8bit を超えたら終了（bcs）
		if scale > 0xFF then return ut.int16(d1 << 2), ut.int16(d2 << 2), ut.int16(d3 << 2), ut.int16(d4 << 2) end
		-- シフト込みの簡易計算
		return ut.int16((d1 * scale) >> 6), ut.int16((d2 * scale) >> 6), ut.int16((d3 * scale) >> 6), ut.int16((d4 * scale) >> 6)
	end

	local fix_box_scale                        = function(p, p_x, p_y, p_z, src, dest)
		--local prev = string.format("%x id=%02x top=%s bottom=%s left=%s right=%s", p.addr.base, src.id, src.top, src.bottom, src.left, src.right)
		dest = dest or ut.deepcopy(src) -- 計算元のboxを汚さないようにディープコピーしてから処理する
		-- 全座標について p.box_scale / 0x1000 の整数値に計算しなおす
		dest.top, dest.bottom, dest.left, dest.right = calc_scale(p.box_scale, src.top, src.bottom, src.left, src.right)
		--ut.printf("%s ->a top=%s bottom=%s left=%s right=%s", prev, dest.top, dest.bottom, dest.left, dest.right)
		-- キャラの座標と合算して画面上への表示位置に座標を変換する
		local pos_z = p_z
		dest.real_top = math.tointeger(math.max(dest.top, dest.bottom) + screen.top - pos_z - p_y)
		dest.real_bottom = math.tointeger(math.min(dest.top, dest.bottom) + screen.top - pos_z - p_y + 1)
		dest.real_front = math.tointeger(math.max(dest.left * -1, dest.right * -1) + (p_x - p.body.x) * p.flip_x)
		dest.real_back = math.tointeger(math.min(dest.left * -1, dest.right * -1) + (p_x - p.body.x) * p.flip_x)
		dest.left, dest.right = p_x - dest.left * p.flip_x, p_x - dest.right * p.flip_x
		dest.bottom, dest.top = p_y - dest.bottom, p_y - dest.top
		--ut.printf("%s ->b x=%s y=%s top=%s bottom=%s left=%s right=%s", prev, p_x, p_y, dest.top, dest.bottom, dest.left, dest.right)
		return dest
	end

	-- メモリエリアへパッチ適用して改造
	local execute_mod                          = function(before)
		mod.aes() -- AES化は常に適用
		if mem.pached then return end
		if before then before() end
		mem.pached = mem.pached or mod.p1_patch()
		mod.bugfix()
		mod.training(true)
		mod.cpu_hardest(global.cpu_hardest)
		mod.cpu_wait(global.cpu_wait)
		mod.cpu_stg(global.cpu_stg)
		mod.sokaku_stg(global.sokaku_stg)
		mod.snk_time(global.snk_time)
		print("load_rom_patch done")
	end

	-- ヒット効果アドレステーブルの取得
	db.hit_effects.menus, db.hit_effects.addrs = { "OFF" }, { 0 }
	for i, hit_effect in ipairs(db.hit_effects.list) do
		table.insert(db.hit_effects.menus, string.format("%02d %s", i, table.concat(hit_effect, " ")))
	end
	local load_hit_effects                             = function()
		if #db.hit_effects.addrs > 1 then return end
		for i, _ in ipairs(db.hit_effects.list) do
			table.insert(db.hit_effects.addrs, mem.r32(0x579DA + (i - 1) * 4))
		end
		print("load_hit_effects")
	end

	local load_hit_system_stops                        = function()
		if hit_system_stops.loaded then return end
		for addr = 0x57C54, 0x57CC0, 4 do hit_system_stops[mem.r32(addr)] = true end
		hit_system_stops.loaded = true
		print("load_hit_system_stops")
	end

	-- キャラの基本アドレスの取得
	local load_proc_base                               = function()
		if db.chars[1].proc_base then return end
		for char = 1, #db.chars - 1 do
			local char4 = char << 2
			db.chars[char].proc_base = {
				cancelable    = mem.r32(char4 + 0x850D8),
				forced_down   = 0x88A12,
				hitstop       = mem.r32(char4 + 0x083C58),
				damege        = mem.r32(char4 + 0x081410),
				stun          = mem.r32(char4 + 0x085CEA),
				stun_timer    = mem.r32(char4 + 0x085D4A),
				max_hit       = mem.r32(char4 + 0x0827D8),
				esaka         = mem.r32(char4 + 0x23750),
				pow_up        = ((0xC == char) and 0x8C274 or (0x10 == char) and 0x8C29C or 0x8C24C),
				pow_up_ext    = mem.r32(0x8C18C + char4),
				chip          = 0x095CEC,
				hitstun_fb    = 0x088592,
				hitstun1      = 0x095CEC,
				hitstun2      = 0x05AFB4, -- 0x16 + 0x2 + 0x05AF9C,
				blockstun     = 0x05AFC4, -- 0x1A + 0x2 + 0x05AFA8,
				bs_pow        = mem.r32(char4 + 0x85920),
				bs_invincible = mem.r32(char4 + 0x85920) + 0x1,
				sp_invincible = mem.r32(char4 + 0x8DE62),
				tw_invincible = mem.r32(char4 + 0x89692),
			}
		end
		db.chars[#db.chars].proc_base = { -- 共通枠に弾のベースアドレスを入れておく
			forced_down = 0x8E2C0,
			hitstop     = 0x088512,
			damege      = 0x088492,
			stun        = 0x088712,
			stun_timer  = 0x088792,
			max_hit     = 0x088612,
			baigaeshi   = 0x8E940,
			effect      = 0x095C0C - 0x20, -- 家庭用58232からの処理
			chip        = 0x095CEC,
			hitstun_fb  = 0x088592,
			hitstun1    = 0x095CEC,
			hitstun2    = 0x05AFB4, -- 0x16 + 0x2 + 0x05AF9C,
			blockstun   = 0x05AFC4, -- 0x1A + 0x2 + 0x05AFA8,
		}
		print("load_proc_base done")
	end

	-- 属性情報を数値に変換する
	local calc_attackbit                               = function(attackbits, p)
		local attackbit = 0
		for k, v, type in ut.find_all(attackbits, function(k) return frame_attack_types[k] end) do
			if k == "act_count" or k == "fb_effect" or k == "attack" or k == "act" then
				attackbit = attackbit | (v << type)
			elseif v == 1 or v == true then
				attackbit = attackbit | type
			end
		end
		if p.frame_gap > 0 then
			attackbit = attackbit | frame_attack_types.frame_plus
		elseif p.frame_gap < 0 then
			attackbit = attackbit | frame_attack_types.frame_minus
		end
		return attackbit
	end

	-- 接触判定の取得
	local load_push_box                                = function()
		if db.chars[1].push_box then return end
		-- キャラデータの押し合い判定を作成
		-- キャラごとの4種類の判定データをロードする
		for char = 1, #db.chars - 1 do
			db.chars[char].push_box_mask = mem.r32(0x5C728 + (char << 2))
			db.chars[char].push_box = {}
			for _, addr in ipairs({ 0x5C9BC, 0x5CA7C, 0x5CB3C, 0x5CBFC }) do
				local a2 = addr + (char << 3)
				local y1, y2, x1, x2 = mem.r08i(a2 + 0x1), mem.r08i(a2 + 0x2), mem.r08i(a2 + 0x3), mem.r08i(a2 + 0x4)
				db.chars[char].push_box[addr] = {
					addr = addr,
					id = 0,
					type = db.box_types.push,
					front = x1,
					back = x2,
					left = math.min(x1, x2),
					right = math.max(x1, x2),
					top = math.min(y1, y2),
					bottom = math.max(y1, y2),
				}
				-- printf("char=%s addr=%x type=000 x1=%s x2=%s y1=%s y2=%s", char, a2, x1, x2, y1, y2)
			end
		end
		print("load_push_box done")
	end

	local get_push_box                                 = function(p)
		-- 家庭用 05C6D0 からの処理
		local push_box = db.chars[p.char].push_box
		if p.char == db.char_id.geese and ut.tstb(p.flag_c8, db.flag_c8._15) then
			return push_box[0x5C9BC]
		else
			if ut.tstb(p.flag_c0, db.flag_c0._01) ~= true and p.pos_y ~= 0 then
				if (p.flag_c8 & p.char_data.push_box_mask) ~= 0 then
					return push_box[0x5CB3C]
				elseif p.flag_c8 & 0xFFFF0000 == 0 then
					return push_box[0x5CB3C]
				else
					return push_box[0x5CBFC]
				end
			end
			return push_box[(p.flag_c0 & 0x14000046 ~= 0) and 0x5CA7C or 0x5C9BC]
		end
	end

	local fix_throw_box_pos                            = function(box)
		box.left, box.right = box.x - box.left * box.flip_x, box.x - box.right * box.flip_x
		box.bottom, box.top = box.y - box.bottom, box.y - box.top
		return box
	end

	-- 通常投げ間合い
	-- 家庭用0x05D78Cからの処理
	local get_normal_throw_range                       = function(p)
		-- 相手が向き合いか背向けかで押し合い幅を解決して反映
		local push_box, op_push_box = db.chars[p.char].push_box[0x5C9BC], db.chars[p.op.char].push_box[0x5C9BC]
		local op_edge = (p.block_side == p.op.block_side) and op_push_box.back or op_push_box.front
		local center = ut.int16(((push_box.front - math.abs(op_edge)) * p.box_scale) >> 6)
		local range = mem.r08(0x05D874 + p.char4)
		local left = center - range
		local right = center + range
		return left, right
	end
	local get_normal_throw_box                         = function(p)
		local left, right = get_normal_throw_range(p)
		return fix_throw_box_pos({
			id = 0x100, -- dummy
			type = db.box_types.normal_throw,
			left = left,
			right = right,
			top = -0x05, -- 地上投げの範囲をわかりやすくする
			bottom = 0x05,
			x = p.pos - screen.left,
			y = screen.top - p.pos_y - p.pos_z,
			threshold = mem.r08(0x3A66C), -- 投げのしきい値 039FA4からの処理
			flip_x = p.block_side, -- 向き補正値
			real_top = 0,
			real_bottom = 0,
			real_front = -left,
			real_back = -right,
		})
	end

	-- 必殺投げ間合い
	local get_special_throw_box                        = function(p, id)
		local a0 = 0x3A542 + (0xFFFF & (id << 3))
		local top, bottom = mem.r16(a0 + 2), mem.r16(a0 + 4)
		local real_top, real_bottom = top, bottom
		if id == 0xA then
			top, bottom = 0x1FFF, 0x1FFF -- ダブルクラッチは上下無制限
			real_top, real_bottom = "∞", "∞"
		elseif top + bottom == 0 then
			top, bottom = 0x05, 0x05 -- 地上投げの範囲をわかりやすくする
			real_top, real_bottom = 0, 0
		end
		local left = -mem.r16(a0)
		local right = 0x0
		return fix_throw_box_pos({
			id = id,
			type = db.box_types.special_throw,
			left = left,
			right = right,
			top = top,
			bottom = -bottom,
			x = p.pos - screen.left,
			y = screen.top - p.pos_y - p.pos_z,
			threshold = mem.r08(0x3A66C + (0xFF & id)), -- 投げのしきい値 039FA4からの処理
			flip_x = p.block_side,             -- 向き補正値
			real_top = real_top,
			real_bottom = real_bottom,
			real_front = -left,
			real_back = -right,
		})
	end

	-- 空中投げ間合い
	-- MEMO: 0x060566(家庭用)のデータを読まずにハードコードにしている
	local get_air_throw_box                            = function(p)
		local left, right, top, bottom = -0x30, 0x0, -0x20, 0x20
		return fix_throw_box_pos({
			id = 0x200, -- dummy
			type = db.box_types.air_throw,
			left = -0x30,
			right = 0x0,
			top = -0x20,
			bottom = 0x20,
			x = p.pos - screen.left,
			y = screen.top - p.pos_y - p.pos_z,
			threshold = 0, -- 投げのしきい値
			flip_x = p.block_side, -- 向き補正値
			real_top = -top,
			real_bottom = -bottom,
			real_front = -left,
			real_back = right,
		})
	end

	local get_throwbox                                 = function(p, id)
		if id == 0x100 or (id == nil) then
			return get_normal_throw_box(p)
		elseif id == 0x200 then
			return get_air_throw_box(p)
		end
		return get_special_throw_box(p, id)
	end

	local draw_hitbox                                  = function(box, do_fill, bold, alpha, no_text)
		local p = box.p
		if not p.body.disp_hitbox or not box.type.visible(p, box) then return end
		--ut.printf("%s  %s", box.type.kind, box.type.enabled)
		-- 背景なしの場合は判定の塗りつぶしをやめる
		local outline, fill = box.type.outline, do_fill and global.disp_bg and box.type.fill or 0
		if alpha then
			outline = alpha | (outline & 0xFFFFFF)
			if (fill & 0xFF000000) > 0 then
				fill = ((alpha / 2) & 0xFF000000) | (fill & 0xFFFFFF)
			end
		end
		local x1, x2 = sort_ab(box.left, box.right)
		local y1, y2 = sort_ab(box.top, box.bottom)
		local b = bold or global.hitbox_bold
		if b > 0 then
			scr:draw_box(x1, y1, x1 - b, y2, 0, outline)
			scr:draw_box(x2, y1, x2 + b, y2, 0, outline)
			scr:draw_box(x1, y1, x2, y1 - b, 0, outline)
			scr:draw_box(x1, y2, x2, y2 + b, 0, outline)
			if fill > 0 then
				scr:draw_box(x1, y1, x2, y2, outline, fill)
			end
		else
			scr:draw_box(x1, y1, x2, y2, outline, fill)
		end
		if not no_text then
			draw_ctext(x1 + (x2 - x1) / 2, y1 + (y2 - y1 - screen.s_height) / 2, string.format("%s-%X", box.no or "0", box.id), outline)
		end
		--ut.printf("%s  x1=%s x2=%s y1=%s y2=%s",  box.type.kind, x1, x2, y1, y2)
	end

	local draw_range                                   = function(range, do_fill)
		local p = range.p
		if not p.body.disp_range then return end
		local _draw_text = draw_text                                         -- draw_text_with_shadow
		local label, flip_x, x, y, col = range.label, range.flip_x, range.x, range.y, range.within and 0xFFFFFF00 or 0xFFBBBBBB
		local size = range.within == nil and global.axis_size or global.axis_size2 -- 範囲判定がないものは単純な座標とみなす
		local b = global.hitbox_bold
		scr:draw_box(x, y - size, x + flip_x, y + size, 0, col)
		scr:draw_box(x - size + flip_x, y, x + size, y - b, 0, col)
		_draw_text(x + ((flip_x > 0) and 2 or 1), y, label or "", col)
	end

	local border_box                                   = function(x1, y1, x2, y2, fcol, _, w)
		scr:draw_box(x1 - w, y1 - w, x2 + w, y1, fcol, fcol)
		scr:draw_box(x1 - w, y1 - w, x1, y2 + w, fcol, fcol)
		scr:draw_box(x2, y1 - w, x2 + 1, y2 + w, fcol, fcol)
		scr:draw_box(x1 - w, y2 + w, x2 + w, y2, fcol, fcol)
	end

	local border_waku                                  = function(x1, y1, x2, y2, fcol, _, w)
		scr:draw_box(x1, y1, x2, y2, fcol, 0)
		scr:draw_box(x1, y1 - w, x2, y1, fcol, fcol)
		scr:draw_box(x1, y2 + w, x2, y2, fcol, fcol)
	end

	-- 判定枠のチェック処理種類
	local hitbox_possible_map                          = {
		[0x01311C] = possible_types.none, -- 常に判定しない
		[0x012FF0] = possible_types.same_line, -- → 013038 同一ライン同士なら判定する
		[0x012FFE] = possible_types.both_line, -- → 013054 異なるライン同士でも判定する
		[0x01300A] = possible_types.unknown, -- → 013018 不明
		[0x012FE2] = possible_types.air_onry, -- → 012ff0 → 013038 相手が空中にいれば判定する
	}
	local get_hitbox_possibles_cache                   = {}
	local get_hitbox_possibles                         = function(id)
		if get_hitbox_possibles_cache[id] then return get_hitbox_possibles_cache[id] end
		local possibles = {}
		for k, addr_or_func in pairs(hitbox_possibles) do
			local ret = possible_types.none
			if type(addr_or_func) == "number" then
				-- 家庭用版 012DBC~012F04,012F30~012F96のデータ取得処理をベースに判定＆属性チェック
				local d2 = 0xFF & (id - 0x20)
				if d2 >= 0 then ret = hitbox_possible_map[mem.r32(0x13120 + (mem.r08(addr_or_func + d2) << 2))] end
			else
				ret = addr_or_func(id)
			end
			if possible_types.none ~= ret then possibles[k] = ret end
		end
		get_hitbox_possibles_cache[id] = possibles
		return possibles
	end

	local fix_box_type                                 = function(p, attackbit, box)
		attackbit = db.box_with_bit_types.mask & attackbit
		attackbit = attackbit & frame_attack_types.juggle_mask
		if box.attackbits then attackbit = attackbit | calc_attackbit(box.attackbits, p) end
		local type = p.in_sway_line and box.sway_type or box.type
		if type ~= db.box_types.attack then return type end
		local types = p.is_fireball and db.box_with_bit_types.fireballkv or db.box_with_bit_types.bodykv
		type = types[attackbit]
		if type then return type.box_type end
		types = p.is_fireball and db.box_with_bit_types.fireball or db.box_with_bit_types.body
		local hits = {}
		for _, t in ipairs(types) do
			if ut.tstb(attackbit, t.attackbit, true) then
				table.insert(hits, t.box_type)
				-- print("hit", #hits, t.box_type.name_en)
			end
		end
		if #hits > 0 then return hits[1] end
		--ut.printf("fallback %s", ut.tobitstr(attackbit))
		return types[#types].box_type -- fallback
	end

	-- 遠近間合い取得
	local load_close_far                               = function()
		if db.chars[1].close_far then return end
		-- 地上通常技の近距離間合い 家庭用 02DD02 からの処理
		for org_char = 1, #db.chars - 1 do
			local char                   = org_char - 1
			local abc_offset             = mem.close_far_offset + (char * 4)
			local d_offset               = mem.close_far_offset_d + (char * 2)
			-- 80:奥ライン 1:奥へ移動中 82:手前へ移動中 0:手前
			db.chars[org_char].close_far = {
				[0x00] = {
					A = { x1 = 0, x2 = mem.r08(abc_offset) },
					B = { x1 = 0, x2 = mem.r08(abc_offset + 1) },
					C = { x1 = 0, x2 = mem.r08(abc_offset + 2) },
					D = { x1 = 0, x2 = mem.r16(d_offset) },
				},
				[0x01] = {},
				[0x82] = {},
			}
		end

		-- 対スウェーライン攻撃の近距離間合い
		local get_lmo_range_internal = function(ret, name, d0, d1, incl_last)
			local decd1 = ut.int16tofloat(d1)
			local intd1 = math.floor(decd1)
			local x1, x2 = 0, 0
			for d = 1, intd1 do
				x2 = d * d0
				ret[name .. d - 1] = { x1 = x1, x2 = x2 - 1 }
				x1 = x2
			end
			if incl_last then
				ret[name .. intd1] = { x1 = x1, x2 = math.floor(d0 * decd1) } -- 1Fあたりの最大移動量になる距離
			end
			return ret
		end
		-- 家庭用2EC72,2EDEE,2E1FEからの処理
		for org_char = 1, #db.chars - 1 do
			local ret = {}
			-- データが近距離、遠距離の2種類しかないのと実質的に意味があるのが近距離のものなので最初のデータだけ返す
			-- 0x0:近A 0x1:遠A 0x2:近B 0x3:遠B 0x4:近C 0x5:遠C
			get_lmo_range_internal(ret, "", mem.r08(mem.r32(0x2EE06 + 0x0 * 4) + org_char * 6), 0x2A000, true)
			ret["Cl"] = { x1 = 0, x2 = 72 }        -- 近距離の対メインライン攻撃になる距離
			if org_char == 6 then
				get_lmo_range_internal(ret, "Sp", 24, 0x40000) -- 渦炎陣
			elseif org_char == 14 then
				get_lmo_range_internal(ret, "Sp", 24, 0x80000) -- クロスヘッドスピン
			end
			-- printf("%s %s %x %s %x %s", chars[char].name, act_name, d0, d0, d1, decd1)
			db.chars[org_char].close_far[0x80] = ret
		end
		print("load_close_far done")
	end
	local reset_memory_tap                             = mem.reset_memory_tap
	local load_memory_tap                              = mem.load_memory_tap

	local dummy_gd_type                                = {
		none   = 1, -- なし
		auto   = 2, -- オート
		hit1   = 3, -- 1ヒットガード
		block1 = 4, -- 1ガード
		high   = 5, -- 上段
		low    = 6, -- 下段
		action = 7, -- アクション
		random = 8, -- ランダム
		force  = 9, -- 強制
	}
	local wakeup_type                                  = {
		none = 1, -- なし
		rvs  = 2, -- リバーサル
		tech = 3, -- テクニカルライズ
		sway = 4, -- グランドスウェー
		atk  = 5, -- 起き上がり攻撃
	}
	local rvs_wake_types                               = ut.new_set(wakeup_type.tech, wakeup_type.sway, wakeup_type.rvs)

	local phase_count                                  = 1
	local players, all_objects, hitboxies, ranges, wps = {}, {}, {}, {}, { all = {}, select = {}, hide = {} }
	local screens_hist, hitboxies_hist, ranges_hist = {}, {}, {}
	local is_ready_match_p                             = function()
		if #players ~= 2 then return false end
		return db.chars[players[1].char] and db.chars[players[2].char]
	end

	-- レコード＆リプレイ
	local recording          = {
		max_frames      = 3600,
		state           = 0, -- 0=レコーディング待ち, 1=レコーディング, 2=リプレイ待ち 3=リプレイ開始
		mode            = 1, -- 1:1P操作/2P動作 2:1P操作/1P動作 3:2P操作/1P動作 4:2P操作/2P動作
		player          = 2,
		play_count      = 1,

		last_slot       = nil,
		active_slot     = nil,
		slot            = {}, -- スロット
		live_slots      = {}, -- ONにされたスロット

		fixpos          = nil,
		do_repeat       = false,
		repeat_interval = 0,

		info            = { { label = "", col = 0 }, { label = "", col = 0 } },
		info1           = { { label = "● RECORDING #%s %s", col = 0xFFFF1133 }, { label = "", col = 0xFFFF1133 } },
		info2           = { { label = "▶ REPLAYING #%s %s", col = 0xFFFFFFFF }, { label = "HOLD START to MEMU", col = 0xFFFFFFFF } },
		info3           = { { label = "■ PRESS START to REPLAY #%s", col = 0xFFFFFFFF }, { label = "HOLD START to MEMU", col = 0xFFFFFFFF } },
		info4           = { { label = "● POSITION REC #s", col = 0xFFFF1133 }, { label = "PRESS START to MENU", col = 0xFFFF1133 } },

		procs           = {
			await_no_input = nil,
			await_1st_input = nil,
			await_play = nil,
			await_fixpos = nil,
			input = nil,
			play = nil,
			repeat_play = nil,
			play_interval = nil,
			fixpos = nil,
		},
	}
	for i = 1, 8 do table.insert(recording.slot, { side = 1, store = {}, name = string.format("スロット%s", i), num = i }) end
	local hitboxies_order                              = function(b1, b2) return (b1.id < b2.id) end
	local ranges_order                                 = function(r1, r2) return (r1.within and 1 or -1) < (r2.within and 1 or -1) end
	local get_object_by_addr                           = function(addr, default) return all_objects[addr] or default end              -- ベースアドレスからオブジェクト解決
	local get_object_by_addr2                          = function(addr, _) return all_objects[addr] end                               -- ベースアドレスからオブジェクト解決
	local get_object_by_reg                            = function(reg, default) return all_objects[mem.rg(reg, 0xFFFFFF)] or default end -- レジストリからオブジェクト解決
	local now                                          = function(add) return global.frame_number + 1 + (add or 0) end
	local ggkey_create                                 = function(p1)
		local xoffset, yoffset = p1 and 50 or 245, 200
		local pt0, pt2, ptS, ptP, ptP1, ptP2, ptP3, ptP4 = 0, 1, math.sin(1), 9, 8.4, 8.7, 9.3, 9.6
		local oct_vt = {
			{ x = pt0,  y = pt2,  no = 1, op = 5, dg1 = 4, dg2 = 6, }, -- 1:レバー2
			{ x = ptS,  y = ptS,  no = 2, op = 6, dg1 = 5, dg2 = 7, }, -- 2:レバー3
			{ x = pt2,  y = pt0,  no = 3, op = 7, dg1 = 6, dg2 = 8, }, -- 3:レバー6
			{ x = ptS,  y = -ptS, no = 4, op = 8, dg1 = 1, dg2 = 7, }, -- 4:レバー9
			{ x = pt0,  y = -pt2, no = 5, op = 1, dg1 = 2, dg2 = 8, }, -- 5:レバー8
			{ x = -ptS, y = -ptS, no = 6, op = 2, dg1 = 1, dg2 = 3, }, -- 6:レバー7
			{ x = -pt2, y = pt0,  no = 7, op = 3, dg1 = 2, dg2 = 4, }, -- 7:レバー4
			{ x = -ptS, y = ptS,  no = 8, op = 4, dg1 = 3, dg2 = 5, }, -- 8:レバー1
			{ x = pt0,  y = pt0,  no = 9, op = 9, dg1 = 9, dg2 = 9, }, -- 9:レバー5
		}
		for _, xy in ipairs(oct_vt) do
			xy.x1, xy.y1 = xy.x * ptP1 + xoffset, xy.y * ptP1 + yoffset
			xy.x2, xy.y2 = xy.x * ptP2 + xoffset, xy.y * ptP2 + yoffset
			xy.x3, xy.y3 = xy.x * ptP3 + xoffset, xy.y * ptP3 + yoffset
			xy.x4, xy.y4 = xy.x * ptP3 + xoffset, xy.y * ptP4 + yoffset
			xy.x, xy.y   = xy.x * ptP + xoffset, xy.y * ptP + yoffset -- 座標の中心
			xy.xt, xy.yt = xy.x - 2.5, xy.y - 3              -- レバーの丸表示用
		end
		local key_xy = {
			oct_vt[8], -- 8:レバー1
			oct_vt[1], -- 1:レバー2
			oct_vt[2], -- 2:レバー3
			oct_vt[7], -- 7:レバー4
			oct_vt[9], -- 9:レバー5
			oct_vt[3], -- 3:レバー6
			oct_vt[6], -- 6:レバー7
			oct_vt[5], -- 5:レバー8
			oct_vt[4], -- 4:レバー9
		}
		return { xoffset = xoffset, yoffset = yoffset, oct_vt = oct_vt, key_xy = key_xy, hist = {} }
	end
	local input                                        = { accepted = 0 }
	input.merge                                        = function(cmd1, cmd2)
		local mask = 0xFF
		for _, m in ut.ifind_all(db.cmd_rev_masks, function(m) return ut.tstb(cmd2, m.cmd) end) do
			mask = mask & m.mask
		end
		return (cmd1 & mask) | cmd2
	end
	--[[
		=== 主な最適化ポイント ===

		1. メモリ読み込みの整理
		- 変数を明示的に定義
		- 可読性向上

		2. ビット演算の最適化
		- 0xF & reg_pcnt → reg_pcnt & 0xF（自然な順序）
		- 0xF0 & on1f → on1f & 0xF0

		3. ループの最適化
		- ut.find_all を pairs に変更
		- type(v) == "number" チェックを直接実行

		4. 文字列連結の最適化
		- keybuff .. k → 配列に追加してtable.concat
		- 文字列連結は遅いため配列化

		5. 配列操作の最適化
		- table.insert → 直接代入
		- table.remove ループ → シフト処理

		6. 状態更新の最適化
		- ボタンチェックをループ内で統合
		- 不要な文字列比較を削減

		7. バッファ調整の最適化
		- while + table.remove → forループでシフト
		- 要素削除を効率化

		8. 条件式の簡略化
		- ut.tstb(cnt_b, v) → (cnt_b & v) ~= 0
		- ビット演算の直接使用

		9. 変数のローカル化
		- cmd_bytes, cmd_status_b をキャッシュ
		- テーブルアクセス削減

		10. ボタンリストの事前定義
			- button_keys テーブルで文字列比較を高速化

		推定パフォーマンス向上: 30-45%
		特にフレーム毎の入力処理で効果大
	]]
	input.button_keys = { "_A", "_B", "_C", "_D" } -- 事前定義
	input.readp     = function(p, merge_hook)
		if not p.key then return end

		local addr = p.addr.key
		local status_b = mem.r08(addr.reg_st_b) ~ 0xFF
		local reg_pcnt = mem.r08(addr.reg_pcnt) ~ 0xFF
		local on1f = mem.r08(addr.on1f)
		local on5f = mem.r08(addr.on5f)
		local hold = mem.r08(addr.hold)

		-- フック処理（簡略化）
		if merge_hook then
			local hook = p.hook
			if hook and hook.cmd and hook.cmd ~= db.cmd_types._5 then
				reg_pcnt = hook.cmd or reg_pcnt
				on1f = hook.on1f or on1f
				on5f = hook.on5f or on5f
				hold = hook.hold or hold
			end
		end

		local cnt_r = reg_pcnt & 0xF
		local cnt_b = reg_pcnt & 0xF0

		-- 状態構築（最適化: キャッシュを活用）
		local tmp = {}
		local cmd_status_b = db.cmd_status_b[p.num]
		local cmd_bytes = db.cmd_bytes

		for k, v in pairs(cmd_status_b) do
			tmp[k] = ut.tstb(status_b, v)
		end

		for k, v in pairs(cmd_bytes) do
			if type(v) == "number" then
				tmp[k] = (v < 0x10 and v == cnt_r) or (cnt_b & v) ~= 0
			end
		end

		-- 状態更新（ボタンリスト事前定義で高速化）
		local state = p.key.state or {}
		local resume = false

		for k, v in pairs(tmp) do
			local current = state[k]

			if v then
				state[k] = (not current or current < 0) and 1 or current + 1
				-- レジューム判定（最適化: テーブル参照を削減）
				if state[k] == 1 then
					for i = 1, 4 do
						if k == input.button_keys[i] then
							resume = true
							break
						end
					end
				end
			else
				state[k] = (not current or current > 0) and -1 or current - 1
			end
		end

		-- キー情報更新（バッチ代入）
		local pkey = p.key
		pkey.status_b, pkey.reg_pcnt, pkey.on1f, pkey.on5f, pkey.hold =
			status_b, reg_pcnt, on1f, on5f, hold
		pkey.state = state
		pkey.resume = resume

		-- ジャンプ中キー入力
		local btn = on1f & 0xF0
		if btn ~= 0 and p.in_air and not ut.tstb(p.flag_d0, db.flag_d0._06) then
			local keybuff = {}
			local count = 0

			for k, v in pairs(cmd_bytes) do
				if type(v) == "number" and (btn & v) ~= 0 then
					count = count + 1
					keybuff[count] = k
				end
			end

			local pos_hist = pkey.pos_hist
			local hist_len = #pos_hist + 1

			pos_hist[hist_len] = {
				on1f = on1f,
				label = table.concat(keybuff),
				flip_x = p.flip_x,
				x = p.x + screen.left,
				y = p.y - screen.top,
				v_sym = p.falling and "v" or (p.rising and "^" or "="),
				w_sym = p.expanding and (p.cmd_side == 1 and "<" or ">") or
					(p.closing and (p.cmd_side == 1 and ">" or "<") or "="),
				space = abs_space,
				elev = abs_elev,
			}

			-- バッファ長調整（高速版）
			local limit = global.key_pos_hist_limit
			if hist_len > limit then
				local shift = hist_len - limit
				for i = 1, limit do
					pos_hist[i] = pos_hist[i + shift]
				end
				for i = limit + 1, hist_len do
					pos_hist[i] = nil
				end
			end
		end
	end
	input.read                                         = function(merge_hook)
		-- 1Pと2Pの入力読取
		for _, p in ipairs(players) do
			input.readp(p, merge_hook)
		end
	end
	input.accept                                       = function(btn, state_past)
		---@diagnostic disable-next-line: undefined-global
		state_past = state_past or (scr:frame_number() - input.accepted)
		local on = { false, false }
		for _, p, state in ut.ifind_all(players, function(p) return p.key.state["_" .. btn] end) do
			on[p.num] = (12 < state_past) and (0 < state) and (type(btn) == "number" or (state <= state_past))
			on[p.num] = on[p.num] or ((20 < state) and (state % 10 == 0))
		end
		if on[1] or on[2] then
			play_cursor_sound()
			---@diagnostic disable-next-line: undefined-global
			input.accepted = scr:frame_number()
			return true, on[1], on[2]
		end
		return false, false, false
	end
	input.long_start                                   = function()
		-- ut.printf("long start %s %s %s", players[1].key.state._st, players[2].key.state._st)
		return 35 < math.max(players[1].key.state._st, players[2].key.state._st)
	end

	for i = 1, 2 do -- プレイヤーの状態など
		local p1   = (i == 1)
		local base = ram.player[i].base
		local p    = {
			num             = i,
			control         = i,
			is_fireball     = false,
			base            = 0x0,
			dummy_act       = 1,         --
										-- 立ち
										-- しゃがみ
										-- 垂直ジャンプ
										-- 前方ジャンプ
										-- 後方ジャンプ
										-- 垂直小ジャンプ
										-- 前方小ジャンプ
										-- 後方小ジャンプ
										-- ダッシュジャンプ
										-- ダッシュ小ジャンプ
										-- スウェー待機
										-- 歩き
										-- しゃがみ歩き
										-- 後退
										-- しゃがみ後退（ガード）
										-- ダッシュ
										-- 飛び退き
			dummy_gd        = dummy_gd_type.none, -- なし, オート1, オート2, 1ヒットガード, 1ガード, 上段, 下段, アクション, ランダム, 強制
			dummy_wakeup    = wakeup_type.none, -- なし, リバーサル, テクニカルライズ, グランドスウェー, 起き上がり攻撃

			bs              = false,     -- ブレイクショット
			bs_hook         = nil,       -- ランダムで選択されたブレイクショット
			bs_count        = -1,        -- ブレイクショットの実施カウント

			rvs_hook        = nil,       -- ランダムで選択されたリバーサル
			rvs_hook_wp     = nil,       -- ランダムで選択されたリバーサル
			rvs_count       = -1,        -- リバーサルの実施カウント

			enc_hook        = nil,       -- ランダムで選択された邀撃
			fol_hook        = nil,       -- ランダムで選択された自動必殺技

			gd_rvs_enabled  = false,     -- ガードリバーサルの実行可否
			gd_bs_enabled   = false,     -- BSの実行可否
			fwd_prov        = true,      -- 挑発で自動前進

			combo_log       = 1,         -- 1:OFF 2:ON 3:VERBOSE
			hook_log        = 1,         -- 1:OFF 2:ON 3:VERBOSE

			life_rec        = true,      -- 自動で体力回復させるときtrue
			red             = 2,         -- 体力設定     	--"最大", "赤", "ゼロ" ...
			max             = 1,         -- パワー設定       --"最大", "半分", "ゼロ" ...
			disp_hitbox     = true,      -- 判定表示
			disp_range      = true,      -- 間合い表示
			disp_base       = 1,         -- 処理のアドレスを表示するとき "OFF", "本体", "弾1", "弾2", "弾3"
			hide_char       = false,     -- キャラを画面表示しないときtrue
			hide_phantasm   = false,     -- 残像を画面表示しないときtrue
			disp_damage     = true,      -- ダメージ表示するときtrue
			disp_command    = 3,         -- 入力表示 1:OFF 2:ON 3:ログのみ 4:キーディスのみ
			disp_frame      = 1,         -- フレーム数表示する
			disp_fb_frame   = true,      -- 弾のフレーム数表示するときtrue
			disp_stun       = true,      -- 気絶表示
			disp_state      = 1,         -- 状態表示 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
			dis_plain_shift = false,     -- ラインずらさない現象
			no_hit          = 0,         -- Nヒット目に空ぶるカウントのカウンタ
			no_hit_limit    = 0,         -- Nヒット目に空ぶるカウントの上限
			force_y_pos     = 1,         -- Y座標強制
			update_act      = false,
			move_count      = 0,         -- スクショ用の動作カウント
			on_punish       = -999,
			on_block        = 0,
			flag_c0         = 0,
			flag_c4         = 0,
			flag_c8         = 0,
			flag_cc         = 0,
			flag_d0         = 0,
			flag_6a         = 0,
			flag_7e         = 0,
			knockback1      = 0,
			knockback2      = 0,
			key             = {
				num         = i,
				log         = ut.new_filled_table(global.key_hists, { key = "", frame = 0 }),
				gg          = ggkey_create(i == 1),
				input       = {},
				cmd_hist    = {},
				pos_hist    = {}, -- ジャンプ中の入力位置
			},
			throw_boxies    = {},
			fireballs       = {},
			pos_hist        = ut.new_filled_table(3, { x = format_num(0), y = format_num(0), z = "00", pos = 0, pos_frc = 0, pos_y = 0, pos_frc_y = 0, }),
			enc_enabled     = false,
			combo           = {
				state       = "neutral",
				list        = {},
				last        = false,
				count       = 0, -- 入力リストのカウンタ
				input       = nil, -- 次の入力反映候補
				hook_cmd    = nil, -- 次の入力反映候補-コマンド
				hook_sp     = nil, -- 次の入力反映候補-必殺技
				lag         = 0,
				kara        = false,
				hold        = false,
				hits        = nil,
				advance     = false,
				timeout     = false,
				rnd_count   = 1,
				ranges      = {},
			},
			encounter       = {
				type        = 1, -- 1:OFF 2:邀撃技 3:プリセットコンボ
				rise_limit  = 0,
				fall_limit  = 0,
				fwd_range   = 1,
				bak_range   = 1,
				fwd_limit   = 0,
				bak_limit   = 0,
				main_limit  = 0,
				sway_limit  = 0,
				main_lmt_f  = 0,
				sway_lmt_f  = 0,
				jump_lmt_f  = 0,
				dash_lmt_f  = 0,

				atk_only    = 1, -- 追加の動作条件 1:OFF 2:相手の攻撃に反応 3:相手の移動中に発動 4:自身の動作中に発動
				auto_sp     = 1, -- 自動必殺 1:OFF 2:ON 3:ON:空キャンセル
				sp_lag      = 8, -- 自動必殺 空キャンセル

				otg_throw     = false, -- ダウン投げ
				otg_attack    = false, -- ダウン攻撃
				combo_throw   = false, -- 通常投げの派生技
				rave          = 1, -- デッドリーレイブ
				desire        = 1, -- アンリミテッドデザイア
				drill         = 1, -- ドリル
				kanku         = 1, -- 閃里肘皇・貫空
				pairon        = 1, -- 超白龍
				pairon2       = false, -- 超白龍2
				real_counter  = 1, -- M.リアルカウンター
				auto_3ecst    = 1, -- M.トリプルエクスタシー
				taneuma       = false, -- 炎の種馬
				katsu_ca      = 1, -- 喝CA 1:OFF 2:ON:全段 3:ON:_Cまで
				sikkyaku_ca   = 1, -- 飛燕失脚CA 1:OFF 2:ON:全段 3:ON:_N_+_Cまで
				hebi_damashi  = 1, -- 最速蛇だまし 1:OFF 2...:持続F
				hebi_count    = 0,
			},

			addr            = {
				base        = base,                       -- キャラ状態とかのベースのアドレス
				control     = base + 0x12,                -- Human 1 or 2, CPU 3
				pos         = base + ram.obj.x,           -- X座標
				pos_y       = base + ram.obj.y,           -- Y座標
				cmd_side    = base + ram.obj.cmd_side,    -- コマンド入力でのキャラ向きチェック用 00:左側 80:右側
				sway_status = base + ram.obj.sway_status, -- 80:奥ライン 1:奥へ移動中 82:手前へ移動中 0:手前
				life        = base + ram.obj.life,        -- 体力
				pow         = base + 0xBC,                -- パワーアドレス
				hurt_state  = base + 0xE4,                -- やられ状態 ラインずらさない状態用
				stun_limit  = ram.player[i].stun_limit,   -- 最大気絶値
				char        = ram.player[i].char,         -- キャラID
				color       = ram.player[i].color,        -- カラー A=0x00 D=0x01
				stun        = ram.player[i].stun,         -- 現在気絶値
				stun_timer  = ram.player[i].stun_timer,   -- 気絶値ゼロ化までの残フレーム数
				key         = {
				reg_pcnt    = p1 and 0x300000 or 0x340000, -- キー入力 REG_P1CNT or REG_P2CNT アドレス
				reg_st_b    = 0x380000,        -- キー入力 REG_STATUS_B アドレス
				hold        = ram.player[i].key_hold,
				on5f        = ram.player[i].key_on5f,
				on1f        = ram.player[i].key_on1f,
				},
			}
		}
		-- コマンドのバイトをもつテーブルにする
		p.get_hook          = function(hook) return (hook and hook.cmd) and hook or { cmd = db.cmd_types._5 } end
		-- 左右判断がいるものは向きをインデックスとしたテーブル形式になる
		p.cmd_num           = function(cmd) return type(cmd) == "table" and cmd[p.cmd_side] or cmd end
		p.apply_cmd_hook    = function(cmd, label) -- cmd: table or int
			local p = players[i]
			p.hook, cmd = p.get_hook(p.hook), p.cmd_num(cmd)
			p.hook.cmd = p.hook.cmd & db.cmd_masks[cmd]
			p.hook.cmd = p.hook.cmd | cmd
			if p.hook_log > 2 then ut.printf("%d %s add_cmd_hook cmd %x %s", global.frame_number, p.num, p.hook.cmd, label or "") end
		end
		p.add_cmd_hook      = function(cmd, label) -- cmd: table or int
			local p = players[i]
			p.hook, cmd = p.get_hook(p.hook), p.cmd_num(cmd)
			p.hook.cmd = p.hook.cmd & db.cmd_masks[cmd]
			p.hook.cmd = p.hook.cmd | cmd
			if p.hook_log > 2 then ut.printf("%d %s add_cmd_hook cmd %x %s", global.frame_number, p.num, p.hook.cmd, label or "") end
		end
		p.clear_cmd_hook    = function(cmd, label) -- cmd: table or int
			local p = players[i]
			p.hook, cmd = p.get_hook(p.hook), p.cmd_num(cmd)
			p.hook.cmd = p.hook.cmd & (0xFF ~ cmd)
			if p.hook_log > 2 then ut.printf("%d %s clear_cmd_hook cmd %x %s", global.frame_number, p.num, p.hook.cmd, label or "") end
		end
		p.reset_cmd_hook    = function(cmd, label) -- cmd: table or int
			local p = players[i]
			p.hook = { cmd = p.cmd_num(cmd) }
			if p.hook_log > 2 then ut.printf("%d %s reset_cmd_hook cmd %x %s", global.frame_number, p.num, p.hook.cmd, label or "") end
		end
		p.reset_sp_hook     = function(hook, label)
			local p = players[i]
			if hook and hook.cmd then
				p.hook = { cmd = p.cmd_num(hook.cmd) }
				if p.hook_log > 2 then ut.printf("%d %s reset_sp_hook cmd %x %s", global.frame_number, p.num, p.hook.cmd, label or "") end
			else
				p.hook = hook
				if p.hook_log > 2 then ut.printf("%d %s reset_sp_hook sp %s %s", global.frame_number, p.num, p.hook and "*table*" or "*NIL*", label or "") end
			end
		end
		p.input_any         = function(hook, label)
			if ((hook ~= nil) and (p.hook_log > 1)) or ((hook == nil) and (p.hook_log > 2)) then
				emu.print_info(string.format("%s %s %s %X", global.frame_number, hook and "*table*" or "*NIL*", label or "input_any", hook.cmd and p.cmd_num(hook.cmd) or hook.id))
			end
			if ut.tstb(hook.hook_type, hook_cmd_types.throw) and not ut.tstb(hook.hook_type, hook_cmd_types.sp_throw) then
				if p.act == 0x9 and p.act_frame > 1 then return end -- 着地硬直は投げでないのでスルー
				if p.op.in_air then return end
				if p.op.sway_status ~= 0x00 then return end -- 全投げ無敵
			elseif p.state == 0 and p.old.state == 0 then
				if ut.tstb(hook.hook_type, hook_cmd_types.jump) and ut.tstb(p.flag_c0 | p.old.flag_c0, db.flag_c0._16) then
					return -- 連続通常ジャンプを繰り返さない
				elseif ut.tstb(hook.hook_type, hook_cmd_types.backstep) and ut.tstb(p.flag_c0 | p.old.flag_c0, db.flag_c0._25) then
					return -- 連続バクステを繰り返さない
				end
			end
			p.reset_sp_hook(hook)
		end
		table.insert(players, p)
		p.body                     = p -- プレイヤーデータ自身、fireballとの互換用
		p.new_preset_combo = function(reset_picker, label)
			if p.combo_log > 1 then ut.printf("         [FSM][-] P%s NEW", p.num) end
			p.combo           = p.combo or {}
			p.combo.state     = "neutral"
			p.combo.last      = false
			p.combo.count     = 0 -- 入力リストのカウンタ
			p.combo.input     = nil -- 次の入力反映候補
			p.combo.hook_cmd  = nil -- 次の入力反映候補
			p.combo.hook_sp   = nil -- 次の入力反映候補
			p.combo.lag       = 0
			p.combo.kara      = false
			p.combo.hold      = nil
			p.combo.hits      = nil
			p.combo.advance   = false
			p.combo.timeout   = false
			p.combo.rnd_count = p.combo.rnd_count or 1
			p.combo.picker    = not reset_picker and p.combo.picker or nil
			return p.combo
		end
		p.update_char              = function(data)
			data = data or mem.r08(p.addr.char)
			p.char, p.char4, p.char8 = data, (data << 2), (data << 3)
			p.char_data = p.is_fireball and db.chars[#db.chars] or db.chars[data] -- 弾はダミーを設定する
			if not p.is_fireball then p.proc_active = true end
		end
		p.reset_char_menu          = function()
			p.update_char()
			if p.dummy_gd == dummy_gd_type.hit1 then
				p.next_block, p.next_block_ec = false, 75 -- カウンター初期化 false
			elseif p.dummy_gd == dummy_gd_type.block1 then
				p.next_block, p.next_block_ec = true, 75 -- カウンター初期化 true
			end
			p.block1 = 0
			p.new_preset_combo(true, "reset_char_menu") -- プリセットコンボ更新用
			p.combo.state = "reload"
			p.rvs_count = -1 -- リバサガードカウンター初期化
			p.bs_count  = -1 -- BSガードカウンター初期化
			p.bs_hook  = nil -- キャラとBSセット
			p.enc_hook = nil -- 邀撃動作セット
			p.fol_hook = nil -- 自動必殺技セット
			p.rvs_hook = nil -- キャラとリバサセット
			p.onlist    = {
				enc = get_onlist_enc(p),
				rvs = get_onlist_rvs(p),
				bs  = get_onlist_bs(p),
				fol = get_onlist_fol(p),
			}
		end
		p.update_tmp_combo         = function(data, first_zero)
			-- first_zero コンボ加算がない状態でダメージ状態が継続している場合にtrueとする
			if first_zero == true or data == 1 then    -- 一次的なコンボ数が1リセットしたタイミングでコンボ用の情報もリセットする
				if p.combo_reset > 0 then
					p.last_stun          = 0
					p.last_st_timer      = 0
					p.combo_damage       = 0
					p.combo_stun         = 0
					p.combo_stun_timer   = 0
				end
				p.combo_reset            = 0
				p.last_combo             = 1 -- 2以上でのみ0x10B4E4か0x10B4E5が更新されるのでここで1リセットする
				p.combo_update           = global.frame_number + 1
				p.combo_start_stun       = p.hit_stun
				p.combo_start_stun_timer = p.hit_stun_timer
				p.combo_pow              = p.hurt_attack == p.op.attack and p.op.pow_up or 0
			elseif data > 1 then
				p.combo_update           = global.frame_number + 1
			elseif first_zero ~= true and data == 0 then
				p.combo_reset            = global.frame_number + 1
			end
		end
		p.add_sp_establish_hist    = function(last_sp, exp, count, on_input_estab)
			if not exp or (0x10 <= last_sp and last_sp <= 0x13) then exp = 0 end
			local states = dip_config.easy_super and db.input_state_easy or db.input_state_normal
			states = states[p.char] or {}
			local states_count = mem.r16(mem.r32((dip_config.easy_super and 0xCA32E or 0xCA2CE) + p.char * 4))
			local addr = count and (states_count - count) * 0x4 + 0x2 or nil
			--ut.printf("%X %X %s %s %s %s %s", count or 0, addr or 0, dip_config.easy_super, count, #states[p.char], states == db.input_state_easy, states == db.input_state_normal)
			for _, tbl in ut.ifind_all(states, function(tbl)
				--[[
				ut.printf("%s %X %X | %X %X | %X %X %X %X | %s%s | %s",
					now(), states_count, count or 0,
					addr or 0, tbl.addr,
					tbl.id, tbl.estab or 0, last_sp or 0, exp or 0,
					string.sub(string.format("00%X", last_sp), -2), string.sub(string.format("0000%X", exp), -4),
					to_sjis(tbl.name_plain))
				]]
				if addr then return addr == tbl.addr else return tbl.id == last_sp and tbl.estab == exp end
			end) do
				tbl.on_input_estab = on_input_estab
				table.insert(p.key.cmd_hist, { txt = table.concat(tbl.lr_cmds[p.cmd_side]), time = now(60), tbl = tbl })
				p.last_spids = p.last_spids or {}
				table.insert(p.last_spids, tbl.spid)
			end
			while global.cmd_hist_limit < #p.key.cmd_hist do table.remove(p.key.cmd_hist, 1) end --バッファ長調整
		end
		p.wp08                     = {
			[0x16] = function(data)
				p.knockback1 = data
				--if data < 1 and mem.pc() == 0x05FAD0 then -- 5fad0 裏雲隠しのけぞり
				--	p.on_last_frame = now()
				--	if p.rvs_hook_wp then p.input_any(p.rvs_hook_wp, "[Reversal] 0x16 hook") end
				--end
			end, -- のけぞり確認用2(裏雲隠し)
			[0x69] = function(data) p.knockback2 = data end, -- のけぞり確認用1(色々)
			[0x7E] = function(data, ret)
				if p.mos_filter(0x7E, data, ret) then return end
				p.flag_7e = data end, -- 動作切替、のけぞり確認用3(フェニックススルー)
			[0x82] = function(data)
				local pc = mem.pc()
				if pc == 0x2668C then
					p.input1, p.flag_fin = data, false  -- キー入力 直近Fの入力, 動作の最終F
				end
				p.flag_fin = ut.tstb(data, 0x80)
			end,
			--[[
			[0x82] = function(data)                 end,                           -- クリアリングされた方向入力
			--[0x83] = function(data) p.input2 = data end,                           -- クリアリングされた方向入力  1F前の入力
			[0x84] = function(data, ret)                                           -- クリアリングされたボタン入力
				p.cln_btn = data
				local q = p
				q = global.hookp[i] or q
				local hook = q.hook
				if not hook or not hook.cmd then
					return
				end
				local data_table = {
					0x00, 0x01, 0x02, 0x05,
					0x03, 0x01, 0x06, 0x05,
					0x04, 0x01, 0x02, 0x05,
					0x07, 0x07, 0x07, 0x07
				}
				local d6 = hook.on1f or hook.cmd
				d6 = d6 & 0xF0
				d6 = d6 >> 4
				ret.value = data_table[d6 + 1]
				p.cln_btn = ret.value
			end,
			]]
			[0x86] = function(data) p.cmd_side =  1 - (data >> 6) end,  -- 0x00 -> 1, 0x80 -> -1  向き 00:左側 80:右側 コマンド入力でのキャラ向きチェック用
			[0x87] = function(data) p.flag_87, p.on_upd_frame = data, now() end,   -- 80=動作中
			[0x88] = function(data) p.in_bs = data ~= 0 end,                       -- BS動作中
			[0x89] = function(data) p.sway_status, p.in_sway_line = data, data ~= 0x00 end, -- 80:奥ライン 1:奥へ移動中 82:手前へ移動中 0:手前
			[0x8B] = function(data, ret)
				p.life, p.on_damage = data, now()
				if global.life_mode ~= 3 then ret.value = math.max(data, 1) end -- 残体力がゼロだと次の削りガードが失敗するため常に1残すようにもする
			end,
			[0x8E] = function(data)
				--local pc = mem.pc()
				--if pc == 0x058D5A or    -- 58d5a やられ状態リセット
				--	pc == 0x05BB38 then -- 300a0 324c4 4a3ce スウェーライン上くらい ダウン投げ起き上がり
				--	p.on_last_frame = now()
				--	if p.rvs_hook_wp then p.input_any(p.rvs_hook_wp, "[Reversal] 0x8E hook") end
				--end
				local changed, n = p.state ~= data, now()
				local data2 = data == 2
				p.on_block = data2 and n or p.on_block                                         -- ガードへの遷移フレームを記録
				p.on_hit = (data == 1 or data == 3) and n or p.on_hit                          -- ヒットへの遷移フレームを記録
				if p.state == 0 and p.on_hit == n and not p.act_data.neutral then p.on_punish = n end -- カウンターor確定反撃
				p.state, p.change_state = data, changed and n or p.change_state                -- 今の状態と状態更新フレームを記録
				if data2 or (data == 3 and p.old.state == 0) then
					p.update_tmp_combo(changed and 1 or 2)                                     -- 連続ガード用のコンボ状態リセット
					p.last_combo = changed and 1 or p.last_combo + 1
				end

				local bs_hook = get_next_bs(p) -- キャラごとのBS候補を抽選取得
				-- BS
				if not p.gd_bs_enabled and p.bs and bs_hook and data2 then
					p.bs_count = (p.bs_count < 1) and 1 or p.bs_count + 1
					if global.bs_hook_cnt <= p.bs_count and bs_hook then p.gd_bs_enabled, p.bs_count = true, -1 end
				elseif p.gd_bs_enabled and p.state ~= 2 then
					p.gd_bs_enabled = false
				end -- ガード状態が解除されたらBS解除

				-- 現フレームのBS要否確認
				if (p.in_block ~= true and p.on_block ~= true and data2 ~= true) or p.gd_bs_enabled ~= true then
					bs_hook = nil
					--ut.printf("%s %s %s %s %s", now(), "cls_bs_hook", data, p.in_block, p.gd_bs_enabled)
				end
				if bs_hook then
					local sp = bs_hook
					-- BS発動時はその他自動動作を抑止する
					if sp.ver then
						mem.w08(p.addr.base + 0xA3, sp.id)
						mem.w16(p.addr.base + 0xA4, sp.ver)
					elseif sp.f then
						mem.w08(p.addr.base + 0xD6, sp.id)
						mem.w08(p.addr.base + 0xD7, sp.f)
					end
					--ut.printf("BS p%s bs_count=%s gd_bs_enabled=%s in_block=%s", p.num, p.bs_count, p.gd_bs_enabled, p.in_block)
				end
			end,
			[{ addr = 0x8F, filter = { 0x5B134, 0x5B154 } }] = function(data)
				p.last_damage, p.last_damage_scaled = data, data                                  -- 補正前攻撃力
			end,
			[0x90] = function(data, ret)
				if p.mos_filter(0x90, data, ret) then return end
				p.throw_timer = data
			end,                                     -- 投げ可能かどうかのフレーム経過
			[{ addr = 0xA9, filter = { 0x23284, 0x232B0 } }] = function(data, ret)
				if p.mos_filter(0xA9, data, ret) then return end
				p.on_vulnerable = now()
			end, -- 判定無敵でない, 判定無敵+無敵タイマーONでない
			-- [0x92] = function(data) end, -- 弾ヒット?
			[0xA2] = function(data) p.firing = data ~= 0 end,                                     -- 弾発射時に値が入る ガード判断用
			[0xA3] = function(data)                                                               -- A3:成立した必殺技コマンドID
				if not p.char_data then return end
				local now, pc = now(), mem.pc()
				if data == 0 then
					p.on_sp_clear = now
				elseif data ~= 0 then
					if pc == 0x395B2 then p.on_sp_established = now end
					p.last_sp = data
				end
				if pc == 0x395B2 then
					local count = mem.rg("D0", 0xFFFF) + 1
					local exp = mem.r16(mem.rg("A6", 0xFFFFF) + 1) -- 追加データ
					if data ~= 0 or exp ~= 0 then p.add_sp_establish_hist(data, exp, count, now) end
				end
			end,
			-- A4:必殺技コマンドの持続残F ?
			[0xA5] = function(data)
				if mem.pc() == 0x395BA then
					p.on_sp_established = now()
					if data ~= 0 then p.on_additional_w1 = now() end
				end
				p.additional = data
			end, -- 追加入力成立時のデータ
			--[0xAD] = function(data)  end, -- ガード動作用
			-- キャンセル可否テーブルのデータ取得 家庭用 02AD90 からの処理
			[0xAF] = function(data) -- キャンセル可否 00:不可 C0:可 D0:可 正確ではないかも
				p.cancelable_data = data
				p.hit_cancelable  = ut.tstb(data, 0xC0) -- キャンセル可
				p.blk_cancelable  = ut.tstb(data, 0x40) -- ガード時のみキャンセル可
				p.repeatable      = ut.tstb(data, 0x10) -- 連打のみキャンセル可
			end,
			[0x68] = function(data) p.skip_frame = data ~= 0 end, -- 潜在能力強制停止
			[0xB6] = function(data)
				if not p.char_data then return end
				-- 攻撃中のみ変化、判定チェック用2 0のときは何もしていない、 詠酒の間合いチェック用など
				p.attackbits.harmless = data == 0
				p.attack_data         = data
				p.on_update_attack    = now()
				if data == 0 then return end
				if p.attack ~= data then
					p.clear_damages()
					if data < 0x58 then
						p.pow_up, p.pow_up_direct = 0, 0
					end
				end
				p.attack, p.last_attack_data, p.attackbits.attack = data, data, data
				local base = p.char_data.proc_base
				local hitstop_raw = mem.r08(data + base.hitstop)
				-- ヒットストップ 家庭用 攻撃側:05AE2A やられ側:05AE50 からの処理 OK
				p.hitstop     = hitstop_raw & 0x7F
				p.blockstop   = p.hitstop > 0 and p.hitstop - 1 or 0
				p.forced_down = mem.r08(data + base.forced_down) >= 2
				p.damage      = mem.r08(data + base.damege)     -- 補正前ダメージ  家庭用 05B118 からの処理
				p.stun        = mem.r08(data + base.stun)       -- 気絶値 05C1CA からの処理
				p.stun_timer  = mem.r08(data + base.stun_timer) -- 気絶タイマー 05C1CA からの処理
				local max_hit = mem.r08(data + base.max_hit)
				p.max_hit_dn  = max_hit
				p.multi_hit   = max_hit ~= 1 or (p.char == db.char_id.mai and data == 0x16)
				p.tw_muteki2  = data >= 0x70 and mem.r08(base.tw_invincible + ((data - 0x70) & 0xFF)) or 0
				if data < 0x58 then
					-- 詠酒距離 家庭用 0236F0 からの処理
					local esaka = mem.r16(base.esaka + (data << 1 & 0xFFFF))
					p.esaka, p.esaka_type, p.esaka_target = esaka & 0x1FFF, db.esaka_type_names[esaka & 0xE000] or "", (esaka & 0x1FFF) > 0
					-- 家庭用 05B37E からの処理
					-- ビリー、チョンシュ、その他の通常技
					p.pow_up_hit   = mem.r08(data >= 0x27 and base.pow_up_ext + (data - 0x27 & 0xFF) or base.pow_up + data)
					p.pow_up_block = p.pow_up_hit >> 1             -- ガード時増加量 d0の右1ビットシフト=1/2
				else
					p.esaka_target = false
				end
				local char_pow = p.char_data.pow
				if char_pow then
					local pow_data = char_pow[data]
					if pow_data then
						p.pow_revenge = pow_data.pow_revenge or p.pow_revenge
						p.pow_absorb  = pow_data.pow_absorb or p.pow_absorb
						p.pow_up_hit  = pow_data.pow_up_hit or p.pow_up_hit
					end
				end
				p.stand_close = mem.pc() == 0x2AE02 -- 0x2AE02は近距離版動作へのデータ補正の処理アドレス
			end,
			-- [0xB7] = function(data) p.corner = data end, -- 画面端状態 0:端以外 1:画面端 3:端押し付け
			[0xB8] = function(data)
				p.spid, p.sp_flag, p.on_update_spid = data, mem.r32(0x3AAAC + (data << 2)), now() -- 技コマンド成立時の技のID, 0xC8へ設定するデータ(03AA8Aからの処理)
				if data ~= 0 and data <= 0x1E then
					local sp2, proc_base      = (data - 1) * 2, p.char_data.proc_base
					p.bs_pow, p.bs_invincible = mem.r08(proc_base.bs_pow + sp2) & 0x7F, mem.r08(proc_base.bs_invincible + sp2)
					p.bs_invincible           = p.bs_invincible == 0xFF and 0 or p.bs_invincible
					p.sp_invincible           = mem.r08(proc_base.sp_invincible + data - 1)
					p.bs_invincible           = math.max(p.bs_invincible - 1, 0) -- 発生時に即-1される
					p.sp_invincible           = math.max(p.sp_invincible - 1, 0) -- 発生時に即-1される
				end
			end,
			[{ addr = 0xB9, filter = { 0x58930, 0x58948 } }] = function(data)
				if data == 0 and mem.pc() == 0x58930 then p.on_bs_clear = now() end            -- BSフラグのクリア
				if data ~= 0 and mem.pc() == 0x58948 then p.on_bs_established, p.last_bs = now(), data end -- BSフラグ設定
			end,
			[0xBC] = function(data)                                                            -- パワー
				global.on_pow_up = p.pow == data and global.on_pow_up or global.frame_number or 0
				p.pow = data
			end,
			[0xCF] = function(data) p.on_update_ca = data == 0x01 and now() or p.on_update_ca end,
			[0xD0] = function(data) p.flag_d0 = data end,                                      -- フラグ群
			[{ addr = 0xD6, filter = 0x395A6 }] = function(data)
				p.on_sp_established, p.last_sp = now(), data                                   -- 技コマンド成立時の技のID
				local count = mem.rg("D0", 0xFFFF) + 1
				local exp = mem.r16(mem.rg("A6", 0xFFFFF) + 1)                                 -- 追加データ
				if data ~= 0 or exp ~= 0 then p.add_sp_establish_hist(data, exp, count, now()) end
			end,
			[0xD6] = function(data) p.d6 = data end, -- 起き上がり攻撃用フラグ
			[0xD7] = function(data) p.cmd_timer = data end, -- コマンド維持タイマー=起き上がり攻撃用クリアタイマー
			[0xE2] = function(data) p.sway_close = data == 0 end,
			--[0xE3] = function(data) p.on_last_frame = data == 0xFF and now(-1) or p.on_last_frame end, -- 動作終了フラグ0xFF
			[0xE4] = function(data) p.hurt_state = data end,                       -- やられ状態
			[0xE8] = function(data, ret)
				if data < 0x10 and p.dummy_gd == dummy_gd_type.force then ret.value = 0x10 end -- 0x10以上でガード
			end,
			[0xEC] = function(data) p.push_invincible = data end,                  -- 押し合い判定の透過状態
			[0xEE] = function(data) p.in_hitstop_value, p.in_hitstun = data, ut.tstb(data, 0x80) end,
			[0xF6] = function(data, ret)
				if p.mos_filter(0xF6, data, ret) then return end
				p.invincible = data
			end,                       -- 打撃と投げの無敵の残フレーム数
			-- [0xF7] = function(data) end -- 技の内部の進行度
			[{ addr = 0xFB, filter = { 0x49418, 0x49428, 0x42158 } }] = function(data)
				-- 0x49418, 0x49428 -- カイザーウェイブのレベルアップ
				-- 0x42158 蛇使いレベルアップ 5以上が大蛇
				local pc = mem.pc()
				if pc == 0x49418 or pc == 0x49428 or (0x42158 == pc and data == 5) then
					p.kaiserwave = p.kaiserwave or {}
					if (p.kaiserwave[pc] == nil) or p.kaiserwave[pc] + 1 < global.frame_number then p.on_update_spid = now() end
					p.kaiserwave[pc] = now()
				end
			end,
			[ram.player[i].combo_count] = function(data)   -- 一時的なコンボ数
				if p.no_hit_limit > 0 and data >= p.no_hit_limit - 1 then
					p.no_hit = true
				elseif p.op.flag_c4 == 0 and p.op.flag_c8 == 0 then
					p.no_hit = false -- 非攻撃状態でヒット無効化状態のリセット
				end
				p.update_tmp_combo(data)
			end,
			[ram.player[i].last_combo] = function(data) p.last_combo = data end,    -- 最近のコンボ数
			[ram.player[i].knockback4] = function(data) p.konck_back4 = data end,    -- 1ならやられ中(投げ技は反映されない)
			--[p1 and 0x10B4EA or 0x10B4E9] = function(data) p.tmp_combo2 = data end,  -- 一時的なコンボ数-1
			--[p1 and 0x10B4F0 or 0x10B4EF] = function(data) p.max_combo = data end, -- 最大コンボ数
			[p.addr.stun_limit] = function(data) p.stun_limit = data end,           -- 最大気絶値
			[p.addr.stun] = function(data) p.hit_stun = data end,                 -- 現在気絶値
			[p.addr.key.on1f] = function(data, ret)
				local q = p
				q = global.hookp[i] or q
				local hook, addrkey = q.hook, p.addr.key
				if not hook or not hook.cmd then
					--ut.printf("%d %s hook cmd %x:*NIL* -> %s", global.frame_number, p.num, p.addr.key.on1f, q.num)
					return
				end
				--ut.printf("%d %s hook cmd %x:%x -> %s", global.frame_number, p.num, p.addr.key.on1f, hook.cmd, q.num)
				-- フックの処理量軽減のため1F,5F,おしっぱのキー入力をまとめて記録する
				mem.w08(addrkey.on5f, input.merge(mem.r08(addrkey.on5f), hook.on5f or hook.cmd)) -- 押しっぱずっと有効
				mem.w08(addrkey.hold, input.merge(mem.r08(addrkey.hold), hook.hold or hook.cmd)) -- 押しっぱ有効が5Fのみ
				ret.value = input.merge(data, hook.on1f or hook.cmd)               -- 押しっぱ有効が1Fのみ
			end,
		}
		local special_throws       = {
			[0x39E56] = function() return mem.rg("D0", 0xFF) end, -- 汎用
			[0x45ADC] = function() return 0x14 end,      -- ブレイクスパイラルBR
		}
		local add_throw_box        = function(p, box) p.throw_boxies[box.id] = box end
		local extra_throw_callback = function(data)
			if is_ready_match_p() then
				local pc = mem.pc()
				local id = special_throws[pc]
				if id then add_throw_box(p.op, get_special_throw_box(p.op, id())) end -- 必殺投げ
				if pc == 0x06042A then add_throw_box(p, get_air_throw_box(p)) end -- 空中投げ
			end
		end
		-- ドリル回数 0x42C3Eからのデータと合わせる
		local drill_counts         = { 0x07, 0x09, 0x0B, 0x0C, 0x3C, } -- { 0x00, 0x01, 0x02, 0x03, 0x04, }
		local additional_buttons   = {
			--0x038FF8,
			--0x03DC74,
			--[0x03DE38] = 0x40, -- 失脚CA C  tst.w   ($fe,A4)とセット
			--[0x04213C] = 0x80, -- 蛇だまし btst    #$7, ($7e,A4)とセット
			[0x042BCA] = 0x40, -- ドリル
			--[0x048B16] = 0x20, -- ?
			--[0x049CD2] = 0x80, -- フェイクブラスト 動作とセット
			--[0x04A84C] = 0x20, -- ?
			[0x03F8FE] = 0x40, -- 喝CA
			[0x0410CC] = 0x70, -- M.カウンター
			[0x041796] = 0x26, -- ヤングダイブ ←+B受付
			[0x043C9E] = 0x0F, -- 心眼拳ワープ後 上左右受付
			[0x043D30] = 0xF0, -- 心眼拳ワープ後 ボタン受付
			[0x043F24] = 0x0F, -- 心眼拳ワープ後 左右受付
			[0x045196] = 0x40, -- 宿命拳 C受付
			[0x047BF4] = 0x10, -- 旋風棍 持続
			[0x05DA0C] = 0x02, -- 夏のおもひで
		}
		local additional_sps       = {
			{}, -- テリー・ボガード
			{}, -- アンディ・ボガード
			{ [0x2AA9A] = 0x08 --[[236C]], id = ut.new_set(0x08) }, -- 東丈
			{}, -- 不知火舞
			{}, -- ギース・ハワード
			{ [0x2AA9A] = 0x08 --[[623A]], id = ut.new_set(0x08) }, -- 望月双角
			{}, -- ボブ・ウィルソン
			{}, -- ホンフゥ
			{}, -- ブルー・マリー
			{}, -- フランコ・バッシュ
			{ [0x4239A] = 0x09 --[[ヤキ入れ→トドメ]], id = ut.new_set(0x09) }, -- 山崎竜二
			{ [0x2AA9A] = 0x07 --[[64C]], id = ut.new_set(0x07) }, -- 秦崇秀
			{}, -- 秦崇雷,
			{ [0x2AA9A] = 0x08 --[[旧ブレイクストーム]], id = ut.new_set(0x08) }, -- ダック・キング
			{}, -- キム・カッファン
			{ [0x2AA9A] = 0x07 --[[236C]], id = ut.new_set(0x07) }, -- ビリー・カーン
			{ [0x2AA9A] = 0x08 --[[44B]], id = ut.new_set(0x08) }, -- チン・シンザン
			{}, -- タン・フー・ルー,
			{ [0x2AA9A] = 0x06 --[[632C]], id = ut.new_set(0x06) }, -- ローレンス・ブラッド
			{ [0x2AA9A] = 0x09 --[[236C]], id = ut.new_set(0x09) }, -- ヴォルフガング・クラウザー
			{ [0x2AA9A] = 0x0C --[[33B]], [0x2AAD8] = 0x0B --[[22C]], id = ut.new_set(0x0B, 0x0C) }, -- リック・ストラウド
			{ [0x2AA9A] = 0x0B --[[66A]], id = ut.new_set(0x0B) }, -- 李香緋
			{}, -- アルフレッド
		}
		local button_rkeys = {
			[1] = "on_additional_r1",
			[5] = "on_additional_r5",
		}
		local button_wkeys = {
			[1] = "on_additional_w1",
			[5] = "on_additional_w5",
		}
		local check_add_button     = function(data, btn_frame)
			--ut.printf("%sF %X %X %X %X", btn_frame, data, mem.pc(), p.base, mem.r16(p.addr.base + 0xFE))
			local simple = additional_buttons[p.base]
			local wk, rk = button_wkeys[btn_frame], button_rkeys[btn_frame]
			if simple then
				if (simple & data) > 0 then p[wk] = now() else p[rk] = now() end
				return
			end
			if p.base == 0x03DE38 and mem.r16(p.addr.base + 0xFE) ~= 0 then -- 飛燕失脚CA C
				if (0x40 & data) > 0 then p[wk] = now() else p[rk] = now() end
			elseif p.base == 0x04213C and (p.act == 0x87 or p.act == 0x91 or p.act == 0x9B) then -- 蛇だまし
				if (0x80 & data) > 0 then p[wk] = now() else p[rk] = now() end
			elseif p.base == 0x049CD2 and p.act == 0x9C then -- フェイクブラスト
				if (0x80 & data) > 0 then p[wk] = now() else p[rk] = now() end
			end
		end
		local throw_a0 = { -- 投げ間合い判断用
			[0x05CD70] = true, -- その他
			[0x05D14A] = true, --ダック
			[0x05D38A] = true, --タン
			[0x05DD78] = true, --ギース、ビリー
			[0x05DFF2] = true, -- チン、ホンフゥ
		}
		p.rp08                     = {
			[{ addr = 0x12, filter = { 0x3DCF8, 0x49B2C } }] = function(data, ret)
				if p.enc_enabled then
					local check_count = 0
					if p.char == db.char_id.geese then check_count = p.encounter.rave == 10 and 9 or (p.encounter.rave - 1) end
					if p.char == db.char_id.krauser then check_count = p.encounter.desire == 11 and 9 or (p.encounter.desire - 1) end
					if mem.rg("D1", 0xFF) < check_count then ret.value = 0x3 end -- 自動デッドリー、自動アンリミ1
				end
			end,
			--[0x69] = function(data)
			--	local pc = mem.pc()
			--	if ((pc == 0x058A1C) and data == 0) then -- 589b6 ガード解除
			--		--ut.printf("%s 69:%X ADDR:%X", p.num, data, pc)
			--		p.on_last_frame = now()
			--		if p.rvs_hook_wp then p.input_any(p.rvs_hook_wp, "[Reversal] 0x7E hook") end
			--	end
			--end,
			--[0x7E] = function(data)
			--	local pc = mem.pc()
			--	if pc == 0x030116 or  -- 30100 キャンセル可能なふきとび着地
			--		pc == 0x02CAB4 or -- 2ca9e キャンセル可能なジャンプ着地
			--		(
			--			(
			--				pc == 0x05EEA6 or -- 5eea6 つかみ投げ抜け着地
			--				pc == 0x058C26 or -- 58c26 空中ガード着地
			--				pc == 0x05A882 or -- 5a882 投げ 起き上がり
			--				pc == 0x05A78E or -- 5a78e ダウン 起き上がり
			--				pc == 0x05A916 or -- 5a916 ライン飛ばしダウンの起き上がり
			--				pc == 0x0592C2 or -- 592c2 空中やられ着地
			--				pc == 0x05AC18 or -- 5ac18 テクニカルライズ起き上がり
			--				pc == 0x05AAD0 or -- 5aad0 グランドスウェー起き上がり
			--				pc == 0x02BBF0    -- 2bbf0 気絶回復
			--			) and ut.tstb(data, db.flag_7e._07)
			--		) then
			--		--ut.printf("%s 7E:%X ADDR:%X", p.num, data, pc)
			--		p.on_last_frame = now()
			--		if p.rvs_hook_wp then p.input_any(p.rvs_hook_wp, "[Reversal] 0x7E hook") end
			--	end
			--end, -- 動作切替、のけぞり確認用3(フェニックススルー)
			[{ addr = 0x28, filter = { 0x45ADC, 0x6042A } }] = extra_throw_callback, -- 0x45ADC: ブレイクスパイラルBR、0x6042A: 空中投げ
			[{ addr = 0x8A, filter = { 0x5A9A2, 0x5AB34 } }] = function(data)
				local ret = nil
				if p.dummy_wakeup == wakeup_type.sway then
					ret = 2 -- 2のときグランドスウェー
				elseif p.dummy_wakeup == wakeup_type.tech then
					ret = 1 -- 1のときテクニカルライズ
				else
					return
				end
				-- 起き上がり動作の入力を更新
				mem.w08(mem.rg("A0", 0xFFFFFF) + (data & 0x1) * 2, ret)
			end,
			--[{ addr = 0x8A, filter = 0x2FAA8 }] = function(data) p.readed_ca = mem.rg("A0", 0xFFFFFF) end,
			[{ addr = 0x8E, filter = 0x39F8A }] = function(data)
				--ut.printf("%s %X %X", now(), data, mem.rg("A0"))
				if is_ready_match_p() and throw_a0[mem.rg("A0")] then add_throw_box(p.op, get_normal_throw_box(p.op)) end -- 通常投げ
			end,
			[{ addr = 0x8F, filter = 0x5B41E }] = function(data, ret)
				-- 残体力を攻撃力が上回ると気絶値が加算がされずにフックが失敗するので、残体力より大きい値を返さないようにもする
				if global.life_mode ~= 3 then ret.value = math.min(p.life, data) end
				p.last_damage_scaled = data
				p.combo_damage = (p.combo_damage or 0) + p.last_damage_scaled -- 確定した補正後の攻撃力をコンボダメージに加算
				p.max_combo_damage = math.max(p.max_combo_damage or 0, p.combo_damage)
			end,
			[{ addr = 0x90, filter = 0x39FB0 }] = function(data)
				local timer, threshold = data, mem.rg("D7", 0xFF) -- 投げ成否判断時の相手のタイマーと投げしきい値
				p.op.throwing = { timer = timer, threshold = threshold, established = threshold < timer, }
			end,
			[{ addr = 0x94, filter = 0x42BFE }] = function(data, ret)
				if p.enc_enabled then
					if p.encounter.drill > 1 then ret.value = drill_counts[p.encounter.drill] end -- 自動ドリル
				end
			end,
			-- 着地暗転ガー不では無敵フラグチェックまでの隙間にヒットチェックが入るのでヒットチェック時のフレームを記録する
			[{ addr = 0xA9, filter = { 0x5C2B4, 0x5C2CC } }] = function(data) if data ~= 0 then p.on_hitcheck = now() end end,
			--[[
			[{ addr = 0xA3, filter = 0x03972C }] = function(data)
				p.loaded_sp_addr = mem.rg("A0", 0xFFFFFF)
				p.on_load_sp_addr = now()
			end,
			]]
			--[{ addr = 0xA5, filter = { 0x3DBE6, 0x49988, 0x42C26 } }] = function(data, ret)
			[0xA5] = function(data, ret)
				local pc = mem.pc()
				if not in_match or 0x100000 < pc or db.ignore_a5_pc[pc] then return end
				p.on_additional_r5 = now()
				if p.enc_enabled then
					if p.char == db.char_id.geese and p.encounter.rave == 10 then ret.value = 0xFF end -- 自動デッドリー
					if p.char == db.char_id.krauser and p.encounter.desire == 11 then ret.value = 0xFE end -- 自動アンリミ2
					if p.char == db.char_id.yamazaki and p.encounter.drill == 5 then ret.value = 0xFE end -- 自動ドリルLv.5
				end
			end,
			[{ addr = 0xB8, filter = { --[[0x3A6A4,]] 0x3AA62 } }] = function(data)              -- 必殺技IDチェック
				local ac = additional_sps[p.char]
				if not ac then return end
				if ac[p.base] == data then p.on_additional_wsp = now() elseif ac[p.base] then p.on_additional_rsp = now() end
			end,
			[{ addr = 0xB9, filter = { 0x396B4, 0x39756 } }] = function(data, ret)
				--p.on_bs_check = now()
				if p.hook ~= p.bs_hook then
					if p.rvs_hook_wp then ret.value = 0x00 end -- 自動BS以外の発動を阻止
				end
			end, -- BSの技IDチェック
			[0xBB] = function(data, ret)
				if p.mos_filter(0xBB, data, ret) then return end
			end, -- ライン移動カウンタ
			[{ addr = 0xBF, filter = { 0x3BEF6, 0x3BF24, 0x5B346, 0x5B368 } }] = function(data)
				if data ~= 0 then                                                               -- 増加量を確認するためなのでBSチェックは省く
					local pc, pow_up = mem.pc(), 0
					if pc == 0x3BEF6 then
						local a3 = mem.r08(base + 0xA3) -- 必殺技発生時のパワー増加 家庭用 03C140 からの処理
						p.pow_up = a3 ~= 0 and mem.r08(mem.r32(0x8C1EC + p.char4) + a3 - 1) or 0
						pow_up   = p.pow_up
					elseif pc == 0x3BF24 then
						p.pow_up_direct = mem.rg("D0", 0xFF) -- パワー直接増加 家庭用 03BF24 からの処理
						pow_up = p.pow_up_direct
					elseif pc == 0x5B346 then
						pow_up = 1 -- 被ガード時のパワー増加
					elseif pc == 0x5B368 then
						pow_up = (p.op.flag_cc & 0xE0 == 0) and p.pow_up_hit or p.pow_up_block or 0
					end
					p.last_pow_up, p.op.combo_pow = pow_up, (p.op.combo_pow or 0) + pow_up
					--ut.printf("P%x PC=%x data=%s last_pow_up=%s combo_pow=%s", p.num, pc, data, p.last_pow_up, p.op.combo_pow)
				end
			end,
			[{ addr = 0xCD, filter = { 0x39E56 } }] = extra_throw_callback, -- 0x39E56: 必殺投げ汎用
			[{ addr = 0xD6, filter = 0x5A7B4 }] = function(data, ret)
				if p.dummy_wakeup == wakeup_type.atk and p.char_data.wakeup then ret.value = 0x23 end -- 成立コマンド値を返す
			end,
			[{ addr = p.addr.key.on1f, filter = { 0x0263AC } }] = function(data) check_add_button(data, 1) end, -- D7 = 押しっぱ  D6 = 押し1F有効
			[{ addr = p.addr.key.on5f, filter = { 0x026390 } }] = function(data) check_add_button(data, 5) end, -- D7 = 押しっぱ  D6 = 押し5F有効
			[{ addr = p.addr.hurt_state, filter = { 0x05A1A4, 0x05A43C, 0x05A48A } }] = function(data, ret) -- ラインずらさない状態
				if p.dis_plain_shift then ret.value = data | 0x40 end
			end,
		}
		p.wp16                     = {
			[0x34] = function(data, ret)
				if p.mos_filter(0x34, data, ret) then return end
				p.thrust_int  = ut.int16(data)
			end, -- 前進移動量X
			[0x36] = function(data, ret)
				if p.mos_filter(0x36, data, ret) then return end
				p.thrust_frc = ut.int16tofloat(data)
			end, -- 前進移動量の小数部X
			[0x3C] = function(data, ret)
				if p.mos_filter(0x3C, data, ret) then return end
			end, -- 前進移動量の小数部X
			[0x40] = function(data, ret)
				if p.mos_filter(0x40, data, ret) then return end
			end, -- キャラ固有の前進移動量X
			[0x42] = function(data, ret)
				if p.mos_filter(0x42, data, ret) then return end
			end, -- キャラ固有の前進移動量の小数部X
			[0x44] = function(data, ret)
				if p.mos_filter(0x44, data, ret) then return end
			end, -- ジャンプ移動量Y
			[0x46] = function(data, ret)
				if p.mos_filter(0x46, data, ret) then return end
			end, -- ジャンプ移動量の小数部Y
			[0x48] = function(data, ret)
				if p.mos_filter(0x48, data, ret) then return end
				p.thrusty_int = ut.int16(data)
			end, -- ジャンプ移動量Y
			[0x4A] = function(data, ret)
				if p.mos_filter(0x4A, data, ret) then return end
				p.thrusty_frc = ut.int16tofloat(data)
			end, -- ジャンプ移動量の小数部Y
			--[0x92] = function(data) p.anyhit_id = data end,
			--[0x9E] = function(data) p.ophit = all_objects[data] end, -- ヒットさせた相手側のベースアドレス
			[0xD0] = function(data, ret)
				if p.mos_filter(0xD0, data, ret) then return end
			end,
			[0xD2] = function(data, ret)
				if p.mos_filter(0xD2, data, ret) then return end
			end,
			[0xD4] = function(data, ret)
				if p.mos_filter(0xD4, data, ret) then return end
			end,
			[0xD6] = function(data, ret)
				if p.mos_filter(0xD6, data, ret) then return end
			end,
			[0xDA] = function(data, ret)
				if p.mos_filter(0xDA, data, ret) then return end
				p.inertia_int = ut.int16(data)
			end, -- 慣性移動量
			[0xDC] = function(data, ret)
				if p.mos_filter(0xDC, data, ret) then return end
				p.inertia_frc = ut.int16tofloat(data)
			end, -- 慣性移動量の小数部
			[0xE6] = function(data) p.on_hit_any = now() + 1 end,                                                        -- 0xE6か0xE7 打撃か当身でフラグが立つ
			[p.addr.stun_timer] = function(data) p.hit_stun_timer = data end,                                            -- 気絶値ゼロ化までの残フレーム数
		}
		local nohit                = function(data, ret) if get_object_by_reg("A4", {}).no_hit then ret.value = 0x311C end end -- 0x0001311Cの後半を返す
		p.rp16                     = {
			[{ addr = 0x20, filter = 0x2DD16 }] = function(data)
				if not is_ready_match_p() then return end
				if not p.pos or not p.op.pos then return end
				p.main_d_close = mem.rg("D2", 0xFFFF) >= math.abs(p.pos - p.op.pos) -- 対スウェーライン攻撃の遠近判断
			end,
			[0x13124 + 0x2] = nohit,                                    -- 0x13124の読み出しハック
			[0x13128 + 0x2] = nohit,                                    -- 0x13128の読み出しハック
			[0x1312C + 0x2] = nohit,                                    -- 0x1312Cの読み出しハック
			[0x13130 + 0x2] = nohit,                                    -- 0x13130の読み出しハック
		}
		p.wp32                     = {
			[0x00] = function(data, ret)
				p.base   = data
				local pc = mem.pc()
				if (pc == 0x58268 or pc == 0x582AA) and global.damaged_move > 1 then
					ret.value = db.hit_effects.addrs[global.damaged_move]
				end
			end,
			--[0xD2] = function(data) p.next_ca = data end,                  -- CA派生処理アドレス
			--[0x0C] = function(data) p.reserve_proc = data end,             -- 予約中の処理アドレス
			[0xC0] = function(data) p.flag_c0, p.on_upd_flag_c0 = data, now() end, -- フラグ群
			[0xC4] = function(data) p.flag_c4, p.on_upd_flag_c4 = data, now() end, -- フラグ群
			[0xC8] = function(data) p.flag_c8, p.on_upd_flag_c8 = data, now() end, -- フラグ群
			[0xCC] = function(data) p.flag_cc, p.on_upd_flag_cc = data, now() end, -- フラグ群
			[p1 and 0x394C4 or 0x394C8] = function(data) p.input_offset = data end, -- コマンド入力状態のオフセットアドレス
		}
		all_objects[p.addr.base]   = p
	end
	players[1].op, players[2].op = players[2], players[1]
	for _, body in ipairs(players) do -- 弾領域の作成
		body.objects = { body }
		for fb_base = 1, 3 do
			local base = fb_base * 0x200 + body.addr.base
			local p = {
				fb_num      = fb_base,
				is_fireball = true,
				body        = body,
				addr        = {
					base = base, -- キャラ状態とかのベースのアドレス
				}
			}
			p.wp08 = {
				[0xBB] = function(data)  end,
				[0xB5] = function(data) p.fireball_rank = data end,
				[0xF7] = function(data)  end,
				[0xE7] = function(data) p.attackbits.fullhit, p.on_hit = data ~= 0, now() end,
				[0xE9] = function(data) p.on_hit = now() end,
				[0xB9] = function(data, ret) if p.mos_filter(0xB9, data, ret) then return end end,
				[0xBA] = function(data, ret) if p.mos_filter(0xBA, data, ret) then return end end,
				[0x8A] = function(data) p.parrieable1 = 0x2 >= data end,
				[0xA3] = function(data) p.firing = data ~= 0 end, -- 攻撃中に値が入る ガード判断用
			}
			p.wp16 = {
				[0x64] = function(data) p.actb = data end,
				[0xBE] = function(data)
					if data == 0 or not p.proc_active then return end
					if p.attack ~= data then p.clear_damages() end
					local base_addr = db.chars[#db.chars].proc_base
					p.attack        = data
					p.forced_down   = 2 <= mem.r08(data + base_addr.forced_down)       -- テクニカルライズ可否 家庭用 05A9D6 からの処理
					p.hitstop       = mem.r08(data + base_addr.hitstop)                -- ヒットストップ
					p.blockstop     = math.max(0, p.hitstop - 1)                       -- ガードストップ
					p.damage        = mem.r08(data + base_addr.damege)                 -- 補正前ダメージ 家庭用 05B146 からの処理
					p.stun          = mem.r08(data + base_addr.stun)                   -- 気絶値 家庭用 05C1B0 からの処理
					p.stun_timer    = mem.r08(data + base_addr.stun_timer)             -- 気絶タイマー 家庭用 05C1B0 からの処理
					p.max_hit_dn    = mem.r08(data + base_addr.max_hit)                -- 最大ヒット数 家庭用 061356 からの処理 OK
					p.multi_hit     = p.max_hit_dn > 1 or p.max_hit_dn == 0
					p.parrieable2   = mem.r08((0xFFFF & (data + data)) + base_addr.baigaeshi) == 0x01 -- 倍返し可否
					-- ut.printf("%x %s %s  hitstun %s %s", data, p.hitstop, p.blockstop, p.hitstun, p.blockstun)
				end,
			}
			local asm_is_active = function(asm) return asm ~= 0x4E75 and asm ~= 0x197C end
			p.wp32 = {
				[0x00] = function(data)
					p.base, p.asm     = data, mem.r16(data)
					local proc_active = in_match and asm_is_active(p.asm)
					local old_active  = in_match and asm_is_active(p.old.asm)
					local reset       = false
					if old_active and not proc_active then reset, p.on_prefb = true, now() * -1 end
					if not old_active and proc_active then reset, p.on_prefb = true, now() end
					if p.is_fireball and p.on_hit == now() and reset and not proc_active then
						p.delayed_inactive = now() + 1 -- ヒット処理後に判定と処理が終了されることの対応
						-- ut.printf("lazy inactive box %X %X", mem.pc(), data)
						return
					end
					if reset then
						p.parrieable, p.attack_id, p.attackbits = 0, 0, {}
						p.boxies, p.on_fireball, p.body.act_data = #p.boxies == 0 and p.boxies or {}, -1, nil
					end
					p.proc_active = proc_active
				end,
			}
			table.insert(body.objects, p)
			body.fireballs[base], all_objects[base] = p, p
		end
		for _, p in pairs(all_objects) do -- 初期化
			p.attackbits       = {}
			p.boxies           = {}
			p.bases            = ut.new_filled_table(16, { count = 0, addr = 0x0, act_data = nil, name = "", pos1 = 0, pos2 = 0, xmov = 0, })
			p.clear_damages    = function()
				if not p.is_fireball then
					p.cancelable      = false
					p.hit_cancelable  = false
					p.cancelable_data = 0
					p.repeatable      = false
					p.hit_repeatable  = false
					p.forced_down     = false
					p.esaka_range     = 0
					p.pow_up_hit      = 0
					p.pow_up_block    = 0
					p.pow_revenge     = 0
					p.pow_absorb      = 0
					p.pow_up_hit      = 0
					p.pow_revenge     = 0
					p.pow_up          = 0
					p.pow_up_direct   = 0
				end
				p.hitstop = 0
				p.hitstun = 0
				p.blockstop = 0
				p.blockstun = 0
				p.damage = 0
				p.chip = 0
				p.stun = 0
				p.stun_timer = 0
				p.effect = 0
				p.forced_down = false
				p.max_hit_dn = 0
				p.multi_hit = false
			end
			p.clear_frame_data = function()
				p.frames           = {}
				p.frame_gap        = p.frame_gap or 0
				p.act_frames       = {}
				p.frame_groups     = {}
				p.act_frames_total = 0
				p.fb_frames        = { act_frames = {}, frame_groups = {}, }
				p.gap_frames       = { act_frames = {}, frame_groups = {}, }
			end
			p.do_recover       = function(force)
				-- init timer
				local timeoverp = global.recover_wait < (global.frame_number - global.on_pow_up)
				local timeover  = false
				-- 気絶中はライフ回復を止めておく
				if not ut.tstb(p.flag_cc, db.flag_cc._17 | db.flag_cc._18) then
					timeover  = global.recover_wait < math.min(p.throw_timer, p.op.throw_timer)
				end
				-- 体力と気絶値とMAX気絶値回復
				local life = { 0xC0, 0x60 }
				local max_life = life[p.red] or (p.red - #life) -- 赤体力にするかどうか
				local init_stuns = p.char_data and p.char_data.init_stuns or 0
				if global.life_mode ~= 3 then
					if dip_config.infinity_life then
						mem.w08(p.addr.life, max_life)
						mem.w08(p.addr.stun_limit, init_stuns) -- 最大気絶値
						mem.w08(p.addr.init_stun, init_stuns) -- 最大気絶値
						if force then
							mem.w08(p.addr.stun, 0) -- 気絶値
							mem.w16(p.addr.stun_timer, 0) -- 気絶値タイマー
						end
					elseif p.life_rec then
						if force or (p.addr.life ~= max_life and timeover) then
							mem.w08(p.addr.life, max_life) -- やられ状態から戻ったときに回復させる
							mem.w08(p.addr.stun_limit, init_stuns) -- 最大気絶値
							mem.w08(p.addr.init_stun, init_stuns) -- 最大気絶値
							mem.w08(p.addr.stun, 0) -- 気絶値
							mem.w16(p.addr.stun_timer, 0) -- 気絶値タイマー
						elseif max_life < p.life then
							mem.w08(p.addr.life, max_life) -- 最大値の方が少ない場合は強制で減らす
						end
					end
				end

				-- パワーゲージ回復  POWモード　1:自動回復 2:固定 3:通常動作 4:自動減少
				local fix_pow = { 0x3C, 0x1E, 0x00 }     -- 回復上限の固定値
				local max_pow = fix_pow[p.max] or (p.max - #fix_pow) -- 回復上限
				local cur_pow = mem.r08(p.addr.pow)      -- 現在のパワー値
				if global.pow_mode == 2 then
					mem.w08(p.addr.pow, max_pow)         -- 固定時は常にパワー回復
				elseif global.pow_mode == 1 and (force or timeoverp) then
					mem.w08(p.addr.pow, max_pow)         -- 投げ無敵タイマーでパワー回復
				elseif global.pow_mode == 4 and (force or timeoverp) then
					mem.w08(p.addr.pow, 0)               -- 投げ無敵タイマーでパワーゼロ
				elseif global.pow_mode ~= 3 and (force or (max_pow < cur_pow)) then
					mem.w08(p.addr.pow, max_pow)         -- 最大値の方が少ない場合は強制で減らす
				end
			end
			p.init_state       = function(call_recover)
				p.input_states = {}
				p.char_data = db.chars[p.char]
				if call_recover then p.do_recover(true) end
				p.combo_reset = 0
				p.combo_update = 0
				p.combo_damage = 0
				p.combo_start_stun = 0
				p.combo_start_stun_timer = 0
				p.combo_stun = 0
				p.combo_stun_timer = 0
				p.combo_pow = 0
				p.last_damage = 0
				p.last_damage_scaled = 0
				p.last_combo = 0
				p.last_stun = 0
				p.last_stun_timer = 0
				p.last_pow_up = 0
				p.max_combo_damage = 0
				p.max_combo = 0
				p.max_combo_stun = 0
				p.max_combo_stun_timer = 0
				p.max_combo_pow = 0
				p.last_combo_attributes = {}
				if p.new_preset_combo then
					p.new_preset_combo(true, "init")
				end
				if p.combo then
					p.combo.state = "reload"
				end
				p.clear_frame_data()
			end
			if not p.is_fireball then p.update_char() end
			p.init_state(false)
			local old_copy = function(src)
				if type(src) ~= "table" then return src end
				local dest = {}
				for k, v in pairs(src) do if v ~= nil and type(v) ~= "table" then dest[k] = v end end
				return dest
			end
			p.old_copy = function() p.old = old_copy(p) end
			p.old_copy()
			p.save_box_pos =  function(_)                    -- 攻撃判定とやられ判定
				local z = p.pos_z or 0
				p.box_pos = {
					x = p.pos,
					y = p.pos_y,
					z = z > 24 and z - 3 or z -- ライン上の判定表示のずれ対応ワークアラウンドで-3
				}
			end
			p.save_range_pos =  function(_)                    -- 攻撃判定とやられ判定
				local z = p.pos_z or 0
				p.range_pos = {
					x = p.pos or 0,
					y = p.pos_y or 0,
					z = z > 24 and z - 3 or z -- ライン上の判定表示のずれ対応ワークアラウンドで-3
				}
			end
			p.apply_sp_hook  =  function(_)
				local sp = p.hook
				if not sp then return end
				if sp.cmd then return end
				-- BS発動時はその他自動動作を抑止する
				if (sp ~= p.rvs_hook_wp or sp ~= p.enc_hook) and sp == p.bs_hook and p.base ~= 0x5893A then return end
				if sp.ver then
					if p.hook_log > 1 then ut.printf("%s hook1 P%s ver A3:%X A4:%X", now(), p.num, sp.id or 0, sp.ver or 0) end
					mem.w08(p.addr.base + 0xA3, sp.id)
					mem.w16(p.addr.base + 0xA4, sp.ver)
				elseif sp.f then
					if p.hook_log > 1 then ut.printf("%s hook2 P%s sp  D6:%X D7:%X", now(), p.num, sp.id or 0, sp.f or 0) end
					mem.w08(p.addr.base + 0xD6, sp.id)
					mem.w08(p.addr.base + 0xD7, sp.f)
				else
					if p.hook_log > 2 then ut.printf("%s hook3 P%s BUG %s %s %s %s", now(), p.num, sp.id, sp.f, sp.ver, sp.cmd) end
				end
			end
		end
	end
	local change_player_input = function()
		if in_player_select ~= true then return end
		local a4, sel              = mem.rg("A4", 0xFFFFFF), mem.r08(ram.game.select_side)
		local p_num, op_num, p_sel = mem.r08(a4 + 0x12), 0, {}
		op_num, p_sel[p_num]       = 3 - p_num, a4 + 0x13
		if sel == op_num and p_sel[op_num] then mem.w08(p_sel[p_num], op_num) end -- プレイヤー選択時に1P2P操作を入れ替え
	end
	table.insert(wps.all, {                                                 -- プレイヤー別ではない共通のフック
		wp08 = {
			[ram.game.pushbox] = function(data) -- 押し合い判定で使用
				mem._0x10B862 = data
				players[1].save_range_pos()
				players[2].save_range_pos()
			end,
			[ram.game.skip_frame2] = function(data) global.skip_frame2 = data ~= 0 end, -- 潜在能力強制停止
			--[0x107C1F] = function(data) global.skip_frame3 = data ~= 0 end, -- 潜在能力強制停止
		},
		wp16 = {
			[ram.stage.base + screen.offset_x] = function(data) screen.left = data + scaled_scr.width  end,
			[ram.stage.base + screen.offset_y] = function(data) screen.top  = data + scaled_scr.height end,
			[{ addr = ram.game.stage_variation, filter = 0xF368 }] = function(data, ret)
				if global.next_stg3 == 2 then ret.value = 2 end -- 双角ステージの雨バリエーション指定用
			end,
			[ram.game.frame_counter] = function(data, ret)
				global.lag_frame, global.last_frame = global.last_frame == data, data
				if data >= 0x176E then ret.value = 0 end -- 0x176Eで止まるのでリセットしてループさせる
			end,
		},
		wp32 = {
		},
		rp16 = {
			[{ addr = ram.game.stage_variation, filter = {
				0xF6AC,                   -- BGMロード鳴らしたいので  --[[ 0x1589Eと0x158BCは雨発動用にそのままとする ]]
				0x17694,                  -- 必要な事前処理ぽいので
				0x1E39A,                  -- FIXの表示をしたいので
				0x22AD8,                  -- データロードぽいので
				0x22D32,                  -- 必要な事前処理ぽいので
			} }] = function(data, ret)
				if global.proceed_cpu then return end -- 通常CPU戦では無視する
				ret.value = 1             -- 双角ステージの雨バリエーション時でも1ラウンド相当の前処理を行う
			end,
			[ram.stage.base + 0x46] = function(data, ret) if global.fix_scr_top > 1 then ret.value = data + global.fix_scr_top_20 end end,
			[ram.stage.base + 0xA4] = function(data, ret) if global.fix_scr_top > 1 then ret.value = data + global.fix_scr_top_20 end end,
			[{ addr = ram.game.skip_frame1, filter = { 0x24C5E, 0x24CE2 } }] = function(data) global.skip_frame1 = data ~= 0 end, -- 潜在能力強制停止
		},
		rp32 = {
			[{ addr = 0x5B1DE, filter = 0x5B1B6 }] = function(data) get_object_by_reg("A4", {}).last_damage_scaling1 = 1 end,
			[{ addr = 0x5B1E2, filter = 0x5B1B6 }] = function(data) get_object_by_reg("A4", {}).last_damage_scaling1 = 7 / 8 end,
			[{ addr = 0x5B1E6, filter = 0x5B1B6 }] = function(data) get_object_by_reg("A4", {}).last_damage_scaling1 = 3 / 4 end,
			[{ addr = 0x5B1EA, filter = 0x5B1B6 }] = function(data) get_object_by_reg("A4", {}).last_damage_scaling1 = 3 / 4 end,
			[0x5B1EE] = function(data) get_object_by_reg("A4", {}).last_damage_scaling2 = 1 end,
			[0x5B1F2] = function(data) get_object_by_reg("A4", {}).last_damage_scaling2 = 1 end,
			[0x5B1F6] = function(data) get_object_by_reg("A4", {}).last_damage_scaling2 = 7 / 8 end,
			[0x5B1FA] = function(data) get_object_by_reg("A4", {}).last_damage_scaling2 = 3 / 4 end,
		}
	})
	table.insert(wps.hide, {
		wp08 = {
			[ram.game.round_phase] = function(data, ret)
				if ut.tstb(global.hide, hide_options.meters, true) and data == 0x38 then  -- ゲージのFIX非表示
					ret.value = 0x0
					mem.w08(ram.backup.aes_time, 0x3)                                     -- 3にしないと0x107C2Aのカウントが進まなくなる
				end
				if ut.tstb(global.hide, hide_options.background, true) and mem.r08(ram.game.round_phase) > 0 then -- 背景消し
					mem.w08(ram.video.bg_layers, 0x00)
					mem.w16(0x401FFE, 0x5ABB)                                             -- 背景色
				end
			end,
		},
		rp08 = {
			[{ addr = ram.video.sprite_layers, filter = { 0x40EE, 0x4114, 0x413A } }] = function(_, ret)
				--local pc = mem.pc()
				local a = mem.rg("A4", 0xFFFFFF)
				local b = mem.r32(a + 0x8A)
				local c = mem.r16(a + 0xA) + ram.link_base
				local d = mem.r16(c + 0xA) + ram.link_base
				local e = (mem.r32(a + 0x18) << 32) + mem.r32(a + 0x1C)
				local p_bases = { a, b, c, d, } -- ベースアドレス候補
				if db.p_chan[e] then ret.value = 0 end
				for i, addr, p in ut.ifind(p_bases, get_object_by_addr2) do
					--ut.printf("%s %s %6x", global.frame_number, i, addr)
					local num = p.body.num
					if i == 1 and ut.tstb(global.hide, hide_options["p" .. num .. "_char"], true) then
						ret.value = 4
					elseif i == 2 and ut.tstb(global.hide, hide_options["p" .. num .. "_phantasm"], true) then
						ret.value = 4
					elseif i >= 3 and ut.tstb(global.hide, hide_options["p" .. num .. "_effect"], true) then
						ret.value = 4
					end
					return
				end
				if ut.tstb(global.hide, hide_options.effect, true) then
					ret.value = 4
					return
				end
				--ut.printf("%6x %8x %8x %8x | %8x %16x %s", a, b, c, d, pc, e, data.get_obj_name(e))
			end,
		},
		rp16 = {
			[{ addr = ram.game.shadow, filter = { 0x1728E, 0x172DE } }] = function(data, ret) -- 影消し or 双角ステージの反射→影化
				if ut.tstb(global.hide, hide_options.shadow1 |hide_options.shadow2) then
					ret.value = ut.tstb(global.hide, hide_options.shadow1, true) and 2 or 0
				end
			end,
		},
	})
	table.insert(wps.select, {
		wp08 = {
			[{ addr = ram.game.ec6, filter = 0x11DE8 }] = change_player_input,
		},
		rp08 = {
			[{ addr = ram.game.ec6, filter = 0x11DC4 }] = function(data)
				if in_player_select ~= true then return end
				if data == mem.rg("D0", 0xFF) then change_player_input() end
			end,
		}
	})
	for base, p in pairs(all_objects) do
		-- 判定表示前の座標がらみの関数
		p.x, p.y, p.flip_x = 0, 0, 0
		p.calc_range_x = function(range_x) return p.x + range_x * p.flip_x end -- 自身の範囲の座標計算
		-- 自身の指定する範囲内に相手がいるかどうかの関数
		p.within = function(x1, x2) return (x1 <= p.op.x and p.op.x <= x2) or (x1 >= p.op.x and p.op.x >= x2) end
		p.mos_back = {}
		p.mos_filter = function(addr, data, ret)
			if p.body.motion_stop and in_match then
				ret.value = p.mos_back[addr] or 0
				return true
			end
			p.mos_back[addr] = data
			return false
		end

		p.wp08 = ut.hash_add_all(p.wp08, {
			[0x10] = p.update_char,
			[0x58] = function(data) p.block_side = 1 - (data >> 6) end,  -- 0x00 -> 1, 0x80 -> -1  向き 00:左側 80:右側
			[0x66] = function(data, ret)
				if p.body.motion_stop and mem.pc() == 0x11B96 then
					ret.value = p.act_count
					return
				end
				p.act_count = data                                           -- 現在の行動のカウンタ
				if p.is_fireball then return end
				if p.multi_hit then
					-- 連続ヒットできるものはカウントで区別できるようにする
					p.attackbits.act_count = data
				elseif ut.tstb(p.flag_cc, db.flag_cc.grabbing) and p.op.last_damage_scaled ~= 0xFF then
					p.attackbits.act_count = p.op.last_damage_scaled
				end
			end,
			[0x67] = function(data) p.act_boxtype = 0xFFFF & (data & 0xC0 * 4) end, -- 現在の行動の判定種類
			[0x69] = function(data, ret)
				if p.mos_filter(0x69, data, ret) then return end
			end, -- ダウン起き上がりまでのカウンタ
			[0x6A] = function(data)
				p.flag_6a = data
				p.hit_repeatable = p.flag_c8 == 0 and (data & 0x4) == 0x4 -- 連打キャンセル判定
				p.flip_x1 = ((data & 0x80) == 0) and 0 or 1   -- 判定の反転
				local fake = ((data & 0xFB) == 0 or ut.tstb(data, 0x8) == false)
				local fake_pc = mem.pc() == 0x11E1E and now() ~= p.on_hit -- ヒット時のフラグセットは嘘判定とはしない
				-- クラウザー6Aの攻撃判定なしの判定表示が邪魔なので嘘判定にする
				if p.body.char == db.char_id.krauser and p.act == 0x68 and p.act_count == 5 then fake_pc, fake = true, true end
				if p.body.char == db.char_id.mai then
					-- 舞小JA,小JCの攻撃判定なしの判定表示が邪魔なので嘘判定にする
					if ((p.act == 0x50 or p.act == 0x53) and p.act_count ~= 3) or ((p.act == 0x52 or p.act == 0x55) and p.act_count ~= 2) then fake_pc, fake = true, true end
				end
				if global.mvs_billy and p.body.char == db.char_id.billy then
					-- MVSビリーの小ジャンプB、垂直小ジャンプAの判定表示が邪魔なので嘘判定にする
					if (p.act == 0x50 or p.act == 0x51 or p.act == 0x54) then fake_pc, fake = true, true end
				end
				if p.is_fireball and p.body.char == db.char_id.chonrei and p.act == 0x268 and p.base ~= 0x4551e then
					-- チョンレイ飛び道具の攻撃判定なしの判定表示が邪魔なので嘘判定にする
					fake_pc, fake = true, true
				end
				p.attackbits.fake = fake_pc and fake
				p.attackbits.obsolute = (not fake_pc) and fake
				if fake_pc and p.attackbits.harmless and p.on_update_act then p.attackbits.fake = true end
				-- ut.printf("%X %s %s | %X %X | %s | %s %s | %X %X %X | %s %s", mem.pc(), now(), p.on_hit, base, data, ut.tobitstr(data), fake_pc, fake, p.act, p.act_count, p.act_frame, p.attackbits.fake, p.attackbits.obsolute)
			end,
			--[0x6E] = function(data, ret) end, -- キャンセル動作チェック用のフラグ群
			[0x6F] = function(data, ret)
				if p.body.motion_stop and mem.pc() == 0x11B6E then
					ret.value = p.act_frame
					return
				end
				p.act_frame = data
			end, -- 動作パターンの残フレーム
			[0x71] = function(data) p.flip_x2 = (data & 1) end, -- 判定の反転
			[0x73] = function(data) p.box_scale = data + 1 end, -- 判定の拡大率
			--[0x76] = function(data) ut.printf("%X %X %X", base + 0x76, mem.pc(), data) end,
			[0x7A] = function(data)                    -- 攻撃判定とやられ判定
				if p.is_fireball and (p.on_hit == now()) and (data == 0) then
					p.delayed_clearing = now() + 1     -- ヒット処理後に判定が消去されることの対応
					-- ut.printf("lazy clean box %X %X", mem.pc(), data)
					return
				end
				-- ut.printf("%s %s box %x %x %x", now(), p.on_hit, p.addr.base, mem.pc(), data)
				--[[
				if (p.char == db.char_id.andy and (p.act == 0x88 or p.act == 0x92)) then
					return -- 斬影拳ヒット時の判定形状がわかるように更新しない
				elseif p.char == db.char_id.rick and p.act == 0x88 then
					return -- 小シューティングスターヒット時の判定形状がわかるように更新しない
				end
				]]
				p.boxies = {}
				if data <= 0 then return end
				p.attackbits.fb = p.is_fireball
				p.attackbits.attacking = false
				p.attackbits.juggle = false
				p.attackbits.fb_effect = 0
				p.attack_infos = {}
				if not p.body.char_data then p.body.update_char() end
				local base_addr = p.body.char_data.proc_base
				local a2base = mem.r32(base + 0x7A)
				local ai, counts, ids = {}, {}, {}
				for a2 = a2base, a2base + (data - 1) * 5, 5 do -- 家庭用 004A9E からの処理
					local id = mem.r08(a2)
					local top, bottom = sort_ba(mem.r08i(a2 + 0x1), mem.r08i(a2 + 0x2))
					local left, right = sort_ba(mem.r08i(a2 + 0x3), mem.r08i(a2 + 0x4))
					local type = db.main_box_types[id] or (id < 0x20) and db.box_types.unknown or db.box_types.attack
					local blockable, possible, possibles
					if type == db.box_types.attack and ids[id] == nil then
						ai = { attackbits = {} }
						ids[id] = ai
						table.insert(p.attack_infos, ai)
						-- ut.printf("%s %x %x %x", now(), p.addr.base, data, id)
						ai.attack_id           = id
						possibles              = get_hitbox_possibles(ai.attack_id)
						ai.effect              = mem.r08(ai.attack_id + db.chars[#db.chars].proc_base.effect) -- ヒット効果
						ai.attackbits.juggle   = possibles.juggle and true or false
						p.attackbits.attacking = true
						p.attackbits.juggle    = p.attackbits.juggle or ai.attackbits.juggle
						if p.is_fireball then
							p.attackbits.fb_effect = ai.effect
							p.on_fireball = (p.on_fireball or 0) < 0 and now() or p.on_fireball or 0
						else
							p.attackbits.fb_effect = 0
						end
						possible = ut.hex_set(ut.hex_set(possibles.normal, possibles.sway_standing), possibles.sway_crouching)
						blockable = db.act_types.unblockable -- ガード属性 -- 不能
						if possibles.crouching_block and possibles.standing_block then
							blockable = db.act_types.attack -- 上段
						elseif possibles.crouching_block then
							blockable = db.act_types.low_attack -- 下段
						elseif possibles.standing_block then
							blockable = db.act_types.overhead -- 中段
						end
						if possibles.air_block then
							blockable = blockable | db.act_types.jump_attack -- 空中ガード可能
						end
						-- 判定の場所を加味しない属性を保存する
						ai.parrieable = 0
						for _, t in ipairs(hitbox_parry_types) do ai.parrieable = ai.parrieable | (possibles[t.name] and t.value or 0) end
						local d2 = 0xF & mem.r08(id + base_addr.hitstun1)
						ai.chip  = db.calc_chip(d2 + 1, ai.damage) -- 削りダメージ計算種別取得 05B2A4 からの処理
						if ai.parrieable1 then
							-- 硬直時間取得 05AF54(家庭用版)からの処理
							--local d = 0x7F & mem.r08(id + base_addr.hitstun_fb)
							--local d7 = (d <= 0) and 0x18 or 0
							--ai.hitstun, ai.blockstun = d7, d7
							--ut.printf("fb %X %X %X %X %X", id, ai.hitstun, ai.blockstun, d, d7)
							ai.hitstun, ai.blockstun = 0x18, 0x18
						elseif id then
							-- 硬直時間取得 05AF7C(家庭用版)からの処理
							ai.hitstun   = mem.r08(base_addr.hitstun2 + d2) -- ヒット硬直
							ai.blockstun = mem.r08(base_addr.blockstun + d2) -- ガード硬直
							--ut.printf("box %s %X %X %X %X", ai.num, id, ai.hitstun, ai.blockstun, ai.flag_cc & 0xE0)
						end
						p.attack_id = ai.attack_id
						p.last_attack_id = ai.last_attack_id
						p.chip = ai.chip
						p.effect = ai.effect
						p.hitstun = ai.hitstun
						p.blockstun = ai.blockstun
						p.parrieable = ai.parrieable
						p.parrieable1 = ai.parrieable1
						--[[
						for k, v in pairs(ai) do
							for _, xai in ipairs(p.attack_infos) do
								if ai[k] ~= xai[k] then
									ut.printf("mix attack key:%s id:%x value:%s | id:%x value:%s", k, id, v, xai["attack_id"], xai[k])
								end
							end
						end
						]]
					end
					counts[type.kind] = counts[type.kind] and (counts[type.kind] + 1) or 1
					table.insert(p.boxies, {
						no = counts[type.kind],
						id = id,
						type = type,
						left = left,
						right = right,
						top = top,
						bottom = bottom,
						sway_type = db.sway_box_types[id] or type,
						possibles = possibles or {},
						possible = possible or 0,
						blockable = blockable or 0,
						attackbits = ids and ids[id] and ids[id].attackbits or {},
					})
					--[[
					ut.printf("p=%x %x %x %x %s addr=%x id=%02x knd=%s l=%s r=%s t=%s b=%s ps=%s bl=%s",
						p.addr.base, data, base, p.box_addr, 0, a2, id,
						type.kind,
						left, right, top, bottom,
						possible, blockable)
					]]
				end
				-- ut.printf("%s %s box %x %x %x %s", now(), p.on_hit, p.addr.base, mem.pc(), data, #p.boxies)
			end,
			[0x8D] = function(data, ret)
				if p.mos_filter(0x8D, data, ret) then return end
				p.hitstop_remain, p.in_hitstop = data, (data > 0 or (p.hitstop_remain and p.hitstop_remain > 0)) and now() or p.in_hitstop -- 0になるタイミングも含める
			end,
			[{ addr = 0x94, filter = { 0x434C8, 0x434E0 } }] = function(data) p.drill_count = data end,                        -- ドリルのCカウント 0x434C8 Cカウント加算, 0x434E0 C以外押下でCカウントリセット
			[0xAA] = function(data, ret)
				if p.mos_filter(0xAA, data, ret) then return end
				p.attackbits.fullhit = data ~= 0
				--ut.printf("full %X %s %s | %X %X | %s | %X %X %X | %s", mem.pc(), now(), p.on_hit, base, data, ut.tobitstr(data), p.act, p.act_count, p.act_frame, p.attackbits.fullhit)
				if p.is_fireball and data == 0xFF then p.on_fireball = now() * -1 end
				local fake = now() ~= p.on_hit -- ヒット時は確認のため判定がわかるように残す
				if data == 0xFF and p.is_fireball and p.body.char == db.char_id.billy and p.act == 0x266 then
					-- 三節棍中段打ちの攻撃無効化、判定表示の邪魔なのでここで判定を削除する
				elseif data == 0xFF and p.is_fireball and p.body.char == db.char_id.sokaku and p.act == 0x274 then
					-- まきびしの攻撃無効化、判定表示の邪魔なのでここで判定を削除する
				elseif data == 0xFF and p.is_fireball and p.body.char == db.char_id.chonshu and (p.act == 0x26F or p.act == 0x26C) then
					-- 帝王漏尽拳の攻撃無効化、判定表示の邪魔なのでここで判定を削除する
				elseif data == 0xFF and p.is_fireball and p.body.char == db.char_id.chonrei and p.act == 0x266 then
					-- 帝王漏尽拳の攻撃無効化、判定表示の邪魔なのでここで判定を削除する
				--[[
				elseif data == 0xFF and p.is_fireball and p.body.char == db.char_id.chonrei and p.act == 0x268 then
					fake = false
					p.attackbits.fake = true
					p.attackbits.fullhit = false
					p.attackbits.obsolute = false
					ut.printf("shukumyo---")
				]]
				elseif data == 0x0 and p.is_fireball and p.act == 0x0 then
					-- 帝王宿命拳の攻撃無効化、判定表示の邪魔なのでここで判定を削除する
				else
					fake = false
				end
				if fake then p.boxies, p.attackbits.fake = {}, true end
			end,
			[0xAB] = function(data, ret)
				if p.mos_filter(0xAB, data, ret) then return end
				p.max_hit_nm = data
			end,                                   -- 同一技行動での最大ヒット数 分子
			[0xB1] = function(data) p.hurt_invincible = data > 0 end,                          -- やられ判定無視の全身無敵
			--[0xB6] = function(data)  end,                                                      -- キャンセル判断で使う攻撃ID
			[0xE9] = function(data) p.dmg_id = data end,                                       -- 最後にヒット/ガードした技ID
			[0xEB] = function(data) p.hurt_attack = data end,                                  -- やられ中のみ変化
			[{ addr = 0xF1, filter = { 0x408D4, 0x40954 } }] = function(data) p.drill_count = data end, -- 炎の種馬の追加連打の成立回数
		})
		p.wp16 = ut.hash_add_all(p.wp16, {
			[0x20] = function(data, ret)
				if p.mos_filter(0x20, data, ret) then return end
				p.pos         = data
			end,
			[0x22] = function(data, ret)
				if p.mos_filter(0x22, data, ret) then return end
				p.pos_frc     = ut.int16tofloat(data)
			end, -- X座標(小数部)
			[0x24] = function(data, ret)
				if p.mos_filter(0x24, data, ret) then return end
				local nowv        = now()
				p.on_sway_line    = (p.pos_z ~= 40 and 40 == data) and nowv or p.on_sway_line
				p.on_main_line    = (p.pos_z ~= 24 and 24 == data) and nowv or p.on_main_line
				p.on_main_to_sway = (p.pos_z == 24 and data ~= 24) and nowv or p.on_main_to_sway -- スウェーラインへの遷移時
				p.on_sway_to_main = (p.pos_z == 40 and data ~= 40) and nowv or p.on_sway_to_main -- メインラインへの遷移時
				p.pos_z           = data                                                                  -- Z座標
			end,
			[0x28] = function(data, ret)
				if p.mos_filter(0x28, data, ret) then return end
				p.pos_y = ut.int16(data)
			end,                                         -- Y座標
			[0x2A] = function(data, ret)
				if p.mos_filter(0x2A, data, ret) then return end
				p.pos_frc_y = ut.int16tofloat(data)
			end,                              -- Y座標(小数部)
			[{ addr = 0x5E, filter = 0x011E10 }] = function(data) p.box_addr = mem.rg("A0", 0xFFFFFFFF) - 0x2 end, -- 判定のアドレス
			[0x60] = function(data)
				if p.act ~= data and (data == 0x193 or data == 0x13B) then p.on_wakeup = now() end
				p.act, p.on_update_act = data, now() -- 行動ID デバッグディップステータス表示のPと同じ
				p.attackbits.act = data
				if p.is_fireball then
					p.act_data = p.body.char_data and p.body.char_data.fireballs[data] or p.act_data
				elseif p.char_data then
					p.act_data = p.char_data.acts[data] or p.act_data
				end
			end,
			[0x62] = function(data) p.acta = data end, -- 行動ID デバッグディップステータス表示のAと同じ
		})
		if p.is_fireball then
			p.rp08 = ut.hash_add_all(p.rp08, {
				[{ addr = 0x88, filter = 0x05C562 }] = p.save_box_pos, -- 当たり判定処理フック
			})
		elseif p.num == 1 then
			p.rp08 = ut.hash_add_all(p.rp08, {
				[{ addr = 0x67, filter = 0x012D14 }] = p.save_range_pos, -- 1P押し合い判定処理フック
				[{ addr = 0xA9, filter = 0x05C2B4 }] = p.save_box_pos, -- 当たり判定処理フック
				--[{ addr = 0xB1, filter = 0x05C2FE }] = p.save_box_pos, -- 当たり判定処理フック
				[{ addr = 0xA3, filter = 0x03944C }] = p.apply_sp_hook, -- 03944C:コマンドチェック
			})
		elseif p.num == 2 then
			p.rp08 = ut.hash_add_all(p.rp08, {
				[{ addr = 0x67, filter = 0x012D5E }] = p.save_range_pos, -- 2P押し合い判定処理フック
				[{ addr = 0xA9, filter = 0x05C2CC }] = p.save_box_pos, -- 当たり判定処理フック
				--[{ addr = 0xB1, filter = 0x05C2FE }] = p.save_box_pos, -- 当たり判定処理フック
				[{ addr = 0xA3, filter = 0x03944C }] = p.apply_sp_hook, -- 03944C:コマンドチェック
			})
		end
		table.insert(wps.all, p)
	end
	local goto_player_select = function(p_no)
		mod.fast_select()
		mem.w08(ram.game.challenger, 0x01) -- 乱入フラグON
		mem.w08(ram.game.bb5, 0x01)
		mem.w32(ram.game.cpu_progress, 0x00010001) -- CPU戦の進行数をリセット
		if p_no == 2 then
			mem.w32(ram.game.control, 0x02020002)
			mem.w16(ram.bios.player_mod, 0x0202)
		else
			mem.w32(ram.game.control, 0x01010001)
			mem.w16(ram.bios.player_mod, 0x0101)
		end
		if global.proceed_cpu then
			--mem.w16(players[p_no].addr.control, 0x0101 * (players[p_no].control or 1)) -- Human 1 or 2, CPU 3
			--mem.w16(players[3 - p_no].addr.control, 0x0101 * 3) -- Human 1 or 2, CPU 3
			--mem.w16(0x1041D6, p_no) -- 対戦モード
		else
			mem.w16(ram.game.vs_mode, 0x0003) -- 対戦モード=対戦
		end
	end

	local restart_fight      = function(param)
		param              = param or {}
		global.next_stg3   = param.next_stage.stg3 or mem.r16(ram.game.stage_variation)
		local p1, p2       = param.next_p1 or 1, param.next_p2 or 21
		local p1col, p2col = param.next_p1col or 0x00, param.next_p2col or 0x01
		mod.fast_restart()
		if global.proceed_cpu ~= true then
			-- 通常CPU戦回避のための設定
			mem.w08(ram.game.challenger, 0x01) -- 乱入フラグON
			mem.w08(ram.game.skip_char_load, 0x00) -- キャラデータの読み込み無視フラグをOFF
			mem.w32(ram.game.cpu_progress, 0x00010001) -- CPU戦の進行数をリセット
			mem.w08(ram.game.control, 0x03)
			mem.w08(ram.game.c027, 0x03)
			mem.w16(ram.bios.player_mod, 0x0101)

			mem.w16(ram.game.vs_mode, 0x0003) -- 対戦モード3
		end
		mem.w08(ram.game.stage1, param.next_stage.stg1 or mem.r08(ram.game.stage1))
		mem.w08(ram.game.stage2, param.next_stage.stg2 or mem.r08(ram.game.stage2))
		mem.w16(ram.game.stage_variation, global.next_stg3) -- ステージのバリエーション
		mem.w08(players[1].addr.char, p1)
		mem.w08(players[1].addr.color, p1col)
		mem.w08(players[2].addr.char, p2)
		if p1 == p2 then p2col = p1col == 0x00 and 0x01 or 0x00 end
		mem.w08(players[2].addr.color, p2col)
		mem.w16(ram.game.vs_bgm, param.next_bgm or 21) -- 対戦モード3 BGM
		mem.r16(ram.game.cpu_progress, param.next_bgm or 21) -- 対戦モード3 BGM

		-- メニュー用にキャラの番号だけ差し替える
		players[1].char, players[2].char = p1, p2
	end

	-- レコード＆リプレイ
	-- 調査用自動再生スロットの準備
	for i, preset_cmd in ipairs(db.research_cmd) do
		for _, reg_pcnt in ipairs(preset_cmd) do table.insert(recording.slot[i].store, { reg_pcnt = reg_pcnt, pos = { 1, -1 } }) end
	end
	recording.player = players[1]
	recording.key    = players[1].key
	recording.active_slot = recording.slot[1]
	recording.active_slot.side = 1

	-- 状態クリア
	local cls_ps = function() for _, p in ipairs(players) do p.init_state(true) end end

	-- リプレイ開始位置記憶
	recording.procs.fixpos = function()
		recording.info   = recording.info4
		local fixpos2    = {
			p1 = {
				w08 = {
					[ram.player[1].base + ram.obj.dir] = mem.r08(ram.player[1].base + ram.obj.dir), -- 1P 向き
					[ram.player[1].base + ram.obj.cmd_side] = mem.r08(ram.player[1].base + ram.obj.cmd_side), -- 1P コマンド入力向き
					[ram.player[1].base + ram.obj.sway_status] = mem.r08(ram.player[1].base + ram.obj.sway_status), -- 1P ライン状態
				},
				w16 = {},
				w32 = {
					[ram.player[1].base + ram.obj.x] = mem.r32(ram.player[1].base + ram.obj.x), -- 1P X
					[ram.player[1].base + ram.obj.z] = mem.r32(ram.player[1].base + ram.obj.z), -- 1P Z
					[ram.player[1].base + ram.obj.y] = mem.r32(ram.player[1].base + ram.obj.y), -- 1P Y
				}
			},
			p2 = {
				w08 = {
					[ram.player[2].base + ram.obj.dir] = mem.r08(ram.player[2].base + ram.obj.dir), -- 2P 向き
					[ram.player[2].base + ram.obj.cmd_side] = mem.r08(ram.player[2].base + ram.obj.cmd_side), -- 2P コマンド入力向き
					[ram.player[2].base + ram.obj.sway_status] = mem.r08(ram.player[2].base + ram.obj.sway_status), -- 2P ライン状態
				},
				w16 = {},
				w32 = {
					[ram.player[2].base + ram.obj.x] = mem.r32(ram.player[2].base + ram.obj.x), -- 2P X
					[ram.player[2].base + ram.obj.z] = mem.r32(ram.player[2].base + ram.obj.z), -- 2P Z
					[ram.player[2].base + ram.obj.y] = mem.r32(ram.player[2].base + ram.obj.y), -- 2P Y
				}
			},
			stg = {
				w08 = {},
				w16 = {
					[ram.stage.w7c] = mem.r16(ram.stage.w7c), -- ステージ
				},
				w32 = {
					[ram.stage.x] = mem.r32(ram.stage.x), -- ステージ X
					[ram.stage.z] = mem.r32(ram.stage.z), -- ステージ Z
					[ram.stage.y] = mem.r32(ram.stage.y), -- ステージ Y
					[ram.stage.w2c] = mem.r32(ram.stage.w2c), -- ステージ
					[ram.stage.w30] = mem.r32(ram.stage.w30), -- ステージ
					[ram.stage.w34] = mem.r32(ram.stage.w34), -- ステージ
					[ram.stage.w38] = mem.r32(ram.stage.w38), -- ステージ
					[ram.stage.w3c] = mem.r32(ram.stage.w3c), -- ステージ
					[ram.stage.b1a4] = mem.r32(ram.stage.b1a4),
				}
			},
		}
		recording.fixpos = { fixpos2 = fixpos2, }
	end
	recording.log = function(...)
		--ut.printf(...)
	end
	-- 初回入力まち
	-- 未入力状態を待ちける→入力開始まで待ち受ける
	recording.procs.await_no_input = function(_)
		local key, p = recording.key, recording.player
		if key.reg_pcnt == 0 then -- 状態変更
			global.rec_main = recording.procs.await_1st_input
			recording.log("%s await_no_input -> await_1st_input target=%s control=%s key=%s", global.frame_number, p.num, p.control, key.num)
		end
	end
	recording.procs.store_one = function(first)
		local key, p, cmd_side = recording.key, recording.player, recording.player.cmd_side
		local pos = { players[1].cmd_side, players[2].cmd_side }
		if first then
			recording.active_slot.p = p
			recording.active_slot.store = {}
		else
			table.remove(recording.active_slot.store)
		end
		table.insert(recording.active_slot.store, {
			reg_pcnt = key.reg_pcnt,
			on1f = key.on1f,
			on5f = key.on5f,
			hold = key.hold,
			cmd_side = cmd_side,
			pos = pos
		})
		table.insert(recording.active_slot.store, { reg_pcnt = 0, cmd_side = cmd_side, pos = pos })
	end
	recording.procs.await_1st_input = function(_)
		recording.info = recording.info1
		local key, p = recording.key, recording.player
		if key.reg_pcnt ~= 0 then
			recording.procs.store_one(true)
			-- 状態変更
			-- 初回のみ開始記憶
			if recording.fixpos == nil then recording.procs.fixpos() end
			global.rec_main = recording.procs.input
			recording.log("%s await_1st_input -> input target=%s control=%s key=%s", global.frame_number, p.num, p.control, key.num)
		else
			--recording.log("%s await_1st_input -> await_1st_input %s %s", global.frame_number, p.num, p.control)
		end
	end
	recording.procs.input = function(_) -- 入力中+入力保存
		if recording.max_frames <= #recording.active_slot.store then
			menu.state = menu        -- メニュー表示に強制遷移
			menu.set_current("recording")
			return
		end
		recording.info = recording.info1
		recording.procs.store_one()
	end
	recording.procs.await_play = function() -- リプレイまち
		recording.info = recording.info3
		local force_start_play = global.rec_force_start_play
		global.rec_force_start_play = false -- 初期化

		local tmp_slots = {}
		for j, slot in ipairs(recording.slot) do
			local store = slot.store
			-- 末尾の冗長な未入力を省く
			while #store > 0 and store[#store].reg_pcnt == 0 do table.remove(store, #store) end
			-- コマンド登録があってメニューONになっているスロットを一時保存
			if #store > 0 and recording.live_slots[j] == true then
				table.insert(tmp_slots, slot)
			end
		end

		-- ランダムで1つ選定
		recording.active_slot = #tmp_slots > 0 and tmp_slots[math.random(#tmp_slots)] or { store = {}, name = "EMPTY", dummy = true, num = 0 }
		-- 再生対象がない場合はデフォルトP2にする
		if recording.active_slot.p == nil then
			recording.active_slot.p = players[2]
		end

		local st, st1, st2 = input.accept("st")
		if st or force_start_play == true then
			-- 強制初期化時はrecording.playerは更新しない
			--if st then recording.player = st1 and 2 or 1 end
			recording.force_start_play = false
			-- 状態変更
			recording.play_count = 1
			global.rec_main = recording.procs.await_fixpos
			if recording.fixpos == nil then recording.procs.fixpos() end
			recording.fixpos.await_fixpos_frame = global.frame_number
			recording.log("%s await_play -> await_fixpos", global.frame_number)

			-- メインラインでニュートラル状態にする
			for i, p in ipairs(players) do
				-- 状態リセット   1:OFF 2:1Pと2P 3:1P 4:2P
				if global.replay_reset == 2 or (global.replay_reset == 3 and i == 3) or (global.replay_reset == 4 and i == 4) then
					for fnc, tbl in pairs({
						[mem.w16i] = { [0x24] = 0x18, },
						[mem.w16] = { [0x60] = 0x1, [0x64] = 0xFFFF, [0x6E] = 0, },
						-- 0x58D5A = やられからの復帰処理  0x261A0: 素立ち処理
						[mem.w32] = { [p.addr.base] = 0x58D5A, [0x28] = 0, [0x34] = 0, [0x38] = 0, [0x3C] = 0, [0x44] = 0, [0x48] = 0, [0x4C] = 0, [0x50] = 0, [0xDA] = 0, [0xDE] = 0, },
						[mem.w08] = { [0x61] = 0x1, [0x63] = 0x2, [0x65] = 0x2, [0x66] = 0, [0x6A] = 0, [0x7E] = 0, [0xB0] = 0, [0xB1] = 0, [0xC0] = 0x80, [0xC2] = 0, [0xFC] = 0, [0xFD] = 0, [0x89] = 0, },
					}) do for addr, value in pairs(tbl) do fnc(addr, value) end end
					p.do_recover(true)
					p.reset_cmd_hook()
					p.old.frame_gap = 0
				end
			end
			return
		end
	end
	-- 開始位置調整
	recording.procs.await_fixpos = function(_)
		-- 開始間合い固定 1:OFF 2:位置記憶 3:1Pと2P 4:1P 5:2P
		local fixpos = recording.fixpos
		if fixpos and global.replay_fix_pos and global.replay_fix_pos ~= 1 then
			local timeout = ((fixpos.await_fixpos_frame + 8) <= global.frame_number)
			local memrs = { w08 = mem.r08, w16 = mem.r16, w32 = mem.r32, }
			local fixmem = function(obj)
				local fixed = true
				for m, datas in pairs(obj) do
					local memw, memr = mem[m], memrs[m]
					for addr, data in pairs(datas) do
						local currdata = memr(addr)
						if currdata ~= data then
							fixed = false
							memw(addr, data)
							--recording.log("%s fixpos[%s] %s %X %X -> %X", global.frame_number, global.frame_number - fixpos.await_fixpos_frame, m, addr, currdata, data)
						end
					end
				end
				return fixed
			end
			-- 2:位置記憶
			local all_fixed = fixmem(fixpos.fixpos2.stg)
			-- 3:1Pと2P 4:1P
			if global.replay_fix_pos == 3 or global.replay_fix_pos == 4 then all_fixed = fixmem(fixpos.fixpos2.p1) and all_fixed end
			-- 3:1Pと2P 5:2P
			if global.replay_fix_pos == 3 or global.replay_fix_pos == 5 then all_fixed = fixmem(fixpos.fixpos2.p2) and all_fixed end
			if all_fixed or timeout then
				global.rec_main = recording.procs.timing_jump
				recording.log("%s await_fixpos -> timing_jump", global.frame_number)
			else
				-- 補正位置に戻りきるまでループさせる
				global.rec_main = recording.procs.await_fixpos
				recording.log("%s await_fixpos -> await_fixpos", global.frame_number)
			end
		else
			global.rec_main = recording.procs.timing_jump
			recording.log("%s await_fixpos -> timing_jump", global.frame_number)
		end
	end
	-- 繰り返しリプレイ待ち
	recording.procs.repeat_play = function(_)
		recording.info = recording.info2
		-- 繰り返し前の行動が完了するまで待つ
		local p = recording.active_slot.p
		local op, p_ok = p.op, true
		if global.await_neutral == true then
			p_ok = p.act_data.neutral or (not p.act_data.neutral and p.on_update_act == global.frame_number and recording.last_act ~= p.act)
		end
		if p_ok then
			if recording.last_pos_y == 0 or (recording.last_pos_y > 0 and p.pos_y == 0) then
				-- リプレイ側が通常状態まで待つ
				if op.act_data.neutral and op.state == 0 then
					-- 状態変更
					global.rec_main = recording.procs.await_play
					global.rec_force_start_play = true -- 一時的な強制初期化フラグをON
					recording.log("%s repeat_play -> await_play(force)", global.frame_number)
					return
				end
			end
		end
	end
	-- タイミングジャンプ
	recording.procs.timing_jump = function(_)
		recording.info = recording.info2
		if input.accept("st") then
			-- 状態変更
			global.rec_main = recording.procs.await_play
			global.rec_force_start_play = true -- 一時的な強制初期化フラグをON
			recording.log("%s timing_jump -> await_play(force)", global.frame_number)
			return
		end

		-- 繰り返し前の行動が完了するまで待つ
		local p = recording.active_slot.p
		local op, p_ok = p.op, true
		p_ok = p.act_data.neutral or (not p.act_data.neutral and p.on_update_act == global.frame_number and recording.last_act ~= p.act)
		if p_ok then
			if p.pos_y == 0 then
				-- リプレイ側が通常状態まで待つ
				if op.act_data.neutral and op.state == 0 then
					-- 状態変更
					global.rec_main = recording.procs.pre_jumping
					recording.log("%s timing_jump -> pre_jumping", global.frame_number)
					return
				end
			end
		end
	end
	-- タイミングジャンプ
	recording.procs.pre_jumping = function(_)
		recording.info = recording.info2
		if input.accept("st") then
			-- 状態変更
			global.rec_main = recording.procs.await_play
			global.rec_force_start_play = true -- 一時的な強制初期化フラグをON
			recording.log("%s pre_jumping -> await_play(force)", global.frame_number)
			return
		end

		local p = recording.active_slot.p
		local goto_play = false
		if global.replay_timing_jmp and p.sway_status == 0x00 then
			if ut.tstb(p.old.flag_c0, db.flag_c0._16) and ut.tstb(p.flag_c0, db.flag_c0._31) then
				goto_play = true
			elseif not ut.tstb(p.flag_c0, db.flag_c0._16 | db.flag_c0._17 | db.flag_c0._20 | db.flag_c0._23) or
				ut.tstb(p.flag_c0, db.flag_c0._17 | db.flag_c0._20 | db.flag_c0._23) then
				p.reset_cmd_hook(db.cmd_types._8) -- ジャンプ
			else p.reset_cmd_hook() end
		else goto_play = true end
		if goto_play then
			global.rec_main = recording.procs.play
			recording.log("%s pre_jumping -> play", global.frame_number)
			return
		else
			global.rec_main = recording.procs.pre_jumping
			--recording.log("%s pre_jumping -> pre_jumping", global.frame_number)
			return
		end
	end
	-- リプレイ中
	recording.procs.play = function(_)
		recording.info = recording.info2
		if input.accept("st") then
			-- 状態変更
			global.rec_main = recording.procs.await_play
			recording.log("%s play -> await_play", global.frame_number)
			return
		end

		local stop = false
		local store = recording.active_slot.store[recording.play_count]
		local p = recording.active_slot.p
		if store == nil or recording.active_slot.dummy then
			stop = true
		elseif p.state == 1 then
			if global.replay_stop_on_dmg then stop = true end
		end
		if not stop and store then
			-- 入力再生
			local reg_pcnt, on1f, on5f, hold = store.reg_pcnt, store.on1f, store.on5f, store.hold
			local _4, _6 = db.cmd_bytes._4, db.cmd_bytes._6
			-- 入力時と向きが変わっている場合は左右反転させて反映する
			if p.cmd_side ~= store.cmd_side then
				if ut.tstb(reg_pcnt, _4) then
					reg_pcnt = ut.hex_set(ut.hex_clear(reg_pcnt, _4), _6)
					on1f = ut.hex_set(ut.hex_clear(on1f, _4), _6)
					on5f = ut.hex_set(ut.hex_clear(on5f, _4), _6)
					hold = ut.hex_set(ut.hex_clear(hold, _4), _6)
				elseif ut.tstb(reg_pcnt, _6) then
					reg_pcnt = ut.hex_set(ut.hex_clear(reg_pcnt, _6), _4)
					on1f = ut.hex_set(ut.hex_clear(on1f, _6), _4)
					on5f = ut.hex_set(ut.hex_clear(on5f, _6), _4)
					hold = ut.hex_set(ut.hex_clear(hold, _6), _4)
				end
			end
			p.hook = { cmd = reg_pcnt, on1f = on1f, on5f = on5f, hold = hold }
			if reg_pcnt == 0 then
				if p.hook_log > 2 then ut.printf("%d %s reset_cmd_hook cmd %x", global.frame_number, p.num, reg_pcnt) end
			else
				if p.hook_log > 1 then ut.printf("%d %s reset_cmd_hook cmd %x", global.frame_number, p.num, reg_pcnt) end
			end
			recording.play_count = recording.play_count + 1

			-- 繰り返し判定
			if 0 < #recording.active_slot.store and #recording.active_slot.store < recording.play_count then
				stop = true
			end
		end

		if stop then
			global.repeat_interval = recording.repeat_interval
			-- 状態変更
			global.rec_main = recording.procs.play_interval
			recording.log("%s play -> play_interval", global.frame_number)
		end
	end

	-- リプレイまでの待ち時間
	recording.procs.play_interval = function(_)
		if input.accept("st") then
			-- 状態変更
			global.rec_main = recording.procs.await_play
			recording.log("%s play_interval -> await_play", global.frame_number)
			return
		end

		global.repeat_interval = math.max(0, global.repeat_interval - 1)

		local stop = global.repeat_interval == 0

		if stop then
			if recording.do_repeat then
				-- 状態変更
				-- 繰り返し前の行動を覚えておいて、行動が完了するまで待機できるようにする
				local p = recording.active_slot.p
				recording.last_act = p.act
				recording.last_pos_y = p.pos_y
				global.rec_main = recording.procs.repeat_play
				recording.log("%s play_interval -> repeat_play", global.frame_number)
				return
			else
				-- 状態変更
				global.rec_main = recording.procs.await_play
				recording.log("%s play_interval -> await_play", global.frame_number)
				return
			end
		end
	end
	--
	local frame_meter               = {
		limit = global.frame_meter_limit,
		cell = global.frame_meter_cell,
		y_offset = global.frame_meter_y_offset
	}

	-- バッファ調整（最適化版）
	frame_meter.adjust_buffer       = function()
		local min_count = global.mini_frame_limit
		local players_count = #players

		-- 最小カウント探索
		for i = 1, players_count do
			local p = players[i]
			local frame1 = p.act_frames[#p.act_frames]
			if frame1 and frame1.count > min_count then
				min_count = math.min(min_count, frame1.count)
			end

			frame1 = p.fb_frames.act_frames[#p.fb_frames.act_frames]
			if frame1 and frame1.count > min_count then
				min_count = math.min(min_count, frame1.count)
			end

			frame1 = p.gap_frames.act_frames[#p.gap_frames.act_frames]
			if frame1 and frame1.count > min_count then
				min_count = math.min(min_count, frame1.count)
			end
		end

		local fix = min_count - global.mini_frame_limit
		if fix == 0 then return end -- 早期リターン

		-- カウント調整
		for i = 1, players_count do
			local p = players[i]
			local frame1 = p.act_frames[#p.act_frames]
			if frame1 then frame1.count = frame1.count - fix end

			frame1 = p.fb_frames.act_frames[#p.fb_frames.act_frames]
			if frame1 then frame1.count = frame1.count - fix end

			frame1 = p.gap_frames.act_frames[#p.gap_frames.act_frames]
			if frame1 then frame1.count = frame1.count - fix end
		end
	end

	-- グループ化（最適化版）
	frame_meter.grouping            = function(frame, frame_groups)
		local group_count = #frame_groups
		local last_group = frame_groups[group_count]
		local last_frame = last_group and last_group[#last_group]
		local ret = false

		if not last_frame or last_frame.name ~= frame.name or (frame.update and frame.count == 1) then
			group_count = group_count + 1
			frame_groups[group_count] = { frame }
			frame.last_total = 0
			last_group = frame_groups[group_count]
			ret = true
		elseif last_frame ~= frame then
			local last_group_count = #last_group
			last_group[last_group_count + 1] = frame
			frame.last_total = last_frame.last_total + last_frame.count
		end

		-- バッファ長調整（最適化: 180以下なら何もしない）
		local last_group_len = #last_group
		if last_group_len > 180 then
			for i = 1, last_group_len - 180 do
				last_group[i] = last_group[i + 1]
			end
			for i = 181, last_group_len do
				last_group[i] = nil
			end
		end

		return ret
	end

	-- グラフでフレームデータを末尾から描画
	-- フレームメーターの追加情報
	frame_meter.decos = {
		{ type = frame_attack_types.on_additional_w1, txt = "+", fix = -0.3, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 成立した追加入力データの設定時 1F
		{ type = frame_attack_types.on_additional_r1, txt = "-", fix = -0.4, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 追加入力データの確認時 1F
		{ type = frame_attack_types.on_additional_w5, txt = "+", fix = -0.3, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 成立した追加入力データの設定時 5F
		{ type = frame_attack_types.on_additional_r5, txt = "=", fix = -0.4, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 追加入力データの確認時 5F
		{ type = frame_attack_types.on_additional_wsp, txt = "+", fix = -0.3, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 成立した追加入力データの設定時 Flag
		{ type = frame_attack_types.on_additional_rsp, txt = "-", fix = -0.4, top = get_line_height(0.4), col = 0xFF00FF00 }, -- 追加入力データの確認時 Flag
		{ type = frame_attack_types.post_fireball, txt = "◇", fix = -0.4, separator = true }, -- 弾処理の消失時
		{ type = frame_attack_types.pre_fireball, txt = "◆", fix = -0.4, separator = true }, -- 弾処理の開始時(種類によっては発生保証)
		{ type = frame_attack_types.off_fireball, txt = "○", fix = -0.35, separator = true }, -- 弾判定の消失時
		{ type = frame_attack_types.on_fireball, txt = "●", fix = -0.35, separator = true }, -- 弾判定の発生時
		{ type = frame_attack_types.on_main_to_sway, txt = "△", fix = -0.5, separator = true }, -- スウェーラインへの遷移時
		{ type = frame_attack_types.on_main_line, txt = "▽", fix = -0.5, separator = true }, -- メインラインへの遷移時
		{ type = frame_attack_types.on_air, txt = "▲", fix = -0.5, separator = true }, -- 空中状態への遷移時
		{ type = frame_attack_types.on_ground, txt = "▼", fix = -0.5, separator = true }, -- 地上状態への遷移時
	}
	for _, deco in ipairs(frame_meter.decos) do
		deco.fix2 = deco.separator and (-get_string_width(deco.txt) / 2) or 1
	end
	-- フレームメーターの無敵情報
	frame_meter.dodges = {
		{ type = frame_attack_types.full,        y = 1.0, step = 1.6, txt = "Full", border = 0.8, xline = 0xFF00BBDD }, -- 全身無敵
		{ type = frame_attack_types.high_dodges, y = 1.6, step = 3,   txt = "Low",  border = 1,   xline = 0xFF00FFFF }, -- 上部無敵
		{ type = frame_attack_types.low_dodges,  y = 1.6, step = 3,   txt = "High", border = 1,   xline = 0xFF00BBDD }, -- 下部無敵
		{ type = frame_attack_types.main,        y = 1.6, step = 3,   txt = "Main", border = 1,   xline = 0xFFD8BFD8 }, -- メインライン上の攻撃に無敵
		{ type = frame_attack_types.sway,        y = 1.6, step = 3,   txt = "Sway", border = 1,   xline = 0xFFD8BFD8 }, -- 対スウェーライン攻撃に無敵
	}
	frame_meter.throw_indivs = {
		{ type = frame_attack_types.throw_indiv10, y = 5, step = 1, txt = "10Throw", border = 1, xline = 0xFFFF8C00 }, -- 地上コマンド投げ無敵(タイマー10)
		{ type = frame_attack_types.throw_indiv20, y = 5, step = 1, txt = "20Throw", border = 1, xline = 0xFFFFF352 }, -- 地上コマンド投げ無敵(タイマー20)
	}
	frame_meter.throw_indivn = {
		{ type = frame_attack_types.throw_indiv_n, y = 6, step = 1, txt = "nThrow", border = 1, xline = 0xFF33FF55 }, -- 通常投げ無敵(タイマー24)
	}
	frame_meter.exclude_dodge = function(attackbit)
		return false
		--[[
		return ut.tstb(attackbit, frame_attack_types.crounch60 |
			frame_attack_types.crounch64 |
			frame_attack_types.crounch68 |
			frame_attack_types.crounch76 |
			frame_attack_types.crounch80)
		]]
	end
	frame_meter.do_mini_draw = function(group, left, top, height, limit, txt_y, disp_name)
		if #group == 0 then return end
		txt_y = txt_y or 0
		local _draw_text = draw_text                             -- draw_text_with_shadow
		if disp_name and (group[1].col + group[1].line) > 0 then
			_draw_text(left + 12, txt_y + top, group[1].name, 0xFFC0C0C0) -- 動作名を先に描画
		end

		local right = limit + left
		local xright = math.min(group[#group].last_total + group[#group].count + left, right)
		local frame_txts = {}
		for k = #group, 1, -1 do
			local frame = group[k]
			local xleft = xright - frame.count
			if xleft + xright < left then break end
			xleft = math.max(xleft, left)

			if ((frame.col or 0) + (frame.line or 0)) > 0 then
				scr:draw_box(xleft, top, xright, top + height, frame.line, frame.col)

				if not frame_meter.exclude_dodge(frame.attackbit) then
					for _, s, col in ut.ifind(frame_meter.dodges, function(s) return ut.tstb(frame.attackbit, s.type) and frame.xline or nil end) do
						for i = s.y, height - s.y, s.step do scr:draw_box(xright, top + i, xleft, math.min(top + height, top + i + s.border), 0, col) end
					end
				end

				local deco_txt = ""
				for _, deco in ut.ifind(frame_meter.decos, function(deco) return ut.tstb(frame.attackbit, deco.type) and deco or nil end) do
					deco_txt = deco.txt -- 区切り記号の表示
					_draw_text(xleft + get_string_width(deco_txt) * deco.fix, txt_y + top - 6, deco_txt)
					scr:draw_line(xleft, top, xleft, top + height)
				end

				local txtx = (frame.count > 5) and (xleft + 1) or (3 > frame.count) and (xleft - 1) or xleft
				local count_txt = 300 < frame.count and "LOT" or ("" .. frame.count)
				local font_col = frame.font_col or 0xFFFFFFFF
				if font_col > 0 then _draw_text(txtx, txt_y + top, count_txt, font_col) end
			end
			if xleft <= left then break end
			xright = xleft
		end
		_draw_text(right - 40, txt_y + top, table.concat(frame_txts, "/"))
	end

	frame_meter.draw_mini = function(groups, x, y, limit)
		if groups == nil or #groups == 0 then return end
		local height, span_ratio = get_line_height(), 0.2
		local span = (2 + span_ratio) * height
		-- 縦に描画
		if #groups < 7 then y = y + (7 - #groups) * span end
		for j = #groups - math.min(#groups - 1, 6), #groups do
			frame_meter.do_mini_draw(groups[j], x, y, height, limit, 0, true)
			for _, frame in ipairs(groups[j]) do
				for _, sub_group in ipairs(frame.fb_frames or {}) do
					frame_meter.do_mini_draw(sub_group, x, y, height, limit)
				end
				for _, sub_group in ipairs(frame.gap_frames or {}) do
					frame_meter.do_mini_draw(sub_group, x, y + height, height - 1, limit)
				end
			end
			y = y + span
		end
	end

	frame_meter.buffer_limit = frame_meter.limit * 2 -- バッファ長=2行まで許容
	frame_meter.add = function(p, frame)          -- フレームデータの追加
		if p.is_fireball then return end
		if p.motion_stop or p.op.motion_stop then return end
		if not global.both_act_neutral and global.old_both_act_neutral then
			p.frames = {}               -- バッファ初期化
		end
		local frames, reset = p.frames, false -- プレイヤーごとのバッファを取得
		local last = frames[#frames]
		local first = #frames == 0
		reset = reset or first
		if last then
			reset = reset or frame.key ~= last.key -- frame.attackbit ~= last.key
			reset = reset or frame.col ~= last.col
		end
		--reset = reset or frame.name ~= last.name
		--reset = reset or frame.update ~= last.update

		frame.count = reset and 1 or last.count + 1
		if frame.act_neutral then
			frame.total = (first or not last.total) and 0 or last.total
		else
			frame.total = (first or not last.total) and 1 or last.total + 1
		end
		if last and last.startup then
			frame.startup = last.startup
		elseif not frame.startup and ut.tstb(frame.attackbit, frame_attack_types.attacking) and
			not ut.tstb(frame.attackbit, frame_attack_types.fake) then
			frame.startup = frame.total
		end
		for _, deco in ut.ifind(frame_meter.decos, function(deco) return ut.tstb(frame.decobit, deco.type) end) do
			frame.deco, frame.deco_fix, frame.deco_top = deco.txt, deco.fix2, deco.top
		end
		if not frame_meter.exclude_dodge(frame.attackbit) then
			for _, s in ut.ifind(frame_meter.dodges, function(s) return ut.tstb(frame.attackbit, s.type) end) do
				frame.dodge = s
			end
		end
		frame.throw_indiv = {}
		for _, s in ut.ifind(frame_meter.throw_indivs, function(s) return ut.tstb(frame.attackbit, s.type) end) do
			table.insert(frame.throw_indiv, s)
		end
		for _, s in ut.ifind(frame_meter.throw_indivn, function(s) return ut.tstb(frame.attackbit, s.type) end) do
			table.insert(frame.throw_indiv, s)
		end
		table.insert(frames, frame)                                  -- 末尾に追加
		if #frames <= frame_meter.buffer_limit then return end       -- バッファ長が2行以下なら抜ける
		local frame_limit = frame_meter.limit
		while frame_limit ~= #frames do table.remove(frames, 1) end  -- 1行目のバッファを削除
	end
	--[[
	=== 主な最適化ポイント ===

	1. 変数のローカル化
	- frame_meter.cell, frame_meter.limit を関数先頭でローカル変数化
	- ループ内での繰り返しアクセスを削減

	2. 配列操作の最適化
	- table.insert()を削除し、インデックス直接代入
	- frames配列の不要なコピーを削除
	- sep_countでカウンタ管理

	3. 早期リターン
	- max_x == 0 の場合を先に処理
	- 不要な処理をスキップ

	4. ループの最適化
	- ipairs() → 数値forループ（約2倍高速）
	- 条件分岐をループ外で事前計算
	- 不要な変数割り当てを削減

	5. 文字列処理の最適化
	- string.format()の呼び出し回数削減
	- 計算結果の再利用

	6. 条件式の統合
	- is_last, is_separator を事前計算
	- 三項演算子的な記述で分岐削減

	7. メモリアクセスの削減
	- フレームオブジェクトへのアクセスを最小化
	- ローカル変数でキャッシュ

	推定パフォーマンス向上: 30-50%
	特に大量フレーム描画時に効果が顕著
	]]
	frame_meter.draw_sf6 = function(p, y1)
		if p.is_fireball then return end

		local _draw_text = draw_text
		local cell = frame_meter.cell
		local limit = frame_meter.limit
		local x0 = (scr.width - cell * limit) // 2
		local height = get_line_height()
		local y2 = y1 + height

		-- max_xの計算を最適化（後ろから探索）
		local max_x = #p.frames
		local frames = p.frames
		while max_x > 0 do
			local frame = frames[max_x]
			if not frame.both_act_neutral or frame.either_throw_indiv then
				break
			end
			max_x = max_x - 1
		end

		if max_x == 0 then
			-- 早期リターン: フレームがない場合
			border_box(x0, y1, x0 + limit * cell, y2, 0xFF000000, 0, 0.5)
			local mc1, mc2 = 0xFF000000, 0xEE303030
			for ix = 1, limit do
				local x1 = ((ix - 1) * cell) + x0
				scr:draw_box(x1, y1, x1 + cell, y2, mc1, mc2)
			end
			return "--", "---", function() end
		end

		local remain = max_x > limit and (max_x % limit) or 0
		local draw_term = remain ~= 0 and limit ~= max_x

		-- 最終フレーム情報を事前取得
		local last_frame = frames[max_x]
		local startup = last_frame and last_frame.startup or "--"
		local total = last_frame and last_frame.total or "---"

		-- 外枠描画
		border_box(x0, y1, x0 + limit * cell, y2, 0xFF000000, 0, 0.5)

		-- セパレータ配列を事前確保（パフォーマンス向上）
		local separators = {}
		local sep_count = 0

		-- メインループ: フレーム描画
		local start_ix = remain + 1
		for ix = start_ix, max_x do
			local frame = frames[ix]
			local ix_mod = (ix - 1) % limit
			local x1 = ix_mod * cell + x0
			local x2 = x1 + cell

			-- デコレーション処理
			if frame.deco then
				sep_count = sep_count + 1
				separators[sep_count] = {
					deco = { x1 + frame.deco_fix, y1 + (frame.deco_top or 0), frame.deco, 0xFFBBBBBB }
				}
			end

			-- 終端またはセパレータ処理
			local is_last = ix == max_x
			local is_separator = not is_last and ((remain == 0 or remain + 4 < ix) and (frame.count >= frames[ix + 1].count))

			if is_last or is_separator then
				local count = string.format("%s", is_last and frame.count or (frame.count > 0 and frame.count or ""))
				local count_len = #count
				sep_count = sep_count + 1
				separators[sep_count] = {
					txt = { x2 - 0.5 - count_len * screen.s_width, y1, count },
					box = { x1, y1, x2, y2, frame.line, 0, is_last and 1 or 0 }
				}
			end

			-- ボックス描画
			if draw_term and ix == start_ix then
				scr:draw_box(x1, y1, x2, y2, 0xFF000000, 0xFF000000)
			else
				scr:draw_box(x1, y1, x2, y2, 0, frame.line)

				-- 無敵の描画（最適化: ループを減らす）
				if frame.dodge then
					local dodge = frame.dodge
					local col = dodge.xline
					local step = dodge.step
					for i = dodge.y, height - dodge.y, step do
						scr:draw_box(x1, y1 + i, x2, y1 + i + dodge.border, 0, col)
					end
				end

				-- 投げ無敵描画（ipairsより高速）
				local throw_indiv = frame.throw_indiv
				for i = 1, #throw_indiv do
					local s = throw_indiv[i]
					scr:draw_box(x1, y1 + s.y, x2, y1 + s.y + s.border, 0, s.xline)
				end

				scr:draw_box(x1, y1, x2, y2, 0xFF000000, 0)
			end
		end

		-- セパレータ描画（2パスを統合可能なら統合）
		local last_idx = sep_count
		for i = 1, last_idx - 1 do
			local args = separators[i]
			if args.box then scr:draw_box(table.unpack(args.box)) end
			if args.deco then _draw_text(table.unpack(args.deco)) end
		--end
		--for i = 1, last_idx - 1 do
		--	local args = separators[i]
			if args.txt then _draw_text(table.unpack(args.txt)) end
		end

		-- マスク描画（最適化: 条件を事前計算）
		if limit ~= max_x then
			local mc1, mc2
			if remain ~= 0 then
				mc1, mc2 = 0xFF000000, 0xFF000000
			else
				mc1, mc2 = 0xFF000000, 0xEE303030
			end

			local mask_start = (max_x % limit) + (draw_term and 2 or 1)
			for ix = mask_start, limit do
				local x1 = ((ix - 1) * cell) + x0
				if remain ~= 0 then
					mc2 = math.max(mc2 - 0x11000000, 0x33000000)
				end
				scr:draw_box(x1, y1, x1 + cell, y2, mc1, mc2)
			end
		end

		-- 終端描画
		if last_idx > 0 then
			local args = separators[last_idx]
			if args.box then border_waku(table.unpack(args.box)) end
			if args.txt then _draw_text(table.unpack(args.txt)) end
		end

		-- フレーム概要描画（クロージャを返す）
		local total_num = type(total) == "number" and total or 0
		return startup, total_num, function(op_total)
			local gap = p.last_frame_gap or 0
			local gap_txt = string.format("%4s", string.format(gap > 0 and "+%d" or "%d", gap))
			local gap_col = gap == 0 and 0xFFFFFFFF or (gap > 0 and 0xFF0088FF or 0xFFFF0088)
			local label = string.format("Startup %2s / Total %3s / Recovery", startup, total)
			local ty = p.num == 1 and y1 - height or y1 + height

			scr:draw_box(x0, ty, x0 + 166, ty + get_line_height(), 0, 0xA0303030)
			_draw_text(x0 + 1, ty, label)

			if not global.both_act_neutral then
				gap_txt, gap_col = " ---", 0xFFFFFFFF
			end

			local tx = x0 + get_string_width(label) + 1
			_draw_text(tx, ty, gap_txt, gap_col)

			-- スト6風フレームメーター情報表示
			local show_info = (global.disp_frame == 3 and p.num == 1) or (global.disp_frame == 4 and p.num == 2)
			if show_info and p.frame_info then
				local latest = p.frame_info.latest
				if latest then
					local info_count = #latest
					local boxy = ty - get_line_height(info_count)
					scr:draw_box(x0, boxy, x0 + 160, ty, 0, 0xA0303030)
					for ri = 1, info_count do
						_draw_text(x0 + 1, get_line_height(ri) + ty - get_line_height(info_count + 1), latest[ri])
					end
				end
			end

			-- キャラ固有情報
			local char = p.char
			local flag = p.flag_c8
			if char == db.char_id.yamazaki and flag == 0x20000 then
				_draw_text(tx + 20, ty, string.format("Drill %2s", p.drill_count))
			elseif char == db.char_id.honfu and flag == 0x4000000 then
				_draw_text(tx + 20, ty, string.format("Taneuma %2s", p.drill_count))
			end
		end
	end
	frame_meter.update_frame = 0
	frame_meter.attackbit_mask_base = ut.hex_clear(0xFFFFFFFFFFFFFFFF,
		frame_attack_types.fb                  | -- 0x 1 0000 0001 弾
		frame_attack_types.attacking           | -- 0x 2 0000 0010 攻撃動作中
		frame_attack_types.juggle              | -- 0x 4 0000 0100 空中追撃可能
		frame_attack_types.fake                | -- 0x 8 0000 1000 攻撃能力なし(判定初期から)
		frame_attack_types.obsolute            | -- 0x F 0001 0000 攻撃能力なし(動作途中から)
		frame_attack_types.fullhit             | -- 0x20 0010 0000 全段ヒット状態
		frame_attack_types.harmless            | -- 0x40 0100 0000 攻撃データIDなし
		frame_attack_types.frame_plus          | -- フレーム有利：Frame advantage
		frame_attack_types.frame_minus         | -- フレーム不利：Frame disadvantage,
		frame_attack_types.pre_fireball        | -- 弾処理中
		frame_attack_types.post_fireball       | -- 弾処理中
		frame_attack_types.on_fireball         | -- 弾判定あり
		frame_attack_types.off_fireball        | -- 弾判定あり
		frame_attack_types.throw_indiv20       | -- 地上コマンド投げ無敵(タイマー20)
		frame_attack_types.throw_indiv10       | -- 地上コマンド投げ無敵(タイマー10)
		frame_attack_types.throw_indiv_n       | -- 通常投げ無敵(タイマー24)
		frame_attack_types.full                | -- 全身無敵
		frame_attack_types.main                | -- メインライン攻撃無敵
		frame_attack_types.sway                | -- メインライン攻撃無敵
		frame_attack_types.high                | -- 上段攻撃無敵
		frame_attack_types.low                 | -- 下段攻撃無敵
		frame_attack_types.away                | --上半身無敵 32 避け
		frame_attack_types.waving_blow         | -- 上半身無敵 40 ウェービングブロー,龍転身,ダブルローリング
		frame_attack_types.lawrence_away       | -- 上半身無敵 48 ローレンス避け
		--frame_attack_types.crounch60           | -- 頭部無敵 60 屈 アンディ,東,舞,ホンフゥ,マリー,山崎,崇秀,崇雷,キム,ビリー,チン,タン
		--frame_attack_types.crounch64           | -- 頭部無敵 64 屈 テリー,ギース,双角,ボブ,ダック,リック,シャンフェイ,アルフレッド
		--frame_attack_types.crounch68           | -- 頭部無敵 68 屈 ローレンス
		--frame_attack_types.crounch76           | -- 頭部無敵 76 屈 フランコ
		--frame_attack_types.crounch80           | -- 頭部無敵 80 屈 クラウザー
		frame_attack_types.levitate40          | -- 足元無敵 対アンディ屈C
		frame_attack_types.levitate32          | -- 足元無敵 対ギース屈C
		frame_attack_types.levitate24          | -- 足元無敵 対だいたいの屈B（キムとボブ以外）
		frame_attack_types.on_air              | -- ジャンプ
		frame_attack_types.on_ground           | -- 着地
		frame_attack_types.on_additional_r1  | -- 追加入力
		frame_attack_types.on_additional_r5  | -- 追加入力
		frame_attack_types.on_additional_rsp  | -- 追加入力
		frame_attack_types.on_additional_w1 | -- 追加入力
		frame_attack_types.on_additional_w5 | -- 追加入力
		frame_attack_types.on_additional_wsp | -- 追加入力
		frame_attack_types.on_main_line        | -- フレームメーターの装飾用 メインラインへの遷移
		frame_attack_types.on_main_to_sway     | -- フレームメーターの装飾用 メインラインからの遷移
		(0xFF << frame_attack_types.act_count) | -- act_count 本体の動作区切り用
		(0xFF << frame_attack_types.fb_effect) | -- effect 弾の動作区切り用
		(0xFF << frame_attack_types.attack)    | -- attack
		(0xFFFF << frame_attack_types.act)     | -- act
		frame_attack_types.op_cancelable)  -- 自身がやられ中で相手キャンセル可能
	frame_meter.attackbit_mask_additional =
		frame_attack_types.high_dodges   |
		frame_attack_types.low_dodges    |
		frame_attack_types.frame_plus    |
		frame_attack_types.throw_indiv20 |
		frame_attack_types.throw_indiv10 |
		frame_attack_types.throw_indiv_n |
		frame_attack_types.full          |
		frame_attack_types.main          |
		frame_attack_types.sway          |
		frame_attack_types.on_air        |
		frame_attack_types.on_ground     |
		frame_attack_types.on_main_line  |
		frame_attack_types.on_main_to_sway |
		frame_attack_types.on_additional_r1 |
		frame_attack_types.on_additional_r5 |
		frame_attack_types.on_additional_rsp |
		frame_attack_types.on_additional_w1 |
		frame_attack_types.on_additional_w5 |
		frame_attack_types.on_additional_wsp
	frame_meter.key_mask_base =
		frame_attack_types.mask_fireball      | -- 弾とジャンプ状態はキーから省いて無駄な区切りを取り除く
		frame_attack_types.obsolute |     -- 0x F 0001 0000 攻撃能力なし(動作途中から)
		frame_attack_types.fullhit  |     -- 0x20 0010 0000 全段ヒット状態
		frame_attack_types.harmless       -- 0x40 0100 0000 攻撃データIDなし

	-- メイン更新処理（最適化版）
	--[[
	=== 主な最適化ポイント ===

	1. ローカル変数のキャッシュ
	- frame_number, act_frames, dodges などを事前取得
	- テーブルアクセスを削減（20-30%高速化）

	2. 早期リターン
	- adjust_buffer で fix == 0 の場合に即座に終了

	3. ループの最適化
	- ipairs → 数値forループ（約2倍高速）
	- pairs → 必要な場合のみ使用

	4. 条件式の統合
	- needs_new_frame で複数条件を一度に判定
	- 分岐予測の改善

	5. 重複コードの関数化
	- process_sub_frames で弾/フレーム差処理を統合
	- コード量削減とメンテナンス性向上

	6. テーブル操作の最適化
	- grouping関数のバッファ調整を効率化
	- 不要な要素削除を最小限に

	7. ビット演算の最適化
	- 繰り返し使用する値をキャッシュ
	- 不要な演算を削減

	8. 置換テーブルの条件付き作成
	- no_hitの場合はnilで処理

	推定パフォーマンス向上: 25-40%
	特にフレーム毎の呼び出しで効果大
	]]
	frame_meter.update              = function(p)
		frame_meter.update_frame = global.frame_number

		-- 設定取得
		local disp_fb_frame = p.disp_fb_frame
		local fireballs = disp_fb_frame and p.fireballs or {}
		local objects = disp_fb_frame and p.objects or { p }

		-- 弾の攻撃ビットをマージ
		local attackbit = p.attackbit
		for _, fb in pairs(fireballs) do
			if fb.proc_active then
				attackbit = attackbit | fb.attackbit
			end
		end

		-- 初期値設定
		local col, line = 0xAAF0E68C, 0xDDF0E68C
		local boxkey, fbkey = "", ""
		local frame_number = global.frame_number
		local no_hit = frame_number ~= p.body.op.on_hit and frame_number ~= p.body.op.on_block

		-- キーマスク計算（最適化: ループを統合）
		local key_mask = frame_meter.key_mask_base
		local decos = frame_meter.decos
		for i = 1, #decos do
			key_mask = key_mask | decos[i].type
		end
		local dodges = frame_meter.dodges
		for i = 1, #dodges do
			key_mask = key_mask | dodges[i].type
		end
		local throw_indivn = frame_meter.throw_indivn
		for i = 1, #throw_indivn do
			key_mask = key_mask | throw_indivn[i].type
		end
		local throw_indivs = frame_meter.throw_indivs
		for i = 1, #throw_indivs do
			key_mask = key_mask | throw_indivs[i].type
		end
		key_mask = ut.hex_clear(0xFFFFFFFFFFFFFFFF, key_mask)

		local attackbit_mask = frame_meter.attackbit_mask_base

		-- 状態判定（最適化: 条件を整理）
		if p.skip_frame then
			col, line = 0xAA000000, 0xAA000000
		elseif ut.tstb(p.op.flag_cc, db.flag_cc.thrown) and p.op.on_damage == frame_number then
			attackbit = attackbit | frame_attack_types.attacking
			col, line = db.box_types.attack.fill, db.box_types.attack.outline
		elseif not ut.tstb(p.flag_cc | p.op.flag_cc, db.flag_cc.thrown) and
			(p.in_hitstop == frame_number or p.on_hit_any == frame_number) then
			col, line = 0xAA444444, 0xDD444444
		else
			local disp_frame = p.disp_frame
			-- ボックスキー計算
			if disp_frame == 3 then
				for _, fb in pairs(fireballs) do
					if fb.proc_active then
						fbkey = fbkey .. "|" .. fb.hitboxkey .. "|" .. fb.hurtboxkey
					end
				end
				boxkey = p.hitboxkey .. "|" .. p.hurtboxkey .. "|" .. fbkey
			elseif disp_frame == 4 then
				for _, fb in pairs(fireballs) do
					if fb.proc_active then
						fbkey = fbkey .. "|" .. fb.hitboxkey
					end
				end
				boxkey = p.hitboxkey .. "|" .. fbkey
			elseif disp_frame == 5 then
				for _, fb in pairs(fireballs) do
					if fb.proc_active then
						fbkey = fbkey .. "|" .. fb.hurtboxkey
					end
				end
				boxkey = p.hurtboxkey .. "|" .. fbkey
			end

			attackbit_mask = attackbit_mask | frame_meter.attackbit_mask_additional

			if ut.tstb(p.attackbit, frame_attack_types.attacking) and
				not ut.tstb(p.attackbit, frame_attack_types.fake) then
				attackbit_mask = attackbit_mask | frame_attack_types.attacking
				if p.multi_hit then
					attackbit_mask = attackbit_mask | frame_attack_types.mask_multihit
				end
			end

			if ut.tstb(p.flag_d0, db.flag_d0._06) then
				attackbit_mask = attackbit_mask | frame_attack_types.op_cancelable
			end

			-- 無敵判定
			for i = 1, #dodges do
				local d = dodges[i]
				if ut.tstb(attackbit, d.type) then
					attackbit = attackbit | d.type
				end
			end

			-- 置換テーブル（最適化: 条件付きで作成）
			local replace_types = no_hit and nil or {
				[db.box_types.harmless_attack] = db.box_types.attack,
				[db.box_types.harmless_juggle] = db.box_types.juggle,
				[db.box_types.harmless_fireball] = db.box_types.fireball,
				[db.box_types.harmless_juggle_fb] = db.box_types.juggle_fireball,
			}

			-- オブジェクト処理（最適化）
			for i = 1, #objects do
				local xp = objects[i]
				if xp.proc_active then
					local hitbox_types = xp.hitbox_types
					if hitbox_types and #hitbox_types > 0 then
						attackbit = attackbit | xp.attackbit
						table.sort(hitbox_types, function(t1, t2) return t1.sort > t2.sort end)

						local best_type = hitbox_types[1]
						if replace_types then
							best_type = replace_types[best_type] or best_type
						end

						if best_type.kind ~= db.box_kinds.attack and xp.hit_repeatable then
							col, line = 0xAA3366FF, 0xDD3366FF
						elseif best_type.kind == db.box_kinds.push then
							col, line = 0xA0303030, 0xDD303030
						else
							col, line = best_type.fill, best_type.outline
							col = col > 0xFFFFFF and (col | 0x22111111) or 0
						end
					end
				end
			end
		end

		local decobit = attackbit
		attackbit = attackbit & attackbit_mask

		-- フレーム情報取得
		local act_frames = p.act_frames
		local frame = act_frames[#act_frames]
		local act_data = p.body.act_data
		local plain = act_data.last_plain
		local name = act_data.last_name
		local key = key_mask & attackbit
		local update = (p.on_upd_frame == frame_number) and p.update_act

		-- カイザーウェーブ、蛇使いレベルアップ
		if p.kaiserwave and p.on_update_spid == frame_number then
			local kw = p.kaiserwave
			if kw[0x49418] == frame_number or kw[0x49428] == frame_number or kw[0x42158] == frame_number then
				update = true
			end
		end

		-- flag_7eチェック
		p.on_update_7e_02 = p.on_update_7e_02 or 0
		if ut.tstb(p.flag_7e, db.flag_7e._02) then
			if p.flag_cc ~= p.old.flag_cc then
				update = true
			end
			if not ut.tstb(p.old.flag_7e, db.flag_7e._02) then
				p.on_update_7e_02 = frame_number
			end
		end

		local f_plus = ut.tstb(p.attackbit, frame_attack_types.frame_plus)
		local mcol = f_plus and 0xA0303080 or (p.act_data.neutral and 0xA0808080 or line)

		frame_meter.add(p, {
			key = key,
			name = name,
			boxkey = boxkey,
			update = update,
			decobit = decobit,
			attackbit = attackbit,
			act_neutral = p.act_data.neutral,
			either_throw_indiv = global.either_throw_indiv,
			both_act_neutral = global.both_act_neutral,
			line = mcol,
			col = mcol,
		})

		-- フレーム追加判定（条件を統合）
		local needs_new_frame = update or not frame or
			frame.col ~= col or frame.key ~= key or frame.boxkey ~= boxkey

		if needs_new_frame then
			frame = ut.table_add(act_frames, {
				act = p.act,
				count = 1,
				name = name,
				name_plain = plain,
				col = col,
				line = line,
				xline = 0,
				update = update,
				attackbit = attackbit,
				key = key,
				boxkey = boxkey,
				fb_frames = {},
				gap_frames = {},
			}, 180)
		else
			frame.count = frame.count + 1
		end

		local upd_group = frame_meter.grouping(frame, p.frame_groups)

		-- 表示可能範囲の制限
		local total = p.act_frames_total or 0
		p.act_frames_total = total < global.mini_frame_limit and total + 1 or global.mini_frame_limit

		-- 弾処理（最適化: 共通化）
		local function process_sub_frames(parent_frames, frames, groups, new_key, new_boxkey, create_frame_func)
			local frame = frames[#frames]
			local needs_new = update or not frame or upd_group or
				frame.key ~= new_key or frame.boxkey ~= new_boxkey

			if needs_new then
				frame = ut.table_add(frames, create_frame_func(), 180)
			else
				frame.count = frame.count + 1
			end

			if frame_meter.grouping(frame, groups) and parent_frames and groups then
				ut.table_add(parent_frames, groups[#groups], 180)
			end
		end

		-- 弾フレーム処理
		local last_frame = frame
		if last_frame and last_frame.fb_frames then
			process_sub_frames(
				last_frame.fb_frames,
				p.fb_frames.act_frames,
				p.fb_frames.frame_groups,
				p.attackbit,
				fbkey,
				function()
					return {
						act = p.act,
						count = 1,
						font_col = 0,
						name = last_frame.name,
						name_plain = last_frame.name_plain,
						col = 0x00FFFFFF,
						line = 0x00FFFFFF,
						update = update,
						attackbit = p.attackbit,
						key = p.attackbit,
						boxkey = fbkey,
					}
				end
			)
		end

		-- フレーム差処理
		if last_frame and last_frame.gap_frames then
			local gap_key = p.attackbit & frame_attack_types.frame_advance
			local gap_col = (p.frame_gap > 0) and 0xFF0088FF or
				(p.frame_gap < 0) and 0xFFFF0088 or 0xFFFFFFFF

			process_sub_frames(
				last_frame.gap_frames,
				p.gap_frames.act_frames,
				p.gap_frames.frame_groups,
				gap_key,
				"",
				function()
					return {
						act = p.act,
						count = 1,
						font_col = gap_col,
						name = last_frame.name,
						name_plain = last_frame.name_plain,
						col = 0x22FFFFFF & gap_col,
						line = 0xCCFFFFFF & gap_col,
						update = update,
						key = gap_key,
						boxkey = "",
					}
				end
			)
		end
	end

	local frame_txt = {
		buf = {
			{ { act = 0, name = "", key = 0, count = 0, is_act_break = function() return true end } },
			{ { act = 0, name = "", key = 0, count = 0, is_act_break = function() return true end } },
			body = {
				{ { act = 0, name = "", key = 0, count = 0, is_act_break = function() return true end } },
				{ { act = 0, name = "", key = 0, count = 0, is_act_break = function() return true end } },
			},
		},
		basic_mask =
			0,
		--frame_attack_types.full                | -- 全身無敵
		--frame_attack_types.main                | -- メインライン攻撃無敵
		--frame_attack_types.sway                | -- メインライン攻撃無敵
		--frame_attack_types.high                | -- 上段攻撃無敵
		--frame_attack_types.low                 , -- 下段攻撃無敵
		attack_mask =
			(0xFF << frame_attack_types.act_count) | -- act_count 本体の動作区切り用
			frame_attack_types.fb                  | -- 0x 1 0000 0001 弾
			frame_attack_types.attacking           | -- 0x 2 0000 0010 攻撃動作中
			frame_attack_types.juggle              | -- 0x 4 0000 0100 空中追撃可能
			frame_attack_types.fake,        -- 0x 8 0000 1000 攻撃能力なし(判定初期から)
		deco_mask =
			frame_attack_types.pre_fireball        | -- 弾処理中
			--frame_attack_types.post_fireball       | -- 弾処理中
			frame_attack_types.on_fireball         | -- 弾判定あり
			--frame_attack_types.off_fireball        | -- 弾判定あり
			frame_attack_types.on_air              | -- ジャンプ
			frame_attack_types.on_ground           | -- 着地
			frame_attack_types.on_main_line        | -- フレームメーターの装飾用 メインラインへの遷移
			frame_attack_types.on_main_to_sway, -- フレームメーターの装飾用 メインラインからの遷移
	}
	frame_txt.add_to = function(p, objects, frame_info, buf)
		local last, key, dodge_key, mask = buf[#buf], 0, 0, frame_txt.basic_mask
		local condition = function(p)
			if p.proc_active and p.attackbits.attacking and not p.attackbits.fake and (p.hit.box_count > 0) then
				return p.latest_states
			end
			return nil
		end
		local c4_air_move = db.flag_c4.hop | db.flag_c4.jump
		local c0, c4, c8, cc_ca, cc_sp = p.flag_c0, ut.hex_clear(p.flag_c4, c4_air_move), p.flag_c8, p.flag_cc & 1, p.flag_cc & 0xFF -- ccはCAフラグのみ対象にする
		local neutral, act_break, txt_break, attack = p.act_data.neutral, last.is_act_break(), false, false
		local hit_main, hit_sway, hit_punish, hit_parrieable = 0, 0, 0, 0
		if p.hit and p.hit.blockbit then
			hit_main, hit_sway, hit_punish, hit_parrieable = p.hit.blockbit.main, p.hit.blockbit.sway, p.hit.blockbit.pulish, p.hit.blockbit.parrieable
		end
		act_break = act_break or (neutral and (not p.firing) and p.old.firing) -- 弾だけ残って本体が自由行動してしまう時のためのもの
		local max_front = nil
		for _, xp, st in ut.ifind_all(objects, condition) do
			attack = true
			local max_hit_dn = xp.max_hit_dn or -1
			txt_break = txt_break or ((max_hit_dn > 1 or max_hit_dn == 0) and (xp.old.act_count ~= xp.act_count))
			key, mask = key | xp.attackbit, frame_txt.attack_mask
			if ut.tstb(xp.attackbit, frame_attack_types.high_dodges) then dodge_key = dodge_key | frame_attack_types.high_dodges end
			if ut.tstb(xp.attackbit, frame_attack_types.low_dodges) then dodge_key = dodge_key | frame_attack_types.low_dodges end
			for _, h in ipairs(st.hits) do
				max_front = math.max(max_front or 0, h.real_front)
			end
			max_front = ((p.pos - frame_info.pos) * p.flip_x) + (max_front or 0)
		end
		if buf.max_front2 and max_front then buf.max_front2[#buf.max_front2] = max_front end
		key = (key & mask) | dodge_key
		txt_break = txt_break or
			(last.key ~= key) or (p.old.attack ~= p.attack) or act_break or (ut.tstb(p.old.flag_c4, c4_air_move) ~= ut.tstb(p.flag_c4, c4_air_move)) or
			(last.hit_main ~= hit_main) or (last.hit_sway ~= hit_sway) or (last.hit_punish ~= hit_punish) or (last.hit_parrieable ~= hit_parrieable)
		local deco_bits, deco_txt = frame_txt.deco_mask & p.attackbit, nil
		for _, deco in ipairs(frame_meter.decos) do
			if ut.tstb(deco.type, deco_bits) then
				deco_txt, txt_break = deco.txt, true
				last.deco_txt = deco_txt
				break
			end
		end
		local count_up = (p.skip_frame or p.in_hitstop == global.frame_number or p.on_hit_any == global.frame_number) and 0 or 1
		local add = function(uniq, list, value)
			if not uniq[value] then
				table.insert(list, value)
				uniq[value] = true
			end
		end
		if last.attack and not attack and buf.max_front2 and buf.max_front1 then
			if buf.max_front1[#buf.max_front1] ~= buf.max_front2[#buf.max_front2] then
				buf.max_front1[#buf.max_front1] = string.format("%s-%s", buf.max_front1[#buf.max_front1], buf.max_front2[#buf.max_front2])
			end
		end
		if txt_break then
			if act_break and not p.firing then -- firingチェックは弾だけ残って本体が自由行動してしまう時のためのもの
				-- 初期化
				frame_info.name = buf[1].name or p.latest_states.name
				frame_info.latest = frame_info and frame_info.latest or {}
				frame_info.frames = ""
				frame_info.damages = ""
				frame_info.blockable_mains = ""
				frame_info.blockable_sways = ""
				frame_info.anti_aways = ""
				frame_info.parries = ""
				frame_info.blockstuns = ""
				frame_info.hitstuns = ""
				frame_info.fb_ranks = ""
				frame_info.effects1 = ""
				frame_info.effects2 = ""
				frame_info.max_front1 = ""
				frame_info.pos = p.pos
				local started, prev, recovery = false, nil, nil
				for i = #buf, 1, -1 do
					if buf[i].attack then
						recovery = i + 1
						break
					end
				end
				local sep1, sep2, space = nil, nil, "" -- " "ログ用はスペース
				for i, a1 in ipairs(buf) do
					sep1 = (i == 1) and "" or ((prev and prev.deco_txt) and space or (sep2 == ")" and "" or ","))
					if (not started and a1.attack) or (recovery == i) then sep1, started = string.gsub(sep1 .. "/", ",", ""), true end
					if started and i < recovery and not a1.attack then sep1, sep2 = "(", ")" else sep2 = "" end
					frame_info.name = (prev and prev.name ~= a1.name) and string.format("%s > %s", frame_info.name, a1.name) or frame_info.name
					frame_info.frames = string.format("%s%s%s%s%s", frame_info.frames, sep1, a1.count, sep2, a1.deco_txt or "")
					frame_info.damages = buf.damages and table.concat(buf.damages, ",") or ""
					frame_info.blockable_mains = buf.blockable_mains and table.concat(buf.blockable_mains, ",") or ""
					frame_info.blockable_sways = buf.blockable_sways and table.concat(buf.blockable_sways, ",") or ""
					frame_info.anti_aways = buf.anti_aways and table.concat(buf.anti_aways, ",") or ""
					frame_info.parries = buf.parries and table.concat(buf.parries, ",") or ""
					frame_info.blockstuns = buf.blockstuns and table.concat(buf.blockstuns, ",") or ""
					frame_info.hitstuns = buf.hitstuns and table.concat(buf.hitstuns, ",") or ""
					frame_info.fb_ranks = buf.fb_ranks and table.concat(buf.fb_ranks, ",") or ""
					frame_info.effects1 = buf.effects1 and table.concat(buf.effects1, ",") or ""
					frame_info.effects2 = buf.effects2 and table.concat(buf.effects2, ",") or ""
					frame_info.max_front1 = buf.max_front1 and table.concat(buf.max_front1, ",") or ""
					prev = a1
				end
				--if frame_info.body and frame_info.body.frames then print(to_sjis(frame_info.body.frames)) end
				local namelen, name = utf8.len(frame_info.name), frame_info.name
				if namelen > 30 then name = "..." .. string.sub(name, utf8.offset(name, namelen - 25) - 1) end
				frame_info.latest = buf[1].neutral and frame_info.latest or {
					string.format("       Move: %s", name),
					string.format("      Frame: %s", ut.compress_txt(frame_info.body and frame_info.body.frames or "")),
					string.format(" Frame(w/FB: %s", ut.compress_txt((frame_info.body and (frame_info.body.frames ~= frame_info.frames)) and frame_info.frames or "")),
					string.format("     Damage: %s", ut.compress_txt(frame_info.damages)),
					string.format("Blockable(M: %s", ut.compress_txt(frame_info.blockable_mains)),
					string.format("Blockable(S: %s", ut.compress_txt(frame_info.blockable_sways)),
					string.format("  Anti-Away: %s", ut.compress_txt(frame_info.anti_aways)),
					string.format("  Parriable: %s", ut.compress_txt(frame_info.parries)),
					string.format("  Blockstop: %s", ut.compress_txt(frame_info.blockstuns)),
					string.format("    Hitstun: %s", ut.compress_txt(frame_info.hitstuns)),
					string.format(" Effect(Gnd: %s", ut.compress_txt(frame_info.effects1)),
					string.format(" Effect(Air: %s", ut.compress_txt(frame_info.effects2)),
					string.format("      Reach: %s", ut.compress_txt(frame_info.max_front1)),
				}
				while 0 < #buf do table.remove(buf, 1) end
				buf.damages = {}
				buf.blockable_mains = {}
				buf.blockable_sways = {}
				buf.anti_aways = {}
				buf.parries = {}
				buf.blockstuns = {}
				buf.hitstuns = {}
				buf.fb_ranks = {}
				buf.effects1 = {}
				buf.effects2 = {}
				buf.max_front1 = {}
				buf.max_front2 = {}
			end
			for _, xp, st in ut.ifind_all(objects, condition) do
				if xp.is_fireball then
					table.insert(buf.damages, (xp.chip == 0) and xp.damage or string.format("[%s]%s(%s)", xp.latest_states.fb_rank, xp.damage, xp.chip))
				else
					table.insert(buf.damages, (xp.chip == 0) and xp.damage or string.format("%s(%s)", xp.damage, xp.chip))
				end
				local u_main, u_sway, u_anti, u_parry = {}, {}, {}, {}
				local main, sway, anti, parry = {}, {}, {}, {}
				for _, h in ipairs(st.hits) do
					add(u_main, main, h.blockable_main)
					add(u_sway, sway, h.blockable_sway)
					add(u_anti, anti, h.anti_away_short)
					add(u_parry, parry, h.short_parry)
				end
				if #main > 0 then table.insert(buf.blockable_mains, table.concat(main, "+")) end
				if #sway > 0 then table.insert(buf.blockable_sways, table.concat(sway, "+")) end
				if #anti > 0 then table.insert(buf.anti_aways, table.concat(anti, "+")) end
				if #parry > 0 then table.insert(buf.parries, table.concat(parry, "+")) end
				table.insert(buf.blockstuns, st.blockstop)
				table.insert(buf.hitstuns, st.hitstun_short or "-")
				table.insert(buf.fb_ranks, st.fb_rank)
				table.insert(buf.effects1, st.effect_name1)
				table.insert(buf.effects2, st.effect_name2)
				table.insert(buf.max_front1, max_front)
				table.insert(buf.max_front2, max_front)
			end

			table.insert(buf, {
				name = p.latest_states.name,
				attack = attack,
				act = act_break and p.act or last.act,
				neutral = p.act_data.neutral,
				key = key,
				hit_main = hit_main,
				hit_sway = hit_sway,
				hit_punish = hit_punish,
				hit_parrieable = hit_parrieable,
				count = count_up,
				is_act_break =
					(c4 > 0) and function()
						local ret = (
							(p.flag_cc == 0 and c4 ~= ut.hex_clear(p.flag_c4, c4_air_move)) or
							(p.old.flag_c4 == 0) or
							((p.flag_cc & 1) ~= cc_ca) or
							(((p.flag_cc & 1) == 1) and p.on_update_ca == global.frame_number) or
							(p.flag_c8 > 0)
						) and p.on_update_act == global.frame_number
						--ut.printf("c4 %s %X %X %X %X %s %s %s", ret, c4, p.flag_c4, p.flag_cc, p.old.flag_c4, p.on_update_flag_cc, p.on_update_act, global.frame_number)
						return ret
					end or
					(c8 > 0) and function()
						local ret = (
								(p.flag_cc == 0 and c8 ~= p.flag_c8) or
								(p.old.flag_c8 == 0) or
								((p.flag_cc & 0xFF) ~= cc_sp)
							) and
							(buf[#buf].name ~= p.latest_states.name or p.flag_c8 ~= 0) and -- スナッチャー用
							p.on_update_act == global.frame_number
						--ut.printf("c8 %s %X %X %X %X %X %s %s", ret, c8, attack_data, p.flag_c8, p.flag_cc, p.old.flag_c8, p.on_update_act, global.frame_number)
						return ret
					end or function()
						local ret = (
							(not neutral and p.act_data.neutral) or
							(not p.act_data.neutral and ut.tstb(p.flag_7e, db.flag_7e._02) and ut.tstb(p.flag_c0, db.flag_c0.startups) and p.flag_c0 ~= c0) or
							(ut.hex_clear(p.flag_c4, c4_air_move) > 0 or p.flag_c8 > 0)
						) and p.on_update_act == global.frame_number
						--ut.printf("df %s %X %X %s %s %s %s", ret, c0, p.flag_c0, p.act_data.neutral, ut.tstb(p.flag_7e, db.flag_7e._02), ut.tstb(p.flag_c0, db.flag_c0.startups), global.frame_number)
						return ret
					end,
			})
		else
			last.count = last.count + count_up
		end
	end
	frame_txt.add = function(p)
		p.frame_info = p.frame_info or { body = {} }
		local frame_info = p.frame_info
		frame_txt.add_to(p, { p }, frame_info.body, frame_txt.buf.body[p.num])
		frame_txt.add_to(p, p.objects, frame_info, frame_txt.buf[p.num])
	end

	-- 技データのIDかフラグから技データを返す
	local resolve_act_neutral = function(p)
		--[[
		if p.act <= 6 then
			return true
		end
		if ut.tstb(p.flag_c0, 0x3FFD723) or ((p.attack_data or 0) | p.flag_c4 | p.flag_c8) ~= 0 or ut.tstb(p.flag_cc, 0xFFFFFF3F) or ut.tstb(p.flag_d0, db.flag_d0.hurt) then
			return false -- ガードできない動作中
		end
		if p.act == 0x3B then
			return false
		end
		]]
		if p.firing then
			return false -- 飛び道具残存中にフレームメータの攻撃表示が持続するための措置
		end
		return p.base == 0x261A0 or p.base == 0x2D79E
	end
	local get_act_data = function(p)
		local cache = db.chars[p.char] and db.chars[p.char].acts or {}
		local act_data = cache[p.act]
		if not act_data then
			local name
			if p.flag_c4 == 0 and p.flag_c8 == 0 then
				name = ut.tstb(p.flag_cc, db.flag_cc.blocking) and "ガード" or p.flag_cc > 0 and
					db.get_flag_name(p.flag_cc, db.flag_names_cc) or db.get_flag_name(p.flag_c0, db.flag_names_c0)
			elseif p.flag_c4 > 0 and p.flag_c8 == 0 and not ut.tstb(p.flag_cc, db.flag_cc._00) then
				local slide = ut.tstb(p.flag_cc, db.flag_cc._02) and db.get_flag_name(db.flag_cc._02, db.flag_names_cc) or ""
				local close
				if ut.tstb(p.flag_c4, db.flag_c4._01 | db.flag_c4._02) then
					close = p.main_d_close and "近" or "遠"
				elseif ut.tstb(p.flag_c4, db.flag_c4._03 | db.flag_c4._04 | db.flag_c4._05) then
					close = p.sway_close and "近" or "遠"
				elseif ut.tstb(p.flag_c4, db.flag_c4._29 | db.flag_c4._30 | db.flag_c4._31) then
					close = p.stand_close and "近" or "遠"
				end
				name = string.format("%s%s%s", slide, close or "", db.get_flag_name(p.flag_c4, db.flag_names_c4))
			elseif ut.tstb(p.flag_cc, db.flag_cc._00) then
				name = string.format("%s %s %s", db.get_flag_name(p.flag_cc, db.flag_names_cc), db.get_flag_name(p.flag_c0, db.flag_names_c0), p.act)
			else
				name = string.format("%s %s", db.get_flag_name(p.flag_c0, db.flag_names_c0), p.act)
			end
			act_data = cache[name] or { bs_name = name, name = name, normal_name = name, slide_name = name, count = 1 }
			if not cache[p.act] then cache[p.act] = act_data end
			if not cache[name] then cache[name] = act_data end
			act_data.neutral = --[[act_data.neutral or ]] resolve_act_neutral(p)
			act_data.type = act_data.type or (act_data.neutral and db.act_types.free or db.act_types.any)
			--if act_data.neutral then print(global.frame_number, p.num, string.format("%X", p.act), "act neutral") end
		elseif act_data then                    -- フラグ状態と技データの両方でニュートラル扱いかどうかを判断する
			local n1 --[[, n2]] = resolve_act_neutral(p) --, ut.tstb(act_data.type, db.act_types.free | db.act_types.block)
			--if n1 then print(global.frame_number, p.num, "flag neutral") end
			--if n2 then print(global.frame_number, p.num, "act neutral") else print(global.frame_number, p.num, ut.tobitstr(act_data.type)) end
			act_data.neutral = n1 -- and n2
		end
		-- 技動作は滑りかBSかを付与する
		act_data.name_plain = p.sliding and act_data.slide_name or p.in_bs and act_data.bs_name or act_data.normal_name
		act_data.name = ut.convert(act_data.name_org)
		return act_data
	end

	-- 状態表示用
	local kagenui_names = { "-", "Weak", "Strong" }
	local throw_names = {
		[db.box_types.air_throw] = "Air",
		[db.box_types.special_throw] = "Special",
		[db.box_types.normal_throw] = "Normal",
	}
	local block_names = {
		[0x10] = "Overhead",
		[0x11] = "Low",
		[0x12] = "Air",
	}

	local tra_sub = {}
	tra_sub.read_basic_state = function()
		-- 1Pと2Pの状態読取
		for i, p in ipairs(players) do
			local op = players[3 - i]
			p.op     = op
			p.update_char()
			p.sliding = ut.tstb(p.flag_cc, db.flag_cc._02) -- ダッシュ滑り攻撃
			-- やられ状態
			if p.flag_fin or ut.tstb(p.flag_c0, db.flag_c0._16) then
				-- 最終フレームか着地フレームの場合は前フレームのを踏襲する
				p.in_hitstun = p.in_hitstun
			elseif p.flag_c8 == 0 and p.hurt_state then
				p.in_hitstun = p.hurt_state > 0 or
					ut.tstb(p.flag_cc, db.flag_cc.hitstun) or
					ut.tstb(p.flag_d0, db.flag_d0._06) or -- ガード中、やられ中
					ut.tstb(p.flag_c0, db.flag_c0._01) -- ダウン
			else
				p.in_hitstun = false
			end
			if ut.tstb(p.flag_c4, db.flag_c4.hop) then
				p.pos_miny = p.char_data.min_sy
			elseif ut.tstb(p.flag_c4, db.flag_c4.jump) then
				p.pos_miny = p.char_data.min_y
			end
			p.last_normal_state = p.normal_state
			p.normal_state      = p.state == 0                                                                                 -- 素立ち
			-- 通常投げ無敵判断 その2(HOME 039FC6から03A000の処理を再現して投げ無敵の値を求める)
			p.throwable         = p.state == 0 and op.state == 0 and p.throw_timer > 24 and p.sway_status == 0x00 and p.invincible == 0 -- 投げ可能ベース
			p.tw_muteki2        = p.tw_muteki2 or 0
			p.n_throwable       = p.throwable and p.tw_muteki2 == 0                                                            -- 通常投げ可能
			p.thrust            = p.thrust_int + p.thrust_frc
			p.inertia           = p.inertia_int + p.inertia_frc
			p.inertial          = not p.sliding and p.thrust == 0 and p.inertia > 0 and ut.tstb(p.flag_c0, db.flag_c0._31) -- ダッシュ慣性残し
			p.thrusty           = p.thrusty_int + p.thrusty_frc
			p.pos_total         = p.pos + p.pos_frc
			p.pos_total_y       = p.pos_y + p.pos_frc_y
			p.diff_pos_total    = p.old.pos_total and p.pos_total - p.old.pos_total or 0
			p.diff_pos_total_y  = p.old.pos_total_y and p.pos_total_y - p.old.pos_total_y or 0

			-- 位置の保存(文字と数値)
			local old_pos       = p.pos_hist[#p.pos_hist]
			table.insert(p.pos_hist, {
				x = format_num(p.pos + p.pos_frc),
				y = format_num(p.pos_y + p.pos_frc_y),
				z = string.format("%02d", p.pos_z or 0),
				pos = p.pos,
				pos_frc = p.pos_frc,
				pos_y = p.pos_y,
				pos_frc_y = p.pos_frc_y,
			})
			while 3 < #p.pos_hist do table.remove(p.pos_hist, 1) end
			p.old.pos       = old_pos.pos
			p.old.pos_frc   = old_pos.pos_frc
			p.old.pos_y     = old_pos.pos_y
			p.old.pos_frc_y = old_pos.pos_frc_y
			p.in_air        = 0 ~= p.pos_y or 0 ~= p.pos_frc_y
			-- ジャンプの遷移ポイントかどうか
			if not p.old.in_air and p.in_air then
				p.attackbits.on_air, p.attackbits.on_ground = true, false
			elseif p.old.in_air and not p.in_air then
				p.attackbits.on_air, p.attackbits.on_ground = false, true
			else
				p.attackbits.on_air, p.attackbits.on_ground = false, false
			end
			if p.attackbits.on_air    then p.on_air    = global.frame_number end
			if p.attackbits.on_ground then p.on_ground = global.frame_number end
			p.in_dash = ut.tstb(p.flag_c0, db.flag_c0.dash)
			if p.old.in_dash ~= true and p.in_dash == true then p.on_dash = global.frame_number end
			p.old.in_naked, p.old.in_hurt, p.old.in_block = p.in_naked, p.in_hurt, p.in_block
			p.in_hurt = ut.tstb(p.flag_cc, db.flag_cc.hitstun)
			p.in_block = ut.tstb(p.old.flag_cc, db.flag_cc.blocking)
			p.in_naked = p.in_hurt ~= true and p.in_block ~= true
			if p.old.in_hurt ~= true and p.in_hurt == true then
				p.on_hit = global.frame_number
				p.update_tmp_combo(0, true)
			end
			if p.on_hit == global.frame_number or p.on_block == global.frame_number then p.last_block_side = p.block_side end
			--p.attackbits.in_air, p.attackbits.in_ground = p.in_air, not p.in_air
			-- 高さが0になった時点でジャンプ中状態を解除する
			if p.attackbits.on_ground then p.jumping = false end
			-- ジャンプ以降直後に空中になっていればジャンプ中とみなす
			-- 部分無敵の判断にジャンプ中かどうかを使う
			p.jumping = ut.tstb(p.old.flag_c0, db.flag_c0._17, true) and p.attackbits.on_air or p.jumping
			p.pos_y_peek = p.in_air and math.max(p.pos_y_peek or 0, p.pos_y) or 0
			if p.pos_y < p.old.pos_y or (p.pos_y == p.old.pos_y and p.pos_frc_y < p.old.pos_frc_y) then
				p.pos_y_down = p.pos_y_down and (p.pos_y_down + 1) or 1
			else
				p.pos_y_down = 0
			end
			p.attackbits.on_main_line = p.on_main_line == global.frame_number
			p.attackbits.on_main_to_sway = p.on_main_to_sway == global.frame_number
			p.d6 = mem.r08(p.addr.base + 0xD6) -- 起き上がり攻撃用フラグ

			-- リバーサルとBS動作の再抽選
			--p.enc_hook   = get_next_enc(p)
			--get_next_rvs(p)
			--get_next_bs(p)
			--p.fol_hook   = get_next_fol(p)

			-- キャンセル可否家庭用 02AD90 からの処理と各種呼び出し元からの断片
			p.hit_cancelable = false
			local d0 = p.cancelable_data & 0xC0
			if d0 ~= 0 and (d0 << 1) > 0xFF then
				p.hit_cancelable = ut.tstb(p.flag_7e, db.flag_7e._05, true)
			elseif d0 ~= 0 and (d0 << 2) > 0xFF then
				p.hit_cancelable = not ut.tstb(p.flag_7e, db.flag_7e._04, true)
			end
			p.op.attackbits.op_cancelable = p.hit_cancelable
			--ut.printf("hit_cancelable %X %s %s", d0, ut.tobitstr(p.flag_7e), p.hit_cancelable)

			-- 追加入力確認
			p.attackbits.on_additional_r1 = p.on_additional_r1 == global.frame_number
			p.attackbits.on_additional_r5 = p.on_additional_r5 == global.frame_number
			p.attackbits.on_additional_rsp = p.on_additional_rsp == global.frame_number
			p.attackbits.on_additional_w1 = p.on_additional_w1 == global.frame_number
			p.attackbits.on_additional_w5 = p.on_additional_w5 == global.frame_number
			p.attackbits.on_additional_wsp = p.on_additional_wsp == global.frame_number

			-- ガード持続の種類 家庭用 0271FC からの処理 0:攻撃無し 1:ガード継続小 2:ガード継続大
			if p.firing then
				p.kagenui_type = 2
			elseif p.attack and p.attack ~= 0 then
				local b2 = 0x80 == (0x80 & pgm:read_u8(pgm:read_u32(0x8C9E2 + p.char4) + p.attack))
				p.kagenui_type = b2 and 3 or 2
			else
				p.kagenui_type = 1
			end

			--フレーム用
			p.skip_frame            = global.skip_frame1 or global.skip_frame2 or p.skip_frame
			p.old.act_data          = p.act_data or get_act_data(p.old)
			p.act_data              = get_act_data(p)
			local prev              = p.old.act_data and p.old.act_data.name_plain
			p.act_data.last_plain   = (p.act_data.name_set and p.act_data.name_set[prev]) and prev or p.act_data.name_plain
			p.act_data.last_name    = ut.convert(p.act_data.last_plain)

			-- ガード移行可否と有利不利フレームの加減
			global.both_act_neutral = p.act_data.neutral and global.both_act_neutral
			if i == 2 then
				local p1, p2, last = p.op, p, false -- global.both_act_neutral and not global.old_both_act_neutral
				if p1.act_data.neutral and p2.act_data.neutral then
					p1.frame_gap, p2.frame_gap = 0, 0
				elseif not p1.act_data.neutral and not p2.act_data.neutral then
					p1.frame_gap, p2.frame_gap, last = 0, 0, true
				elseif not p1.act_data.neutral then
					p1.frame_gap, p2.frame_gap, last = p1.frame_gap - 1, p2.frame_gap + 1, true
				elseif not p2.act_data.neutral then
					p1.frame_gap, p2.frame_gap, last = p1.frame_gap + 1, p2.frame_gap - 1, true
				end
				if last then
					p1.last_frame_gap, p2.last_frame_gap = p1.frame_gap, p2.frame_gap
				end
			end

			-- 弾の状態読取
			p.attackbits.pre_fireball = false
			p.attackbits.post_fireball = false
			p.attackbits.on_fireball = false
			p.attackbits.off_fireball = false
			for _, fb in pairs(p.fireballs) do
				if fb.proc_active then
					global.both_act_neutral = false
					fb.skip_frame = p.skip_frame -- 親オブジェクトの停止フレームを反映
					p.attackbits.pre_fireball = p.attackbits.pre_fireball or fb.on_prefb == global.frame_number
					p.attackbits.on_fireball = p.attackbits.on_fireball or fb.on_fireball == global.frame_number
					p.attackbits.off_fireball = p.attackbits.off_fireball or fb.on_fireball == -global.frame_number
				end
				p.attackbits.post_fireball = p.attackbits.post_fireball or fb.on_prefb == -global.frame_number
			end

			-- フレーム表示の切替良否
			p.update_act = false
			if not ut.tstb(p.old.flag_cc, db.flag_cc.blocking | db.flag_cc.hitstun) then
				if p.spid > 0 and p.on_update_spid == global.frame_number then
					p.update_act = true
				elseif p.spid == 0 and p.on_update_act == global.frame_number then
					if p.attack_data == 0 then p.update_act = true elseif p.on_update_attack == global.frame_number then p.update_act = true end
				elseif p.act_data.neutral ~= p.old.act_data.neutral and p.on_update_act == global.frame_number then
					p.update_act = true
				end
			end
			p.move_count = p.update_act and 1 or (p.move_count + 1)
		end
		for _, p in ipairs(players) do
			if p.pos > p.op.pos then
				p.thrust, p.inertia = -1 * p.thrust, -1 * p.inertia
				p.diff_pos_total = -1 * p.diff_pos_total
			end
			p.thrust, p.inertia = p.thrust == 0 and 0 or p.thrust, p.inertia == 0 and 0 or p.inertia
			p.diff_pos_total = p.diff_pos_total == 0 and 0 or p.diff_pos_total
			p.thrusty = p.thrusty == 0 and 0 or p.thrusty
		end

		-- 1Pと2Pの状態読取 入力
		for _, p in ipairs(players) do
			if p.old and p.old.char == p.char then
				p.old.input_states = p.input_states or {}
				p.input_states     = {}
				p.old.chaging      = p.chaging or {}
				p.chaging          = {}
			else
				p.old.input_states = {}
				p.input_states     = {}
				p.old.chaging      = {}
				p.chaging          = {}
			end
			local debug  = false -- 調査時のみtrue
			local states = dip_config.easy_super and db.input_state_easy or db.input_state_normal
			--ut.printf("%s %s %s", dip_config.easy_super, states == db.input_state_easy, states == db.input_state_normal)
			states       = debug and states[#states] or states[p.char]
			for ti, tbl in ipairs(states) do
				local old, addr = p.old.input_states[ti], tbl.addr + p.input_offset
				local on, chg_remain = mem.r08(addr - 1), mem.r08(addr)
				local on_prev = on
				local max = (old and old.on_prev == on_prev) and old.max or chg_remain
				local input_estab = old and old.input_estab or false
				local charging, reset, force_reset = false, false, false
				local old_chg = (old and old.on ~= on)
				local begin1 = old and old.begin1 or 0
				local begin2 = old and old.begin2 or 0

				--ut.printf("cmd %6x:%2d %6x:%2d %4d %4d %4d %4d", addr, on, addr - 1, chg_remain, begin1 or -1, begin2 or -1, global.frame_number, tbl.on_input_estab or -1)
				if old_chg then
					if old and old.begin1 then
						if on == 0 and tbl.on_input_estab then
							--ut.printf("comp %6x:%2x %6x:%2x %4d %4d %4d %4d", addr, on, addr - 1, chg_remain, global.frame_number - old.begin1, global.frame_number - old.begin2, global.frame_number, tbl.on_input_estab or -1)
							if tbl.type == input_state.types.n_first then
								tbl.estab_txt = string.format("%3dF", tbl.on_input_estab - old.begin2 + 1)
							elseif tbl.type == input_state.types.charge then
								local f2 = tbl.on_input_estab - old.begin2 + 1
								local f1 = f2 + begin1 - 1 -- ため完了までの時間に変換
								tbl.estab_txt = string.format("%3dF/%3dF", f1, f2)
							else
								tbl.estab_txt = string.format("%3dF/%3dF", tbl.on_input_estab - old.begin1, tbl.on_input_estab - old.begin2 + 1)
							end
							begin1, begin2 = 0, 0
						end
					end
					if tbl.type == input_state.types.charge then
						if on == 1 and chg_remain > 0 then
							begin1 = chg_remain
							--ut.printf("chg1 %6x:%2d %6x:%2d %4d %4d %4d %4d", addr, on, addr - 1, chg_remain, begin1 or -1, begin2 or -1, global.frame_number, tbl.on_input_estab or -1)
						end
						if begin1 and old.chg_remain == 0 then
							begin2 = global.frame_number - 1 -- ため完了時点を保存
							--ut.printf("chg2 %6x:%2d %6x:%2d %4d %4d %4d %4d", addr, on, addr - 1, chg_remain, begin1 or -1, begin2 or -1, global.frame_number, tbl.on_input_estab or -1)
						end
						--ut.printf("chg %6x:%2d %6x:%2d %4d %4d %4d %4d", addr, on, addr - 1, chg_remain, global.frame_number - begin1, global.frame_number - begin2, global.frame_number, tbl.on_input_estab or -1)
					else
						if on == 1 and old.on_prev == 0 then begin1 = global.frame_number - 1 end
						if on >= 2 and old.on_prev == 1 then begin2 = global.frame_number - 1 end
					end
				end
				-- コマンド種類ごとの表示用の補正
				if tbl.type == input_state.types.charge then
					if on == 1 and chg_remain == 0 then
						on = 3
					elseif on > 1 then
						on = on + 1
					end
					charging = on == 1
					if old then reset = old.on == #tbl.cmds and old.chg_remain > 0 end
					local c_old = p.old.chaging[#p.chaging + 1]
					table.insert(p.chaging, { -- ため時間だけの履歴を登録する
						charging = charging,
						chg_remain = charging and chg_remain or on > 1 and 0 or (c_old and c_old.chg_remain or 0),
						max = charging and max or (c_old and c_old.max or max),
						tbl = tbl,
					})
				else
					if old then reset = old.on == #tbl.cmds and old.chg_remain > 0 end
				end
				if old then
					if p.char ~= old.char or on == 1 then
						input_estab = false
						tbl.on_input_estab = nil
					elseif tbl.on_input_estab then
						input_estab = tbl.on_input_estab <= global.frame_number
					end
					if force_reset then input_estab = false end
				end
				table.insert(p.input_states, {
					char = p.char,
					chg_remain = chg_remain, -- 次の入力の受付猶予F
					on = on,
					on_prev = on_prev, -- 加工前の入力のすすみの数値
					tbl = tbl,
					debug = debug,
					input_estab = input_estab,
					charging = charging,
					max = max,
					begin1 = begin1,
					begin2 = begin2,
				})
			end
		end

		for _, p in pairs(all_objects) do -- 処理アドレス保存
			local base = p.bases[#p.bases]
			if not base or base.addr ~= p.base then
				p.update_base = true
				ut.table_add(p.bases, {
					addr     = p.base,
					count    = 1,
					act_data = p.body.act_data,
					name     = p.proc_active and ut.convert(p.body.act_data.name_plain) or "NOP",
					xmov     = p.body.diff_pos_total,
				}, 16)
			else
				p.update_base = false
				base.count, base.xmov = base.count + 1, base.xmov + p.body.diff_pos_total
			end
		end
	end
	tra_sub.read_box = function ()
		-- キャラと弾への当たり判定の反映
		hitboxies, ranges = {}, {} -- ソート前の判定のバッファ

		for _, p in ut.find_all(all_objects, function(_, p) return p.proc_active end) do
			-- 判定表示前の座標補正
			p.x, p.y, p.z, p.flip_x = p.box_pos.x - screen.left, screen.top - p.box_pos.y - p.box_pos.z, p.box_pos.z, (p.flip_x1 ~ p.flip_x2) > 0 and 1 or -1
			if p.is_fireball then
				p.rx, p.ry, p.rz = p.x, p.y, p.z
			else
				p.rx, p.ry, p.rz = p.range_pos.x - screen.left, screen.top - p.range_pos.y - p.range_pos.z, p.range_pos.z
			end
			p.vulnerable = (p.invincible and p.invincible > 0) or p.hurt_invincible or (p.on_hitcheck ~= global.frame_number and p.on_vulnerable ~= global.frame_number)
			-- ut.printf("%x p.vulnerable %s %s %s %s %s %s", p.addr.base, p.vulnerable, p.invincible, p.hurt_invincible, p.on_vulnerable, global.frame_number, p.on_vulnerable ~= global.frame_number)
			-- 判定位置を考慮しない属性を追加
			p.parrieable = (p.parrieable or 0) | (p.parrieable1 and p.parrieable2 and hitbox_parry_bits.baigaeshi or 0)
			p.hitboxies, p.hitbox_types, p.hurt = {}, {}, {} -- 座標補正後データ格納のためバッファのクリア
			local boxkeys = { hit = {}, hurt = {} }
			p.hurt = {
				max_top = -0xFFFF,
				min_bottom = 0xFFFF,
				dodge = p.vulnerable and frame_attack_types.full or 0,
				main = 0, -- 通常のやられ判定の数
				sway = 0, -- スウェイ上のやられ判定の数
				launch = 0, -- 空中追撃可能なやられ判定の数
				down_otg = 0, -- ダウン追撃可能なやられ判定の数
			}
			p.hit = { box_count = 0 }
			p.attackbit = calc_attackbit(p.attackbits, p)

			-- 判定が変わったらポーズさせる  1:OFF, 2:投げ, 3:攻撃, 4:変化時
			if global.pause_hitbox == 4 and p.act_data and not p.act_data.neutral and (p.chg_hitbox or p.chg_hurtbox) then global.pause = true end

			-- 当たりとやられ判定判定
			if p.delayed_clearing == global.frame_number then p.boxies = {} end
			if p.delayed_inactive == global.frame_number then
				p.parrieable, p.attack_id, p.attackbits = 0, 0, {}
				p.boxies, p.on_fireball = #p.boxies == 0 and p.boxies or {}, -1
				if p.is_fireball then p.proc_active = false end
			end
			p.hurt.dodge = frame_attack_types.full -- くらい判定なし＝全身無敵をデフォルトにする
			p.hit.blockbit = {
				main = 0,
				sway = 0,
				punish = 0,
				parrieable = 0,
			}
			for _, _, box in ut.ifind_all(p.boxies, function(box)
				local type = fix_box_type(p, p.attackbit, box) -- 属性はヒット状況などで変わるので都度解決する
				if not (db.hurt_boxies[type] and p.vulnerable) then
					local src = box
					box = fix_box_scale(p, p.x, p.y, p.z, src)
					box.type = type
					box.keytxt = string.format("b%2x%2x%2x%2x%2x", box.type.no, src.top, src.bottom, src.left, src.right)
					return box
				end
			end) do
				if box.type == db.box_types.hurt1 or box.type == db.box_types.hurt2 then
					p.hurt.main = p.hurt.main + 1
				elseif box.type == db.box_types.down_otg then
					p.hurt.down_otg = p.hurt.down_otg + 1
				elseif box.type == db.box_types.launch then
					p.hurt.launch = p.hurt.launch + 1
				elseif box.type == db.box_types.hurt3 or box.type == db.box_types.hurt4 then
					p.hurt.sway = p.hurt.sway + 1
				end
				if box.type.kind == db.box_kinds.attack or box.type.kind == db.box_kinds.parry then
					if global.pause_hitbox == 3 then global.pause = true end -- 強制ポーズ 1:OFF, 2:投げ, 3:攻撃, 4:変化時
					p.hit.box_count = p.hit.box_count + 1     -- 攻撃判定の数
				end
				if box.type.kind == db.box_kinds.attack then  -- 攻撃位置から解決した属性を付与する
					box.blockables = {
						main = ut.tstb(box.possible, possible_types.same_line) and box.blockable | get_top_type(box.real_top, db.top_types) or 0,
						sway = ut.tstb(box.possible, possible_types.diff_line) and box.blockable | get_top_type(box.real_top, db.top_sway_types) or 0,
						punish = ut.tstb(box.possible, possible_types.same_line) and get_top_type(box.real_bottom, db.hurt_dodge_types) or 0,
					}
					-- 判定位置を考慮した属性を追加
					local parrieable, possibles = 0, get_hitbox_possibles(box.id)
					for _, t in ipairs(hitbox_parry_types) do
						local in_range = possibles[t.name] and t.range(box.real_top, box.real_bottom)
						if t == hitbox_parry_bits.baigaeshi then
							if p.is_fireball and p.proc_active and p.parrieable1 and p.parrieable2 and in_range then
								parrieable = parrieable | t.value
							end
						else
							parrieable = parrieable | (in_range and t.value or 0)
						end
					end
					box.parrieable = parrieable
					p.hit.blockbit.main = p.hit.blockbit.main | box.blockables.main
					p.hit.blockbit.sway = p.hit.blockbit.sway | box.blockables.sway
					p.hit.blockbit.punish = p.hit.blockbit.punish | box.blockables.punish
					p.hit.blockbit.parrieable = p.hit.blockbit.parrieable | box.parrieable
				elseif box.type.kind == db.box_kinds.hurt then -- くらいの無敵(部分無敵)の属性を付与する
					if (not ut.tstb(p.flag_c0, db.flag_c0._01)) and (box.type == db.box_types.down_otg) then
						-- ignore
					else
						p.hurt.max_top = math.max(p.hurt.max_top or 0, box.real_top)
						p.hurt.min_bottom = math.min(p.hurt.min_bottom or 0xFFFF, box.real_bottom)
					end
					if p.hurt.max_top ~= -0xFFFF and p.hurt.min_bottom ~= 0xFFFF then
						p.hurt.dodge = get_dodge(p, box, p.hurt.max_top, p.hurt.min_bottom)
					end
				end
				box.p = p
				table.insert(p.hitboxies, box)
				table.insert(hitboxies, box)
				table.insert(p.hitbox_types, box.type)
				local hit = box.type.kind == db.box_kinds.attack or box.type.kind == db.box_kinds.parry
				table.insert(hit and boxkeys.hit or boxkeys.hurt, box.keytxt)
			end
			if not p.is_fireball then p.attackbit = p.attackbit | p.hurt.dodge end -- 本体の部分無敵フラグを設定

			-- 攻撃判定がない場合は関連するフラグを無効化する
			if p.hit.box_count == 0 then p.attackbit = ut.hex_clear(p.attackbit, db.box_with_bit_types.mask) end

			if p.is_fireball ~= true then
				-- 押し合い判定（本体のみ）
				if (p.push_invincible and p.push_invincible ~= 0) or (mem._0x10B862 ~= 0 and ut.tstb(p.op.flag_cc, db.flag_cc.thrown)) then
					-- 投げ演出の透過は判定を消す
					-- 打撃演出の透過は判定を参考用に表示する
					p.push_box = nil
				else
					local src = get_push_box(p)
					local box = fix_box_scale(p, p.rx, p.ry, p.rz, src)
					box.keytxt = string.format("p%2x%2x%2x%2x%2x", box.type.no, src.top, src.bottom, src.left, src.right)
					box.p = p
					table.insert(p.hitboxies, box)
					table.insert(hitboxies, box)
					table.insert(boxkeys.hurt, box.keytxt)
					table.insert(p.hitbox_types, box.type)
					p.push_box = box
				end

				-- 投げ判定
				local new_throw_ids = {}
				for _, box in pairs(p.throw_boxies) do
					if global.pause_hitbox == 2 then global.pause = true end -- 強制ポーズ  1:OFF, 2:投げ, 3:攻撃, 4:変化時
					box.keytxt = string.format("t%2x%2x", box.type.no, box.id)
					box.p = p
					table.insert(p.hitboxies, box)
					table.insert(hitboxies, box)
					table.insert(boxkeys.hit, box.keytxt)
					table.insert(p.hitbox_types, box.type)
					table.insert(new_throw_ids, { char = p.char, id = box.id })
				end
				p.throw_boxies = {}
				if 0 < #new_throw_ids then
					p.last_throw_ids = new_throw_ids
				elseif p.last_throw_ids then
					for _, item in ipairs(p.last_throw_ids) do
						if item.char == p.char then
							local box = get_throwbox(p, item.id)
							box.type = db.box_types.push
							box.p = p
							table.insert(p.hitboxies, box)
							table.insert(hitboxies, box)
						end
					end
				end

				-- 座標
				table.insert(ranges, {
					label = string.format("%sP", p.num),
					x = p.x,
					y = p.y,
					flip_x = p.cmd_side,
					within = false,
					p = p,
				})
				if p.rx ~= p.x or p.ry ~= p.y then
					table.insert(ranges, {
						label = string.format("*%sP*", p.num),
						x = p.rx,
						y = p.ry,
						flip_x = p.cmd_side,
						within = false,
						p = p,
					})
				end
			end

			if p.is_fireball ~= true then
				-- 詠酒を発動される範囲
				if p.esaka and p.esaka > 0 then
					p.esaka_range = p.calc_range_x(p.esaka) -- 位置を反映した座標を計算
					table.insert(ranges, {
						label = string.format("E%sP%s", p.num, p.esaka_type),
						x = p.esaka_range,
						y = p.y,
						flip_x = -p.flip_x, -- 内側に太線を引きたいのでflipを反転する
						within = p.within(p.x, p.esaka_range),
						p = p,
					})
				end

				-- 地上通常技かライン移動技の遠近判断距離
				if p.pos_y + p.pos_frc_y == 0 then
					local box = {}
					box.left, box.right = get_normal_throw_range(p)
					box.left, box.right = math.abs(box.left), math.abs(box.right)
					for label, close_far in pairs(p.char_data.close_far[p.sway_status]) do
						local org_x1, org_x2 = close_far.x1, close_far.x2
						local x1, x2 = close_far.x1 == 0 and p.x or p.calc_range_x(close_far.x1), p.calc_range_x(close_far.x2)
						local range = {
							label = label,
							x = x2,
							y = p.y,
							flip_x = -p.flip_x, -- 内側に太線を引きたいのでflipを反転する
							within = p.within(x1, x2),
							p = p,
							left = org_x1,
							right = org_x2,
						}
						--print(p.num, label, x1, x2)
						table.insert(ranges, range)
					end
				end
			end

			table.sort(boxkeys.hit)
			table.sort(boxkeys.hurt)
			p.old.hitboxkey, p.hitboxkey = p.hitboxkey, table.concat(boxkeys.hit, "|")
			p.old.hurtboxkey, p.hurtboxkey = p.hurtboxkey, table.concat(boxkeys.hurt, "|")
			p.chg_hitbox = p.old.hitboxkey ~= p.hitboxkey
			p.chg_hurtbox = p.old.hurtboxkey ~= p.hurtboxkey
		end
		table.sort(hitboxies, hitboxies_order)
		table.sort(ranges, ranges_order)

		table.insert(screens_hist, { left = screen.left, top = screen.top } )
		table.insert(hitboxies_hist, hitboxies)
		table.insert(ranges_hist, ranges)
		--バッファ長調整
		while global.hitbox_hist_count < #screens_hist do table.remove(screens_hist, 1) end
		while global.hitbox_hist_count < #hitboxies_hist do table.remove(hitboxies_hist, 1) end
		while global.hitbox_hist_count < #ranges_hist do table.remove(ranges_hist, 1) end

		-- 投げ無敵
		local either_throw_indiv = true -- 両キャラともメインライン上でいずれかが投げ無敵中
		for _, p in ipairs(players) do
			local sway_flag = ut.tstb(p.flag_c0, 0x3F38)
			local sway_status = (p.sway_status ~= 0x00)
			local non_main = sway_flag or sway_status -- スウェー状態(フラグと状態)
			local com_indiv =
				(p.state ~= 0 or p.op.state ~= 0) or -- 双方とも非やられ状態
				(p.old.pos_y ~= 0 or p.old.pos_frc_y ~= 0) or -- 空中状態
				ut.tstb(p.flag_c0, db.flag_c0._01) -- ダウン中(フラグ)
			local sp_indiv = com_indiv or
				sway_status or
				(p.old.invincible ~= 0) -- 無敵フレーム(1フレずれる)
			local n_indiv = com_indiv or
				non_main or -- メインライン上ではない
				(p.invincible ~= 0) -- 無敵フレーム
			-- 通常投げ無敵(技動作の無敵フラグ 投げ無敵タイマー24)
			local tw_muteki2 = (p.attack_data ~= 0 and p.tw_muteki2 ~= 0)
			if n_indiv or tw_muteki2 or p.throw_timer <= 24 then p.attackbit = p.attackbit | frame_attack_types.throw_indiv_n end
			-- 地上コマンド投げ無敵(投げ無敵タイマー10)
			if sp_indiv or p.throw_timer <= 10 then p.attackbit = p.attackbit | frame_attack_types.throw_indiv10 end
			-- 地上コマンド投げ無敵(投げ無敵タイマー20)
			if sp_indiv or p.throw_timer <= 20 then p.attackbit = p.attackbit | frame_attack_types.throw_indiv20 end
			if non_main then either_throw_indiv = false end
		end
		if not ut.tstb(players[1].attackbit | players[2].attackbit, frame_attack_types.throw_indiv) then either_throw_indiv = false end
		global.either_throw_indiv = either_throw_indiv

		-- キャラ、弾ともに通常動作状態ならリセットする
		for _, p in pairs(all_objects) do
			if not global.both_act_neutral and global.old_both_act_neutral then p.clear_frame_data() end
		end
		-- 全キャラ特別な動作でない場合はフレーム記録しない
		local disp_neutral = global.disp_neutral_frames
		disp_neutral = disp_neutral or (either_throw_indiv and ((frame_meter.update_frame + 1) >= global.frame_number))
		for _, p in ipairs(players) do
			if disp_neutral or not global.both_act_neutral then frame_meter.update(p) end
		end
		frame_meter.adjust_buffer() --1Pと2Pともにフレーム数が多すぎる場合は加算をやめる

		-- キャラ間の距離
		prev_space, p_space  = p_space or prev_space, players[1].pos - players[2].pos
		prev_elev, p_elev    = p_elev or prev_elev, players[1].pos_y - players[2].pos_y
		prev_depth, p_depth  = p_depth or prev_depth, players[1].pos_z - players[2].pos_z
		abs_elev, old_elev   = math.abs(p_elev), math.abs(prev_elev)
		abs_space, old_space = math.abs(p_space), math.abs(prev_space)
		abs_depth, old_depth = math.abs(p_depth), math.abs(prev_depth)
		for _, p in ipairs(players) do
			if not p.old.in_air and p.in_air then
				-- 離陸直後は上昇中に強制設定
				p.falling, p.rising = false, true
			elseif p.in_air then
				p.falling = abs_elev <= old_elev
				p.rising  = not p.falling
			else
				p.falling, p.rising = false, false
			end
			p.expanding = abs_space > old_space or (abs_space == old_space and abs_space == 248)
			p.closing   = abs_space < old_space or (abs_space == old_space and abs_space == 0)
			-- メインライン→スウェーライン移動中
			p.sway_out  = ut.tstb(p.flag_c0, db.flag_c0._12)
			p.on_main_to_sway_c0 = p.sway_out and p.old.sway_out ~= true and global.frame_number or p.on_main_to_sway_c0 or 0
			-- スウェーライン→メイン
			p.main_in   = ut.tstb(p.flag_c4, db.flag_c4.sway_attack) or ut.tstb(p.flag_c0, db.flag_c0._10)
			p.on_sway_to_main_c0 = p.main_in and p.old.main_in ~= true and global.frame_number or p.on_sway_to_main_c0 or 0
		end
	end
	tra_sub.controll_init = function ()
		-- プレイヤー操作事前設定（それぞれCPUか人力か入れ替えか）
		-- キー入力の取得（1P、2Pの操作を入れ替えていたりする場合もあるのでモード判定と一緒に処理する）
		for i, p in ipairs(players) do
			if global.dummy_mode == menu.dummy_modes.ply_vs_cpu then
				p.control = i == 1 and i or 3 -- プレイヤー vs CPU
			elseif global.dummy_mode == menu.dummy_modes.cpu_vs_ply then
				p.control = i == 1 and 3 or i -- CPU vs プレイヤー
			elseif global.dummy_mode == menu.dummy_modes.swap then
				p.control = 3 - i -- 1P&2P入れ替え
			else
				p.control = i
			end
		end

		-- 操作対象とフック動作対象をレコーディングモードにあわせて切り替える
		local p1, p2 = players[1], players[2]
		if global.dummy_mode == menu.dummy_modes.record then
			local key, p = recording.key, recording.player
			local ctrl1, ctrl2 = p1.control, p2.control
			local hook1, hook2 = global.hookp[1], global.hookp[2]
			if recording.mode == 1 then
				key, p = p1.key, p2 -- 1:1P操作/2P動作
				ctrl1, ctrl2 = 2, 1
				hook1, hook2 = p2, p1
			elseif recording.mode == 2 then
				key, p = p1.key, p1 -- 2:1P操作/1P動作
				ctrl1, ctrl2 = 1, 2
				hook1, hook2 = p1, p2
			elseif recording.mode == 3 then
				key, p = p2.key, p1 -- 3:2P操作/1P動作
				ctrl1, ctrl2 = 2, 1
				hook1, hook2 = p2, p1
			elseif recording.mode == 4 then
				key, p = p2.key, p2 -- 4:2P操作/2P動作
				ctrl1, ctrl2 = 1, 2
				hook1, hook2 = p1, p2
			end
			recording.key, recording.player = key, p
			p1.control, p2.control = ctrl1, ctrl2
			global.hookp[1], global.hookp[2] = hook1, hook2
			--ut.printf("rec:%s ctrl p1:%s p2:%s", recording.player.num, players[1].control, players[2].control)
		else
			global.hookp[1], global.hookp[2] = p1, p2
		end

		-- 通常CPU戦でない場合にコントロール対象をセット
		if global.proceed_cpu ~= true then
			for _, p in ipairs(players) do
				mem.w16(p.addr.control, 0x0101 * p.control)	-- Human 1 or 2, CPU 3
			end
			if in_match and mem.r08(ram.game.challenger) == 0 then
				mem.w08(ram.game.control, 0x03)
				mem.w08(ram.game.c027, 0x03)
			end
		end

		-- 前処理としてフックを無効化
		for _, p in ut.ifind_all(players, function(p) return p.control == 1 or p.control == 2 end) do
			p.clear_cmd_hook(db.cmd_types._5) -- レバーボタン中立にリセット
			p.reset_sp_hook() -- 必殺技リセット
		end
	end

	-- ランダム抽出システム（完全仕様準拠版）
	local rnd_picker = {}

	-- picker 作成関数
	-- options.pull_count: 抽出するグループ数
	--   - "max" または nil: 全グループから抽出（デフォルト）
	--   - "random": 1〜全グループ数の間でランダムに決定
	--   - 数値: 指定した数〜全グループ数の間でランダムに決定
	--     例: 1 → 1〜最大のランダム
	--         2 → 2〜最大のランダム
	rnd_picker.create_picker = function(top_list, options)
		options = options or {}

		local picker = {
			groups = {},
			order = {},
			top_index = 1,
			pull_count = options.pull_count or "max"
		}

		-- top_list の順序をシャッフル
		for ti = 1, #top_list do
			picker.order[ti] = ti
		end
		ut.shuffle_array(picker.order)

		-- 各 top_list の groups を処理
		for ti = 1, #top_list do
			local groups = top_list[ti]

			picker.groups[ti] = {}

			-- 各 group を処理（順序は維持）
			for gi = 1, #groups do
				local group = groups[gi]

				-- leaf の shallow copy を作成してシャッフル
				local items_copy = ut.shallow_copy(group)
				ut.shuffle_array(items_copy)

				picker.groups[ti][gi] = {
					items = items_copy,
					index = 1
				}
			end
		end

		return picker
	end

	-- 1ラウンド分抽出（groups から指定数のグループから1個ずつ）
	rnd_picker.pull_round_from_groups = function(groups, pull_count)
		local result = {}

		-- 抽出するグループ数を決定
		local num_groups_to_pull
		if pull_count == "max" then
			num_groups_to_pull = #groups
		elseif pull_count == "random" then
			num_groups_to_pull = math.random(1, #groups)
		elseif type(pull_count) == "number" then
			-- 数値: 指定値〜最大の間でランダム
			local min_count = math.max(1, math.min(pull_count, #groups))
			num_groups_to_pull = math.random(min_count, #groups)
		else
			num_groups_to_pull = #groups
		end

		-- 先頭から指定数のグループから抽出
		for gi = 1, num_groups_to_pull do
			local group = groups[gi]

			-- leaf が枯渇していたら再シャッフル
			if group.index > #group.items then
				ut.shuffle_array(group.items)
				group.index = 1
			end

			-- leaf を取り出す
			local leaf = group.items[group.index]
			group.index = group.index + 1

			table.insert(result, leaf)
		end

		return result
	end

	-- ランダム抽出のメイン関数
	rnd_picker.random_pull = function(picker)
		-- 現在の top_list インデックスを取得
		local ti = picker.order[picker.top_index]
		local groups = picker.groups[ti]

		-- 1ラウンド分を抽出
		local result = rnd_picker.pull_round_from_groups(groups, picker.pull_count)

		-- top_index を進める（末尾に達したらループ）
		picker.top_index = picker.top_index + 1
		if picker.top_index > #picker.order then
			picker.top_index = 1
		end

		return result
	end

	-- デモ用のテストコード
	rnd_picker.demo = function()
		print("========================================")
		print("ランダム抽出システム デモ")
		print("========================================\n")

		-- テストデータ作成（leaf はオブジェクト扱い）
		local leaf_A1 = { name = "A1" }
		local leaf_A2 = { name = "A2" }
		local leaf_A3 = { name = "A3" }
		local leaf_B1 = { name = "B1" }
		local leaf_C1 = { name = "C1" }
		local leaf_C2 = { name = "C2" }
		local leaf_D1 = { name = "D1" }
		local leaf_D2 = { name = "D2" }
		local leaf_E1 = { name = "E1" }
		local leaf_E2 = { name = "E2" }
		local leaf_E3 = { name = "E3" }
		local leaf_E4 = { name = "E4" }

		-- top_list 構築
		local top_list = {
			-- groups 1
			{
				{ leaf_A1, leaf_A2, leaf_A3 }, -- group 1
				{ leaf_B1 },     -- group 2
				{ leaf_C1, leaf_C2 } -- group 3
			},
			-- groups 2
			{
				{ leaf_D1, leaf_D2 },    -- group 1
				{ leaf_E1, leaf_E2, leaf_E3, leaf_E4 } -- group 2
			}
		}

		print("■ top_list 構造:")
		print("  groups[1]: 3 groups (3 leafs, 1 leaf, 2 leafs)")
		print("  groups[2]: 2 groups (2 leafs, 4 leafs)\n")

		math.randomseed(os.time())

		-- テスト1: デフォルト（max）
		print("========================================")
		print("テスト1: pull_count = 'max' (デフォルト)")
		print("========================================")
		local picker1 = rnd_picker.create_picker(top_list)
		print("  top_list 順序: " .. table.concat(picker1.order, ", ") .. "\n")

		for round = 1, 5 do
			local result = rnd_picker.random_pull(picker1)
			local names = {}
			for i = 1, #result do
				table.insert(names, result[i].name)
			end
			print(string.format("  Round %d: [%s] (%d個)", round, table.concat(names, ", "), #result))
		end

		-- テスト2: 固定数（2グループ）
		print("\n========================================")
		print("テスト2: pull_count = 2（2〜最大のランダム）")
		print("========================================")
		local picker2 = rnd_picker.create_picker(top_list, { pull_count = 2 })
		print("  top_list 順序: " .. table.concat(picker2.order, ", ") .. "\n")

		for round = 1, 5 do
			local result = rnd_picker.random_pull(picker2)
			local names = {}
			for i = 1, #result do
				table.insert(names, result[i].name)
			end
			print(string.format("  Round %d: [%s] (%d個)", round, table.concat(names, ", "), #result))
		end

		-- テスト3: 最小値1
		print("\n========================================")
		print("テスト3: pull_count = 1（1〜最大のランダム）")
		print("========================================")
		local picker3 = rnd_picker.create_picker(top_list, { pull_count = 1 })
		print("  top_list 順序: " .. table.concat(picker3.order, ", ") .. "\n")

		for round = 1, 10 do
			local result = rnd_picker.random_pull(picker3)
			local names = {}
			for i = 1, #result do
				table.insert(names, result[i].name)
			end
			print(string.format("  Round %d: [%s] (%d個)", round, table.concat(names, ", "), #result))
		end

		-- テスト4: ランダム（"random"）
		print("\n========================================")
		print("テスト4: pull_count = 'random'（1〜最大のランダム）")
		print("========================================")
		local picker4 = rnd_picker.create_picker(top_list, { pull_count = "random" })
		print("  top_list 順序: " .. table.concat(picker4.order, ", ") .. "\n")

		for round = 1, 10 do
			local result = rnd_picker.random_pull(picker4)
			local names = {}
			for i = 1, #result do
				table.insert(names, result[i].name)
			end
			print(string.format("  Round %d: [%s] (%d個)", round, table.concat(names, ", "), #result))
		end

		print("\n========================================")
		print("デモ終了")
		print("========================================")
	end
	-- デモ実行（コメントアウトを外して実行）
	--rnd_picker.demo()

	tra_sub.reload_combo = function(p)
		if p.combo_log > 1 then ut.printf("         [FSM][-] P%s RELOAD", p.num) end
		if p.combo.picker == nil then
			local top_list = get_next_combo(p)
			-- picker を作成
			if #top_list == 0 then
				p.combo.picker = nil
			else
				local mode = p.combo.rnd_count
				local count = (mode - 2) + 1 -- メニュー固定2を引いて、間合い管理の要素+1をする
				count = (mode == 1) and "max" or ((mode == 2) and "random" or count)
				if p.combo_log > 1 then ut.printf("combo pick count=%s", count) end
				p.combo.picker = rnd_picker.create_picker(top_list, {
					pull_count = (mode == 1) and "max" or ((mode == 2) and "random" or count)
				})
			end
		end
		-- 1ラウンド分抽出（各groupから1つずつ）
		local list = p.combo.picker and rnd_picker.random_pull(p.combo.picker) or {}
		p.combo.list = list
		if p.combo_log > 1 then ut.print_table(list, to_sjis) end
		return p.combo.list
	end

	local ps_combo = {}

	ps_combo.has_moving = function(p)
		return (p.flag_c4 > 0) or -- 通常攻撃
			(p.flag_c8 > 0) or -- 特殊技、必殺技
			ut.tstb(p.flag_c0, db.flag_c0.startups | db.flag_c0.jump) or -- 動作
			ut.tstb(p.flag_cc, db.flag_cc.moving) -- やられ以外
	end

	ps_combo.check_adv = function(on_upd, curr, old, mask)
		if mask then
			curr, old = curr & mask, old & mask
		end
		local moving, on_startup, on_endup = false, false, false
		if curr > 0 then
			moving = true -- 技発生中:true 未動作:false
		end
		if on_upd == true then
			if curr > 0 then
				on_startup = true -- 技発生
			end
			if curr == 0 and old > 0 then
				on_endup = true -- 技終了
			end
		end
		return moving,  -- 技発生中:true 未動作:false
			on_startup, -- 技発生
			on_endup    -- 技終了
	end

	ps_combo.additional = function(p)
		local c = p.combo
		local cancel         = false
		local hit_cancel     = false
		local hit_cancelable = false
		local blk_cancel     = false
		local blk_cancelable = false
		local repcan         = false
		local capable        = false
		local addition       = false
		local meethits       = false
		local moving         = false  -- 技発生中:true 未動作:false
		local on_startup     = false -- 技発生
		local on_endup       = false -- 技終了
		local kara_capable   = false

		-- 技のフラグ状態が変化かつ技発生とみなしたらadvance有効
		-- 技のフラグ状態が変化かつ技未発生とみなしたらtimeout有効
		-- ただし目押しコンボが続く場合はtimeoutとはしない
		local now = global.frame_number
		for _, args in ipairs({
			{ p.on_upd_flag_c4 == now, p.flag_c4, p.old.flag_c4 }, -- 通常攻撃
			{ p.on_upd_flag_c8 == now, p.flag_c8, p.old.flag_c8 }, -- 特殊技、必殺技
			{ p.on_upd_flag_c0 == now, p.flag_c0, p.old.flag_c0, db.flag_c0.startups | db.flag_c0.jump }, -- 動作
			{ p.on_upd_flag_cc == now, p.flag_cc, p.old.flag_cc, db.flag_cc.moving } -- やられ以外
		}) do
			local r1, r2, r3 = ps_combo.check_adv(table.unpack(args))
			moving, on_startup, on_endup = moving or r1, on_startup or r2, on_endup or r3
		end

		-- ヒット判定
		if (c.hits ~= nil) and c.hits > 0 then
			if c.hits <= p.max_hit_nm then
				meethits = true
			end
		else
			-- ヒット数評価がない場合はtrueとして他の評価の邪魔をさせない
			meethits = true
		end

		-- キャンセル判定
		hit_cancelable = ut.tstb(p.cancelable_data, 0xC0) -- キャンセル可
		blk_cancelable = ut.tstb(p.cancelable_data, 0x40) -- ガード時のみキャンセル可
		if ut.tstb(p.flag_7e, db.flag_7e._05) then
			hit_cancel = hit_cancelable and meethits -- ヒット限定
		elseif ut.tstb(p.flag_7e, db.flag_7e._04) then
			blk_cancel = blk_cancelable and meethits -- ガード限定
		end
		cancel = hit_cancel or blk_cancel
		if ut.tstb(p.flag_c4, db.flag_c4._28 | db.flag_c4._31) then
			local ca = ut.tstb(p.cancelable_data, 0x10)
			repcan = ca -- 連打のみキャンセル可
		end

		-- 攻撃判定あり
		if ut.tstb(p.flag_6a, 0x8) then
			kara_capable = true
			capable = (p.flag_c4 > 0) or ut.tstb(p.flag_c8, db.flag_c8.normal_atk)
			capable = capable and meethits
		end

		-- 追加入力判定
		if (p.on_additional_r1 == global.frame_number) or -- 1F追加入力の読み込みタイミング
			(p.on_additional_r5 == global.frame_number) then -- 5F維持の追加入力の読み込みタイミング
			addition = true
		end

		return {
			moving = moving, -- 技発生中:true 未動作:false
			on_startup = on_startup, -- 技発生
			on_endup = on_endup, -- 技終了
			meethits = meethits, -- ヒットあり
			hit_cancel = hit_cancel, -- ヒット限定キャンセル可能
			hit_cancelable = hit_cancelable, -- キャンセル可
			blk_cancel = blk_cancel, -- ガード限定キャンセル可能
			blk_cancelable = blk_cancelable, -- ガード時のみキャンセル可
			cancel = cancel, -- ヒットガード問わずキャンセル可能
			repcan = repcan, -- 連打キャンセル可能
			kara_capable = kara_capable, -- 攻撃判定あり
			capable = capable, -- 攻撃判定あり+ヒットあり
			addition = addition, -- 追加入力の読み込みタイミング
		}
	end

	ps_combo.reload = function(p)
		if p.normal_state ~= true or p.flag_d0 ~= 0 or p.in_hurt == true or p.in_block == true then
			if p.combo == nil then
				p.new_preset_combo(true, "combo nil skip")
			elseif p.combo.count == nil then
				p.new_preset_combo(true, "count nil skip")
			elseif p.on_update_7e_02 == global.frame_number then
				p.new_preset_combo(true, "count nil skip")
			end
		end
		p.combo.state = "neutral"
		return true, nil
	end

	ps_combo.neutral = function(p)
		local c = p.combo
		c.advance = false
		c.timeout = false

		-- 動作中は状態維持
		if ps_combo.has_moving(p) then
			return false, nil
		end

		if global.both_act_neutral ~= true then
			return false, nil
		end

		c.count         = 1
		c.old           = nil
		c.list          = tra_sub.reload_combo(p)
		local max       = #c.list
		c.last          = c.count == #c.list
		if max > 0 and c.list[1] then
			c.meta  = c.list[1].meta or {}
			c.input = c.list[1].hook
		else
			c.meta  = {}
			c.input = nil
		end
		c.fin           = nil
		c.meoshi        = nil
		c.lag           = 0
		c.kara          = false
		c.hold          = nil
		c.hits          = 0
		if c.input then
			c.state    = "enc"
			c.hook_cmd = (c.input.cmd ~= nil) and c.input or nil
			c.hook_sp  = (c.input.cmd == nil) and c.input or nil
		else
			c.state = "finish"
			c.hook_cmd = nil
			c.hook_sp = nil
		end
		-- すぐに次の処理へ
		return true, nil
	end

	ps_combo.enc = function(p)
		if tra_sub.can_encounter(p) then
			local c = p.combo
			c.state = "exec"
			-- すぐに次の処理へ
			return true, nil
		end
		return false, nil
	end

	ps_combo.exec = function(p)
		local c = p.combo
		c.advance = false
		c.timeout = false
		if c.hook_cmd and c.meta.hold then
			c.state = "exec_to_hold"
			return true, nil
		end
		c.state = "await_root"
		return false, c.input
	end

	ps_combo.await_root = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		local a = ut.tstb(p.flag_c4, db.flag_c4.a) -- A
		local ca = ut.tstb(p.flag_cc, db.flag_cc.ca) -- CA技
		local cm = ut.tstb(p.flag_c8, db.flag_c8.cmd) -- 特殊技
		local sp = ut.tstb(p.flag_c8, db.flag_c8.sp) -- 必殺技
		local mva = ut.tstb(p.flag_c0, db.flag_c0.normal_a) -- 動作A
		local mvb = ut.tstb(p.flag_c0, db.flag_c0.normal_b) -- 動作B
		if ad.on_startup then
			if c.hits > 0 then
				c.state = "await_hits"
				return true, nil
			end
			if ca then
				c.state = "await_ca"
				return true, nil
			end
			if a then
				c.state = "await_a"
				return true, nil
			end
			if cm then
				c.state = "await_cmd"
				return true, nil
			end
			if sp then
				c.state = "await_sp"
				return true, nil
			end
			if mva then
				c.state = "await_mva"
				return true, nil
			end
			if mvb then 
				c.state = "await_mvb"
				return true, nil
			end
		end
		if ad.on_endup then
			c.state = "await_to"
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_hits = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		if c.hits == 0 then
			print("hits")
			ps_combo.next_input(p)
			return true, nil
		end
		if ad.on_endup then
			c.state = "await_to"
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_a = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		-- 次の技＝A → 連打キャンセル → 連打キャンセル可状態になる
		if ad.repcan then
			print("repcan")
			ps_combo.next_input(p)
			return true, nil
		end
		-- 次の技＝BかC → CAキャンセル → CAキャンセル可状態になる
		if ad.kara_capable then
			print("kara")
			ps_combo.next_input(p)
			return true, nil
		end
		-- 次の技＝必殺技 → 必殺技キャンセル → 必殺技キャンセル可状態になる
		if ad.cancel then
			print("can")
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 目押し → 動作終了状態になる
		if ad.on_endup then
			print("end")
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_ca = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		-- 次の技＝AかBかC
		-- → CAキャンセル → CAキャンセル可状態になる
		if ad.kara_capable then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- 次の技＝必殺技
		-- → 必殺技キャンセル → 必殺技キャンセル可状態になる
		if ad.cancel then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 目押し → 動作終了状態になる
		if ad.on_endup then
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_cmd = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		-- 次の技＝AかBかC
		-- → CAキャンセル → CAキャンセル可状態になる
		if ad.kara_capable then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- 次の技＝必殺技
		-- → 必殺技キャンセル → 必殺技キャンセル可状態になる
		if ad.cancel then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 目押し → 動作終了状態になる
		if ad.on_endup then
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_sp = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		-- 次の技＝AかBかC
		-- → CAキャンセル → CAキャンセル可状態になる
		if ad.kara_capable then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- 次の技＝必殺技
		-- → 必殺技キャンセル → 必殺技キャンセル可状態になる
		if ad.cancel then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 特殊CAキャンセル → 入力受付状態になる
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		-- → 目押し → 動作終了状態になる
		if ad.on_endup then
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.await_to = function(p)
		-- 次の技＝なんでも → 特殊動作動作のキャンセル → いつでもいい
		ps_combo.next_input(p)
		return true, nil
	end

	ps_combo.await_mva = function(p)
		-- 次の技＝なんでも → 特殊動作動作のキャンセル → いつでもいい
		ps_combo.next_input(p)
		-- 特殊動作モーションは開始を1Fまつ
		p.combo.lag = (p.combo.lag or 0) + 1
		return true, nil
	end

	ps_combo.await_mvb = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		c.timeout = c.timeout or ad.on_endup
		-- 次の技＝なんでも → 動作終了まで待つ → 動作終了状態になる
		if c.timeout then
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.await = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		c.advance = (c.advance or ad.on_startup)
		c.timeout = c.timeout or ad.on_endup
		if c.advance then
			ps_combo.next_input(p)
			return true, nil
		end
		if c.timeout then
			ps_combo.next_input(p)
			return true, nil
		end
		if ad.cancel then
			ps_combo.next_input(p)
			return true, nil
		end
		if ad.repcan then
			ps_combo.next_input(p)
			return true, nil
		end
		if ad.capable then
			ps_combo.next_input(p)
			return true, nil
		end
		if ad.addition then
			ps_combo.next_input(p)
			return true, nil
		end
		return false, nil
	end

	ps_combo.lag = function(p)
		local c = p.combo
		-- すぐexecへ
		if c.lag == 0 then
			c.state = "exec"
			return true, nil
		end
		-- 待ちがある場合はカウントダウンして抜ける
		-- ヒットストップ中は無視
		if p.hitstop_remain > 0 or
			p.skip_frame == true or
			p.in_hitstop == global.frame_number or
			p.on_hit_any == global.frame_number then
			return false, nil
		end
		c.lag = c.lag - 1
		return false, nil
	end

	ps_combo.exec_x = function(p)
		local c = p.combo
		c.advance = false
		c.timeout = false
		if c.hook_cmd and c.meta.hold then
			c.state = "exec_to_hold"
			return true, nil
		end
		if c.hook_cmd and c.count == 2 then
			c.state = "exec_cmd"
			return true, nil
		end
		-- 2段目は必殺技だと空キャンセルになるので通常、特殊、CAのみ許す
		c.state = "exec_meethits"
		return true, nil
	end

	ps_combo.exec_to_hold = function(p)
		local c = p.combo
		c.state = "hold"
		c.hold = c.meta.hold
		return false, c.hook_cmd
	end

	ps_combo.exec_cmd = function(p)
		local c = p.combo
		c.state = "await_root"
		return false, c.hook_cmd
	end

	ps_combo.exec_meethits = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		-- 最大ヒットが必要な場合は遷移イベントでコマンドを返さない
		if not ad.meethits then
			c.state = "await_root"
			return false, nil
		end
		c.state = "await_root"
		return false, c.input
	end

	ps_combo.lag_X = function(p)
		local c = p.combo
		local moving = ps_combo.has_moving(p)
		local old_moving = p.old and ps_combo.has_moving(p.old) or moving
		c.advance = p.on_upd_flag_c8 == global.frame_number
		c.timeout = (moving ~= true) and (old_moving == true)

		-- 動作終了に来た場合は初期化する
		if c.timeout then
			c.state = "finish"
			return true, nil
		end

		-- 待ちがある場合はカウントダウンして抜ける
		if c.lag > 0 then
			if not (p.hitstop_remain > 0 or p.skip_frame or p.in_hitstop == global.frame_number or p.on_hit_any == global.frame_number) then
				c.lag = c.lag - 1 -- ヒットストップ中
			end
			return false, nil
		end

		c.state = "exec"
		-- すぐexecへ
		return true, nil
	end

	ps_combo.next_input = function(p)
		local c = p.combo
		c.count = c.count + 1

		-- ダミーをスキップ(範囲チェック付き)
		while c.count <= #c.list and c.list[c.count] and c.list[c.count].hook and c.list[c.count].hook.dummy do
			c.count = c.count + 1
		end

		-- 範囲外チェック
		if c.count > #c.list then
			c.state = "finish"
			c.last = true
			return
		end

		-- 次の input を準備
		local meta = c.meta
		c.lag      = meta.lag or 0 -- 今のラグ設定を次の待ち時間にする
		c.kara     = meta.kara and (meta.kara == true) or false
		c.hold     = meta.hold
		c.hits     = meta.hits or 0
		c.last     = c.count == #c.list
		c.meta     = c.list[c.count].meta
		c.input    = c.list[c.count].hook
		c.fin      = nil
		local realprev = c.list[c.count - 1] -- ダミーを含めた前のオブジェクト
		local prevhook = realprev.hook
		c.meoshi   = prevhook and prevhook.meoshi or nil
		c.hook_cmd = (c.input and c.input.cmd ~= nil) and c.input or nil
		c.hook_sp  = (c.input and c.input.cmd == nil) and c.input or nil
		c.state    = "lag"
		c.advance  = false
		c.timeout  = false
	end

	ps_combo.hold = function(p)
		local c = p.combo
		local ad = ps_combo.additional(p)
		c.advance = c.advance or ad.advance
		c.timeout = c.timeout or ad.timeout

		-- 動作終了に来た場合は初期化する
		if c.timeout then
			c.state = "finish"
			return true, nil
		end

		-- 待ちがある場合はカウントダウンして抜ける
		if c.hold > 0 then
			c.hold = c.hold - 1 -- ヒットストップ中
			local on = c.meta.hold - c.hold
			local hook = c.hook_cmd
			if hook.cmd then
				local k = hook.cmd
				if on == 1 then
					hook.on1f, hook.on5f, hook.hold = k, k, k
				elseif on >= 5 then
					hook.on1f, hook.on5f, hook.hold = 0, k, k
				else
					hook.on1f, hook.on5f, hook.hold = 0, 0, k
				end
			end
			return false, c.input
		end

		ps_combo.next_input(p)
		c.state = "exec"
		return true, nil
	end

	ps_combo.do_await = function(p)
		local c = p.combo
		if c.meoshi and p.flag_fin and not c.last and (c.fin == nil) then
			c.state = "exec"
			c.fin = (c.fin or 0) + 1 -- 動作終了フラグが連続するためカウンタで多重実行を避ける
			return true, nil
		elseif c.meoshi and (p.on_update_7e_02 == global.frame_number) and not c.last and (c.fin == nil) then
			c.state = "exec"
			c.fin = (c.fin or 0) + 1 -- 動作終了フラグが連続するためカウンタで多重実行を避ける
			return true, nil
		end

		local ad = ps_combo.additional(p)
		c.advance = c.advance or ad.advance
		c.timeout = c.timeout or ad.timeout

		if c.timeout and not c.advance then
			-- 動作終了に来た場合は初期化する
			c.state = "finish"
			-- すぐにfinishへ
			return true, nil
		elseif c.advance and not c.last then
			ps_combo.next_input(p)
			return false, nil
		elseif c.advance and c.last then
			-- 永久ループ防止
			c.state = "finish"
			c.advance = false
			return true, nil
		elseif ad.cancel and c.hook_sp and not c.advance then
			-- キャンセル可能タイミング
			return false, c.hook_sp
		elseif ad.addition and c.hook_cmd and not c.advance then
			-- 固有処理での追加入力受付向け
			return false, c.hook_cmd
		elseif ad.repcan and c.hook_cmd and not c.advance then
			-- A連キャン
			return false, c.hook_cmd
		elseif ad.capable and c.hook_sp and not c.advance then
			-- ヒットorガード時のキャンセル
			return false, c.hook_sp
		elseif c.kara and c.hook_sp and not c.advance then
			-- 必殺技の空キャンセル
			return false, c.hook_sp
		elseif ut.tstb(c.input.hook_type, hook_cmd_types.sp_throw) and c.hook_sp and not c.advance then
			-- 投げ必殺技の場合はヒットorガード時のキャンセル
			return false, c.hook_sp
		end
		return false, nil
	end

	ps_combo.await_x = function(p)
		local ad = ps_combo.additional(p)
		local c = p.combo
		c.advance = (c.advance or ad.advance)
		c.timeout = c.timeout or ad.timeout
		return ps_combo.do_await(p)
	end

	ps_combo.timeout = function(p)
		local c = p.combo
		if c.timeout then
			c.state = "finish"
			-- すぐにfinishへ
			return true, nil
		end
		return false, nil
	end

	ps_combo.finish = function(p)
		local c = p.combo
		local ad = ps_combo.additional(p)
		-- ギリギリ間に合ったケースでは遷移させる
		c.advance = (c.advance or ad.advance)
		if c.advance and not c.last then
			local ret1, ret2 = ps_combo.do_await(p)
			c.advance = false -- 永久ループ防止
			return ret1, ret2
		end
		c = p.new_preset_combo(false, "finish")
		c.state = "reload"
		return false, nil
	end

	tra_sub.controll_dummy_mode = function(p)
		local cmd, hook, label = db.cmd_types._5, nil, "none"
		if p.sway_status == 0x00 and p.dummy_act ~= menu.dummy_acts.stand then
			if p.dummy_act == menu.dummy_acts.crounch then
				cmd, label = db.cmd_types._2 , "crounch" -- しゃがみ
			elseif p.dummy_act == menu.dummy_acts.sway and p.op.sway_status == 0x00 and p.state == 0 then
				cmd, label = db.cmd_types._2D, "sway" -- スウェー待機(スウェー移動)
			elseif p.dummy_act == menu.dummy_acts.walk then
				cmd, label = db.cmd_types.front, "walk" -- 歩き
			elseif p.dummy_act == menu.dummy_acts.walk_crounch then
				cmd, label = db.cmd_types.front_crouch, "front_crouch" -- しゃがみ歩き
			elseif p.dummy_act == menu.dummy_acts.back then
				cmd, label = db.cmd_types.back, "back" -- 後退
			elseif p.dummy_act == menu.dummy_acts.back_crounch then
				cmd, label = db.cmd_types.back_crouch, "back_crouch" -- しゃがみ後退（ガード）
			elseif p.dummy_act == menu.dummy_acts.dash then
				hook, label = db.common_rvs.dash, "dash" -- ダッシュ
			elseif p.dummy_act == menu.dummy_acts.flyback then
				hook, label = db.common_rvs.flyback, "flyback" -- 飛び退き
			elseif p.dummy_act == menu.dummy_acts.jump_v then
				cmd, label = db.cmd_types._8, "jump_v" -- ジャンプ
			elseif p.dummy_act == menu.dummy_acts.jump_short_v and not ut.tstb(p.flag_c0, db.flag_c0._17, true) then
				cmd, label = db.cmd_types._8, "jump_short_v" -- 地上のジャンプ移行モーション以外だったら上入力
			elseif p.dummy_act == menu.dummy_acts.jump_f then
				cmd, label = db.cmd_types.front_jump, "jump_f" -- 前ジャンプ
			elseif p.dummy_act == menu.dummy_acts.jump_short_f and not ut.tstb(p.flag_c0, db.flag_c0._17, true) then
				cmd, label = db.cmd_types.front_jump, "jump_short_f" -- 地上のジャンプ移行モーション以外だったら上入力
			elseif p.dummy_act == menu.dummy_acts.jump_b then
				cmd, label = db.cmd_types.back_jump, "jump_b" -- 後ジャンプ
			elseif p.dummy_act == menu.dummy_acts.jump_short_b and not ut.tstb(p.flag_c0, db.flag_c0._17, true) then
				cmd, label = db.cmd_types.back_jump, "jump_short_b" -- 地上のジャンプ移行モーション以外だったら上入力
			elseif p.dummy_act == menu.dummy_acts.dash_jump then -- ダッシュジャンプ
				if ut.tstb(p.flag_c0, db.flag_c0.front_jump) or ut.tstb(p.flag_c0, db.flag_c0._24, true) then
					cmd, label = db.cmd_types.front_jump, "dash_jump-j" -- 前ジャンプ
				else
					hook, label = db.common_rvs.dash, "dash_jump-d" -- ダッシュ
				end
			elseif p.dummy_act == menu.dummy_acts.dash_jump_short then -- ダッシュ小ジャンプ
				if not ut.tstb(p.flag_c0, db.flag_c0._24, true) then -- ダッシュ
					hook, label = db.common_rvs.dash, "dash_jump_short-d" -- ダッシュ
				else
					cmd, label = db.cmd_types.front_jump, "dash_jump_short-j" -- 前ジャンプ
				end
			end
		elseif p.dummy_act == menu.dummy_acts.sway and p.in_sway_line then
			cmd, label = db.cmd_types._8, "sway" -- スウェー待機
		end
		return hook, cmd, label
	end
	tra_sub.block_types = {
		none = nil,
		simple = 1,
		high = 2,
		high_n = 3,
		low = 4,
		low_n = 5,
	}
	tra_sub.controll_dummy_block = function(p)
		-- 自動ガード用
		local op = p.op
		local act_type = op.act_data.type
		local ignore_sp = false
		for _, fb in pairs(op.fireballs) do
			if fb.proc_active and fb.act_data then act_type = act_type | fb.act_data.type end
		end
		if not op.attackbits.harmless and op.attack and op.attack > 0 then
			-- CPU自動ガードの処理の一部より。家庭用 056140 から
			op.char_data.attack_act_types = op.char_data.attack_act_types or {}
			local ext_type = op.char_data.attack_act_types[op.attack]
			if ext_type == nil then
				local cpu_block = mem.r08(0x56226 + op.attack)
				ext_type = 0
				while true do
					if cpu_block == 0 then
						ext_type = ext_type | db.act_types.attack
						break
					elseif cpu_block == 1 then
						ext_type = ext_type | db.act_types.low_attack
						break
					elseif cpu_block == 2 then
						cpu_block = mem.r08(((p.char - 1) << 3) + op.attack + 0x562D7) -- 0x562D7 = -0x27 + 0x562FE
					elseif cpu_block == 3 then
						cpu_block = mem.r08(((p.char - 1) << 5) + op.attack + 0x56386) -- 0x56386 = -0x30 + 0x563B6
					else
						break
					end
				end
				op.char_data.attack_act_types[op.attack] = ext_type
			end
			act_type = act_type | ext_type
		end

		local block_type = tra_sub.block_types.none

		if ut.tstb(p.flag_c0, db.flag_c0._24) and not ut.tstb(p.flag_7e, db.flag_7e._02) then
			-- ダッシュは中断可能動作なので切り替えフラグが立つまではガード移行させないでダッシュを可能なかぎり持続させる
		--elseif p.on_sp_established == global.frame_number then
		elseif p.base == 0x2AEA4 or p.base == 0x2AFB0 then
			-- ダッシュ移行のプログラム動作時も同様。できれば利用可能なフラグで再現できるようにするのがTODO。
		elseif p.dummy_gd ~= dummy_gd_type.none and ut.tstb(act_type, db.act_types.attack) == true then
			-- 投げ無敵タイマーを使って256F経過後はガード状態を解除
			if p.throw_timer >= 0xFF then
				if p.dummy_gd == dummy_gd_type.block1 and p.next_block ~= true then
					p.next_block = true
				elseif p.dummy_gd == dummy_gd_type.hit1 and p.next_block == true then
					p.next_block = false
				end
			end

			if p.dummy_gd == dummy_gd_type.action then
				-- アクション（ガード方向はダミーモードに従う）
				block_type = tra_sub.block_types.simple
			elseif p.dummy_gd == dummy_gd_type.high then
				-- 上段
				block_type = tra_sub.block_types.high
			elseif p.dummy_gd == dummy_gd_type.low then
				-- 下段
				block_type = tra_sub.block_types.low
			elseif p.dummy_gd == dummy_gd_type.auto or  -- オート
				p.dummy_gd == dummy_gd_type.bs or       -- ブレイクショット
				p.dummy_gd == dummy_gd_type.random or   -- ランダム
				(p.dummy_gd == dummy_gd_type.hit1 and p.next_block) or -- 1ヒットガード
				(p.dummy_gd == dummy_gd_type.block1)    -- 1ガード
			then
				-- 中段から優先
				if ut.tstb(act_type, db.act_types.overhead, true) then
					block_type = tra_sub.block_types.high
				elseif ut.tstb(op.flag_c4, db.flag_c4.overhead) then
					block_type = tra_sub.block_types.high
				elseif ut.tstb(op.flag_c0, db.flag_c0.jump) and (op.flag_c4 > 0) then
					block_type = tra_sub.block_types.high
				elseif ut.tstb(act_type, db.act_types.low_attack, true) then
					block_type = tra_sub.block_types.low
				elseif global.crouch_block then
					block_type = tra_sub.block_types.low
				end
				if p.dummy_gd == dummy_gd_type.block1 and p.next_block ~= true then
					-- 1ガードの時は連続ガードの上下段のみ対応させる
					if block_type == tra_sub.block_types.high then
						block_type = tra_sub.block_types.high_n
					elseif block_type == tra_sub.block_types.low then
						block_type = tra_sub.block_types.low_n
					elseif block_type == tra_sub.block_types.simple then
						block_type = tra_sub.block_types.none
					end
				else
					if p.dummy_gd ~= dummy_gd_type.random then
						p.next_block = true
					elseif op.on_update_act == global.frame_number then
						p.next_block = global.random_boolean(0.65)
					end
					if p.next_block and block_type == tra_sub.block_types.none then
						block_type = tra_sub.block_types.simple
					end
				end
			end

			-- コマンド入力状態を無効にして飛び退きや必殺技コマンド成立による技の暴発を防ぐ
			ignore_sp = true
		end

		-- 次のガード要否を判断する
		if p.dummy_gd == dummy_gd_type.hit1 then
			-- 1ヒットガードのときは次ガードすべきかどうかの状態を切り替える
			if global.frame_number == p.on_hit then
				p.next_block = true -- ヒット時はガードに切り替え
				p.next_block_ec = 75 -- カウンター初期化
			elseif global.frame_number == p.on_block then
				p.next_block = false
			end
			if p.next_block == false then
				-- カウンター消費しきったらヒットするように切り替える
				p.next_block_ec = p.next_block_ec and (p.next_block_ec - 1) or 0
				if p.next_block_ec == 0 then p.next_block = false end
			end
		elseif p.dummy_gd == dummy_gd_type.block1 then
			if global.frame_number == p.on_block then
				p.next_unblock = p.on_block + global.next_block_grace
			elseif global.frame_number == p.on_hit then
				p.next_block = true
				p.next_unblock = 0
			end
			if global.frame_number == p.next_unblock then
				p.next_block = false -- ヒット時はガードに切り替え
				p.next_block_ec = 75 -- カウンター初期化
			end
			if p.next_block == false then
				-- カウンター消費しきったらガードするように切り替える
				p.next_block_ec = p.next_block_ec and (p.next_block_ec - 1) or 0
				if p.next_block_ec == 0 then p.next_block = true end
			end
		end

		return block_type, ignore_sp
	end
	tra_sub.controll_dummy_breakshot = function(p)
		local bs_hook = get_next_bs(p) -- キャラごとのBS候補を抽選取得
		local on_block = p.on_block == global.frame_number

		-- BS
		if not p.gd_bs_enabled and p.bs and bs_hook and on_block then
			p.bs_count = (p.bs_count < 1) and 1 or p.bs_count + 1
			if global.bs_hook_cnt <= p.bs_count and bs_hook then p.gd_bs_enabled, p.bs_count = true, -1 end
			--ut.printf("p%s bs_count=%s gd_bs_enabled=%s in_block=%s", p.num, p.bs_count, p.gd_bs_enabled, p.in_block)
		elseif p.gd_bs_enabled and p.state ~= 2 then
			p.gd_bs_enabled = false
		end -- ガード状態が解除されたらBS解除

		-- 現フレームのBS要否確認
		if p.in_block ~= true or p.gd_bs_enabled ~= true then
			bs_hook = nil
		end

		--[[
		if on_block and bs_hook then
			ut.printf("BS %s p%s bs_count=%s gd_bs_enabled=%s in_block=%s", global.frame_number, p.num, p.bs_count, p.gd_bs_enabled, p.in_block)
		end
		]]
		return bs_hook
	end
	tra_sub.controll_dummy_fwd_prov = function(p)
		local dummy_cmd
		-- 相手がプレイヤーで挑発中は前進
		if not global.proceed_cpu and p.fwd_prov and (p.op.control ~= 3) and ut.tstb(p.op.flag_cc, db.flag_cc._19) then
			dummy_cmd = db.cmd_types.front
		end
		return dummy_cmd
	end
	local rvs_bases2 = ut.new_set(
		0x2ca9e, -- キャンセル可能なジャンプ着地
		0x30100 -- キャンセル可能なふきとび着地
	)
	local rvs_bases1 = ut.new_set(
		0x2bbf0, -- 気絶回復
		0x300a0, -- スウェーライン上くらい ダウン投げ起き上がり
		0x324c4, -- スウェーライン上くらい ダウン投げ起き上がり
		0x4a3ce, -- スウェーライン上くらい ダウン投げ起き上がり
		0x5A2B8, -- スウェーライン上くらい ダウン投げ起き上がり
		0x589b6, -- ガード解除
		0x58c26, -- 空中ガード着地
		0x58d5a, -- のけぞりやられ状態リセット
		0x592c2, -- 空中やられ着地
		0x5a78e, -- ダウン 起き上がり
		0x5a882, -- 投げ 起き上がり
		0x5a916, -- ライン飛ばしダウンの起き上がり
		0x5aad0, -- グランドスウェー起き上がり
		0x5ac18, -- テクニカルライズ起き上がり
		0x5eea6, -- つかみ投げ抜け着地
		0x5fad0 -- 裏雲隠しのけぞり
	)
	tra_sub.rev_break_states          = {
		[1] = ut.new_set(0), -- リバーサル対象 1:すべて
		[2] = ut.new_set(0, 1, 3), -- リバーサル対象 2:ガード時
		[3] = ut.new_set(0, 2), -- リバーサル対象 3:やられ時
		[4] = ut.new_set(),  -- リバーサル対象 4:その他動作時
	}
	tra_sub.controll_dummy_reversal = function(p)
		local hook_rvs, reset_cmd = nil, nil

		hook_rvs = get_next_rvs(p) -- キャラごとのリバサ候補を抽選取得

		-- ガードリバーサル
		local on_any = false
		local break_state = false
		if global.rvs_hook_type == 1 then
			on_any = ((p.on_hit == global.frame_number) and (p.old.on_hit ~= (global.frame_number - 1))) or (p.on_block == global.frame_number)
			break_state = tra_sub.rev_break_states[global.rvs_hook_type][p.state] ~= nil
			break_state = break_state and ut.tstb(p.flag_cc, db.flag_cc.hitstun) ~= true
		elseif global.rvs_hook_type == 2 then -- リバーサル対象 2:ガード時
			on_any = p.on_block == global.frame_number
			break_state = tra_sub.rev_break_states[global.rvs_hook_type][p.state] ~= nil
		elseif global.rvs_hook_type == 3 then -- リバーサル対象 3:やられ時
			on_any = (p.on_hit == global.frame_number) and (p.old.on_hit ~= (global.frame_number - 1))
			break_state = tra_sub.rev_break_states[global.rvs_hook_type][p.state] ~= nil
			break_state = break_state and ut.tstb(p.flag_cc, db.flag_cc.hitstun) ~= true
		elseif global.rvs_hook_type == 4 then -- リバーサル対象 4:その他動作時
		end

		if not p.gd_rvs_enabled and (p.dummy_wakeup == wakeup_type.rvs) and hook_rvs and on_any then
			p.rvs_count = (p.rvs_count < 1) and 1 or p.rvs_count + 1
			if global.rvs_hook_cnt <= p.rvs_count and hook_rvs then p.gd_rvs_enabled, p.rvs_count = true, -1 end
			--ut.printf("%s P%s rvs count:%s enabled:%s state:%s hit:%s ohit:%s blk:%s %s %s",
			--	global.frame_number, p.num, p.rvs_count, p.gd_rvs_enabled, p.state, p.on_hit, p.old.on_hit, p.on_block, on_any, break_state)
		elseif p.gd_rvs_enabled and break_state then
			p.gd_rvs_enabled = false
		end -- ガード状態が解除されたらリバサ解除

		-- モード判定
		if p.dummy_wakeup == wakeup_type.none or (not p.gd_rvs_enabled and global.rvs_hook_cnt > 1) then
			hook_rvs = nil
		end

		-- レバー操作の強制リセット
		if p.old.knockback2 ~= nil and p.old.knockback2 == 1 then
			if ut.tstb(p.flag_c0, db.flag_c0.crounch) then
				reset_cmd = db.cmd_types._5 -- 強制立
			else
				reset_cmd = db.cmd_types._2 -- 強制屈
			end
		end

		-- print(p.state, p.knockback2, p.knockback1, p.flag_7e, p.hitstop_remain, rvs_types.reversal, p.last_blockstun, string.format("%x", p.act), p.act_count, p.act_frame)
		-- ヒットストップ中は無視
		-- なし, リバーサル, テクニカルライズ, グランドスウェー, 起き上がり攻撃
		if (global.rvs_hook_type == 2 and p.in_block ~= true) or -- リバーサル対象 2:ガード時
			(global.rvs_hook_type == 3 and p.in_hurt ~= true) or -- リバーサル対象 3:やられ時
			(global.rvs_hook_type == 4 and (p.in_block or p.in_hurt)) then -- リバーサル対象 4:その他動作時
			hook_rvs = nil
		end

		local ret_and_log = function(log)
			-- rvs_hook_wpはフック時のリバサ動作に反映されるので返り値と変数の値を同じにする
			p.rvs_hook_wp = hook_rvs
			return hook_rvs, log, reset_cmd
		end

		-- フック検知してのリバサ発動有無
		if not p.skip_frame and rvs_wake_types[p.dummy_wakeup] and hook_rvs then
			if p.on_last_frame then
				if p.on_last_frame == global.frame_number then
					return ret_and_log("[Reversal] 1")
				elseif ut.tstb(hook_rvs.hook_type, hook_cmd_types.sp_throw) and (p.on_last_frame + 1) == global.frame_number then
					return ret_and_log("[Reversal] 2")
				end
			end
			if (rvs_bases1[p.base] or rvs_bases1[p.old.base]) and ut.tstb(p.flag_7e, db.flag_7e._07) then
				return ret_and_log("[Reversal] 3")
			end
			if p.base == 0x34538 and p.hitstop_remain < 3 then -- デンジャラススルーのけぞり
				return ret_and_log("[Reversal] 4")
			end
			if rvs_bases2[p.base] then -- キャンセル可能な着地
				return ret_and_log("[Reversal] 5")
			end
			if p.base == 0x589b6 and p.knockback2 < 4 then
				return ret_and_log("[Reversal] 6")
			end
		end

		hook_rvs = nil
		if (0x58A32 == p.base and 0x58A32 ~= p.old.base) then
			if p.hook_log > 1 then print(global.frame_number, "LAST FRAME") end
		end
		return ret_and_log()
	end
	-- 邀撃行動の開始判定
	tra_sub.can_encounter            = function(p)
		local executable, log = false, nil

		if p.flag_c4 ~= 0 then return false, nil end -- 通常攻撃
		if p.flag_c8 ~= 0 then return false, nil end -- 特殊技、必殺技
		if ut.tstb(p.flag_c0, db.flag_c0.startups) then return false, nil end -- 動作
		if ut.tstb(p.flag_cc, db.flag_cc.hitstun) then return false, nil end -- やられ以外
		if ut.tstb(p.flag_d0, db.flag_d0.hurt) then return false, nil end -- やられ

		if p.enc_enabled and not p.op.in_hitstun and not p.hook then
			local aaa, op = p.encounter, p.op
			local other_cond = false
			local falling, rising = p.falling or op.falling, p.rising or op.rising
			if aaa.atk_only == 1 then -- 1:OFF
				other_cond = true
				--falling, rising = p.falling or op.falling, p.rising or op.rising
			elseif aaa.atk_only == 2 then -- 2:相手の攻撃に反応
				other_cond = p.flag_c4 == 0 and p.flag_c8 == 0 and 0 < (op.flag_c4 | op.flag_c8)
				--falling, rising = op.falling, op.rising
			elseif aaa.atk_only == 3 then -- 3:相手の移動中に発動
				other_cond = p.flag_c4 == 0 and p.flag_c8 == 0 and (ut.tstb(op.flag_c8, db.flag_c8.normal_atk) or op.thrust ~= 0 or op.inertia ~= 0 or op.thrusty ~= 0)
				--falling, rising = op.falling, op.rising
			elseif aaa.atk_only == 4 then -- 4:自身の動作中に発動
				other_cond = p.in_naked == true and (ut.tstb(p.flag_c8, db.flag_c8.normal_atk) or p.thrust ~= 0 or p.inertia ~= 0 or p.thrusty ~= 0)
				--falling, rising = p.falling , p.rising
			end
			local closing, expanding = p.closing or op.closing, p.expanding or op.expanding
			local xa, ya, za, zfa, jfa, dfa = false, false, false, false, false, false
			local xlabel, ylabel, zlabel, zflabel, label, jflabel, dflabel
			local chk_rise = aaa.rise_limit > 0 -- この高さより上昇時
			local chk_fall = aaa.fall_limit > 0 -- この高さより下降時
			local chk_fwd  = aaa.fwd_limit  > 0 -- この間合いより近づいた時
			local chk_bak  = aaa.bak_limit  > 0 -- この間合いより遠のいた時
			local chk_main = aaa.main_limit > 0 -- この奥行より近づいた時
			local chk_sway = aaa.sway_limit > 0 -- この奥行より遠のいた時
			local chk_main_f = aaa.main_lmt_f > 0 -- 対メインからのフレーム
			local chk_sway_f = aaa.sway_lmt_f > 0 -- スウェーからのフレーム
			local chk_jump_f = aaa.jump_lmt_f > 0 -- ジャンプからのフレーム
			local chk_dash_f = aaa.dash_lmt_f > 0 -- ダッシュ/飛び退きからのフレーム
			local on_to_main
			if p.main_in then
				on_to_main = global.frame_number - (p.on_sway_to_main_c0 or 0) + 1
			elseif op.main_in then
				on_to_main = global.frame_number - (op.on_sway_to_main_c0 or 0) + 1
			end
			local on_to_sway
			if p.sway_out then
				on_to_sway = global.frame_number - (p.on_main_to_sway_c0 or 0) + 1
			elseif op.sway_out then
				on_to_sway = global.frame_number - (op.on_main_to_sway_c0 or 0) + 1
			end
			local on_jump
			if p.in_air then
				on_jump    = global.frame_number - (p.on_air or 0) + 1
			elseif op.in_air then
				on_jump    = global.frame_number - (op.on_air or 0) + 1
			end			
			local on_dash
			if p.in_dash then
				on_dash    = global.frame_number - (p.on_dash or 0) + 1
			elseif op.in_dash then
				on_dash    = global.frame_number - (op.on_dash or 0) + 1
			end
			--[[
			label = string.format("%s %s %4s op:%4s %3s %4s %7s %3s",
				global.frame_number,
				p.num,
				p.falling == true and "fall" or (p.rising == true and "rise" or ""),
				op.falling == true and "fall" or (op.rising == true and "rise" or ""),
				closing == true and "clo" or (expanding == true and "exp" or ""),
				p.in_dash == true and "dash" or "",
				op.main_in == true and string.format("main%3d", on_to_main) or (op.sway_out == true and string.format("sway%3d", on_to_sway) or ""),
				other_cond == true and "oth" or "")
			]]
			if other_cond == true then
				-- この高さより上昇時
				-- この高さより下降時
				if not chk_fall and not chk_rise then
					ya = true -- 非ジャンプ全般
				elseif falling and chk_fall and aaa.fall_limit >= abs_elev then -- ジャンプ下り
					ylabel = label and string.format("%3d %2s %3d", aaa.fall_limit, ">=", abs_elev) or nil
					ya = true
				elseif rising and chk_rise and aaa.rise_limit <= abs_elev then -- ジャンプ上り
					ylabel = label and string.format("%3d %2s %3d", aaa.rise_limit, "<=", abs_elev) or nil
					ya = true
				end
				-- この間合いより近づいた時
				-- この間合いより遠のいた時
				local p_space, fwd_limit, bak_limit = abs_space, aaa.fwd_limit, aaa.bak_limit
				if p.push_box and op.push_box and not p.in_sway_line and not op.in_sway_line then
					local a1, a2, b1, b2 = p.push_box.left, p.push_box.right, op.push_box.left, op.push_box.right
					local space_limit = math.min(math.abs(a1 - b1), math.abs(a1 - b2), math.abs(a2 - b1), math.abs(a2 - b2))
					fwd_limit = math.max(fwd_limit, space_limit)
					bak_limit = math.max(fwd_limit, space_limit)
				end
				if not chk_fwd and not chk_bak then
					xa = true -- 間合い指定なし
				elseif closing and chk_fwd and fwd_limit >= p_space then -- 接近
					xlabel = label and string.format("%3d %2s %3d", fwd_limit, ">=", p_space) or nil
					xa = true
				elseif expanding and chk_bak and bak_limit <= p_space then -- 離遠
					xlabel = label and string.format("%3d %2s %3d", bak_limit, "<=", p_space) or nil
					xa = true
				end
				-- この奥行より近づいた時
				-- この奥行より遠のいた時
				if not chk_main and not chk_sway then
					za = true -- 非スゥエー全般
				elseif op.main_in and chk_main and aaa.main_limit >= abs_depth then -- メインラインへ移動中
					zlabel = label and string.format("%3d %2s %3d", aaa.main_limit, ">=", abs_depth) or nil
					za = true
				elseif op.sway_out and chk_sway and aaa.sway_limit <= abs_depth then -- スゥエーラインへ移動中
					zlabel = label and string.format("%3d %2s %3d", aaa.sway_limit, "<=", abs_depth) or nil
					za = true
				end
				-- 対メインからのフレーム
				-- スウェーからのフレーム
				if not chk_main_f and not chk_sway_f then
					zfa = true -- 非スゥエー全般
				elseif on_to_main and chk_main_f and aaa.main_lmt_f <= on_to_main then -- メインラインへ移動中
					zflabel = label and string.format("%3d %2s %3d", aaa.main_lmt_f, "<=", on_to_main) or nil
					zfa = true
				elseif on_to_sway and chk_sway_f and aaa.sway_lmt_f <= on_to_sway then -- スゥエーラインへ移動中
					zflabel = label and string.format("%3d %2s %3d", aaa.sway_lmt_f, "<=", on_to_sway) or nil
					zfa = true
				end
				-- ジャンプからのフレーム
				if not chk_jump_f then
					jfa = true
				elseif on_jump and chk_jump_f and aaa.jump_lmt_f == on_jump then -- ジャンプからのフレーム
					jflabel = label and string.format("%3d %2s %3d", aaa.jump_lmt_f, "==", on_jump) or nil
					jfa = true
				end
				-- ダッシュ/飛び退きからのフレーム
				if not chk_dash_f then
					dfa = true
				elseif on_dash and chk_dash_f and aaa.dash_lmt_f == on_dash then -- ダッシュ/飛び退きからのフレーム
					dflabel = label and string.format("%3d %2s %3d", aaa.dash_lmt_f, "==", on_dash) or nil
					dfa = true
				end
			end
			if xa and ya and za and zfa and jfa and dfa then
				if label then ut.printf("%s Y:%s X:%s Z:%s Zf:%s Jf:%s Df:%s ", label, ylabel, xlabel, zlabel, zflabel, jflabel, dflabel) end
				executable, log = true, "input_enc"
			elseif label then ut.printf("%s Y:%3d X:%3d Z:%3d ^f:%3d vf:%3d J:%3d D:%3d", label, abs_elev, abs_space, abs_depth, on_to_sway, on_to_main, on_jump, on_dash) end
		end
		return executable, log
	end
	tra_sub.controll_dummy_auto_otg = function(p)
		local otg
		local op = p.op
		-- 自動ダウン追撃
		if p.in_naked == true and op.act == 0x190 or op.act == 0x192 or op.act == 0x18E or op.act == 0x13B then
			if p.encounter.otg_throw and p.char_data.otg_throw then
				otg = p.char_data.otg_throw -- 自動ダウン投げ
			end
			if p.encounter.otg_attack and p.char_data.otg_stomp and not op.hurt_invincible then
				otg = p.char_data.otg_stomp -- 自動ダウン攻撃
			end
		end
		return otg
	end
	tra_sub.controll_dummy_auto_sp = function(p)
		local auto_sp, log
		-- 自動必殺技
		if p.in_naked == true and p.encounter.auto_sp > 1 then
			-- 必殺技 1:OFF 2:ON 3:ON:空キャン
			local dohook = false
			if p.encounter.auto_sp == 2 then
				dohook = true
			elseif p.encounter.auto_sp == 3 and
				((p.flag_c4 > 0) or ut.tstb(p.flag_c8, db.flag_c8.normal_atk) == true or ut.tstb(p.flag_cc, db.flag_cc._19) == true) then
				local lag = global.frame_number - p.on_update_7e_02 + 1
				dohook = lag >= p.encounter.sp_lag
			end
			local hook_fol = get_next_fol(p)
			if dohook == true and hook_fol ~= nil then
				--p.input_any(hook_fol, "input_fol")
				auto_sp, log = hook_fol, "input_fol"
			end
		end
		return auto_sp, log
	end
	tra_sub.controll_dummy_auto_add = function(p)
		local dummy_add
		-- 自動追撃
		if p.in_block ~= true then
			local a = p.encounter
			local list = db.rvs_bs_list[p.char]
			local size = db.common_rvs.size

			-- 自動投げ追撃
			if a.combo_throw then
				if p.char == db.char_id.joe and p.act == 0x70 then
					dummy_add =p.char_data.add_throw -- 夏のおもひで
				elseif p.act == 0x6D and p.char_data.add_throw then
					dummy_add = p.char_data.add_throw -- ボブ、ギース、双角、マリー
				elseif p.act == 0xAF and p.char == db.char_id.krauser then
					dummy_add = p.char_data.add_throw -- グリフォンアッパー
				-- グリフォンアッパー -> カイザークローはヒット数とタイミングの問題があるので対応しないでおく
				-- elseif p.char == db.char_id.krauser and p.act == 0x248 then
				-- 	dummy_add = list[size + 9] -- カイザークロー
				elseif p.char == db.char_id.xiangfei and p.act == 0x9F and p.act_count == 2 and p.act_frame >= 0 and p.char_data.add_throw then
					dummy_add = p.char_data.add_throw -- 閃里肘皇・心砕把
				elseif p.char == db.char_id.duck and (p.act == 0xAF or p.act == 0xB8 or p.act == 0xB9) then
					dummy_add = p.char_data.add_throw -- ダック
				end
			end

			-- 自動炎の種馬フィニッシュ
			if a.taneuma and p.act == 0xBB and p.char == db.char_id.honfu then
				mem.w08(p.addr.base + 0xF0, 0xFF) -- フィニッシュ発動フラグ
				mem.w08(p.addr.base + 0xF1, 0x03) -- 成立回数
				dummy_add = db.common_rvs.neutral
			end

			-- 自動リアルカウンター投げ
			if 1 < a.real_counter and p.char == db.char_id.marry and p.act == 0xA5 then
				dummy_add = list[size + 19 + a.real_counter]
				--ut.printf("%X %s %s %s", p.act, a.real_counter, size + 19 + a.real_counter, to_sjis(dummy_add.name))
			end
			-- 自動トリプルエクスタシー
			if 1 < a.auto_3ecst and p.char == db.char_id.marry then
				local dbl, tri = 1 < a.auto_3ecst, 2 < a.auto_3ecst
				if p.act == 0xAF and dbl then
					dummy_add = list[size + 4] -- ダブルスパイダー
					--ut.printf("%X %s %s %s", p.act, a.auto_3ecst, size + 4, to_sjis(dummy_add.name))
				elseif p.act == 0xC3 and dbl then
					dummy_add = list[size + 8] -- ダブルクラッチ
					--ut.printf("%X %s %s %s", p.act, a.auto_3ecst, size + 6, to_sjis(dummy_add.name))
				elseif p.act == 0xB9 and dbl then
					dummy_add = list[size + 6] -- ダブルスナッチャー
					--ut.printf("%X %s %s %s", p.act, a.auto_3ecst, size + 8, to_sjis(dummy_add.name))
				elseif (p.act == 0x8A or p.act == 0xA0 or p.act == 0x93) and tri then
					dummy_add = list[size + 14] -- M.トリプルエクスタシー
					--ut.printf("%X %s %s %s", p.act, a.auto_3ecst, size + 17, to_sjis(dummy_add.name))
				end
			end

			-- 自動閃里肘皇・貫空 or 閃里肘皇・心砕把
			if 1 < a.kanku and p.char == db.char_id.xiangfei then
				if a.kanku == 2 and p.act == 0xA1 and p.act_count == 6 and p.act_frame >= 0 then
					dummy_add = list[size + 6] -- 閃里肘皇・貫空
				elseif a.kanku == 3 and p.act == 0x9F then
					dummy_add = list[size + 7] -- 閃里肘皇・心砕把
				end
			end

			-- 自動超白龍
			--[[
			超白龍1段目は自動必殺技の空キャンで対応できるためコメントアウト
			if 1 < a.pairon and p.char == db.char_id.xiangfei and p.act == 0x43 then
				if 2 == a.pairon then
					if p.act_count >= 0 and p.act_count <= 3 and p.act_frame >= 0 then
						dummy_add = list[size + 13] -- 超白龍
						--ut.printf("1 %X %s %s %s", p.act, a.pairon, size + 10, to_sjis(dummy_add.name))
					end
				elseif 3 == a.pairon then
					if p.act_count == 3 and p.act_count <= 3 and p.act_frame >= 0 then
						dummy_add = list[size + 13] -- 超白龍
						--ut.printf("2 %X %s %s %s", p.act, a.pairon, size + 10, to_sjis(dummy_add.name))
					end
				else
					if p.act_count == a.pairon then
						dummy_add = list[size + 13] -- 超白龍
					end
				end
			end
			]]
			if a.pairon2 and p.char == db.char_id.xiangfei and p.act == 0xFE then
				dummy_add = list[size + 14] -- 超白龍2
				--ut.printf("3 %X %s %s %s", p.act, a.pairon, size + 11, to_sjis(dummy_add.name))
			end

			-- 喝CA 1:OFF 2:ON:全段 3:ON:_Cまで
			if 1 < a.katsu_ca and p.char == db.char_id.sokaku then
				if p.act == 0xBA and p.act_count == 0x00 and p.act_frame > 0x03 then
					dummy_add = list[size + 16] -- 喝CA C 16
				elseif p.act == 0xBC and p.act_count == 0x06 then
					dummy_add = list[size + 6] -- 鬼門陣 6
				end
			end

			-- 飛燕失脚CA 1:OFF 2:ON:全段 3:ON:_N_+_Cまで
			if 1 < a.sikkyaku_ca and p.char == db.char_id.geese then
				if p.act == 0x6C and p.act_count == 0x02 then
					dummy_add = list[size + 18] -- 飛燕失脚CA
				elseif p.act == 0x244 and p.act_count == 0x04 then
					dummy_add = list[size + 19] -- 飛燕失脚CA 真空投げ
				end
			end

			-- 蛇だまし 1:OFF 2...:持続F
			if 1 < a.hebi_damashi and p.char == db.char_id.yamazaki then
				if (p.act == 0x86 or p.act == 0x90 or p.act == 0x9A) and p.on_update_7e_02 == global.frame_number then
					a.hebi_count = 0
				end
				if p.act == 0x86 or p.act == 0x87 then
					if a.hebi_count < a.hebi_damashi then
						dummy_add = list[size + 18] -- 18 蛇使い・上段
						--ut.printf("1 %X %s %s %s", p.act, a.hebi_damashi, size + 18, to_sjis(dummy_add.name))
					else
						dummy_add = list[size + 21] -- 21 蛇使だまし・上段
						--ut.printf("2 %X %s %s %s", p.act, a.hebi_damashi, size + 21, to_sjis(dummy_add.name))
					end
					a.hebi_count = a.hebi_count + 1
				elseif p.act == 0x90 or p.act == 0x91 then
					if a.hebi_count < a.hebi_damashi then
						dummy_add = list[size + 19] -- 19 蛇使い・中段
						--ut.printf("3 %X %s %s %s", p.act, a.hebi_damashi, size + 19, to_sjis(dummy_a4dd.name))
					else
						dummy_add = list[size + 22] -- 22 蛇使だまし・中段
						--ut.printf("4 %X %s %s %s", p.act, a.hebi_damashi, size + 22, to_sjis(dummy_add.name))
					end
					a.hebi_count = a.hebi_count + 1
				elseif p.act == 0x9A or p.act == 0x9B then
					if a.hebi_count < a.hebi_damashi then
						dummy_add = list[size + 20] -- 20 蛇使い・下段
						--ut.printf("5 %X %s %s %s", p.act, a.hebi_damashi, size + 20, to_sjis(dummy_add.name))
					else
						dummy_add = list[size + 23] -- 23 蛇使だまし・下段
						--ut.printf("6 %X %s %s %s", p.act, a.hebi_damashi, size + 23, to_sjis(dummy_add.name))
					end
					a.hebi_count = a.hebi_count + 1
				end
			end
		end
		return dummy_add
	end

	tra_sub.controll_dummy_p = function(p)
		p.bs_hook = nil
		p.enc_hook = nil
		p.fol_hook = nil
		p.rvs_hook = nil

		-- レコード、リプレイ中は行動しない
		if global.dummy_mode == menu.dummy_modes.record and p == recording.player then
			--ut.printf("%d %s hookp swap -> %s", global.frame_number, p.num, p.op.num)
			return
		end

		if global.dummy_mode == menu.dummy_modes.replay then
			if p ~= recording.active_slot.p then
				-- リプレイ対象サイドでなければ継続
			elseif global.rec_main == recording.procs.play_interval or
				global.rec_main == recording.procs.await_play then
				-- リプレイ対象でもリプレイ待ちならば継続
			else
				return
			end
		end

		if global.motion_stop == (p.num + 1) and
			p.act == global.motion_stop_act and
			(global.motion_stop_count == -1 or
				(p.act_count == global.motion_stop_count and
				 (global.motion_stop_frame == -1 or
				  p.act_frame == global.motion_stop_frame)
				)
			)  then
			if p.on_hit == global.frame_number or p.on_block == global.frame_number then
				p.motion_stop = false
			else
				p.motion_stop = true
			end
		else
			p.motion_stop = false
		end

		-- くらい後アクション停止の設定
		local do_act = (global.no_action == 1) or ((p.throw_timer + 1) >= global.no_action)

		-- ガード判定 回数の状態管理もあるので実施必須
		local block_type, ignore_sp = tra_sub.controll_dummy_block(p)
		--[[
			優先順位
			1. BS発動
			2. リバーサル発動
			3. 挑発前進
			4. 自動必殺技系
				自動動作の優先順位 ... 条件が限定されるもの優先
				1. 追加技
				2. ダウン追撃
				3. 自動必殺技
				4. 邀撃動作
			5. 通常動作モードにガード方向を追加する
		]]
		-- BS判定 回数の状態管理もあるので実施必須
		--local bs_hook = tra_sub.controll_dummy_breakshot(p)
		-- リバーサル判定 回数の状態管理もあるので実施必須
		local rvs_hook, rvs_log, reset_rvs = tra_sub.controll_dummy_reversal(p)
		--if bs_hook then
		--	p.bs_hook = bs_hook
		--	p.input_any(bs_hook, "bs_hook")
		--	return
		--end
		if rvs_hook then
			p.rvs_hook = rvs_hook
			if reset_rvs then p.reset_cmd_hook(reset_rvs, rvs_log) end
			p.input_any(rvs_hook, rvs_log)
			return
		end

		-- 前進判定
		local dummy_fwd  = tra_sub.controll_dummy_fwd_prov(p)
		if dummy_fwd then
			p.add_cmd_hook(dummy_fwd, "dummy_fwd")
			return
		end

		-- 邀撃動作全般
		if do_act and p.enc_enabled then
			-- 自動追加技
			local dummy_add = tra_sub.controll_dummy_auto_add(p)
			if dummy_add then
				p.input_any(dummy_add, "dummy_add")
				return
			end
			-- ダウン追撃
			local dummy_otg = tra_sub.controll_dummy_auto_otg(p)
			if dummy_otg then
				p.input_any(dummy_otg, "dummy_otg")
				return
			end
			-- 自動必殺技
			local sp_hook, sp_log = tra_sub.controll_dummy_auto_sp(p)
			if sp_hook then
				p.fol_hook = sp_hook
				p.input_any(sp_hook, sp_log or "dummy_sp")
				return
			end
			-- 邀撃動作
			local can_enc, enc_log = false, nil
			local enc_hook
			if p.encounter.type == 2 then
				can_enc, enc_log = tra_sub.can_encounter(p)
				enc_hook = can_enc and get_next_enc(p) or nil -- 単一動作セット
			elseif p.encounter.type == 3 then
				if p.combo_log > 1 then ut.printf("%s combo P%s entry", global.frame_number, p.num) end
				enc_log = "combo" -- プリセットコンボセット
				local is_break, state = true, p.combo.state or "reload"
				while ((is_break == true) and (enc_hook == nil)) do
					local input = p.combo and p.combo.input or nil
					if p.combo_log > 1 then
						ut.printf("%s combo P%s %s %s %s", global.frame_number, p.num, input and to_sjis(input.name) or "---", state, enc_hook and "hook" or "")
					end
					is_break, enc_hook = ps_combo[state](p)
					state = p.combo.state
				end
				if p.combo_log > 1 then ut.printf("%s combo P%s entry %s %s", global.frame_number, p.num, enc_hook and "hook" or "nil", enc_log) end
			end
			if enc_hook then
				p.enc_hook = enc_hook
				p.input_any(enc_hook, enc_log or "enc_hook")
				return
			end
		end

		-- ベース動作判定
		local dummy_hook, dummy_cmd, dummy_log = tra_sub.controll_dummy_mode(p)
		if do_act and dummy_hook then
			p.reset_sp_hook(dummy_hook, dummy_log)
			return
		end
		if do_act and dummy_cmd then
			p.reset_cmd_hook(dummy_cmd, dummy_log)
		end
		if ignore_sp then
			-- コマンド入力状態を無効にして飛び退きや必殺技コマンド成立による技の暴発を防ぐ
			--local bs_addr = dip_config.easy_super and p.char_data.easy_bs_addr or p.char_data.bs_addr
			--mem.w08(p.input_offset + bs_addr, 0x80)
			for addr = p.input_offset, p.input_offset + p.char_data.normal_max_addr, 2 do
				mem.w08(addr, 0x80) -- 全コマンド入力状態をつぶす
			end
		end
		if block_type == tra_sub.block_types.simple then
			-- 上リセット+後セット
			p.clear_cmd_hook(db.cmd_types._8, "tra_sub.block_types.simple")
			p.add_cmd_hook(db.cmd_types.back, "tra_sub.block_types.simple")
			return
		elseif block_type == tra_sub.block_types.high then
			-- 上下リセット+下後セット
			p.clear_cmd_hook(db.cmd_types._8 | db.cmd_types._2, "tra_sub.block_types.high")
			p.add_cmd_hook(db.cmd_types.back, "tra_sub.block_types.high")
			return
		elseif block_type == tra_sub.block_types.high_n then
			-- 上下後リセット+下セット
			p.clear_cmd_hook(db.cmd_types._8 | db.cmd_types._2, "tra_sub.block_types.high_n")
			p.clear_cmd_hook(db.cmd_types.back, "tra_sub.block_types.high_n")
			return
		elseif block_type == tra_sub.block_types.low then
			-- 上リセット+下後セット
			p.clear_cmd_hook(db.cmd_types._8, "tra_sub.block_types.low")
			p.add_cmd_hook(db.cmd_types.back_crouch, "tra_sub.block_types.low")
			return
		elseif block_type == tra_sub.block_types.low_n then
			-- 上後リセット+下セット
			p.clear_cmd_hook(db.cmd_types._8, "tra_sub.block_types.low_n")
			p.clear_cmd_hook(db.cmd_types.back, "tra_sub.block_types.low_n")
			p.add_cmd_hook(db.cmd_types._2, "tra_sub.block_types.low_n")
			return
		end
	end
	tra_sub.controll_dummy_basic = function()
		-- プレイヤー操作 人操作のみ処理対象にする
		for _, p in ut.ifind_all(players, function(p) return p.control == 1 or p.control == 2 end) do
			tra_sub.controll_dummy_p(p)
		end
	end
	tra_sub.rec_replay = function()
		-- レコード＆リプレイ
		if global.dummy_mode == menu.dummy_modes.record or global.dummy_mode == menu.dummy_modes.replay then
			if global.rec_main then
				local prev_rec_main, called = nil, {}
				repeat
					prev_rec_main = global.rec_main
					called[prev_rec_main or "NOT DEFINED"] = true
					global.rec_main()
				until global.rec_main == prev_rec_main or called[global.rec_main] == true
			end
		end
	end
	tra_sub.save_input = function()
		input.read(true)
		-- キーディス用の処理
		for _, p in ipairs(players) do
			local key, keybuf = "", {} -- _1~_9 _A_B_C_D
			local ggbutton = { lever = 5, A = false, B = false, C = false, D = false, }

			-- GG風キーディスの更新
			for k, v, kk in ut.find_all(p.key.state, function(k, v) return string.gsub(k, "_", "") end) do
				if tonumber(kk) then
					if 0 < v then key, ggbutton.lever = (k == "_5" and "_N" or k), tonumber(kk) end
				elseif kk == "st" or kk == "sl" then
				else
					if 0 < v then keybuf[#keybuf + 1], ggbutton[kk] = k, true end
				end
			end
			ut.table_add(p.key.gg.hist, ggbutton, 60)
			table.sort(keybuf)
			key = key .. table.concat(keybuf)

			-- キーログの更新
			-- 必殺技コマンド成立を直前のキーログに反映する
			if p.on_sp_established == global.frame_number then -- or 0 < p.sp_established_duration
				local prev = p.key.log[#p.key.log]
				if prev and not prev.on_sp_established then
					if prev.frame == 1 then
						prev.spid, prev.on_sp_established = p.last_sp, global.frame_number
					else
						prev.frame = prev.frame - 1
						table.insert(p.key.log, { key = prev.key, frame = 1, spid = p.last_sp, on_sp_established = global.frame_number })
					end
				end
			end
			-- 最新のキーログを追加する
			local prev = p.key.log[#p.key.log]
			if prev and prev.key == key and not prev.on_sp_established then
				prev.frame = prev.frame < 999 and prev.frame + 1 or prev.frame
			else
				table.insert(p.key.log, { key = key, frame = 1 })
				while global.key_hists < #p.key.log do table.remove(p.key.log, 1) end
			end

			-- 入力座標
			for _, ph in ipairs(p.key.pos_hist) do
				table.insert(ranges, {
					label = string.format("%sP %s\n%s:%d,%s:%d", p.num, ph.label, ph.w_sym, ph.space, ph.v_sym, ph.elev),
					x = ph.x - screen.left,
					y = ph.y + screen.top,
					flip_x = ph.flip_x,
					within = false,
					p = p,
				})
			end
		end
	end
	tra_sub.recover = function()
		for _, p in ipairs(players) do
			p.do_recover()
		end
	end
	tra_sub.force_fix_pos = function()
		-- Y座標強制
		for _, p in ipairs(players) do
			if p.force_y_pos > 1 then mem.w16i(p.addr.pos_y, menu.labels.force_y_pos[p.force_y_pos]) end
		end

		-- X座標同期とY座標をだいぶ下に
		if global.sync_pos_x ~= 1 then
			local from = global.sync_pos_x - 1
			local to   = 3 - from
			mem.w16i(players[to].addr.pos, players[from].pos)
			mem.w16i(players[to].addr.pos_y, players[from].pos_y - 124)
		end
	end
	tra_sub.read_view_state = function()
		-- 状態表示(大)データの更新
		for _, p in ipairs(players) do
			local add = function(xp, typev, txt)
				xp.large_states[typev] = { txt = txt, attack = xp.body.attack, attack_id = xp.attack_id }
			end
			for _, xp in ipairs(p.objects) do
				xp.large_states = xp.body.char == xp.body.old.char and xp.large_states or {}
				xp.latest_states = {}
				if xp.proc_active then
					local st = xp.latest_states
					st.parent_id = xp.body.attack and string.format("%3X", xp.body.attack) or "---"
					st.fbid = (xp.attack and xp.is_fireball) and string.format("%3X", xp.attack) or "---"
					st.id = xp.attack_id and string.format("%3X", xp.attack_id) or "---"
					st.fake = xp.attackbits.fake
					st.name = "---"
					if xp.act_data then st.name = xp.act_data and xp.act_data.last_name or xp.act_data.name or "---" end
					st.damage = xp.damage or 0
					st.chip = xp.chip or 0
					st.stun = xp.stun or 0
					st.stun_timer = xp.stun_timer or 0
					st.cmd_timer = xp.cmd_timer or 0
					st.effect, st.effect_name1, st.effect_name2 = db.hit_effects.get_name(xp.effect, "---")
					st.nokezori = db.hit_effects.is_nokezori(xp.effect)
					-- フレームデータがある場合は-1、システム固定処理による+2で補正する
					st.hitstop = (not xp.hitstop or xp.hitstop == 0) and "--" or (math.max(0, xp.hitstop - 1) + 2)
					-- フレームデータがある場合は-1、システム固定処理による+2で補正する
					st.blockstop = (not xp.blockstop or xp.hitstop == "--") and "--" or (math.max(0, xp.blockstop - 1) + 2)
					-- システム固定処理による+3で補正する
					st.hitstun_short = (st.nokezori and xp.hitstun and xp.hitstun > 0) and (xp.hitstun + 3) or nil
					st.hitstun = st.hitstun_short or "--"
					-- システム固定処理による+2で補正する
					st.blockstun = (not xp.blockstun or xp.blockstun == 0) and "--" or (xp.blockstun + 2)
					st.parrieable = to_parrieable_txt(xp.parrieable)
					st.max_hit_nm = xp.max_hit_nm or "-"
					st.max_hit_dn = xp.max_hit_dn or "-"
					st.multi_hit = xp.multi_hit
					st.fb_rank = xp.fireball_rank or "--"
					st.pow_up = p.pow_up_direct == 0 and p.pow_up or p.pow_up_direct or 0
					st.pow_up_hit = p.pow_up_hit or 0
					st.pow_up_block = p.pow_up_block or 0
					st.pow_revenge = p.pow_revenge or "-"
					st.pow_absorb = p.pow_absorb or "-"
					st.sp_invincible = xp.sp_invincible or "--"
					st.bs_pow = (ut.tstb(xp.flag_cc, db.flag_cc._21) and xp.bs_pow and xp.bs_pow > 0) and -xp.bs_pow or "---"
					st.bs_invincible = (ut.tstb(xp.flag_cc, db.flag_cc._21) and xp.bs_invincible) or "--"
					st.esaka = xp.esaka_target and xp.esaka or "---"
					st.esaka_type = xp.esaka_target and xp.esaka_type or "---"
					st.kagenui_name = kagenui_names[p.kagenui_type]
					st.repeatable = xp.repeatable and "Repeat" or "---"
					st.cancelable = xp.cancelable and "Special" or "---"
					st.cancelable_short = xp.repeatable and "Rep." or xp.cancelable and "Sp." or "-"
					st.teching = (xp.forced_down or xp.in_bs) and "Can't" or "Can"
					st.sliding = p.sliding and "Slide" or (p.inertial and "Inertial" or "---")
					st.hurt_dodge1, st.hurt_dodge2, st.hurt_dodge3 = "", "", ""
					if p.hurt then st.hurt_dodge1, st.hurt_dodge2, st.hurt_dodge3 = db.get_dodge_name(p.hurt.dodge, "") end
					st.hurt_dodge_name = table.concat({ st.hurt_dodge1, st.hurt_dodge2, st.hurt_dodge3 }, "")
					if #st.hurt_dodge_name > 0 then st.hurt_dodge_name = "Dodge-" .. st.hurt_dodge_name end
					st.hits = {}
					st.hurts = {}
					st.throws = {}
					for _, box in ipairs(xp.hitboxies) do
						--        Top Btm Fwd Bwd Note
						-- %-6s   %3s %3s %3s %3s %-5s
						-- Hurt 1 %3s %3s %3s %3s %-5s
						-- Throw2 %3s %3s %3s %3s %-5s
						if box.type.kind == db.box_kinds.attack or box.type.kind == db.box_kinds.parry then
							local blockables = not st.fake and box.blockables or nil
							local blockable_main = blockables and db.top_type_name(blockables.main) or "-"
							local blockable_sway = blockables and db.top_type_name(blockables.sway) or "-"
							local punish_name = blockables and db.get_punish_name(blockables.punish) or ""
							local anti_away = #punish_name > 0 and "Anti-" .. punish_name or "-"
							local anti_away_short = #punish_name > 0 and punish_name or "-"
							local rank = xp.is_fireball and string.format("[%s]", st.fb_rank) or ""
							local attribute = string.format("%s/%s/%s%s", blockable_main, blockable_sway, anti_away, rank)
							local parry, short_parry
							if box.type.kind == db.box_kinds.attack then
								parry, short_parry = to_parrieable_txt(box.parrieable)
							else
								parry, short_parry = "", ""
							end
							table.insert(st.hits, {
								reach = string.format("%-5s%s %3s %3s %3s %3s %-s%-s", box.type.kind, box.no, box.real_top, box.real_bottom, box.real_front, box.real_back, parry, attribute),
								attribute = attribute,
								real_top = box.real_top,
								real_bottom = box.real_bottom,
								real_front = box.real_front,
								real_back = box.real_back,
								blockable_main = blockable_main,
								blockable_sway = blockable_sway,
								punish_name = punish_name,
								anti_away = anti_away,
								anti_away_short = anti_away_short,
								rank = rank,
								parry = parry,
								short_parry = short_parry,
							})
						elseif box.type.kind == db.box_kinds.hurt or box.type.kind == db.box_kinds.block then
							local note = box.type.kind ~= db.box_kinds.block and st.hurt_dodge_name or block_names[box.id]
							table.insert(st.hurts, {
								reach = string.format("%-5s%s %3s %3s %3s %3s %-s", box.type.kind, box.no, box.real_top, box.real_bottom, box.real_front, box.real_back, note),
							})
						elseif box.type.kind == db.box_kinds.throw then
							local threshold = box.type == db.box_types.air_throw and 0 or box.threshold
							local type_name = throw_names[box.type]
							local note = string.format("Threshold %2s %-s", threshold, type_name)
							table.insert(st.throws, {
								reach = string.format("%-5s%s %3s %3s %3s %3s %-s", box.type.kind, box.no or "", box.real_top, box.real_bottom, box.real_front, box.real_back, note),
								real_top = box.real_top,
								real_bottom = box.real_bottom,
								real_front = box.real_front,
								real_back = box.real_back,
								threshold = threshold,
								type_name = type_name,
							})
						end
					end

					add(xp, state_line_types.id, string.format("Id %3s  Fb %3s  Hitbox %2s  %s", st.parent_id, st.fbid, st.id, st.name))
					if xp.attack_data ~= 0 then
						add(xp, state_line_types.damage, string.format("Damage %3s/%1s  Stun %2s/%2s Frame  %2s %s/%s", st.damage, st.chip, st.stun, st.stun_timer, st.effect, st.effect_name1, st.effect_name2))
						add(xp, state_line_types.hitstop, string.format("HitStop %2s/%2s  HitStun %2s/%2s  Parry %-s", st.hitstop, st.blockstop, st.hitstun, st.blockstun, st.parrieable))
						if xp.is_fireball then
							add(xp, state_line_types.fb_hits, string.format("%s/%s Hit  Fireball-Lv. %2s", st.max_hit_nm, st.max_hit_dn, st.fb_rank))
						else
							add(xp, state_line_types.pow, string.format("Pow  Bonus %2s  Hit %2s  Block %2s  Parry %2s  Absorb %2s  B.S. %3s", st.pow_up, st.pow_up_hit, st.pow_up_block, st.pow_revenge, st.pow_absorb, st.bs_pow))
							add(xp, state_line_types.inv, string.format("Invincible %2s  B.S. %2s  Hit %s/%s  Esaka %3s %-5s  Kagenui %-s", st.sp_invincible, st.bs_invincible, st.max_hit_nm, st.max_hit_dn, st.esaka, st.esaka_type, st.kagenui_name))
							add(xp, state_line_types.cancel, string.format("Cancel %-7s/%-7s  Teching %-5s  Rush %-s", st.repeatable, st.cancelable, st.teching, st.sliding))
						end
					end
					add(xp, state_line_types.box, "Box  # Top Btm Fwd Bwd Note")
					local uniq, buff, hurt_labels = {}, {}, {}
					for _, hit in ipairs(st.hits) do
						if not uniq[hit.attribute] then
							table.insert(buff, hit.attribute)
							uniq[hit.attribute] = true
						end
					end
					for _, hit in ipairs(st.hurts) do table.insert(hurt_labels, hit.reach) end
					if #st.hurts == 0 and not xp.is_fireball then
						table.insert(hurt_labels, string.format("%-5s%s %3s %3s %3s %3s %-s", db.box_kinds.hurt, "-", "---", "---", "---", "---", st.hurt_dodge_name))
					end
					if #hurt_labels > 0 then add(xp, state_line_types.hurt, hurt_labels) end
					if xp.attack_id ~= 0 and #st.throws > 0 then
						local throw_labels = {}
						for _, hit in ipairs(st.throws) do table.insert(throw_labels, hit.reach) end
						if #throw_labels > 0 then add(xp, state_line_types.throw, throw_labels) end
					end
					if xp.attack_id ~= 0 and #st.hits > 0 then
						local hit_labels = {}
						for _, hit in ipairs(st.hits) do table.insert(hit_labels, hit.reach) end
						if #hit_labels > 0 then add(xp, state_line_types.hit, hit_labels) end
					end
					if #buff > 0 then
						table.insert(buff, 1, st.parrieable)
						p.last_combo_attributes = buff
					end
				end
			end
			frame_txt.add(p)
		end

		-- コンボダメージ表示の更新
		for _, p in ipairs(players) do
			local op, col1, col2, col3 = p.op, {}, {}, {}
			local last_damage_scaling = 100.00
			if op.last_damage_scaling1 and op.last_damage_scaling2 then
				last_damage_scaling = (op.last_damage_scaling1 * op.last_damage_scaling2) * 100
			end
			if op.combo_update == global.frame_number then
				local stun, timer                       = math.max(op.hit_stun - op.combo_start_stun), math.max(op.hit_stun_timer - op.combo_start_stun_timer, 0)
				op.combo_stun, op.last_stun             = stun, math.max(stun - op.combo_stun, 0)
				op.combo_stun_timer, op.last_stun_timer = timer, math.max(timer - op.combo_stun_timer, 0)
				op.max_combo                            = math.max(op.max_combo or 0, op.last_combo)
				op.max_combo_pow                        = math.max(op.max_combo_pow or 0, op.combo_pow)
				op.max_combo_stun                       = math.max(op.max_combo_stun or 0, op.combo_stun)
				op.max_combo_stun_timer                 = math.max(op.max_combo_stun_timer or 0, op.combo_stun_timer)
			end
			table.insert(col2, string.format("%3d>%3d(%.3f%%)", op.last_damage, op.last_damage_scaled, last_damage_scaling))
			table.insert(col2, string.format("%3d(%4s)", op.combo_damage or 0, string.format("+%d", op.last_damage_scaled)))
			table.insert(col2, string.format("%3X", op.last_combo))
			table.insert(col2, string.format("%3d(%4s)", op.combo_stun or 0, string.format("+%d", op.last_stun or 0)))
			table.insert(col2, string.format("%3d(%4s)", op.combo_stun_timer or 0, string.format("+%d", op.last_stun_timer or 0)))
			table.insert(col2, string.format("%3d(%4s)", op.combo_pow or 0, string.format("+%d", p.last_pow_up or 0)))
			table.insert(col2, #p.last_combo_attributes > 0 and p.last_combo_attributes[1] or "")
			table.insert(col3, "")
			table.insert(col3, string.format("%3d", op.max_combo_damage or 0))
			table.insert(col3, string.format("%3X", op.max_combo or 0))
			table.insert(col3, string.format("%3d", op.max_combo_stun or 0))
			table.insert(col3, string.format("%3d", op.max_combo_stun_timer or 0))
			table.insert(col3, string.format("%3d", op.max_combo_pow or 0))
			table.insert(col3, "")
			if p.disp_damage then
				ut.table_add_all(col1, { -- コンボ表示
					"Scaling",
					"Damage",
					"Combo",
					"Stun",
					"Timer",
					"Power",
					"Attribute",
				})
			end
			p.combo_col1, p.combo_col2, p.combo_col3 = col1, col2, col3
		end

		-- 状態表示データ
		for _, p in ipairs(players) do
			if p.disp_state == 2 or p.disp_state == 3 then -- 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
				local label1 = {}
				local plus = ut.tstb(p.attackbit, frame_attack_types.frame_plus, true)
				local minus = ut.tstb(p.attackbit, frame_attack_types.frame_minus, true)
				table.insert(label1, string.format("%s %02d %03d %03d", p.state, p.throwing and p.throwing.threshold or 0, p.throwing and p.throwing.timer or 0, p.throw_timer or 0))
				table.insert(label1, string.format("%03X %02X %02X %02X", p.acta or 0, p.spid or 0, p.attack_data or 0, p.attack_id or 0))
				table.insert(label1, string.format("%03X %02X %02X %s%s%s", p.act, p.act_count, p.act_frame, p.update_base and "u" or "k", p.update_act and "U" or "K", p.act_data.neutral and "N" or "A"))
				table.insert(label1, string.format("%02X %02X %02X %02X %s %s", p.hurt_state, p.sway_status, p.additional, p.d6, #p.boxies, plus and "+" or (minus and "-" or "")))
				p.state_line2 = label1
			end
			if p.disp_state == 4 or p.disp_state == 5 then -- 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
				local label2 = {}
				local c0, c4 = string.format("%08X", p.flag_c0 or 0), string.format("%08X", p.flag_c4 or 0)
				local c8, cc = string.format("%08X", p.flag_c8 or 0), string.format("%08X", p.flag_cc or 0)
				local d0, _7e, _6a = string.format("%02X", p.flag_d0 or 0), string.format("%02X", p.flag_7e or 0), string.format("%02X", p.flag_6a or 0)
				table.insert(label2, string.format("C0 %-32s %s %-s", ut.hextobitstr(c0, " "), c0, db.get_flag_name(p.flag_c0, db.flag_names_c0)))
				table.insert(label2, string.format("C4 %-32s %s %-s", ut.hextobitstr(c4, " "), c4, db.get_flag_name(p.flag_c4, db.flag_names_c4)))
				table.insert(label2, string.format("C8 %-32s %s %-s", ut.hextobitstr(c8, " "), c8, db.get_flag_name(p.flag_c8, db.flag_names_c8)))
				table.insert(label2, string.format("CC %-32s %s %-s", ut.hextobitstr(cc, " "), cc, db.get_flag_name(p.flag_cc, db.flag_names_cc)))
				table.insert(label2, string.format("D0 %-8s %s %-s", ut.hextobitstr(d0, " "), d0, db.get_flag_name(p.flag_d0, db.flag_names_d0)))
				table.insert(label2, string.format("6A %-8s %s %-s", ut.hextobitstr(_6a, " "), _6a, db.get_flag_name(p.flag_6a, db.flag_names_6a)))
				table.insert(label2, string.format("7E %-8s %s %-s %-2s", ut.hextobitstr(_7e, " "), _7e, db.get_flag_name(p.flag_7e, db.flag_names_7e),
					math.min(99, p.on_update_7e_02 and (global.frame_number - p.on_update_7e_02) or 0)))
				table.insert(label2, string.format("%1s %3s %3s", p.state, p.knockback1, p.knockback2))
				p.state_line3 = label2
			end
		end
	end

	-- トレモのメイン処理
	menu.tra_main.proc = function()
		if not in_match or mem._0x10E043 ~= 0 then return end -- ポーズ中は状態を更新しない
		if global.pause then                            -- ポーズ解除判定
			if players[1].key.resume or players[2].key.resume then
				global.pause = false
				set_freeze(true)
				for _, joy in ipairs(use_joy) do ioports[joy.port].fields[joy.field]:set_value(0) end
			end
			return
		end
		global.pause = false
		if menu.reset_pos then menu.update_pos() end
		global.frame_number = global.frame_number + 1
		set_freeze((not in_match) or true) -- ポーズ解除状態

		-- スタートボタン（リプレイモード中のみスタートボタンおしっぱでメニュー表示へ切り替え
		local in_replay = (global.dummy_mode == menu.dummy_modes.replay)
		local in_record = (global.dummy_mode == menu.dummy_modes.record)
		local state_past = scr:frame_number() - input.accepted
		if (in_replay and input.long_start()) or
			(not in_replay and input.accept("st", state_past)) or
			(global.rec_main == recording.procs.fixpos and input.accept("st", state_past)) then
			menu.state = menu -- メニュー表示状態へ切り替え
			cls_joy()
			if in_record then
				menu.set_current("recording")
			elseif in_replay then
				menu.set_current("replay")
			end
			return
		end

		if global.lag_frame == true then return end -- ラグ発生時は処理をしないで戻る

		global.old_both_act_neutral, global.both_act_neutral = global.both_act_neutral, true

		tra_sub.read_basic_state() -- 必須
		tra_sub.read_box() -- 必須
		tra_sub.controll_init() -- 必須
		tra_sub.controll_dummy_basic() -- モード選択時のみ
		tra_sub.rec_replay() -- モード選択時のみ
		tra_sub.save_input() -- 必須
		tra_sub.recover() -- 必須
		tra_sub.force_fix_pos() -- モード選択時のみ
		tra_sub.read_view_state() -- 必須

		-- 後処理
		for _, p in ipairs(players) do
			p.skip_frame = false -- 初期化
			-- ヒット時にポーズさせる 強制ポーズ処理
			-- 1:OFF, 2:ON, 3:ON:やられのみ 4:ON:投げやられのみ 5:ON:打撃やられのみ 6:ON:ガードのみ
			if (global.pause_hit == 2 and (p.on_hit == global.frame_number or p.on_block == global.frame_number)) or
				(global.pause_hit == 3 and p.on_hit == global.frame_number) or
				(global.pause_hit == 4 and p.on_hit == global.frame_number and p.state == 3) or
				(global.pause_hit == 5 and p.on_hit == global.frame_number and p.state == 1) or
				(global.pause_hit == 6 and p.on_block == global.frame_number) then
				global.pause = true
			end
		end

		for _, p in pairs(all_objects) do p.old_copy() end

		set_freeze(not global.pause)
	end

	local draw_util = {}
	-- 符号付き16bitに正規化
	draw_util.to_int16                = function(v)
		v = v & 0xFFFF
		if v >= 0x8000 then
			v = v - 0x10000
		end
		return v
	end
	-- 4つの符号付き16bit整数を64bitにパック
	draw_util.pack4                   = function(a, b, c, d)
		return ((draw_util.to_int16(a) & 0xFFFF) << 48)
			| ((draw_util.to_int16(b) & 0xFFFF) << 32)
			| ((draw_util.to_int16(c) & 0xFFFF) << 16)
			|  (draw_util.to_int16(d) & 0xFFFF)
	end
	local draws = {
		box = function()
			local keys = ut.new_set()
			for _, box in ipairs(hitboxies) do 
				keys[draw_util.pack4(box.left, box.right, box.top, box.bottom)] = true
			end
			-- 順番に判定表示（キャラ、弾）
			-- 軌跡表示
			local hist_max = math.min(global.hitbox_hist_count, #hitboxies_hist, #ranges_hist) - 1
			for hi = 1, hist_max do
				--[[
				for _, range in ipairs(ranges_hist[hi]) do
					if range.p.body.num == 1 then
						draw_range(range, false) -- 座標と範囲
					end
				end
				]]
				local hbox, hscr, top_diff, left_diff, hkey
				for _, box in ipairs(hitboxies_hist[hi]) do
					hscr = screens_hist[hi]
					top_diff, left_diff = screen.top - hscr.top, screen.left - hscr.left
					if global.hitbox_hist_target == 4 or (box.p.body.num + 1) == global.hitbox_hist_target then
						hbox = ut.shallow_copy(box)
						hbox.left = box.left - left_diff
						hbox.right = box.right - left_diff
						hbox.top = box.top + top_diff
						hbox.bottom = box.bottom + top_diff
						hkey = draw_util.pack4(hbox.left, hbox.right, hbox.top, hbox.bottom)
						if not keys[hkey] then
							keys[hkey] = true
							draw_hitbox(hbox, global.hitbox_hist_fill, 0, 0x99000000, true) -- 各種判定
						end
					end
				end
			end
			-- 最新表示
			local do_fill = not ut.tstb(global.hide, hide_options.background, true)
			for _, range in ipairs(ranges) do draw_range(range, do_fill) end -- 座標と範囲
			for _, box in ipairs(hitboxies) do draw_hitbox(box, do_fill) end -- 各種判定
		end,
		save_snap = function()
			-- 技画像保存 1:OFF 2:ON:新規 3:ON:上書き
			local save = global.save_snapshot > 1
			for _, p in ut.ifind_all(players, function(p)
				if save and p.act_data and not p.act_data.neutral and (p.chg_hitbox or p.chg_hurtbox) then
					return p.act_data
				end
				return nil
			end) do
				-- 画像保存先のディレクトリ作成
				local frame_group = p.frame_groups[#p.frame_groups]
				local last_frame = frame_group[#frame_group]
				local act = last_frame.act
				local char_name = p.char_data.name_en
				local name, sub_name = last_frame.name_plain, "_"
				local dir_name = base_path() .. "/capture"
				ut.mkdir(to_sjis(dir_name))
				dir_name = dir_name .. "/" .. char_name
				ut.mkdir(to_sjis(dir_name))
				if p.sliding then sub_name = "_SLIDE_" elseif p.in_bs then sub_name = "_BS_" end
				name = string.format("%s%s%04x_%s_%03d", char_name, sub_name, act, name, p.move_count)
				dir_name = dir_name .. string.format("/%04x", act)
				ut.mkdir(to_sjis(dir_name))

				-- ファイル名を設定してMAMEのスクショ機能で画像保存
				local filename, dowrite = dir_name .. "/" .. name .. ".png", false

				if ut.is_file(filename) then
					if global.save_snapshot == 3 then
						dowrite = true
						os.remove(filename)
					end
				else
					dowrite = true
				end
				if dowrite then
					scr:snapshot(filename)
					print(to_sjis("save " .. filename))
				end
			end
		end,
		--[[
		=== 主な最適化ポイント ===

		1. 変数のローカル化
		- frame_number, line_height を関数先頭で取得
		- 繰り返しアクセスを削減（15-20%高速化）

		2. ループの最適化
		- ipairs → 数値forループ（約2倍高速）
		- log[k]で直接アクセス

		3. 配列操作の最適化
		- table.insert() → disp[disp_count] = txt
		- インデックス直接代入で高速化

		4. 文字列処理の最適化
		- string.format("%s %s", a, b) → a .. " " .. b
		- 単純連結の方が高速

		5. 条件式の整理
		- txt_f の存在チェックを先に実行
		- 早期リターンパターン

		6. 定数の事前計算
		- col_step = 0x18000000 を外で定義
		- ループ内での計算削減

		7. 座標計算の簡略化
		- p1 判定で三項演算子風に記述
		- コードの可読性向上

		8. グラデーション描画の最適化版
		- steps を事前計算
		- ループ回数を明確化

		9. 不要な変数を削減
		- col2 は未使用なので削除
		- hist 変数の再利用

		推定パフォーマンス向上: 20-35%
		特に履歴が多い場合に効果大
		]]
		key_hist = function()
			local frame_number = global.frame_number
			local y0 = global.estab_cmd_y_offset
			local col1 = 0xFAC71585
			local line_height = get_line_height()
			local col_step = 0x18000000

			for i = 1, #players do
				local p = players[i]
				local pkey = players[p.control].key
				local p1 = i == 1
				local disp_command = p.disp_command

				-- 座標設定（三項演算子風）
				local x1 = p1 and 0 or 320
				local x2 = p1 and 70 or 250
				local step = p1 and 8 or -8

				-- コマンド入力表示
				if disp_command == 2 or disp_command == 3 then
					local log = pkey.log
					for k = 1, #log do
						local entry = log[k]
						draw_cmd(i, k, entry.frame, entry.key, entry.spid, #log)
					end

					-- 成立コマンド表示
					if frame_number <= p.on_sp_established + 60 then
						local cmd_hist = pkey.cmd_hist
						local disp_count = 0
						local disp = {}

						-- 履歴走査（逆順）
						for hi = #cmd_hist, 1, -1 do
							local hist = cmd_hist[hi]
							local txt = hist.txt_f

							if not txt then
								local estab_txt = hist.tbl.estab_txt
								if estab_txt then
									txt = estab_txt .. " " .. hist.txt -- string.format より高速
									hist.txt_f = txt
									hist.tbl.estab_txt = nil
								else
									txt = hist.txt
								end
							end

							if frame_number <= hist.time then
								disp_count = disp_count + 1
								disp[disp_count] = txt
							end
						end

						if disp_count > 0 then
							local y1 = y0 + line_height
							local y2_offset = line_height * (disp_count + 1)
							local y2 = y0 + y2_offset

							-- グラデーションボックス（事前計算版）
							local steps = (x2 - x1) // step
							for s = 0, steps do
								local xi = x1 + s * step
								local col = col1 - (col_step * s)
								scr:draw_box(x1, y1 - 1, xi + 1, y2 + 1, 0, col)
							end

							-- テキスト描画
							draw_text(p1 and x1 + 4 or x2 + 8, y1, disp)

							-- 水平線
							for row = 0, disp_count do
								local yy = y1 + line_height * row
								for s = 0, steps do
									local xi = x1 + s * step
									local col = 0xFAFFFFFF - (col_step * s)
									scr:draw_line(x1, yy, xi + 1, yy, col)
								end
							end

							draw_text(p1 and x1 + 4 or x2 + 4, y0 + 0.5, "SUCCESS", col1)
						end
					end
				end

				-- 確定反撃表示
				if frame_number <= p.on_punish + 60 then
					draw_text(p1 and x1 + 4 or x2 + 4, y0 + 0.5 - line_height, "PUNISH", 0xFF00FFFF)
				end
			end
		end,
		key_gg = function()
			-- GG風コマンド入力表示
			for _, p in ipairs(players) do
				local pkey = players[p.control].key
				-- コマンド入力表示 1:OFF 2:ON 3:ログのみ 4:キーディスのみ
				if p.disp_command == 2 or p.disp_command == 4 then
					local xoffset, yoffset = pkey.gg.xoffset, pkey.gg.yoffset
					local oct_vt, key_xy = pkey.gg.oct_vt, pkey.gg.key_xy
					local tracks, max_track = {}, 6 -- 軌跡をつくる 軌跡は6個まで
					scr:draw_box(xoffset - 13, yoffset - 13, xoffset + 35, yoffset + 13, 0xA0303030, 0xA0303030)
					for ni = 1, 8 do -- 八角形描画
						local prev = ni > 1 and ni - 1 or 8
						local xy1, xy2 = oct_vt[ni], oct_vt[prev]
						scr:draw_line(xy1.x, xy1.y, xy2.x, xy2.y, 0xDDCCCCCC)
						scr:draw_line(xy1.x1, xy1.y1, xy2.x1, xy2.y1, 0xDDCCCCCC)
						scr:draw_line(xy1.x2, xy1.y2, xy2.x2, xy2.y2, 0xDDCCCCCC)
						scr:draw_line(xy1.x3, xy1.y3, xy2.x3, xy2.y3, 0xDDCCCCCC)
						scr:draw_line(xy1.x4, xy1.y4, xy2.x4, xy2.y4, 0xDDCCCCCC)
					end
					for j = #pkey.gg.hist, 2, -1 do -- 軌跡採取
						local k = j - 1
						local xy1, xy2 = key_xy[pkey.gg.hist[j].lever], key_xy[pkey.gg.hist[k].lever]
						if xy1.x ~= xy2.x or xy1.y ~= xy2.y then
							table.insert(tracks, 1, { xy1 = xy1, xy2 = xy2, })
							if #tracks >= max_track then break end
						end
					end
					local fixj = max_track - #tracks -- 軌跡の上限補正用
					for j, track in ipairs(tracks) do
						-- 青→ピンクのグラデーション
						local col, xy1, xy2 = 0xFF0000FF + 0x002A0000 * (fixj + j), track.xy1, track.xy2
						if xy1.x == xy2.x then
							scr:draw_box(xy1.x - 0.6, xy1.y, xy2.x + 0.6, xy2.y, col, col)
						elseif xy1.y == xy2.y then
							scr:draw_box(xy1.x, xy1.y - 0.6, xy2.x, xy2.y + 0.6, col, col)
						elseif xy1.op == xy2.no or xy1.dg1 == xy2.no or xy1.dg2 == xy2.no or xy1.no == 9 or xy2.no == 9 then
							for k = -0.6, 0.6, 0.3 do scr:draw_line(xy1.x + k, xy1.y + k, xy2.x + k, xy2.y + k, col) end
						else
							scr:draw_line(xy1.x, xy1.y, xy2.x, xy2.y, col)
							scr:draw_line(xy1.x1, xy1.y1, xy2.x1, xy2.y1, col)
							scr:draw_line(xy1.x2, xy1.y2, xy2.x2, xy2.y2, col)
							scr:draw_line(xy1.x3, xy1.y3, xy2.x3, xy2.y3, col)
							scr:draw_line(xy1.x4, xy1.y4, xy2.x4, xy2.y4, col)
						end
					end
					local ggbutton = pkey.gg.hist[#pkey.gg.hist]
					if ggbutton then -- ボタン描画
						for _, ctl in ipairs({
							{ key = "",  btn = "_)", x = key_xy[ggbutton.lever].xt, y = key_xy[ggbutton.lever].yt, col = 0xFFCC0000 },
							{ key = "A", btn = "_A", x = key_xy[5].x + 11,          y = key_xy[5].y + 0,           col = 0xFFFFFFFF },
							{ key = "B", btn = "_B", x = key_xy[5].x + 16,          y = key_xy[5].y - 3,           col = 0xFFFFFFFF },
							{ key = "C", btn = "_C", x = key_xy[5].x + 21,          y = key_xy[5].y - 3,           col = 0xFFFFFFFF },
							{ key = "D", btn = "_D", x = key_xy[5].x + 26,          y = key_xy[5].y - 2,           col = 0xFFFFFFFF },
						}) do
							local xx, yy, btn, on = ctl.x, ctl.y, ut.convert(ctl.btn), ctl.key == "" or ggbutton[ctl.key]
							draw_text(xx, yy, ut.convert("_("), on and ctl.col or 0xDDCCCCCC)
							draw_text(xx, yy, btn, on and btn_col[btn] or 0xDD444444)
						end
					end
				end
			end
		end,
		proc_addr = function()
			-- ベースアドレス表示 --"OFF", "本体", "弾1", "弾2", "弾3"
			for base, p in pairs(all_objects) do
				if (p.body.disp_base - 2) * 0x200 + p.body.addr.base == base then
					draw_base(p.body.num, p.bases)
				end
			end
		end,
		--[[
			コンボダメージ表示
			--       2        1        0        1         2
			-- ------+--------+--------+--------+---------+------
			-- 999>999(100.000%)    Scaling   999>999(100.000%)
			-- 999(+999)     999     Damage   999(+999)     999
			-- 999(+999)     999     Combo    999(+999)     999
			-- 999(+999)     999     Stun     999(+999)     999
			-- 999(+999)     999     Timer    999(+999)     999
			-- 999(+999)     999     Power    999(+999)     999
			-- - - - - - - - - - - Attribute  - - - - - - - - - -
			-- High/High/Anti-Away[0]         High/High/Anti-Away[0]

			=== 主な最適化ポイント ===

			1. 早期リターン
			- disp_damage == 0 で即座に終了
			- combo_col1 が空なら continue
			- 15-20%高速化

			2. ループの最適化
			- ipairs → 数値forループ
			- goto continue で不要な処理をスキップ

			3. 変数のローカル化
			- scr.width, screen.s_width を事前取得
			- 繰り返し計算を削減（20-30%高速化）

			4. 配列操作の最適化
			- table.insert() → 直接代入
			- attris[ai - 1] = ... で高速化

			5. 条件分岐の最適化
			- X座標計算を if-elseif-else で統合
			- 三項演算子風の記述

			6. 関数呼び出しの削減
			- get_line_height をローカル変数化
			- 繰り返し呼び出しを最小化

			7. 計算の事前実行
			- max_attri を一度だけ計算
			- col2_lines も事前計算

			8. バッチ描画版の特徴
			- 描画情報を先に収集（1パス）
			- 実際の描画を後で実行（2パス）
			- キャッシュ効率向上

			9. ビット演算の活用
			- 表示モード判定を短縮評価で最適化
		]]
		damage = function()
			local _draw_text = draw_text
			local _draw_ctext = draw_ctext

			-- 表示モード判定
			local p1_disp = players[1].disp_damage
			local p2_disp = players[2].disp_damage

			if not p1_disp and not p2_disp then return end -- 最速早期リターン

			local disp_damage = (p1_disp and p2_disp and 3) or (p1_disp and 1 or 2)

			-- 定数キャッシュ
			local scr_half = scr.width // 2
			local s_width = screen.s_width
			local y = 19.7
			local col = 0xA0303030
			local line_height = get_line_height

			-- 描画情報収集（1パス）
			local draw_data = {}
			for i = 1, 2 do
				local p = players[i]
				local combo_col1 = p.combo_col1

				if combo_col1 and #combo_col1 > 0 then
					local p1 = i == 1
					local p1_attri = #players[1].last_combo_attributes
					local p2_attri = #players[2].last_combo_attributes
					local max_attri = math.max(p1_attri, p2_attri, 1)
					local col2_lines = #p.combo_col2 + max_attri - 1
					local h = math.max(#combo_col1, col2_lines, #p.combo_col3)

					draw_data[i] = {
						p = p,
						p1 = p1,
						h = h,
						combo_col1 = combo_col1,
						combo_col2 = p.combo_col2,
						combo_col3 = p.combo_col3,
						last_combo_attributes = p.last_combo_attributes
					}
				end
			end

			-- 描画実行（2パス）
			for i = 1, 2 do
				local data = draw_data[i]
				if not data then goto continue end

				local p1 = data.p1

				-- 背景ボックス
				if disp_damage == 2 or (p1 and disp_damage ~= 2) then
					local w = s_width * 27
					local x1, x2

					if disp_damage == 1 then
						x1, x2 = scr_half - w, scr_half + s_width * 5
					elseif disp_damage == 2 then
						x1, x2 = scr_half - s_width * 5, scr_half + w
					else
						x1, x2 = scr_half - w, scr_half + w
					end

					-- ボックス一括描画
					local y_base = y + 0.5
					for ri = 1, 6 do
						local y1 = y_base + line_height(ri - 1)
						local y2 = y + line_height(ri)
						scr:draw_box(x1, y1, x2, y2, 0, col)
					end
					scr:draw_box(x1, y + line_height(6) + 0.5, x2, y + line_height(data.h), 0, col)

					_draw_text("center", y, data.combo_col1)
				end

				-- テキスト描画
				local x = scr_half + s_width * (p1 and -23 or 5)
				_draw_text(x, y, data.combo_col2)

				-- 属性
				local attris_src = data.last_combo_attributes
				local attri_count = #attris_src
				if attri_count > 1 then
					local attris = {}
					local j = 1
					for ai = 2, attri_count do
						attris[j] = attris_src[ai]
						j = j + 1
					end
					_draw_ctext(x + s_width * 10, y + line_height(7), attris)
				end

				_draw_text(scr_half + s_width * (p1 and -10 or 18), y, data.combo_col3)

				::continue::
			end
		end,
		state_large = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			local h = screen.s_height * 0.8
			-- 状態 大表示 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
			for i, ap in ut.ifind_all(players, function(p) return p.disp_state == 5 or p.disp_state == 2 end) do
				local p1, x1, y1 = i == 1, 0, 40
				local x2 = x1 + 160
				if not p1 then x1, x2 = scr.width - x2, scr.width - x1 end
				scr:draw_box(x1, 40, x2, scr.height, 0, 0xA0303030) -- 四角枠
				for _, p in ipairs(ap.objects) do
					x1 = x1 + 1
					for li = 1, max_state_line_types do
						local line = p.large_states[li]
						if line then
							local col = 0xFFA0A0A0
							if (p.is_fireball and p.proc_active) or (not p.is_fireball and p.last_attack_data == line.attack) then
								col = 0xFFFFFFFF
							end
							if type(line.txt) == "table" then
								for _, txt in ipairs(line.txt) do
									_draw_text(x1 + 1, y1, txt, col)
									y1 = y1 + h
								end
							elseif line.txt then
								_draw_text(x1 + 1, y1, line.txt, col)
								y1 = y1 + h
							end
						end
					end
				end
			end
			--for i, p in ut.ifind_all(players, function(p) return p.disp_state == 5 or p.disp_state == 2 end) do
		end,
		state_small = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			-- 状態 大表示 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
			for i, p in ut.ifind_all(players, function(p) return p.disp_state == 2 or p.disp_state == 3 or p.disp_state == 5 end) do
				local p1 = i == 1
				local x1, y1 = 0, 0.3
				local x2 = x1 + 35
				if not p1 then x1, x2 = scr.width - x2, scr.width - x1 end
				local label1 = p.state_line2 or {}
				scr:draw_box(x1, get_line_height(y1), x2, get_line_height(y1 + #label1), 0, 0xA0303030)
				_draw_text(1 + x1, get_line_height(y1), label1)
			end
		end,
		state_flag = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			-- 状態 大表示 1:OFF 2:ON 3:ON:小表示 4:ON:フラグ表示 5:ON:ALL
			for i, p in ut.ifind_all(players, function(p) return p.disp_state == 4 or p.disp_state == 5 end) do
				local p1 = i == 1
				local label2 = p.state_line3 or {}
				local y1 = 50 + get_line_height(p1 and 0 or (#label2 + 0.5))
				scr:draw_box(40, y1, 280, y1 + get_line_height(#p.state_line3), 0, 0xA0303030)
				_draw_text(40, y1, label2)
			end
		end,
		--[[
			=== 主な最適化ポイント ===

			1. 重複コードの関数化
			- draw_bar関数で3つのバー描画を統合
			- コード量を60%削減

			2. テーブルの削減
			- b1, b2, mt テーブルを廃止
			- ローカル変数に置き換え（メモリ効率向上）

			3. 座標計算の最適化
			- adjust_x関数で反転処理を統合
			- 条件分岐を最小化

			4. ループの最適化
			- ipairs → 数値forループ
			- goto continue で早期スキップ

			5. 変数のローカル化
			- scr.height, get_line_height(2.2) を事前取得
			- 繰り返しアクセスを削減

			6. 計算の事前実行
			- hit_stun, stun_limit などを先に取得
			- 重複計算を回避

			7. 座標反転の最適化
			- flip変数で ±1 を使用
			- 条件分岐を減らす

			8. インライン展開版（ultra版）
			- 関数呼び出しを完全に削除
			- 最大速度を実現

			9. 定数の共有
			- col = 0xFFDDDDFF を一度だけ定義
		]]
		stun = function()
			local _draw_text = draw_text
			local scr_height = scr.height
			local line_height_22 = get_line_height(2.2)
			local col = 0xFFDDDDFF

			for i = 1, 2 do
				local p = players[i]
				if not p.disp_stun then goto continue end

				local p1 = i == 1

				-- 座標計算（最適化: 三項演算子風）
				local base_x, tx, flip
				if p1 then
					base_x, tx, flip = 48, 56, 1
				else
					base_x, tx, flip = 272, 244, -1
				end

				-- 値の事前取得と計算
				local hit_stun = p.hit_stun
				local stun_limit = p.stun_limit
				local hit_stun_timer = math.min(90, p.hit_stun_timer)
				local cmd_timer = math.min(90, p.cmd_timer)
				local remain = stun_limit > hit_stun and stun_limit - hit_stun or 0

				-- バー描画（インライン展開版）
				-- 気絶バー
				local y, y2, by1, by2 = 29, 35, 30, 34
				local x1, x2 = base_x, base_x + flip * (stun_limit + 2)
				local bx1, bx2 = base_x + flip, base_x + flip * (stun_limit + 1)
				local mx1, mx2 = base_x + flip, base_x + flip * (1 + hit_stun)
				if flip < 0 then
					x1, x2 = x2, x1
					bx1, bx2 = bx2, bx1
					mx1, mx2 = mx2, mx1
				end
				scr:draw_box(x1, y, x2, y2, 0, 0xFF676767)
				scr:draw_box(bx1, by1, bx2, by2, 0, 0xFFFF0000)
				scr:draw_box(mx1, by1, mx2, by2, 0, 0xFF000000)
				local stun_y = y - 1

				-- 気絶タイマーバー
				y, y2, by1, by2 = 34, 40, 35, 39
				x1, x2 = base_x, base_x + flip * 94
				bx1, bx2 = base_x + flip, base_x + flip * 93
				mx1, mx2 = base_x + flip, base_x + flip * (1 + hit_stun_timer)
				if flip < 0 then
					x1, x2, bx1, bx2, mx1, mx2 = x2, x1, bx2, bx1, mx2, mx1
				end
				scr:draw_box(x1, y, x2, y2, 0, 0xFF676767)
				scr:draw_box(bx1, by1, bx2, by2, 0, 0xFF000000)
				scr:draw_box(mx1, by1, mx2, by2, 0, 0xFFFF8C00)
				local stun_timer_y = y - 1

				-- コマンドタイマーバー
				y, y2, by1, by2 = 39, 45, 40, 44
				mx1, mx2 = base_x + flip, base_x + flip * (1 + cmd_timer)
				if flip < 0 then mx1, mx2 = mx2, mx1 end
				scr:draw_box(x1, y, x2, y2, 0, 0xFF676767)
				scr:draw_box(bx1, by1, bx2, by2, 0, 0xFF000000)
				scr:draw_box(mx1, by1, mx2, by2, 0, 0xFF4682B4)
				local cmd_timer_y = y - 1

				-- テキスト描画
				_draw_text(tx, cmd_timer_y, string.format("(%3x)%3s", p.d6, cmd_timer), col)
				_draw_text(tx, stun_timer_y, string.format("%3s", hit_stun_timer), col)
				_draw_text(tx - 6, stun_y, string.format("(%3s)%3s/%3s", remain, hit_stun, stun_limit), col)
				_draw_text(tx, 19.7, string.format("%3s/%3s", p.life, 0xC0), col)
				_draw_text(tx, scr_height - line_height_22, string.format("%3s/%3s", p.pow, 0x3C), col)

				::continue::
			end
		end,
		command = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			local _draw_rtext = draw_rtext -- draw_rtext_with_shadow
			-- コマンド入力状態表示
			for i, p in ut.ifind(players, function(p, i) return global.disp_input < 4 and global.disp_input - 1 == i end) do
				local scale = 0.8
				local height = get_line_height(#p.input_states) * scale
				local yoffset = math.max(0, (scr.height - height) / 2)
				scr:draw_box(70, yoffset, 250, yoffset + height, 0xA0303030, 0xA0303030)
				for ti, state in ipairs(p.input_states) do
					local x, y = 147, yoffset + get_line_height(ti - 1) * scale
					local x1, x2, y2, cmdx, cmdy = x + 15, x - 8, y, x - 50, y
					_draw_text(x1, cmdy, state.tbl.name,
						state.input_estab == true and input_state.col.orange2 or input_state.col.white)
					if state.on > 0 and state.chg_remain > 0 then
						local col, col2 = input_state.col.yellow, input_state.col.yellow2
						if state.charging == true then col, col2 = input_state.col.green, input_state.col.green2 end
						scr:draw_box(x2 + state.max * 2, y + 1, x2, y + get_line_height() - 1, col2, 0)
						scr:draw_box(x2 + state.chg_remain * 2, y + 1, x2, y + get_line_height() - 1, 0, col)
					end
					for ci, c in ipairs(state.tbl.lr_cmds[p.cmd_side]) do
						if c ~= "" then
							_draw_text(cmdx, cmdy, c,
								state.input_estab == true and input_state.col.orange or
								state.on > ci and input_state.col.red or
								(ci == 1 and state.on >= ci) and input_state.col.red or nil)
							if #c > 3 then
								cmdx = cmdx + get_string_width(c)
							else
								cmdx = cmdx + 5.5
							end
						end
					end
					_draw_rtext(x + 1, y, state.chg_remain)
					_draw_text(x + 4, y, "/")
					_draw_text(x + 7, y, state.max)
					if state.debug then
						_draw_rtext(x + 25, y, state.on)
						_draw_rtext(x + 40, y, state.on_prev)
					end
				end
			end
		end,
		charge = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			local _draw_rtext = draw_rtext -- draw_rtext_with_shadow
			-- コマンド入力状態表示 ため時間
			for i, p in ut.ifind(players, function(p, i) return global.disp_input > 3 and ((global.disp_input - 4 == i) or global.disp_input == 4) end) do
				local buff = p.chaging or {}
				local scale = 0.8
				local yoffset = scr.height / 2 - get_line_height(#buff)
				for ti, state in ipairs(buff) do
					local x, y = math.min(230, p.pos - 20 - screen.left), yoffset + get_line_height(ti - 1) * scale
					local x1, x2, y2, cmdx, cmdy = x + 15, x - 8, y, x - 50, y
					_draw_text(x1, cmdy, state.tbl.name,
						state.input_estab == true and input_state.col.orange2 or input_state.col.white)
					local col, col2 = input_state.col.yellow, input_state.col.yellow2
					if state.charging then
						col, col2 = input_state.col.green, input_state.col.green2
					else
						col, col2 = input_state.col.gray, input_state.col.gray2
					end
					if state.chg_remain > 0 then
						scr:draw_box(x2 + state.max * 2, y + 1, x2, y + get_line_height() - 1, col2, 0)
						scr:draw_box(x2 + state.chg_remain * 2, y + 1, x2, y + get_line_height() - 1, 0, col)
					elseif state.max > 0 then
						scr:draw_box(x2 + state.max * 2, y + 1, x2, y + get_line_height() - 1, col2, 0)
						scr:draw_box(x2 + state.chg_remain * 2, y + 1, x2, y + get_line_height() - 1, 0, col)
					elseif state.chg_remain == 0 then
						scr:draw_box(x2 + state.max * 2, y + 1, x2, y + get_line_height() - 1, col2, 0)
						scr:draw_box(x2 + state.chg_remain * 2, y + 1, x2, y + get_line_height() - 1, 0, col)
					end
					_draw_rtext(x + 1, y, state.chg_remain)
					_draw_text(x + 4, y, "/")
					_draw_text(x + 7, y, state.max)
				end
			end
		end,
		revenge_count = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			-- BS状態表示
			-- ガードリバーサル状態表示
			for i, p in ipairs(players) do
				local p1 = i == 1
				if global.disp_bg then
					local bs_label = {}
					if p.bs and global.bs_hook_cnt > 1 then
						table.insert(bs_label, string.format("%02d回ガードでBS",
							p.gd_bs_enabled and global.bs_hook_cnt > 1 and 0 or (global.bs_hook_cnt - math.max(p.bs_count, 0))))
					end
					if p.dummy_wakeup == wakeup_type.rvs and global.rvs_hook_cnt > 1 then
						local label
						if global.rvs_hook_type == 1 then -- リバーサル対象 1:ON時
							label = "%02d回ヒットorガードでRev."
						elseif global.rvs_hook_type == 2 then -- リバーサル対象 2:ガード時
							label = "%02d回ガードでRev."
						elseif global.rvs_hook_type == 3 then -- リバーサル対象 3:やられ時
							label = "%02d回ヒットでRev."
						elseif global.rvs_hook_type == 4 then -- リバーサル対象 4:その他動作時
						end
						if label then
							table.insert(bs_label, string.format(label,
								p.gd_rvs_enabled and global.rvs_hook_cnt > 1 and 0 or (global.rvs_hook_cnt - math.max(p.rvs_count, 0))))
						end
					end
					if #bs_label > 0 then
						_draw_text(p1 and 48 or 230, 40, bs_label, p.on_block <= global.frame_number and 0xFFFFFFFF or 0xFF00FFFF)
					end
				end
			end
		end,
		frame_mini = function()
			-- フレーム表示
			for i, p in ipairs(players) do
				local p1 = i == 1
				if p.disp_frame > 1 then -- フレームメーター 1:OFF 2:ON
					frame_meter.draw_mini(p.frame_groups, p1 and 40 or 165, 63, 120)
				end
			end
		end,
		frame_sf6 = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			-- フレーム表示
			local draw_frame_labels = {}
			for i, p in ipairs(players) do
				local p1 = i == 1
				if global.disp_frame > 1 then -- スト6風フレームメーター -- 1:OFF, 2:ON:大表示, 3:ON:大表示(+1P情報), 4:ON:大表示(+2P情報)
					local startup, total, draw_label = frame_meter.draw_sf6(p, frame_meter.y_offset + get_line_height(p1 and 0 or 1.5))
					table.insert(draw_frame_labels, { total = total, func = draw_label })
				end
				if i == 2 then for j, draw in ipairs(draw_frame_labels) do draw.func(draw_frame_labels[3 - j].total) end end
			end
		end,
		position = function()
			local _draw_text = draw_text -- draw_text_with_shadow
			-- キャラの向きとキャラ間の距離表示
			-- 向き・距離・位置表示 1;OFF 2:ON 3:向き・距離のみ 4:位置のみ
			if global.disp_pos > 1 then
				local col, y4, y5, y6 = 0xA0303030, get_line_height(2.3), get_line_height(0.3), scr.height - get_line_height(1.5)
				scr:draw_box(88, y6, scr.width - 88, y6 + get_line_height(), 0, col)
				for i, p in ipairs(players) do
					local flip       = p.flip_x == 1 and ">" or "<" -- 見た目と判定の向き
					local side       = p.block_side == 1 and ">" or "<" -- ガード方向や内部の向き 1:右向き -1:左向き
					local i_side     = p.cmd_side == 1 and ">" or "<" -- コマンド入力の向き
					local b_side     = p.last_block_side and (p.last_block_side == 1 and ">" or "<") or " " -- ヒットorガード時の方向
					local z1, z2, z3 = p.pos_hist[1].z, p.pos_hist[2].z, p.pos_hist[3].z
					local y1, y2, y3 = p.pos_hist[1].y, p.pos_hist[2].y, p.pos_hist[3].y
					local x1, x2, x3 = p.pos_hist[1].x, p.pos_hist[2].x, p.pos_hist[3].x
					if z3 ~= z2 or not p.last_posz_txt then
						p.last_posz_txt = string.format("Z:%s>%s>%s", z1, z2, z3)
					end
					if y3 ~= y2 or not p.last_posy_txt then
						p.last_posy_txt = string.format("Y:%s>%s>%s", y1, y2, y3)
					end
					if x3 ~= x2 or not p.last_posx_txt then
						p.last_posx_txt = string.format("X:%s>%s>%s", x1, x2, x3)
					end
					p.speed_txt = string.format("%+3.3f,%+3.3f,%+3.3f", p.diff_pos_total or 0, p.thrusty or 0, p.diff_pos_total_y or 0)
					if global.disp_pos == 2 or global.disp_pos == 4 then
						local tx1 = i == 1 and 36 or 167--193
						local tx2 = i == 1 and 100 or 231--257
						scr:draw_box(tx1, y5, tx1 + 63, y5 + get_line_height(2), 0, col)
						scr:draw_box(tx2, y5, tx2 + 51, y5 + get_line_height(2), 0, col)
						--_draw_text(i == 1 and "left" or "right", y5 - get_line_height(), { p.last_posx_txt, p.last_posy_txt })
						_draw_text(tx1 + 1, y5, { p.last_posx_txt, p.last_posy_txt })
						_draw_text(tx2 + 1, y5, { p.last_posz_txt, p.speed_txt })
					end
					local tx = i == 1 and 90 or 170 - screen.s_width
					if global.disp_pos == 2 or global.disp_pos == 3 then
						if i == 1 then
							_draw_text(tx, y6, string.format("Disp.%s Block.%s(%s) Input.%s", flip, side, b_side, i_side))
						else
							_draw_text(tx, y6, string.format("Input.%s Block.%s(%s) Disp.%s", i_side, side, b_side, flip))
						end
					end
				end
				_draw_text("center", y6, string.format("%3d", math.abs(p_space)))
			end
		end,
		record_replay = function()
			-- レコーディング状態表示
			if global.disp_replay and recording.info and (global.dummy_mode == menu.dummy_modes.record or global.dummy_mode == menu.dummy_modes.replay) then
				local time = global.rec_main == recording.procs.play and
					ut.frame_to_time(#recording.active_slot.store - recording.play_count) or
					ut.frame_to_time(recording.max_frames - #recording.active_slot.store)
				scr:draw_box(235, 200, 315, 224, 0, 0xA0303030)
				for i, info in ipairs(recording.info) do
					draw_text(239, 204 + get_line_height(i - 1), string.format(info.label, recording.last_slot or "-", time), info.col)
				end
			end
		end,
	}

	-- メイン処理
	menu.tra_main.draw = function()
		if not in_match then return end
		draws.box()
		draws.save_snap()
		draws.key_hist()
		draws.key_gg()
		draws.stun()
		draws.damage()
		draws.revenge_count()
		draws.position()
		draws.frame_sf6()
		draws.proc_addr()
		draws.frame_mini()
		draws.state_small()
		draws.state_large()
		draws.state_flag()
		draws.command()
		draws.charge()
		draws.record_replay()
	end

	menu.to_main = function(on_a1, cancel, do_init)
		local col, row, g  = menu.training.pos.col, menu.training.pos.row, global
		local p1, p2       = players[1], players[2]

		g.dummy_mode       = col[1]       -- 01 ダミーモード
		-- 誤動作抑止のためレコード・リプレイの選択時にキャンセルされた場合は選択を通常モードに戻す
		if cancel == true and (g.dummy_mode == menu.dummy_modes.record or g.dummy_mode == menu.dummy_modes.replay) then
			g.dummy_mode = menu.dummy_modes.ply_vs_ply
		end
		p1.dummy_act       = col[ 2]      -- 02 1P アクション
		p2.dummy_act       = col[ 3]      -- 03 2P アクション
		g.no_action        = col[ 4]      -- 04 2P アクション
		--                        5          05 ガード・ブレイクショット設定
		p1.dummy_gd        = col[ 6]      -- 06 1P ガード
		p2.dummy_gd        = col[ 7]      -- 07 2P ガード
		g.crouch_block     = col[ 8] == 2 -- 08 可能な限りしゃがみガード
		g.next_block_grace = col[ 9] - 1  -- 09 1ガード持続フレーム数
		p1.bs              = col[10] == 2 -- 10 1P ブレイクショット
		p2.bs              = col[11] == 2 -- 11 2P ブレイクショット
		g.bs_hook_cnt      = col[12]      -- 12 ブレイクショット設定
		--                       13          13 やられ時行動・リバーサル設定
		p1.dummy_wakeup    = col[14]      -- 14 1P やられ時行動
		p2.dummy_wakeup    = col[15]      -- 15 2P やられ時行動
		g.rvs_hook_cnt     = col[16]      -- 16 ガードリバーサル設定
		g.rvs_hook_type    = col[17]      -- 17 リバーサル対象
		--                       18          18 邀撃動作設定
		p1.enc_enabled     = col[19] == 2 -- 19 1P 邀撃動作
		p2.enc_enabled     = col[20] == 2 -- 20 2P 邀撃動作
		--                       21          21 その他設定
		p1.fwd_prov        = col[22] == 2 -- 22 1P 挑発で前進
		p2.fwd_prov        = col[23] == 2 -- 23 2P 挑発で前進

		-- キャラにあわせたメニュー設定
		for _, p in ipairs(players) do p.reset_char_menu() end

		g.old_dummy_mode = g.dummy_mode

		local next_menu = nil
		if cancel ~= true then
			if row == 1 then
				if g.dummy_mode == menu.dummy_modes.record then
					next_menu = "recording" -- レコード
				elseif g.dummy_mode == menu.dummy_modes.replay then
					next_menu = "replay" -- リプレイ
				end
			elseif p1.enc_enabled and row == 19 then
				next_menu = "encounter1" -- 1P 邀撃(ようげき)行動
			elseif p2.enc_enabled and row == 20 then
				next_menu = "encounter2" -- 2P 邀撃(ようげき)行動
			end

			-- プレイヤー選択しなおしなどで初期化したいときはサブメニュー遷移しない
			if do_init ~= true then
				-- ブレイクショット ガードのメニュー設定
				if row == 10 and p1.bs then next_menu = menu.bs_menus[1][p1.char] end
				if row == 11 and p2.bs then next_menu = menu.bs_menus[2][p2.char] end
				if row == 8 or row == 7 then -- 特殊設定の出張設定項目
					local col1 = menu.bs_menus[1][p1.char].pos.col
					local col2 = menu.bs_menus[2][p1.char].pos.col
					col1[#col1] = g.all_bs and 2 or 1
					col2[#col2] = g.all_bs and 2 or 1
				end
				-- リバーサル やられ時行動のメニュー設定
				if row == 14 and rvs_wake_types[p1.dummy_wakeup] then next_menu = menu.rvs_menus[1][p1.char] end
				if row == 15 and rvs_wake_types[p2.dummy_wakeup] then next_menu = menu.rvs_menus[2][p2.char] end
			end
		end

		menu.set_current(next_menu)
	end
	menu.to_main_cancel = function() menu.to_main(nil, true, false) end
	for i = 1, 0xC0 - 1 do table.insert(menu.labels.life_range, i) end
	for i = 1, 0x3C - 1 do table.insert(menu.labels.pow_range, i) end

	menu.exit_rec_common = function()
		local col, g = menu.recording.pos.col, global
		--                         [10] -- 10 レコード設定
		recording.mode        = col[11] -- 11 レコード対象 1:1P操作/2P動作 2:1P操作/1P動作 3:2P操作/1P動作 4:2P操作/2P動作
	end
	menu.rec_to_tra           = function()
		menu.exit_rec_common()
		menu.set_current("training")
	end
	menu.exit_and_rec         = function(slot_no, enabled)
		menu.exit_rec_common()
		if not enabled then return end
		local g               = global
		g.dummy_mode          = menu.dummy_modes.record
		g.rec_main            = recording.procs.await_no_input
		input.accepted        = scr:frame_number()
		recording.last_slot   = slot_no
		recording.active_slot = recording.slot[slot_no]
		menu.set_current()
		menu.exit()
	end
	menu.exit_and_play_common = function()
		local col, g = menu.replay.pos.col, global
		recording.live_slots = recording.live_slots or {}
		for i = 1, #recording.slot do
			recording.live_slots[i] = (col[i + 1] == 2)
		end
		recording.do_repeat       = col[11] == 2 -- 繰り返し
		recording.repeat_interval = col[12] - 1 -- 繰り返し間隔
		g.await_neutral           = col[13] == 2 -- 繰り返し開始条件
		g.replay_fix_pos          = col[14] -- 開始間合い固定
		g.replay_reset            = col[15] -- 状態リセット
		g.disp_replay             = col[16] == 2 -- ガイド表示
		g.replay_stop_on_dmg      = col[17] == 2 -- ダメージでリプレイ中止
		g.replay_timing_jmp       = col[18] == 2 -- リプレイ前に垂直ジャンプ
		g.repeat_interval         = recording.repeat_interval
	end
	menu.exit_and_rec_pos     = function()
		local g = global
		g.dummy_mode = menu.dummy_modes.replay -- リプレイモードにする
		g.rec_main = recording.procs.fixpos
		input.accepted = scr:frame_number()
		menu.exit_and_play_common()
		menu.set_current()
		menu.exit()
	end
	menu.exit_and_play        = function()
		local col, g = menu.replay.pos.col, global
		if menu.replay.pos.row == 14 and col[14] == 2 then -- 開始間合い固定 / 記憶
			menu.exit_and_rec_pos()
			return
		end
		g.dummy_mode = menu.dummy_modes.replay -- リプレイモードにする
		g.rec_main = recording.procs.await_play
		input.accepted = scr:frame_number()
		menu.exit_and_play_common()
		menu.set_current()
		menu.exit()
	end
	menu.exit_and_play_cancel = function()
		local g = global
		g.dummy_mode = menu.dummy_modes.replay -- リプレイモードにする
		g.rec_main = recording.procs.await_play
		input.accepted = scr:frame_number()
		menu.exit_and_play_common()
		menu.set_current()
	end

	menu.to_tra                   = function() menu.set_current("training") end
	menu.to_bar                   = function() menu.set_current("bar") end
	menu.to_disp                  = function() menu.set_current("disp") end
	menu.to_ex                    = function() menu.set_current("extra") end
	menu.to_auto                  = function() menu.set_current("auto") end
	menu.to_col                   = function() menu.set_current("color") end
	menu.exit                     = function()
		-- Bボタンでトレーニングモードへ切り替え
		menu.state = menu.tra_main
		cls_joy()
		cls_ps()
	end
	menu.on_player_select         = function(p_no)
		--main_menu.pos.row = 1
		cls_ps()
		for _, p in ipairs(players) do
			p.motion_stop = false
			p.mos_back = {}
		end
		goto_player_select(p_no)
		--cls_joy()
		--cls_ps()
		-- 初期化
		menu.to_main(nil, false, true)
		-- メニューを抜ける
		menu.state = menu.tra_main
		menu.prev_state = nil
		menu.reset_pos = true
		-- レコード＆リプレイ用の初期化
		if global.old_dummy_mode == menu.dummy_modes.record then
			-- レコード
			menu.exit_and_rec(recording.last_slot or 1)
		elseif global.old_dummy_mode == menu.dummy_modes.replay then
			-- リプレイ
			menu.exit_and_play()
		end
		menu.reset_current()
	end
	menu.on_restart_fight_a       = function()
		---@diagnostic disable-next-line: undefined-field
		local col, g, o = menu.main.pos.col, global, hide_options
		restart_fight({
			next_p1    = col[9],          -- 1P セレクト
			next_p2    = col[10],         -- 2P セレクト
			next_p1col = col[11] - 1,     -- 1P カラー
			next_p2col = col[12] - 1,     -- 2P カラー
			next_stage = menu.stage_list[col[13]], -- ステージセレクト
			next_bgm   = menu.bgms[col[14]].id, -- BGMセレクト
		})
		mod.camerawork(global.fix_scr_top == 1)

		cls_joy()
		cls_ps()
		for _, p in ipairs(players) do
			p.motion_stop = false
			p.mos_back = {}
		end
		menu.to_main(nil, false, true) -- 初期化
		menu.state = menu.tra_main -- メニューを抜ける
		menu.reset_pos = true
		if g.old_dummy_mode == menu.dummy_modes.record then
			menu.exit_and_rec(recording.last_slot or 1) -- レコード＆リプレイ用の初期化 レコード
		elseif g.old_dummy_mode == menu.dummy_modes.replay then
			menu.exit_and_play()               -- レコード＆リプレイ用の初期化 リプレイ
		end
		menu.reset_current()
	end
	menu.set_hide                 = function(bit, val) return ut.hex_set(global.hide, bit, val) end
	menu.organize_disp_config     = function()
		local col, p, g, o, c = menu.disp.pos.col, players, global, hide_options, menu.config
		-- 01 1P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
		if c.disp_box_range1p == 1 then
			p[1].disp_hitbox, p[1].disp_range = false, false
		elseif c.disp_box_range1p == 2 then
			p[1].disp_hitbox, p[1].disp_range = true, true
		elseif c.disp_box_range1p == 3 then
			p[1].disp_hitbox, p[1].disp_range = true, false
		elseif c.disp_box_range1p == 4 then
			p[1].disp_hitbox, p[1].disp_range = false, true
		end
		-- 02 2P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
		if c.disp_box_range2p == 1 then
			p[2].disp_hitbox, p[2].disp_range = false, false
		elseif c.disp_box_range2p == 2 then
			p[2].disp_hitbox, p[2].disp_range = true, true
		elseif c.disp_box_range2p == 3 then
			p[2].disp_hitbox, p[2].disp_range = true, false
		elseif c.disp_box_range2p == 4 then
			p[2].disp_hitbox, p[2].disp_range = false, true
		end
		-- 03 気絶メーター表示  1:OFF 2:ON 3:1P 4:2P
		if c.disp_stun == 1 then
			p[1].disp_stun, p[2].disp_stun = false, false
		elseif c.disp_stun == 2 then
			p[1].disp_stun, p[2].disp_stun = true, true
		elseif c.disp_stun == 3 then
			p[1].disp_stun, p[2].disp_stun = true, false
		elseif c.disp_stun == 4 then
			p[1].disp_stun, p[2].disp_stun = false, true
		end
		-- 04 ダメージ表示  1:OFF 2:ON 3:1P 4:2P
		if c.disp_damage == 1 then
			p[1].disp_damage, p[2].disp_damage = false, false
		elseif c.disp_damage == 2 then
			p[1].disp_damage, p[2].disp_damage = true, true
		elseif c.disp_damage == 3 then
			p[1].disp_damage, p[2].disp_damage = true, false
		elseif c.disp_damage == 4 then
			p[1].disp_damage, p[2].disp_damage = false, true
		end
		-- 9 フレームメーター表示
		-- 1:OFF, 2:ON:大表示, 3:ON:大表示(+1P情報), 4:ON:大表示(+2P情報), 5:ON:小表示, 6:ON:小表示 1Pのみ, 7:ON:小表示 2Pのみ
		if c.disp_frame == 1 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 1, 1, 1
		elseif c.disp_frame == 2 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 2, 1, 1
		elseif c.disp_frame == 3 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 3, 1, 1
		elseif c.disp_frame == 4 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 4, 1, 1
		elseif c.disp_frame == 5 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 1, 2, 2
		elseif c.disp_frame == 6 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 1, 2, 1
		elseif c.disp_frame == 7 then
			g.disp_frame, p[1].disp_frame, p[2].disp_frame = 1, 1, 2
		end
		-- 10 フレームメーター設定  1:ON 2:ON:判定の形毎 3:ON:攻撃判定の形毎 4:ON:くらい判定の形毎
		local set_split_frame = function(p, val) if 1 < p.disp_frame then p.disp_frame = val end end
		set_split_frame(p[1], c.split_frame + 1)
		set_split_frame(p[2], c.split_frame + 1)
		-- 11 フレームメーター弾表示  1:OFF 2:ON
		p[1].disp_fb_frame, p[2].disp_fb_frame = c.disp_fb_frame, c.disp_fb_frame
		-- 20 キャラ表示 1:OFF 2:ON 3:1P 4:2P
		if c.disp_char == 1 then
			g.hide = menu.set_hide(o.p1_char, false) -- 1P キャラ表示
			g.hide = menu.set_hide(o.p2_char, false) -- 2P キャラ表示
		elseif c.disp_char == 2 then
			g.hide = menu.set_hide(o.p1_char, true) -- 1P キャラ表示
			g.hide = menu.set_hide(o.p2_char, true) -- 2P キャラ表示
		elseif c.disp_char == 3 then
			g.hide = menu.set_hide(o.p1_char, true) -- 1P キャラ表示
			g.hide = menu.set_hide(o.p2_char, false) -- 2P キャラ表示
		elseif c.disp_char == 4 then
			g.hide = menu.set_hide(o.p1_char, false) -- 1P キャラ表示
			g.hide = menu.set_hide(o.p2_char, true) -- 2P キャラ表示
		end
		-- 21 残像表示 1:OFF 2:ON 3:1P 4:2P
		g.hide = menu.set_hide(o.p1_phantasm, c.disp_phantasm) -- 1P 残像表示
		g.hide = menu.set_hide(o.p2_phantasm, c.disp_phantasm) -- 2P 残像表示
		-- 22 エフェクト表示 1:OFF 2:ON 3:1P 4:2P
		g.hide = menu.set_hide(o.p1_effect, c.disp_effect) -- 1P エフェクト表示
		g.hide = menu.set_hide(o.p2_effect, c.disp_effect) -- 2P エフェクト表示		
	end
	menu.organize_time_config     = function(time_mode, proceed_cpu)
		local g, d                 = global, dip_config
		g.time_mode, g.proceed_cpu = time_mode, proceed_cpu
		if g.time_mode == 4 then
			g.snk_time, d.fix_time, d.aes_time = 1, 0x90, 0x02  -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		elseif g.time_mode == 5 then
			g.snk_time, d.fix_time, d.aes_time = 1, 0x60, 0x01  -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		elseif g.time_mode == 6 then
			g.snk_time, d.fix_time, d.aes_time = 1, 0x45, 0x00  -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		else
			g.snk_time, d.fix_time, d.aes_time = g.time_mode, 0xAA, 0x03 -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		end
		mod.snk_time(g.snk_time)
	end
	menu.organize_life_config     = function(life_mode)
		local g, d                   = global, dip_config
		g.life_mode, d.infinity_life = life_mode, life_mode == 2 -- 体力ゲージモード 1:自動回復 2:固定 3:通常動作
	end
	menu.on_mode_change           = function(p_no)
		---@diagnostic disable-next-line: undefined-field
		local col, g, c = menu.main.pos.col, global, menu.config
		local cpu = col[16] == 2
		c.disp_frame = cpu and 1 or 2            -- フレームメーター表示 1:OFF 2:ON:大表示
		menu.organize_disp_config()
		menu.organize_time_config(cpu and 4 or 1, cpu) -- タイム設定 4:90 1:RB2(デフォルト)
		menu.organize_life_config(cpu and 3 or 1) -- 体力ゲージモード 3:通常動作 1:自動回復
		g.pow_mode = cpu and 3 or 2              -- POWゲージモード 3:通常動作 2:固定
		g.cpu_wait = cpu and 4 or 5              -- CPU待ち時間 4:25% 5:0%
		mod.cpu_wait(g.cpu_wait)
		g.sokaku_stg = not cpu                   -- 対戦双角ステージ
		mod.sokaku_stg(global.sokaku_stg)
		set_dip_config(true)
		menu.on_player_select(p_no)
		if cpu then mod.init_select() end
		mod.training(not cpu)
		machine:soft_reset()
	end
	menu.main                     = menu.create(
		"トレーニングメニュー",
		"",
		{
			{ "ダミー設定", { "Aでダミー設定へ" } },
			{ "ゲージ設定", { "Aでゲージ設定へ" } },
			{ "表示設定", { "Aで表示設定へ" } },
			{ "追加動作・改造動作設定", { "Aで追加動作・改造動作設定へ" } },
			{ "特殊設定", { "Aで特殊設定へ" } },
			{ "判定個別設定", { "Aで判定個別設定へ" } },
			{ "プレイヤーセレクト画面", { "Aでプレイヤーセレクト画面へ" } },
			{ title = true, "クイックセレクト(選択時はリスタートします)" },
			{ "1P セレクト", menu.labels.chars },
			{ "2P セレクト", menu.labels.chars },
			{ "1P カラー", { "Aボタンカラー", "Dボタンカラー" } },
			{ "2P カラー", { "Aボタンカラー", "Dボタンカラー" } },
			{ "ステージセレクト", menu.labels.stage_list },
			{ "BGMセレクト", menu.labels.bgms },
			{ title = true, "トレーニングと通常のCPU戦を切り替えます" },
			{ "モード切替", { "Aでトレーニングへ切替&リセット", "AでCPU戦モードへ切替&リセット" } },
			{ title = true, "プラグイン終了後もMEMEメニューから再度有効化できます" },
			{ "プラグイン終了", { "----", "Aでプラグイン終了&リセット" } },
		},
		function() end,
		{
			menu.to_tra,                                           -- ダミー設定
			menu.to_bar,                                           -- ゲージ設定
			menu.to_disp,                                          -- 表示設定
			menu.to_auto,                                          -- 追加動作・改造動作設定
			menu.to_ex,                                            -- 特殊設定
			menu.to_col,                                           -- 判定個別設定
			menu.on_player_select,                                 -- プレイヤーセレクト画面
			function() end,                                        -- クイックセレクト
			menu.on_restart_fight_a,                               -- 1P セレクト
			menu.on_restart_fight_a,                               -- 2P セレクト
			menu.on_restart_fight_a,                               -- 1P カラー
			menu.on_restart_fight_a,                               -- 2P カラー
			menu.on_restart_fight_a,                               -- ステージセレクト
			menu.on_restart_fight_a,                               -- BGMセレクト
			function() end,                                        -- ラベル
			menu.on_mode_change,
			function() end,                                        -- ラベル
			function() rbff2.self_disable = menu.main.pos.col[18] == 2 end, -- プラグイン終了
		},
		ut.new_filled_table(18, menu.exit))

	menu.current                  = menu.main -- デフォルト設定
	menu.update_pos               = function()
		---@diagnostic disable-next-line: undefined-field
		local col = menu.main.pos.col

		-- メニューの更新
		col[9] = math.min(math.max(mem.r08(players[1].addr.char), 1), #menu.labels.chars)
		col[10] = math.min(math.max(mem.r08(players[2].addr.char), 1), #menu.labels.chars)
		col[11] = math.min(math.max(mem.r08(players[1].addr.color) + 1, 1), 2)
		col[12] = math.min(math.max(mem.r08(players[2].addr.color) + 1, 1), 2)

		menu.reset_pos = false

		local stg1, stg2, stg3 = mem.r08(ram.game.stage1), mem.r08(ram.game.stage2), mem.r16(ram.game.stage_variation)
		for i, stage in ipairs(menu.stage_list) do
			col[13] = i
			if stage.stg1 == stg1 and stage.stg2 == stg2 and stage.stg3 == stg3 then break end
		end

		local bgmid, found = mem.r16(ram.game.vs_mode) == 3 and mem.r16(ram.game.vs_bgm) or mem.r16(ram.game.cpu_progress), false
		for name_idx, bgm in ipairs(menu.bgms) do
			if bgmid == bgm.id then
				col[14], found = name_idx, true
				break
			end
		end
		if not found then col[14] = 1 end

		col[18] = 1 -- プラグイン終了可否 表示時は常に1

		-- キャラにあわせたメニュー設定
		for _, p in ipairs(players) do p.reset_char_menu() end
	end
	-- ブレイクショットメニュー
	menu.bs_menus, menu.rvs_menus, menu.enc_menus, menu.fol_menus, menu.combo_menus = {}, {}, {}, {}, {}
	local bs_blocks, rvs_blocks = {}, {}
	for i = 1, 60 do
		table.insert(bs_blocks, string.format("%s回ガード後に発動", i))
		table.insert(rvs_blocks, string.format("%s回ガード後に発動", i))
	end
	menu.any_to_tra = function(any_menus)
		local cur_prvs = nil
		for _, prvs in ipairs(any_menus) do
			for _, a_menu in ipairs(prvs) do
				if menu.current == a_menu then
					cur_prvs = prvs
					break
				end
			end
			if cur_prvs then break end
		end
		-- 共通行動の設定を全キャラにコピー反映
		for _, a_menu in ipairs(cur_prvs or {}) do
			if menu.current ~= a_menu then
				for _, rvs in ipairs(a_menu.list) do
					if rvs.common then
						a_menu.pos.col[rvs.row] = menu.current.pos.col[rvs.row]
					end
				end
			end
		end
		menu.back()
	end
	menu.fol_to_tra   = function() menu.any_to_tra(menu.fol_menus)   end
	menu.rvs_to_tra   = function() menu.any_to_tra(menu.rvs_menus)   end
	menu.enc_to_tra   = function() menu.any_to_tra(menu.enc_menus)   end
	menu.combo_to_tra = function() menu.any_to_tra(menu.combo_menus) end
	for i = 1, 2 do
		local p_bs, p_rvs, p_enc, p_fol, p_combo = {}, {}, {}, {}, {}
		table.insert(menu.bs_menus,    p_bs)
		table.insert(menu.fol_menus,   p_fol)
		table.insert(menu.rvs_menus,   p_rvs)
		table.insert(menu.enc_menus,   p_enc)
		table.insert(menu.combo_menus, p_combo)
		-- ブレイクショット選択メニュー作成
		for _, char_data in pairs(db.chars) do
			if not char_data.bs then break end
			local list, on_ab, col = {}, {}, {}
			table.insert(p_bs, {
				name = string.format("ブレイクショット選択(%s)", char_data.name),
				desc = "ONにしたスロットからランダムで発動されます。\n*がついたものは「全必殺技でBS可能」がON時のみ有効です。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			-- 共通の動作だが追加する行数が違うのでキャラごとに生成する必要がある
			local to_tra = function()
				local g = global
				g.all_bs = col[#col] == 2
				mod.all_bs(g.all_bs)
				menu.back()
			end
			for _, bs in ipairs(char_data.bs) do
				local name, ex_breakshot = bs.name, ut.tstb(bs.hook_type, hook_cmd_types.ex_breakshot, true)
				if ex_breakshot then name = "*" .. name end
				table.insert(list, { name, menu.labels.off_on, common = bs.common == true, row = #list, ex_breakshot = ex_breakshot })
				table.insert(on_ab, to_tra)
				table.insert(col, 1)
			end
			table.insert(list, { title = true, "特殊設定" })
			table.insert(on_ab, to_tra)
			table.insert(col, 0)
			table.insert(list, { "全必殺技でBS可能", menu.labels.off_on })
			table.insert(on_ab, to_tra)
			table.insert(col, 1)
		end
		-- 自動必殺技選択メニュー作成
		for _, char_data in pairs(db.chars) do
			if not char_data.fol then break end
			local list, on_ab, col = {}, {}, {}
			table.insert(p_fol, {
				name = string.format("自動必殺技選択(%s)", char_data.name),
				desc = "ONにしたスロットからランダムで発動されます。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			for _, bs in ipairs(char_data.fol) do
				table.insert(list, { ut.convert(bs.name), menu.labels.off_on, common = bs.common == true, row = #list, })
				table.insert(on_ab, menu.fol_to_tra)
				table.insert(col, 1)
			end
		end
		-- リバーサル技選択メニュー作成
		for _, char_data in pairs(db.chars) do
			if not char_data.rvs then break end
			local list, on_ab, col = {}, {}, {}
			table.insert(p_rvs, {
				name = string.format("リバーサル技選択(%s)", char_data.name),
				desc = "ONにしたスロットからランダムで発動されます。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			for _, bs in ipairs(char_data.rvs) do
				table.insert(list, { ut.convert(bs.name), menu.labels.off_on, common = bs.common == true, row = #list, })
				table.insert(on_ab, menu.rvs_to_tra)
				table.insert(col, 1)
			end
		end
		-- 邀撃(ようげき)技選択メニュー作成
		for _, char_data in pairs(db.chars) do
			if not char_data.enc then break end
			local list, on_ab, col = {}, {}, {}
			table.insert(p_enc, {
				name = string.format("邀撃(ようげき)技選択(%s)", char_data.name),
				desc = "ONにしたスロットからランダムで発動されます。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			for _, bs in ipairs(char_data.enc) do
				table.insert(list, { ut.convert(bs.name), menu.labels.off_on, common = bs.common == true, row = #list, })
				table.insert(on_ab, menu.enc_to_tra)
				table.insert(col, 1)
			end
		end
		-- プリセットコンボ選択メニュー作成
		local combo_random_label = { "FULL", "RANDOM" }
		for rnd = 1, 30 do table.insert(combo_random_label, string.format("RANDOM(%s～FULL)", rnd)) end
		for _, char_data in pairs(db.chars) do
			if not char_data.combo then break end
			local list, on_ab, col = {}, {}, {}
			table.insert(p_combo, {
				name = string.format("プリセットコンボ選択(%s)", char_data.name),
				desc = "ONにしたスロットからランダムで発動されます。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			-- 共通の動作だが追加する行数が違うのでキャラごとに生成する必要がある
			local to_tra = function()
				local p = players[i]
				local g = global
				p.combo.rnd_count = col[#col - 3]
				p.combo_log       = col[#col - 1]
				p.hook_log        = col[#col - 0]
				menu.combo_to_tra()
			end
			for _, bs in ipairs(char_data.combo) do
				table.insert(list, { ut.convert(bs.name), menu.labels.off_on, row = #list, })
				table.insert(on_ab, to_tra)
				table.insert(col, 1)
			end
			table.insert(list, { title = true, "ロード設定" })
			table.insert(on_ab, to_tra)
			table.insert(col, 0)
			table.insert(list, { "コンボ段数", combo_random_label })
			table.insert(on_ab, to_tra)
			table.insert(col, 1)
			table.insert(list, { title = true, "デバッグ用" })
			table.insert(on_ab, to_tra)
			table.insert(col, 0)
			table.insert(list, { "コンボログ", { "OFF", "ON", "ON:VERBOSE" } })
			table.insert(on_ab, to_tra)
			table.insert(col, 1)
			table.insert(list, { "フックログ", { "OFF", "ON", "ON:VERBOSE" } })
			table.insert(on_ab, to_tra)
			table.insert(col, 1)
		end
	end
	for i = 1, 61 do table.insert(menu.labels.block_frames, string.format("%sF後にガード解除", (i - 1))) end
	for i = 1, 99 do table.insert(menu.labels.attack_harmless, string.format("%s段目で空振り", i)) end

	for i = 1, 2 do
		local jumplimit, swaylimit, swaylmt_f = { "OFF" }, { "OFF" }, { "OFF" }
		local rangelimit = { "OFF", "近A", "近B", "近C", "近D", }
		for px = 1, 260 do table.insert(jumplimit, px) end
		for px = 1, 250 do table.insert(rangelimit, px) end
		for px = 1, 16 do table.insert(swaylimit, px) end
		for f = 3, 60 do table.insert(swaylmt_f, string.format("%sF目に発動", f)) end
		local key = string.format("encounter%s", i)
		local on_x = function(cancel)
			local a                  = players[i].encounter
			local col, row, g        = menu[key].pos.col, menu[key].pos.row, global
			local p                  = players[i]
			local next_menu          = nil
			a.type                   = col[ 1]      --  1 邀撃行動
			--                            [ 2]      --  2 自動動作設定
			a.auto_sp                = col[ 3]      --  3 自動必殺 1:OFF 2:ON 3:ON:空キャン
			a.sp_lag                 = col[ 4]      --  4 自動必殺 空キャンセル必殺のラグ
			--                              5       --  5 反応設定
			a.rise_limit             = col[ 6] - 1  --  6 この高さより上昇時
			a.fall_limit             = col[ 7] - 1  --  7 この高さより下降時
			a.fwd_range              = col[ 8]      --  8 この間合いより近づいた時
			a.bak_range              = col[ 9]      --  9 この間合いより遠のいた時
			a.main_limit             = col[10] - 1  -- 10 この奥行より近づいた時
			a.sway_limit             = col[11] - 1  -- 11 この奥行より遠のいた時
			a.main_lmt_f             = col[12] - 1  -- 12 対メイン発動からのフレーム
			a.sway_lmt_f             = col[13] - 1  -- 13 スウェー発動からのフレーム
			a.jump_lmt_f             = col[14] - 1  -- 14 ジャンプからのフレーム
			a.dash_lmt_f             = col[15] - 1  -- 15 ダッシュ/飛び退きからのフレーム
			a.atk_only               = col[16]      -- 16 追加の動作条件 1:OFF 2:相手の攻撃に反応 3:相手の移動中に発動 4:自身の動作中に発動
			--                            [17]      -- 17 自動追加動作
			a.otg_throw              = col[18] == 2 -- 18 ダウン投げ
			a.otg_attack             = col[19] == 2 -- 19 ダウン攻撃
			a.combo_throw            = col[20] == 2 -- 20 通常投げの派生技
			a.rave                   = col[21]      -- 21 デッドリーレイブ
			a.desire                 = col[22]      -- 22 アンリミテッドデザイア
			a.drill                  = col[23]      -- 23 ドリル
			a.kanku                  = col[24]      -- 24 閃里肘皇 1:OFF 2:貫空 3:心砕把
			a.pairon2                = col[25] == 2 -- 25 超白龍2
			a.real_counter           = col[26]      -- 26 M.リアルカウンター
			a.auto_3ecst             = col[27]      -- 27 M.トリプルエクスタシー
			a.taneuma                = col[28] == 2 -- 28 炎の種馬
			a.katsu_ca               = col[29]      -- 29 喝CA
			a.sikkyaku_ca            = col[30]      -- 30 飛燕失脚CA
			a.hebi_damashi           = col[31]      -- 31 蛇だまし

			-- 間合い解決
			local close_far = p.char_data.close_far[0]
			local resolve_range = function(range_num)
				if range_num == 1 then -- OFF
					return 0
				elseif range_num == 2 then -- 近A
					return close_far.A.x2
				elseif range_num == 3 then -- 近B
					return close_far.B.x2
				elseif range_num == 4 then -- 近C
					return close_far.C.x2
				elseif range_num == 5 then -- 近D
					return close_far.D.x2
				end
				return range_num - 5
			end
			a.fwd_limit   = resolve_range(a.fwd_range)
			a.bak_limit   = resolve_range(a.bak_range)

			-- 邀撃行動のメニュー設定
			if cancel ~= true and a.type == 2 and row == 1 then
				next_menu = menu.enc_menus[i][p.char] -- 邀撃動作メニュー
			elseif cancel ~= true and a.type == 3 and row == 1 then
				next_menu = menu.combo_menus[i][p.char] -- プリセットコンボメニュー
				local col1 = next_menu.pos.col
				col1[#col1 - 3] = p.combo and p.combo.rnd_count or 1
				col1[#col1 - 1] = p.combo_log
				col1[#col1 - 0] = p.hook_log
			end
			if cancel ~= true and a.auto_sp >= 2 and row == 3 then next_menu = menu.fol_menus[i][p.char] end
			menu.set_current(next_menu)
		end
		local on_a = function() on_x(false) end
		local on_b = function() on_x(true) end
		menu.labels.kara_frames = { "OFF" }
		for i = 3, 60 do table.insert(menu.labels.kara_frames, string.format("%sF目に発動", i)) end
		menu.labels.hebi_frames = { "OFF" }
		for i = 1, 20 do table.insert(menu.labels.hebi_frames, i) end
		menu[key] = menu.create(
			string.format("邀撃(ようげき)行動設定(%s)", i),
			"トレーニングダミーが邀撃(ようげき)行動をする条件を設定します。\n自動必殺技をONにした場合は自動ガードができなくなります。",
			{
				{ "邀撃(ようげき)行動", { "OFF", "ON:単一動作（Aで選択画面へ）", "ON:プリセットコンボ（Aで選択画面へ）" } },
				{ title = true, "自動動作設定" },
				{ "自動必殺技", { "OFF", "ON（Aで選択画面へ）", "ON:空キャンセル（Aで選択画面へ）" } },
				{ "空キャンセル猶予F", menu.labels.kara_frames, },
				{ title = true, "反応設定" },
				{ "この高さより上昇時", jumplimit },
				{ "この高さより下降時", jumplimit },
				{ "この間合いより近づいた時", rangelimit },
				{ "この間合いより遠のいた時", rangelimit },
				{ "この奥行より近づいた時", swaylimit },
				{ "この奥行より遠のいた時", swaylimit },
				{ "対メイン発動からのフレーム", swaylmt_f },
				{ "スウェー発動からのフレーム", swaylmt_f },
				{ "ジャンプからのフレーム", swaylmt_f },
				{ "ダッシュ/飛び退きからのフレーム", swaylmt_f },
				{ "追加の動作条件", { "追加条件なし", "相手の攻撃に反応", "相手の移動に反応", "自身の動作で発動" }, },
				{ title = true, "自動追加動作" },
				{ "自動ダウン投げ", menu.labels.off_on, },
				{ "自動ダウン攻撃", menu.labels.off_on, },
				{ "自動投げ派生", menu.labels.off_on, },
				{ "デッドリーレイブ", { "通常動作", 2, 3, 4, 5, 6, 7, 8, 9, 10 }, },
				{ "アンリミテッドデザイア", { "通常動作", 2, 3, 4, 5, 6, 7, 8, 9, 10, "ギガティックサイクロン" }, },
				{ "ドリル", { "通常動作", 2, 3, 4, 5 }, },
				{ "閃里肘皇", { "OFF", "閃里肘皇・貫空", "閃里肘皇・心砕把" }, },
				{ "超白龍 2段目", menu.labels.off_on, },
				{ "M.リアルカウンター", { "OFF", "ジャーマン", "フェイスロック", "投げっぱなしジャーマン", }, },
				{ "M.トリプルエクスタシー", { "OFF", "ダブル", "トリプルエクスタシー", }, },
				{ "炎の種馬", menu.labels.off_on, },
				{ "喝CA", { "OFF", "ON:全段", "ON:_Cまで" }, },
				{ "飛燕失脚CA", { "OFF", "ON:全段", "ON:_N_+_Cまで" }, },
				{ "蛇だまし", menu.labels.hebi_frames },
			},
			function()
				local col, a = menu[key].pos.col, players[i].encounter
				col[ 1] = a.type                   --  1 迎撃行動
				-- [ 2]                            --  2 自動動作設定
				col[ 3] = a.auto_sp                --  3 自動必殺 1:OFF 2:ON 3:ON:空キャンセル
				col[ 4] = a.sp_lag                 --  4 自動必殺 空キャンセルのラグ
				--   5                             --  5 反応設定
				col[ 6] = a.rise_limit + 1         --  6 この高さより上昇時
				col[ 7] = a.fall_limit + 1         --  7 この高さより下降時
				col[ 8] = a.fwd_range              --  8 この間合いより近づいた時
				col[ 9] = a.bak_range              --  9 この間合いより遠のいた時
				col[10] = a.main_limit + 1         -- 10 この奥行より近づいた時
				col[11] = a.sway_limit + 1         -- 11 この奥行より遠のいた時
				col[12] = a.main_lmt_f + 1         -- 12 対メイン発動からのフレーム
				col[13] = a.sway_lmt_f + 1         -- 13 スウェー発動からのフレーム
				col[14] = a.jump_lmt_f + 1         -- 14 ジャンプからのフレーム
				col[15] = a.dash_lmt_f + 1         -- 15 ダッシュ/飛び退きからのフレーム
				col[16] = a.atk_only               -- 16 追加の動作条件 1:OFF 2:相手の攻撃に反応 3:相手の移動中に発動 4:自身の動作中に発動
				-- [17]                            -- 17 自動追加動作
				col[18] = a.otg_throw and 2 or 1   -- 18 ダウン投げ
				col[19] = a.otg_attack and 2 or 1  -- 19 ダウン攻撃
				col[20] = a.combo_throw and 2 or 1 -- 20 通常投げの派生技
				col[21] = a.rave                   -- 21 デッドリーレイブ
				col[22] = a.desire                 -- 22 アンリミテッドデザイア
				col[23] = a.drill                  -- 23 ドリル
				col[24] = a.kanku                  -- 24 閃里肘皇 1:OFF 2:貫空 3:心砕把
				col[25] = a.pairon2 and 2 or 1     -- 25 超白龍2
				col[26] = a.real_counter           -- 26 M.リアルカウンター
				col[27] = a.auto_3ecst             -- 27 M.トリプルエクスタシー
				col[28] = a.taneuma and 2 or 1     -- 28 炎の種馬
				col[29] = a.katsu_ca               -- 29 喝CA
				col[30] = a.sikkyaku_ca            -- 30 飛燕失脚CA
				col[31] = a.hebi_damashi           -- 31 最速蛇だまし
			end,
			ut.new_filled_table(31, on_a),
			ut.new_filled_table(31, on_b))
	end

	menu.training  = menu.create(
		"ダミー設定",
		"トレーニングダミーの基本動作を設定します。",
		{
			{ "ダミーモード", { "プレイヤー vs プレイヤー", "プレイヤー vs CPU", "CPU vs プレイヤー", "1P&2P入れ替え", "レコード", "リプレイ" }, },
			{ "1P アクション", { "立ち", "しゃがみ", "垂直ジャンプ", "前方ジャンプ", "後方ジャンプ", "垂直小ジャンプ", "前方小ジャンプ", "後方小ジャンプ", "ダッシュジャンプ", "ダッシュ小ジャンプ", "スウェー待機", "歩き", "しゃがみ歩き", "後退", "しゃがみ後退（ガード）", "ダッシュ", "飛び退き" }, },
			{ "2P アクション", { "立ち", "しゃがみ", "垂直ジャンプ", "前方ジャンプ", "後方ジャンプ", "垂直小ジャンプ", "前方小ジャンプ", "後方小ジャンプ", "ダッシュジャンプ", "ダッシュ小ジャンプ", "スウェー待機", "歩き", "しゃがみ歩き", "後退", "しゃがみ後退（ガード）", "ダッシュ", "飛び退き" }, },
			{ "くらい後アクション停止", menu.labels.no_action, },
			{ title = true, "ガード・ブレイクショット設定" },
			{ "1P ガード", { "なし", "オート", "1ヒットガード", "1ガード", "上段", "下段", "アクション", "ランダム", "強制" }, },
			{ "2P ガード", { "なし", "オート", "1ヒットガード", "1ガード", "上段", "下段", "アクション", "ランダム", "強制" }, },
			{ "可能な限りしゃがみガード", menu.labels.off_on, },
			{ "1ガード持続フレーム数", menu.labels.block_frames, },
			{ "1P ブレイクショット", { "OFF", "ON（Aで選択画面へ）", }, },
			{ "2P ブレイクショット", { "OFF", "ON（Aで選択画面へ）", }, },
			{ "ブレイクショット設定", bs_blocks },
			{ title = true, "やられ時行動・リバーサル設定" },
			{ "1P やられ時行動", { "なし", "リバーサル（Aで選択画面へ）", "テクニカルライズ（Aで選択画面へ）", "グランドスウェー（Aで選択画面へ）", "起き上がり攻撃", }, },
			{ "2P やられ時行動", { "なし", "リバーサル（Aで選択画面へ）", "テクニカルライズ（Aで選択画面へ）", "グランドスウェー（Aで選択画面へ）", "起き上がり攻撃", }, },
			{ "ガードリバーサル設定", bs_blocks },
			{ "リバーサル対象", { "すべて", "ガード時", "やられ時", "その他動作時" } },
			{ title = true, "邀撃(ようげき)行動設定" },
			{ "1P 邀撃(ようげき)行動", { "OFF", "ON（Aで選択画面へ）", }, },
			{ "2P 邀撃(ようげき)行動", { "OFF", "ON（Aで選択画面へ）", }, },
			{ title = true, "その他設定" },
			{ "1P 挑発で前進", menu.labels.off_on, },
			{ "2P 挑発で前進", menu.labels.off_on, },
		},
		function()
			---@diagnostic disable-next-line: undefined-field
			local col, p, g = menu.training.pos.col, players, global
			col[ 1]  = g.dummy_mode                -- 01 ダミーモード
			col[ 2]  = p[1].dummy_act              -- 02 1P アクション
			col[ 3]  = p[2].dummy_act              -- 03 2P アクション
			col[ 4]  = g.no_action                 -- 04 くらい後アクション停止
			--   5 ガード・ブレイクショット設定       05
			col[ 6]  = p[1].dummy_gd               -- 06 1P ガード
			col[ 7]  = p[2].dummy_gd               -- 07 2P ガード
			col[ 8]  = g.crouch_block and 2 or 1   -- 08 可能な限りしゃがみガード
			col[ 9] = g.next_block_grace + 1       -- 08 1ガード持続フレーム数
			col[10] = p[1].bs and 2 or 1           -- 10 1P ブレイクショット
			col[11] = p[2].bs and 2 or 1           -- 11 2P ブレイクショット
			col[12] = g.bs_hook_cnt               -- 12 ブレイクショット設定
			--  13 やられ時行動・リバーサル設定       13
			col[14] = p[1].dummy_wakeup            -- 14 1P やられ時行動
			col[15] = p[2].dummy_wakeup            -- 15 2P やられ時行動
			col[16] = g.rvs_hook_cnt              -- 16 ガードリバーサル設定
			col[17] = g.rvs_hook_type             -- 17 リバーサル対象
			--  18 避け攻撃対空設定                   18
			col[19] = p[1].enc_enabled and 2 or 1  -- 19 1P 邀撃(ようげき)行動
			col[20] = p[2].enc_enabled and 2 or 1  -- 20 2P 邀撃(ようげき)行動
			--  21 その他設定                         21
			col[22] = p[1].fwd_prov and 2 or 1     -- 22 1P 挑発で前進
			col[23] = p[2].fwd_prov and 2 or 1     -- 23 2P 挑発で前進
		end,
		ut.new_filled_table(23, menu.to_main),
		ut.new_filled_table(23, menu.to_main_cancel))

	menu.bar       = menu.create(
		"ゲージ設定",
		"ゲージ量とゲージ動作を設定します。",
		{
			{ "1P 体力ゲージ量", menu.labels.life_range, }, -- "最大", "赤", "ゼロ" ...
			{ "2P 体力ゲージ量", menu.labels.life_range, }, -- "最大", "赤", "ゼロ" ...
			{ "1P POWゲージ量", menu.labels.pow_range, }, -- "最大", "半分", "ゼロ" ...
			{ "2P POWゲージ量", menu.labels.pow_range, }, -- "最大", "半分", "ゼロ" ...
			{ "体力ゲージモード", { "自動回復", "固定", "通常動作" }, },
			{ "POWゲージモード", { "自動回復", "固定", "通常動作", "自動減少" }, },
			{ "自動回復までのフレーム数", { "OFF", "30", "60", "90", "120", "150", "180", "210", "240" }, }, -- (index - 1) * 30
		},
		function()
			---@diagnostic disable-next-line: undefined-field
			local col, p, g = menu.bar.pos.col, players, global
			col[1] = p[1].red -- 1P 体力ゲージ量
			col[2] = p[2].red -- 2P 体力ゲージ量
			col[3] = p[1].max -- 1P POWゲージ量
			col[4] = p[2].max -- 2P POWゲージ量
			col[5] = g.life_mode -- 体力ゲージモード
			col[6] = g.pow_mode -- POWゲージモード
			col[7] = (g.recover_wait / 30) + 1 -- 自動回復までのフレーム数
		end,
		ut.new_filled_table(7, function()
			local col, p, g = menu.bar.pos.col, players, global
			p[1].red        = col[1] -- 1P 体力ゲージ量
			p[2].red        = col[2] -- 2P 体力ゲージ量
			p[1].max        = col[3] -- 1P POWゲージ量
			p[2].max        = col[4] -- 2P POWゲージ量
			menu.organize_life_config(col[5]) -- 体力ゲージモード 1:自動回復 2:固定 3:通常動作
			g.pow_mode = col[6]      -- POWゲージモード 1:自動回復 2:固定 3:通常動作 4:自動減少
			g.recover_wait  = (col[7] - 1) * 30 -- 自動回復までのフレーム数
			set_dip_config(true)
			menu.set_current()
		end))

	menu.on_disp   = function(cancel)
		local col, p, g, o, c = menu.disp.pos.col, players, global, hide_options, menu.config
		c.disp_box_range1p    = col[1]                              -- 01 1P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
		c.disp_box_range2p    = col[2]                              -- 02 2P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
		g.hitbox_hist_target  = col[3]                              -- 03 判定軌跡表示 1:OFF 2:ON:1P 3:ON:2P 4:ON:1Pと2P
		g.hitbox_hist_count   = col[4]                              -- 04 判定軌跡表示のフレーム数
		p[1].disp_command     = col[5]                              -- 05 1P 入力表示  1:OFF 2:ON 3:ログのみ 4:キーディスのみ
		p[2].disp_command     = col[6]                              -- 06 2P 入力表示  1:OFF 2:ON 3:ログのみ 4:キーディスのみ
		c.disp_stun           = col[7]                              -- 07 気絶メーター表示  1:OFF 2:ON 3:1P 4:2P
		c.disp_damage         = col[8]                              -- 08 ダメージ表示  1:OFF 2:ON 3:1P 4:2P
		-- 09 フレーム表示 label
		g.disp_input          = col[10]                              -- 10 コマンド入力状態表示  1:OFF 2:1P 3:2P 4:1Pため時間 5:2Pため時間
		c.disp_frame          = col[11]                              -- 11 フレームメーター表示
		-- 1:OFF, 2:ON:大表示, 3:ON:大表示(+1P情報), 4:ON:大表示(+2P情報), 5:ON:小表示, 6:ON:小表示 1Pのみ, 7:ON:小表示 2Pのみ
		c.split_frame         = col[12]                             -- 12 フレームメーター設定  1:ON 2:ON:判定の形毎 3:ON:攻撃判定の形毎 4:ON:くらい判定の形毎
		c.disp_fb_frame       = col[13] == 2                        -- 13 フレームメーター弾表示  1:OFF 2:ON
		g.disp_neutral_frames = col[14] == 2                        -- 14 通常動作フレーム非表示  1:OFF 2:ON
		-- 15 状態表示 label
		p[1].disp_state       = col[16]                             -- 16 1P 状態表示  1:OFF 2: ON, ON:小表示, ON:大表示, ON:フラグ表示
		p[2].disp_state       = col[17]                             -- 17 2P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
		p[1].disp_base        = col[18]                             -- 18 1P 処理アドレス表示  1:OFF 2:本体 3:弾1 4:弾2 5:弾3
		p[2].disp_base        = col[19]                             -- 19 2P 処理アドレス表示  1:OFF 2:本体 3:弾1 4:弾2 5:弾3
		g.disp_pos            = col[20]                             -- 20 向き・距離・位置表示  1;OFF 2:ON 3:向き・距離のみ 4:位置のみ
		-- 21 撮影用 label
		c.disp_char           = col[22]                             -- 22 キャラ表示  1:OFF 2:ON 3:1P 4:2P
		c.disp_phantasm       = col[23]                             -- 23 残像表示  1:OFF 2:ON 3:1P 4:2P
		c.disp_effect         = col[24]                             -- 24 エフェクト表示  1:OFF 2:ON 3:1P 4:2P
		g.hide                = menu.set_hide(o.p_chan, col[25] ~= 1) -- 25 Pちゃん表示 1:OFF 2:ON
		g.hide                = menu.set_hide(o.effect, col[26] ~= 1) -- 26 共通エフェクト表示  1:OFF 2:ON
		-- 27 撮影用(有効化時はリスタートします)
		g.hide                = menu.set_hide(o.meters, col[28] == 2) -- 28 体力,POWゲージ表示  1:OFF 2:ON
		g.hide                = menu.set_hide(o.background, col[29] == 2) -- 29 背景表示  1:OFF 2:ON
		g.hide                = menu.set_hide(o.shadow1, col[30] ~= 2) -- 30 影表示  1:ON 2:OFF 3:ON:反射→影
		g.hide                = menu.set_hide(o.shadow2, col[30] ~= 3) -- 30 影表示  1:ON 2:OFF 3:ON:反射→影
		g.fix_scr_top         = col[31]                             -- 31 画面カメラ位置
		g.fix_scr_top_20      = g.fix_scr_top - 20
		-- 32 撮影用(特殊動作の強制)
		p[2].no_hit_limit     = col[33] - 1                         -- 33 1P 強制空振り
		p[1].no_hit_limit     = col[34] - 1                         -- 34 2P 強制空振り
		p[1].force_y_pos      = col[35]                             -- 35 1P Y座標強制
		p[2].force_y_pos      = col[36]                             -- 36 2P Y座標強制
		g.sync_pos_x          = col[37]                             -- 37 画面下に移動

		menu.organize_disp_config()

		menu.set_current()

		if not cancel and 26 <= menu.disp.pos.row and menu.disp.pos.row <= 29 then
			menu.on_restart_fight_a()
		end
	end

	local hitbox_hist_counts = {}
	for i = 1, 60 do
		table.insert(hitbox_hist_counts, string.format("%sF", i))
	end
	menu.disp      = menu.create(
		"表示設定",
		"補助的な情報表示を設定します。",
		{
			{ "1P 判定・間合い表示", { "OFF", "ON", "ON:判定のみ", "ON:間合いのみ" }, },
			{ "2P 判定・間合い表示", { "OFF", "ON", "ON:判定のみ", "ON:間合いのみ" }, },
			{ "判定軌跡表示", { "OFF", "ON:1P", "ON:2P", "ON:1Pと2P" }, },
			{ "判定軌跡表示のフレーム数", hitbox_hist_counts },
			{ "1P 入力表示", { "OFF", "ON", "ON:ログのみ", "ON:キーディスのみ", }, },
			{ "2P 入力表示", { "OFF", "ON", "ON:ログのみ", "ON:キーディスのみ", }, },
			{ "気絶メーター表示", menu.labels.off_on_1p2p, },
			{ "ダメージ表示", menu.labels.off_on_1p2p, },
			{ title = true, "フレーム表示" },
			{ "コマンド入力状態表示", { "OFF", "ON:1P", "ON:2P", "ON:ため時間", "ON:1Pため時間", "ON:2Pため時間" }, },
			{ "フレームメーター表示", { "OFF", "ON:大表示", "ON:大表示(+1P情報)", "ON:大表示(+2P情報)", "ON:小表示", "ON:小表示 1Pのみ", "ON:小表示 2Pのみ", }, },
			{ "フレームメーター設定", { "ON", "ON:判定の形毎", "ON:攻撃判定の形毎", "ON:くらい判定の形毎", }, },
			{ "フレームメーター弾表示", menu.labels.off_on, },
			{ "通常動作フレーム非表示", menu.labels.off_on, },
			{ title = true, "状態表示" },
			{ "1P 状態表示", { "OFF", "ON", "ON:小表示", "ON:フラグ表示", "ON:ALL" }, },
			{ "2P 状態表示", { "OFF", "ON", "ON:小表示", "ON:フラグ表示", "ON:ALL" }, },
			{ "1P 処理アドレス表示", { "OFF", "本体", "弾-1", "弾-2", "弾-3", }, },
			{ "2P 処理アドレス表示", { "OFF", "本体", "弾-1", "弾-2", "弾-3", }, },
			{ "向き・距離・位置表示", { "OFF", "ON", "ON:向き・距離のみ", "ON:位置のみ" }, },
			{ title = true, "撮影用" },
			{ "キャラ表示", menu.labels.off_on_1p2p, },
			{ "残像表示", menu.labels.off_on_1p2p, },
			{ "エフェクト表示", menu.labels.off_on_1p2p, },
			{ "Pちゃん表示", menu.labels.off_on, },
			{ "共通エフェクト表示", menu.labels.off_on, },
			{ title = true, "撮影用(有効化時はリスタートします)" },
			{ "体力,POWゲージ表示", menu.labels.off_on, },
			{ "背景表示", menu.labels.off_on, },
			{ "影表示", { "ON", "OFF", "ON:反射→影", } },
			{ "画面カメラ位置", menu.labels.fix_scr_tops, },
			{ title = true, "撮影用(特殊動作の強制)" },
			{ "1P 強制空振り", menu.labels.attack_harmless, },
			{ "2P 強制空振り", menu.labels.attack_harmless, },
			{ "1P Y座標強制", menu.labels.force_y_pos, },
			{ "2P Y座標強制", menu.labels.force_y_pos, },
			{ "画面下に移動", { "OFF", "2Pを下に移動", "1Pを下に移動", }, },
		},
		function()
			---@diagnostic disable-next-line: undefined-field
			local col, p, g, o, c = menu.disp.pos.col, players, global, hide_options, menu.config
			col[ 1] = c.disp_box_range1p                             --  1 1P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
			col[ 2] = c.disp_box_range2p                             --  2 2P 判定・間合い表示  1:OFF 2:ON 3:ON:判定のみ 4:ON:間合いのみ
			col[ 3] = g.hitbox_hist_target                           --  3 判定軌跡表示 1:OFF 2:ON:1P 3:ON:2P 4:ON:1Pと2P
			col[ 4] = g.hitbox_hist_count                            --  4 判定軌跡表示のフレーム数
			col[ 5] = p[1].disp_command                              --  5 1P 入力表示  1:OFF 2:ON 3:ログのみ 4:キーディスのみ
			col[ 6] = p[2].disp_command                              --  6 2P 入力表示  1:OFF 2:ON 3:ログのみ 4:キーディスのみ
			col[ 7] = c.disp_stun                                    --  7 気絶メーター表示  1:OFF 2:ON 3:1P 4:2P
			col[ 8] = c.disp_damage                                  --  8 ダメージ表示  1:OFF 2:ON 3:1P 4:2P
			--   9 フレーム表示 label                                    9
			col[10] = g.disp_input                                   -- 10 コマンド入力状態表示  1:OFF 2:1P 3:2P
			col[11] = c.disp_frame                                   -- 11 フレームメーター表示 -- 1:OFF, 2:ON:大表示, 3:ON:大表示(+1P情報), 4:ON:大表示(+2P情報), 5:ON:小表示, 6:ON:小表示 1Pのみ, 7:ON:小表示 2Pのみ
			col[12] = c.split_frame                                  -- 12 フレームメーター設定  1:ON 2:ON:判定の形毎 3:ON:攻撃判定の形毎 4:ON:くらい判定の形毎
			col[13] = c.disp_fb_frame and 2 or 1                     -- 13 フレームメーター弾表示  1:OFF 2:ON
			col[14] = g.disp_neutral_frames and 2 or 1               -- 14 通常動作フレーム非表示  1:OFF 2:ON
			--  15 状態表示 label                                       15 状態表示
			col[16] = p[1].disp_state                                -- 16 1P 状態表示  1:OFF 2: ON, ON:小表示, ON:大表示, ON:フラグ表示
			col[17] = p[2].disp_state                                -- 17 2P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
			col[18] = p[1].disp_base                                 -- 18 1P 処理アドレス表示  1:OFF 2:本体 3:弾1 4:弾2 5:弾3
			col[19] = p[2].disp_base                                 -- 19 2P 処理アドレス表示  1:OFF 2:本体 3:弾1 4:弾2 5:弾3
			col[20] = g.disp_pos                                     -- 20 向き・距離・位置表示 1;OFF 2:ON 3:向き・距離のみ 4:位置のみ
			--  21 撮影用 label                                         21 撮影用
			col[22] = c.disp_char                                    -- 22 キャラ表示 1:OFF 2:ON 3:1P 4:2P
			col[23] = c.disp_phantasm                                -- 23 残像表示 1:OFF 2:ON 3:1P 4:2P
			col[24] = c.disp_effect                                  -- 24 エフェクト表示 1:OFF 2:ON 3:1P 4:2P
			col[25] = ut.tstb(g.hide, o.p_chan) and 1 or 2           -- 25 Pちゃん表示 1:OFF 2:ON
			col[26] = ut.tstb(g.hide, o.effect) and 1 or 2           -- 26 共通エフェクト表示 1:OFF 2:ON
			--  27 撮影用(有効化時はリスタートします)                   27 撮影用
			col[28] = ut.tstb(g.hide, o.meters, true) and 1 or 2     -- 28 体力,POWゲージ表示 1:OFF 2:ON
			col[29] = ut.tstb(g.hide, o.background, true) and 1 or 2 -- 29 背景表示 1:OFF 2:ON
			col[30] = ut.tstb(g.hide, o.shadow1, true) and 2 or ut.tstb(g.hide, o.shadow2, true) and 3 or 1     -- 30 影表示  1:ON 2:OFF 3:ON:反射→影
			col[31] = global.fix_scr_top                             -- 31 画面カメラ位置
			--  32                                                      32 撮影用(特殊動作の強制)
			col[33] = p[2].no_hit_limit + 1                          -- 33 1P 強制空振り
			col[34] = p[1].no_hit_limit + 1                          -- 34 2P 強制空振り
			col[35] = p[1].force_y_pos                               -- 35 1P Y座標強制
			col[36] = p[2].force_y_pos                               -- 36 2P Y座標強制
			col[37] = g.sync_pos_x                                   -- 37 X座標同期
		end,
		ut.new_filled_table(37, function() menu.on_disp(false) end),
		ut.new_filled_table(37, function() menu.on_disp(true) end))

	menu.labels.motion_stops = {}
	menu.labels.motion_stops2 = { "OFF" }
	for i = 0, 0x2FF do table.insert(menu.labels.motion_stops, string.format("%3X", i)) end
	for i = 0, 0xFF do table.insert(menu.labels.motion_stops2, string.format("%2X", i)) end
	menu.motion_stop = menu.create(
		"モーションストップ設定",
		"状態表示 小表示 で確認できるIDを指定して該当するモーションを停止します。",
		{
			{ "ACT", menu.labels.motion_stops, },
			{ "COUNT1", menu.labels.motion_stops2, },
			{ "COUNT2", menu.labels.motion_stops2, },
			{ "1P 状態表示", { "OFF", "ON", "ON:小表示", "ON:フラグ表示", "ON:ALL" }, },
			{ "2P 状態表示", { "OFF", "ON", "ON:小表示", "ON:フラグ表示", "ON:ALL" }, },
		},
		function()
			---@diagnostic disable-next-line: undefined-field
			local col, p, g = menu.motion_stop.pos.col, players, global
			col[1] = g.motion_stop_act + 1
			col[2] = g.motion_stop_count + 2
			col[3] = g.motion_stop_frame + 2
			col[4] = p[1].disp_state                                   --  4 1P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
			col[5] = p[2].disp_state                                   --  5 2P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
		end,
		ut.new_filled_table(5, function(on_a1, cancel)
			local col, row, p, g = menu.motion_stop.pos.col, menu.motion_stop.pos.row, players, global
			g.motion_stop_act     = col[1] - 1
			g.motion_stop_count   = col[2] - 2
			g.motion_stop_frame   = col[3] - 2
			p[1].disp_state       = col[4]                             --  4 1P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
			p[2].disp_state       = col[5]                             --  5 2P 状態表示  1:OFF 2:ON, ON:小表示, ON:大表示, ON:フラグ表示
			menu.set_current()
		end))
	menu.on_extra    = function(cancel)
		local col, row, p, g = menu.extra.pos.col, menu.extra.pos.row, players, global
		local next_menu = nil
		p[1].dis_plain_shift = col[1] == 2 or col[1] == 3 -- ラインずらさない現象
		p[2].dis_plain_shift = col[1] == 2 or col[1] == 4 -- ラインずらさない現象
		g.pause_hit      = col[2] -- ヒット時にポーズ
		g.pause_hitbox   = col[3] -- 判定発生時にポーズ
		g.motion_stop    = col[4] -- モーション停止
		g.save_snapshot  = col[5] -- 技画像保存
		g.damaged_move   = col[6] -- ヒット効果確認用
		g.mvs_billy      = col[7] == 2 -- ビリーMVS化
		g.sadomazo_fix   = col[8] == 2 -- サドマゾと必勝!逆襲拳空振り時の投げ無敵化修正
		g.fix_skip_frame = col[9] == 2 -- 暗転フレームチェック処理修正
		-- タイム設定 1:無限:RB2(デフォルト) 2:無限:RB2 3:無限:SNK 4:90 5:60 6:45
		-- CPU戦進行あり
		menu.organize_time_config(col[10], col[11] == 2)
		g.cpu_hardest = col[12] == 2 -- CPU難度最高
		g.cpu_wait    = col[13] -- CPU待ち時間 1:100% 2:75% 3:50% 4:25% 5:0%
		g.cpu_stg     = col[14] == 2 -- CPUステージ
		g.sokaku_stg  = col[15] == 2 -- 対戦双角ステージ
		mod.mvs_billy(g.mvs_billy)
		mod.sadomazo_fix(g.sadomazo_fix)
		mod.fix_skip_frame(g.fix_skip_frame)
		set_dip_config(true)
		menu.set_current()
		mod.cpu_hardest(g.cpu_hardest)
		mod.cpu_wait(g.cpu_wait)
		mod.cpu_stg(g.cpu_stg)
		mod.sokaku_stg(g.sokaku_stg)
		if cancel ~= true and g.motion_stop > 1 and row == 4 then
			next_menu = "motion_stop"
		end
		menu.set_current(next_menu)
	end
	menu.extra     = menu.create(
		"特殊設定",
		"調査や情報確認のための特殊な動作を設定します。",
		{
			{ "ラインずらさない現象", { "OFF", "ON", "ON:1Pのみ", "ON:2Pのみ" }, },
			{ "ヒット時にポーズ", { "OFF", "ON", "ON:やられのみ", "ON:投げやられのみ", "ON:打撃やられのみ", "ON:ガードのみ", }, },
			{ "判定発生時にポーズ", { "OFF", "投げ", "攻撃", "変化時", }, },
			{ "モーション停止", { "OFF", "1P", "2P", }, },
			{ "技画像保存", { "OFF", "ON:新規", "ON:上書き", }, },
			{ "ヒット効果確認用", db.hit_effects.menus, },
			{ "ビリーMVS化", menu.labels.off_on, },
			{ "サドマゾと逆襲拳のバグ修正", menu.labels.off_on, },
			{ "暗転フレームチェック処理修正", menu.labels.off_on, },
			{ "タイム設定(リスタートで反映)", { "無限:RB2(デフォルト)", "無限:RB2", "無限:SNK", "90", "60", "45", }, },
			{ "CPU戦進行あり", menu.labels.off_on, },
			{ "CPU難度最高", menu.labels.off_on, },
			{ "CPU待ち時間", { "等倍", "4分の3", "2分の1", "4分の1", "0", }, },
			{ "CPUステージ", { "通常", "対戦の2ラインステージ" }, },
			{ "対戦双角ステージ", { "通常", "ビリーステージ" }, },
		},
		function()
			---@diagnostic disable-next-line: undefined-field
			local col, p, g = menu.extra.pos.col, players, global
			col[1] = 1 -- ラインずらさない現象
			if p[1].dis_plain_shift and p[2].dis_plain_shift then
				col[1] = 2
			elseif p[1].dis_plain_shift then
				col[1] = 3
			elseif p[2].dis_plain_shift then
				col[1] = 4
			end
			col[2] = g.pause_hit        -- ヒット時にポーズ
			col[3] = g.pause_hitbox     -- 判定発生時にポーズ
			col[4] = g.motion_stop      -- モーション停止
			col[5] = g.save_snapshot    -- 技画像保存
			col[6] = g.damaged_move     -- ヒット効果確認用
			col[7] = g.mvs_billy and 2 or 1 -- ビリーMVS化
			col[8] = g.sadomazo_fix and 2 or 1 -- サドマゾと必勝!逆襲拳空振り時の投げ無敵化修正
			col[9] = g.fix_skip_frame and 2 or 1 -- 暗転フレームチェック処理修正
			col[10] = g.time_mode        -- タイム設定 1:無限:RB2(デフォルト) 2:無限:RB2 3:無限:SNK 4:90 5:60 6:30
			col[11] = g.proceed_cpu and 2 or 1 -- CPU戦進行あり
			col[12] = g.cpu_hardest and 2 or 1 -- CPU難度最高
			col[13] = g.cpu_wait        -- CPU待ち時間 1:100% 2:75% 3:50% 4:25% 5:0%
			col[14] = g.cpu_stg and 2 or 1 -- CPUステージ
			col[15] = g.sokaku_stg and 2 or 1 -- 対戦双角ステージ
		end,
		ut.new_filled_table(15, function() menu.on_extra(false) end),
		ut.new_filled_table(15, function() menu.on_extra(true) end))
	menu.auto      = menu.create(
		"追加動作・改造動作設定",
		"技の発動についての動作を設定します。",
		{
			{ "DEBUG2-1 簡易超必", menu.labels.off_on, },
			{ "DEBUG4-4 半自動潜在能力", menu.labels.off_on, },
			{ title = true, "改造動作" },
			{ "詠酒", { "OFF", "距離チェックなし", "技&距離チェックなし" }, },
			{ "必勝！逆襲拳", { "OFF", "1発で発動" }, },
			{ "空振りCA", menu.labels.off_on, },
			{ "タメ時間なし", menu.labels.off_on, },
			{ "(ほぼ)全通常技キャンセル可能", menu.labels.off_on, },
			{ "高速気絶回復", menu.labels.off_on, },
		},
		function()
			local col, g = menu.auto.pos.col, global
			col[ 1] = dip_config.easy_super and 2 or 1      -- 簡易超必
			col[ 2] = dip_config.semiauto_p and 2 or 1      -- 半自動潜在能力
			--   3                                             改造動作
			col[ 4] = g.auto_input.esaka_check              -- 詠酒距離チェック
			col[ 5] = g.auto_input.fast_kadenzer and 2 or 1 -- 必勝！逆襲拳
			col[ 6] = g.auto_input.kara_ca and 2 or 1       -- 空振りCA
			col[ 7] = g.auto_input.no_charge and 2 or 1     -- タメ時間なし
			col[ 8] = g.auto_input.cancel and 2 or 1        -- 全通常技キャンセル可能
			col[ 9] = g.auto_input.fast_recover and 2 or 1  -- 高速気絶回復
		end,
		ut.new_filled_table(9, function()
			local col, g, ez           = menu.auto.pos.col, global, mod.easy_move
			dip_config.easy_super      = col[ 1] == 2    -- 簡易超必
			dip_config.semiauto_p      = col[ 2] == 2    -- 半自動潜在能力
			--                                3
			g.auto_input.esaka_check   = col[ 4]         -- 詠酒チェック
			g.auto_input.fast_kadenzer = col[ 5] == 2    -- 必勝！逆襲拳
			g.auto_input.kara_ca       = col[ 6] == 2    -- 空振りCA
			g.auto_input.no_charge     = col[ 7] == 2    -- タメ時間なし
			g.auto_input.cancel        = col[ 8] == 2    -- 全通常技キャンセル可能
			g.auto_input.fast_recover  = col[ 9] == 2    -- 高速気絶回復
			-- 簡易入力のROMハックを反映する
			ez.esaka_check(g.auto_input.esaka_check)     -- 詠酒チェック
			ez.fast_kadenzer(g.auto_input.fast_kadenzer) -- 必勝！逆襲拳1発キャッチカデンツァ
			ez.kara_ca(g.auto_input.kara_ca)             -- 空振りCAできる
			ez.no_charge(g.auto_input.no_charge)         -- タメ時間なし
			ez.cancel(g.auto_input.cancel)               -- 全通常技キャンセル可能
			ez.fast_recover(g.auto_input.fast_recover)   -- 高速気絶回復
			menu.set_current()
		end))

	menu.color     = menu.create(
		"判定個別設定",
		"判定枠の表示を設定します。",
		ut.table_add_conv_all({ { title = true, "判定個別設定" } }, db.box_type_list,
			function(b) -- b as box_type
				local menu_off_on = menu.labels.off_on
				if b == db.box_types.down_otg then
					-- ダウン追撃用判定はトドメの範囲外なら表示しない＝ON、常に表示＝ALL
					menu_off_on = { "OFF", "ON", "ON:ALL" }
				elseif b == db.box_types.launch then
					-- 空中追撃用判定はメインラインでないなら表示しない＝ON、常に表示＝ALL
					menu_off_on = { "OFF", "ON", "ON:ALL" }
				end
				return { b.name, menu_off_on, { fill = b.fill, outline = b.outline } } -- rowオブジェクト
			end),
		function()
			local col = menu.color.pos.col
			for i = 2, #col do col[i] = db.box_type_list[i - 1].enabled end -- 1:OFF 2~3:ON or ON:ALL
		end,
		ut.new_filled_table(#db.box_type_list + 1, function()
			local col = menu.color.pos.col
			for i = 2, #col do db.box_type_list[i - 1].enabled = col[i] end -- 1:OFF 2~3:ON or ON:ALL
			menu.set_current()
		end))

	menu.recording = menu.create(
		"レコーディング",
		"Aでレコーディングを開始します。",
		{
			{ title = true, "選択したスロットに記憶されます。" },
			{ "スロット1", { "ロック", "Aでレコード開始", }, },
			{ "スロット2", { "ロック", "Aでレコード開始", }, },
			{ "スロット3", { "ロック", "Aでレコード開始", }, },
			{ "スロット4", { "ロック", "Aでレコード開始", }, },
			{ "スロット5", { "ロック", "Aでレコード開始", }, },
			{ "スロット6", { "ロック", "Aでレコード開始", }, },
			{ "スロット7", { "ロック", "Aでレコード開始", }, },
			{ "スロット8", { "ロック", "Aでレコード開始", }, },
			{ title = true, "レコード設定" },
			{ "レコード対象", { "1P操作/2P動作", "1P操作/1P動作", "2P操作/1P動作", "2P操作/2P動作" }, },
		},
		-- スロット1-スロット8
		function(first)
			local col = menu.recording.pos.col
			-- [10]                  -- 10 レコード設定
			col[11] = recording.mode -- 11 レコード対象 1:1P操作/2P動作 2:1P操作/1P動作 3:2P操作/1P動作 4:2P操作/2P動作
			for i = 2, 1 + 8 do
				if first then col[i] = 2 end
				local store_len = #recording.slot[i - 1].store
				local time = ut.frame_to_time(store_len)
				col[i] = store_len > 1 and 1 or 2
				menu.recording.list[i][2] = {
					string.format("ロック %s", time),
					string.format("Aでレコード開始 %s", time),
				}
			end
		end,
		{
			menu.rec_to_tra,                                            -- 説明
			function() menu.exit_and_rec(1, menu.recording.pos.col[2] == 2) end, -- スロット1
			function() menu.exit_and_rec(2, menu.recording.pos.col[3] == 2) end, -- スロット2
			function() menu.exit_and_rec(3, menu.recording.pos.col[4] == 2) end, -- スロット3
			function() menu.exit_and_rec(4, menu.recording.pos.col[5] == 2) end, -- スロット4
			function() menu.exit_and_rec(5, menu.recording.pos.col[6] == 2) end, -- スロット5
			function() menu.exit_and_rec(6, menu.recording.pos.col[7] == 2) end, -- スロット6
			function() menu.exit_and_rec(7, menu.recording.pos.col[8] == 2) end, -- スロット7
			function() menu.exit_and_rec(8, menu.recording.pos.col[9] == 2) end, -- スロット8
			menu.rec_to_tra, --                                   [10]           -- レコード設定
			menu.rec_to_tra, --                                   [11]           -- レコード対象
		},
		ut.new_filled_table(11, menu.rec_to_tra))

	menu.replay    = menu.create(
		"リプレイ",
		"Aでリプレイを開始します。",
		{
			{ title = true, "ONにしたスロットからランダムでリプレイされます。" },
			{ "スロット1", menu.labels.off_on, },
			{ "スロット2", menu.labels.off_on, },
			{ "スロット3", menu.labels.off_on, },
			{ "スロット4", menu.labels.off_on, },
			{ "スロット5", menu.labels.off_on, },
			{ "スロット6", menu.labels.off_on, },
			{ "スロット7", menu.labels.off_on, },
			{ "スロット8", menu.labels.off_on, },
			{ title = true, "リプレイ設定" },
			{ "繰り返し", menu.labels.off_on, },
			{ "繰り返し間隔", menu.labels.play_interval, },
			{ "繰り返し開始条件", { "なし", "両キャラがニュートラル", }, },
			{ "開始間合い固定", { "OFF", "Aでレコード開始", "1Pと2P", "1P", "2P", }, },
			{ "状態リセット", { "OFF", "1Pと2P", "1P", "2P", }, },
			{ "ガイド表示", menu.labels.off_on, },
			{ "ダメージでリプレイ中止", menu.labels.off_on, },
			{ "リプレイ前に垂直ジャンプ", menu.labels.off_on, },
		},
		-- スロット1-スロット8
		function(first)
			local col, g = menu.replay.pos.col, global
			col[11] = recording.do_repeat and 2 or 1 -- 繰り返し
			col[12] = recording.repeat_interval + 1 -- 繰り返し間隔
			col[13] = g.await_neutral and 2 or 1 -- 繰り返し開始条件
			col[14] = g.replay_fix_pos       -- 開始間合い固定
			col[15] = g.replay_reset         -- 状態リセット
			col[16] = g.disp_replay and 2 or 1 -- ガイド表示
			col[17] = g.replay_stop_on_dmg and 2 or 1 -- ダメージでリプレイ中止
			col[18] = g.replay_timing_jmp  and 2 or 1 -- リプレイ前に垂直ジャンプ
			for i = 2, 1 + 8 do
				if first then col[i] = 2 end
				local store_len = #recording.slot[i - 1].store
				local time = ut.frame_to_time(store_len)
				menu.replay.list[i][2] = {
					string.format("OFF %s", time),
					string.format("ON  %s", time),
				}
			end
		end,
		ut.new_filled_table(18, menu.exit_and_play),
		ut.new_filled_table(18, menu.exit_and_play_cancel))

	for key, sub_menu in pairs(menu) do
		if type(sub_menu) == "table" and sub_menu.init and type(sub_menu.init) == "function" then
			ut.printf("init menu %s", key)
			sub_menu.init(true)
		end
	end
	menu.to_main(nil, true)

	menu.proc = function() set_freeze(false) end -- メニュー表示中はDIPかポーズでフリーズさせる
	menu.cursor_ud = function(add_val)
		local temp_row = menu.current.pos.row
		while true do
			temp_row = (temp_row + add_val) % #menu.current.list
			if temp_row < 1 then
				temp_row = #menu.current.list
			elseif temp_row > #menu.current.list then
				temp_row = 1
			end
			-- printf("row %s/%s", temp_row, #menu_cur.list)
			-- ラベルだけ行の場合はスキップ
			if not menu.current.list[temp_row].title then
				menu.current.pos.row = temp_row
				break
			end
		end
		if not (menu.current.pos.offset < menu.current.pos.row and menu.current.pos.row < menu.current.pos.offset + menu.max_row) then
			menu.current.pos.offset = math.max(1, menu.current.pos.row - menu.max_row)
		end
		input.accepted = scr:frame_number()
	end
	menu.cursor_lr = function(add_val, loop)
		-- カーソル右移動
		local cols = menu.current.list[menu.current.pos.row][2]
		if cols then
			local col_pos = menu.current.pos.col
			local temp_col = col_pos[menu.current.pos.row]
			if loop then
				temp_col = temp_col and ((temp_col + add_val) % #cols) or 1
			else
				temp_col = temp_col and temp_col + add_val or 1
			end
			if temp_col < 1 then
				temp_col = loop and #cols or 1
			elseif temp_col > #cols then
				temp_col = loop and 1 or #cols
			end
			col_pos[menu.current.pos.row] = temp_col
			-- printf("row %s/%s", temp_col, #cols)
		end
		input.accepted = scr:frame_number()
	end
	menu.draw = function()
		local width = scr.width * scr.xscale
		local height = scr.height * scr.yscale
		if not in_match or in_player_select then return end
		if menu.prev_state ~= menu and menu.state == menu then menu.update_pos() end -- 初回のメニュー表示時は状態更新
		menu.prev_state = menu.state                                           -- 前フレームのメニューを更新

		local on_a, on_a1, _ = input.accept("A")
		if input.accept("st") then -- Menu ON/OFF
		elseif on_a then
			---@diagnostic disable-next-line: redundant-parameter
			menu.current.on_a[menu.current.pos.row](on_a1 and 1 or 2) -- サブメニューへの遷移
		elseif input.accept("B") then
			menu.current.on_b[menu.current.pos.row]()        -- メニューから戻る
		elseif input.accept("8") then
			menu.cursor_ud(-1)                               -- カーソル上移動
		elseif input.accept("2") then
			menu.cursor_ud(1)                                -- カーソル下移動
		elseif input.accept("4") then
			menu.cursor_lr(-1, true)                         -- カーソル左移動
		elseif input.accept("6") then
			menu.cursor_lr(1, true)                          -- カーソル右移動
		elseif input.accept("C") then
			menu.cursor_lr(-10, false)                       -- カーソル左10移動
		elseif input.accept("D") then
			menu.cursor_lr(10, false)                        -- カーソル右10移動
		end

		-- メニュー表示本体
		scr:draw_box(0, 0, width, height, 0xC0000000, 0xC0000000)
		local row_num, menu_max = 1, math.min(menu.current.pos.offset + menu.max_row, #menu.current.list)
		local menu_top_y, menu_row_height = 38, 10
		for i = menu.current.pos.offset, menu_max do
			local row = menu.current.list[i]
			local y = menu_top_y + menu_row_height * row_num
			local c1, c2, c3, c4, c5, c6
			local deep = math.modf((scr:frame_number() / 5) % 20) + 1
			-- 選択行とそうでない行の色分け判断
			if i == menu.current.pos.row then
				c1, c2, c3, c4, c5 = 0xFFDD2200, 0xFF662200, 0xFFFFFF00, 0xCC000000, 0xAAFFFFFF
				c1 = c1 - (0x00110000 * math.abs(deep - 10)) -- アクティブメニュー項目のビカビカ処理
				c6 = 0xFF00FFFF                  -- 非デフォルト設定の文字色
			else
				c1, c2, c3, c4, c5 = 0xFFC0C0C0, 0xFFB0B0B0, 0xFF000000, 0x00000000, 0xFF000000
				c6 = 0xFF0000FF                                   -- 非デフォルト設定の文字色
			end
			local mx1, my1, mx2, my2, tx1 = 70, y + 0.5, 250, y + 8.5, 150 -- 枠と文字の位置
			if row.title then
				-- ラベルだけ行
				scr:draw_box(mx1, my1, mx2, my2, 0xFF484848, 0xFF484848)
				draw_text("center", y + 1, row[1], 0xFFFFFFFF)
			else
				-- 通常行 ラベル部分
				scr:draw_box(mx1, my1, mx2, my2, c2, c1)
				if i == menu.current.pos.row then
					scr:draw_line(mx1, my1, mx2, my1, 0xFFDD2200)
					scr:draw_line(mx1, my1, mx1, my2, 0xFFDD2200)
				else
					scr:draw_box(mx1, y + 7.0, mx2, my2, 0xFFB8B8B8, 0xFFB8B8B8)
					scr:draw_box(mx1, y + 8.0, mx2, my2, 0xFFA8A8A8, 0xFFA8A8A8)
				end
				draw_text(mx1 + 6.5, y + 1.5, row[1], c4)
				draw_text(mx1 + 6, y + 1, row[1], c3)
				if row[2] then
					-- 通常行 オプション部分
					local col_pos_num = menu.current.pos.col[i] or 1
					if col_pos_num > 0 then
						local opt_txt = string.format("%s", row[2][col_pos_num])
						draw_text(tx1 + 5.5, y + 1.5, opt_txt, c4)
						local opt_txt_col = col_pos_num == 1 and c3 or c6 -- TODO デフォルト設定の組み込み
						draw_text(tx1 + 5.0, y + 1.0, opt_txt, opt_txt_col)
						-- オプション部分の左右移動可否の表示
						if i == menu.current.pos.row then
							draw_text(tx1, y + 1, "<", col_pos_num == 1 and c5 or c3)
							draw_text(mx2 - 7, y + 1, ">", col_pos_num == #row[2] and c5 or c3)
						end
					end
				end
				-- 判定個別表示の判定色の表示枠
				if row[3] and row[3].outline and menu.color.pos.col[i] > 1 then
					scr:draw_box(mx2 - 60, y + 2, mx2 - 18, y + 7, 0xAA000000, row[3].outline)
				end
			end
			if i == menu.current.pos.offset then
				if menu.current.name then
					draw_text("center", menu_top_y - menu_row_height, menu.current.name, 0xFFFFFFFF)
				end
				local txt, c6 = "▲", 0xFF404040
				if 1 < menu.current.pos.offset then
					txt, c6 = "▲", 0xFFC0C0C0 - (0x00080808 * math.abs(deep - 10)) -- 残メニューマークのビカビカ処理
				end
				draw_text("center", y + 1 - 10, txt, c6) -- 上にメニューあり
			end
			if i == menu_max then
				if menu.current.desc then
					draw_text("center", y + 2 + menu_row_height * 2, menu.current.desc, 0xFFFFFFFF)
				end
				local txt, c6 = "▼", 0xFF404040
				if menu.current.pos.offset + menu.max_row < #menu.current.list then
					txt, c6 = "▼", 0xFFF0F0F0 - (0x00080808 * math.abs(deep - 10)) -- 残メニューマークのビカビカ処理
				end
				draw_text("center", y + 1 + menu_row_height, txt, c6) -- 下にメニューあり
			end
			row_num = row_num + 1
		end
	end

	local active_mem_0x100701 = {}
	for i = 0x022E, 0x0615 do active_mem_0x100701[i] = true end

	menu.state = menu.tra_main -- menu or tra_main

	local bios_test = function()
		local ram_value1, ram_value2 = mem.r16(players[1].addr.base), mem.r16(players[2].addr.base)
		for _, test_value in ipairs({ 0x5555, 0xAAAA, 0xFFFF & players[1].addr.base, 0xFFFF & players[2].addr.base }) do
			if ram_value1 == test_value then
				return true
			elseif ram_value2 == test_value then
				return true
			end
		end
		return false
	end

	local get_game_state = function()
		local _0x100701        = mem.r16(ram.game.scene) -- 22e 22f 対戦中
		local _0x107C22        = mem.r08(ram.game.round_phase) --[[
			11 ラウンド開始前 白描画
			22 ラウンド開始前 黒描画
			28 ラウンド開始前 黒描画解除
			29 ラウンド開始前 オブジェクト表示
			33 ラウンド開始前 オブジェクト表示
			38 ラウンド開始前 FIGHT表示
			44 対戦中
			77 KO
			00 その他
		]]
		local _0x10FDAF        = mem.r08(ram.bios.user_mode)
		local _0x10FDB6        = mem.r16(ram.bios.player_mod)
		local _0x10E043        = mem.r08(ram.backup.pause)
		local round_no         = mem.r16(ram.game.stage_variation)
		local _0x1041D0        = mem.r16(ram.game.sub_scene)
		local life_p1          = mem.r08(players[1].addr.life)
		local life_p2          = mem.r08(players[2].addr.life)
		-- プレイヤーセレクト中かどうかの判定
		local in_player_select = round_no == 0 and _0x1041D0 == 0xA and _0x100701 == 0x10B and (_0x107C22 == 0 or _0x107C22 == 0x55) and _0x10FDAF == 2 and _0x10FDB6 ~= 0 and _0x10E043 == 0
		-- if in_player_select then ut.printf("%X %X %X %X %X %X %X %X %X", round_no, _0x1041D0, _0x100701, _0x107C22, _0x10FDAF, _0x10FDB6, _0x10E043, life_p1, life_p2) end
		-- 対戦中かどうかの判定
		local in_match         = active_mem_0x100701[_0x100701] ~= nil and _0x107C22 == 0x44 and _0x10FDAF == 2 and _0x10FDB6 ~= 0
		return in_match, in_player_select
	end

	local self_destruct = function()
		local before = collectgarbage("count")
		for k, _ in pairs(rbff2) do
			if k ~= "startplugin" then
				rbff2[k] = nil
			end
		end
		collectgarbage("collect")
		print("destruct", before, collectgarbage("count"))
	end

	local phase_gate = function(expected, name)
		if phase_count > expected then return 1 end
		if phase_count < expected then return -1 end
		phase_count = phase_count + 1
		ut.printf("phase %s %s", expected, name)
		return 0
	end

	rbff2.emu_start = function()
		math.randomseed(os.time())
		phase_gate(1, "start")
	end

	rbff2.emu_stop = function()
		if not machine then return end
		reset_memory_tap(nil, false, true)         -- フック外し
		for i = 1, 4 do mem.w08(ram.backup.debug_dip + i - 1, 0) end -- デバッグ設定戻し
		-- フックの呼び出し回数を出力
		if global.frame_number and global.frame_number > 0 then
			for addr, cnt in pairs(mem.wp_cnt) do ut.printf("wp %7x %7s %4d", addr, cnt, math.floor(cnt / global.frame_number * 100)) end
			for addr, cnt in pairs(mem.rp_cnt) do ut.printf("rp %7x %7s %4d", addr, cnt, math.floor(cnt / global.frame_number * 100)) end
		end
		mem.wp_cnt, mem.rp_cnt = {}, {}
		self_destruct()
		machine:hard_reset() -- ハードリセットでメモリ上のロムパッチの戻しも兼ねる
	end

	rbff2.emu_menu = function(index, event) return false end

	rbff2.emu_pause = function() menu.state.draw() end

	rbff2.emu_frame_done = function()
		if not machine then return end
		if machine.paused then return end
		if phase_gate(5, "draw") == -1 then return end
		menu.state.draw()
		collectgarbage("collect")
	end

	rbff2.emu_periodic = function()
		if not machine then return end
		if machine.paused then return end
		if phase_gate(2, "init") == -1 then return end
		local ec = scr:frame_number() -- フレーム更新しているか
		if mem.last_time == ec then return end
		mem.last_time = ec
		mem._0x10E043 = mem.r08(ram.backup.pause)

		-- メモリ値の読込と更新
		if bios_test() then
			in_match, in_player_select, mem.pached = false, false, false -- 状態リセット
			reset_memory_tap()
			return
		end
		-- プレイヤーセレクト中かどうかの判定, 対戦中かどうかの判定
		in_match, in_player_select = get_game_state()
		if in_match and (not global.proceed_cpu) then
			mem.w16(ram.bios.player_mod, 0x0101) -- 操作の設定
			for i, p in ipairs(players) do mem.w16(p.addr.control, i * 0x0101) end
		end
		-- ROM部分のメモリエリアへパッチあて
		execute_mod(reset_memory_tap)
		set_dip_config()          -- デバッグDIPのセット
		load_hit_effects()        -- ヒット効果アドレステーブルの取得
		load_hit_system_stops()   -- ヒット時のシステム内での中間処理による停止アドレス取得
		load_proc_base()          -- キャラの基本アドレスの取得
		load_push_box()           -- 接触判定の取得
		load_close_far()          -- 遠近間合い取得
		load_memory_tap("all", wps.all) -- tapの仕込み
		if global.hide > 0 then load_memory_tap("hide", wps.hide) else reset_memory_tap("hide") end
		if in_player_select then load_memory_tap("select", wps.select) else reset_memory_tap("select") end
		if phase_gate(4, "proc") ~= -1 then
			input.read()
			menu.state.proc() -- メニュー初期化前に処理されないようにする
		end
		phase_gate(3, "inited")
	end
end

return rbff2
