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
local ram = require("rbff2training/ram")
-- rbff2.lua から new(deps) で生成する。deps には REQUIRED の変数を渡す。
local M = {}

local REQUIRED = { "base_path", "db", "mem", "pgm", "ut" }

M.new = function(deps)
	for _, dep in ipairs(REQUIRED) do
		assert(deps[dep] ~= nil, "mod.new: deps." .. dep .. " is required")
	end
	local base_path, db, mem, pgm, ut = deps.base_path, deps.db, deps.mem, deps.pgm, deps.ut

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

	return mod
end

return M
