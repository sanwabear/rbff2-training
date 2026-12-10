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
-- rbff2.lua から new(deps) で生成する。deps には REQUIRED の変数を渡す。
local M = {}

local REQUIRED = { "db", "frame_attack_types", "frame_meter", "global", "ut" }

M.new = function(deps)
	for _, dep in ipairs(REQUIRED) do
		assert(deps[dep] ~= nil, "frame_txt.new: deps." .. dep .. " is required")
	end
	local db, frame_attack_types, frame_meter, global, ut = deps.db, deps.frame_attack_types, deps.frame_meter, deps.global, deps.ut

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

	return frame_txt
end

return M
