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
local ut  = require("rbff2training/util")
local db  = require("rbff2training/data")
local mem = require("rbff2training/mem")
local ram = require("rbff2training/ram")
-- トレーニングのメニュー。rbff2.lua の startplugin から2段階で生成する。
-- new() はメニューの状態と遷移を作り、build(menu, deps) はプレイヤーや記録の準備後に各画面を組み立てる。
local M = {}

M.new = function()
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
	return menu
end

M.build = function(menu, deps)
	-- is_in_match と is_in_player_select は、startplugin で毎フレーム更新する値を返す関数である
	local rbff2, choice, cls_joy, cls_ps, dip_config, draw,
		global, goto_player_select, hide_options, hook_cmd_types, input, machine,
		mod, players, recording, restart_fight, rvs_wake_types, scr,
		set_dip_config, set_freeze, is_in_match, is_in_player_select = ut.take_deps("menu", deps,
		"rbff2", "choice", "cls_joy", "cls_ps", "dip_config", "draw",
		"global", "goto_player_select", "hide_options", "hook_cmd_types", "input", "machine",
		"mod", "players", "recording", "restart_fight", "rvs_wake_types", "scr",
		"set_dip_config", "set_freeze", "is_in_match", "is_in_player_select")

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
				desc = "ONにしたスロットからランダムで発動されます。\n記録スロットはリバーサルのタイミングから記録した入力を再生します。",
				list = list,
				pos = { offset = 1, row = 1, col = col, },
				on_a = on_ab,
				on_b = on_ab,
			})
			for _, bs in ipairs(choice.rvs_list(char_data)) do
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
			-- 12〜15 の表示は「3F目」から始まるが値は 1 から始まる。相手の動作がゲームに反映されてから
			-- 実質的に動作するのが 3F 目になるため、表示を 2F 進めている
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
		if not is_in_match() or is_in_player_select() then return end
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
				draw.text("center", y + 1, row[1], 0xFFFFFFFF)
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
				draw.text(mx1 + 6.5, y + 1.5, row[1], c4)
				draw.text(mx1 + 6, y + 1, row[1], c3)
				if row[2] then
					-- 通常行 オプション部分
					local col_pos_num = menu.current.pos.col[i] or 1
					if col_pos_num > 0 then
						local opt_txt = string.format("%s", row[2][col_pos_num])
						draw.text(tx1 + 5.5, y + 1.5, opt_txt, c4)
						local opt_txt_col = col_pos_num == 1 and c3 or c6 -- TODO デフォルト設定の組み込み
						draw.text(tx1 + 5.0, y + 1.0, opt_txt, opt_txt_col)
						-- オプション部分の左右移動可否の表示
						if i == menu.current.pos.row then
							draw.text(tx1, y + 1, "<", col_pos_num == 1 and c5 or c3)
							draw.text(mx2 - 7, y + 1, ">", col_pos_num == #row[2] and c5 or c3)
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
					draw.text("center", menu_top_y - menu_row_height, menu.current.name, 0xFFFFFFFF)
				end
				local txt, c6 = "▲", 0xFF404040
				if 1 < menu.current.pos.offset then
					txt, c6 = "▲", 0xFFC0C0C0 - (0x00080808 * math.abs(deep - 10)) -- 残メニューマークのビカビカ処理
				end
				draw.text("center", y + 1 - 10, txt, c6) -- 上にメニューあり
			end
			if i == menu_max then
				if menu.current.desc then
					draw.text("center", y + 2 + menu_row_height * 2, menu.current.desc, 0xFFFFFFFF)
				end
				local txt, c6 = "▼", 0xFF404040
				if menu.current.pos.offset + menu.max_row < #menu.current.list then
					txt, c6 = "▼", 0xFFF0F0F0 - (0x00080808 * math.abs(deep - 10)) -- 残メニューマークのビカビカ処理
				end
				draw.text("center", y + 1 + menu_row_height, txt, c6) -- 下にメニューあり
			end
			row_num = row_num + 1
		end
	end
end

return M
