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
local gm                       = {}
-- ワーク RAM の番地（AES 版 rbff2h）
-- 役割を確かめられない番地は、名前の末尾を番地の下位桁にし、コメントに「要確認」と書く。
local ram = {
	link_base = 0x100000, -- 16ビットリンクの基底。リンクの値に足して番地にする
	-- プレイヤーごとの番地。[1] が 1P、[2] が 2P
	player    = {
		{
			base         = 0x100400, -- プレイヤー構造体の先頭
			char         = 0x107BA5, -- キャラID
			color        = 0x107BAC, -- カラー A=0x00 D=0x01
			stun_limit   = 0x10B84E, -- 最大気絶値
			stun         = 0x10B850, -- 現在気絶値
			stun_timer   = 0x10B854, -- 気絶値ゼロ化までの残フレーム数
			combo_count  = 0x10B4E1, -- 一時的なコンボ数
			last_combo   = 0x10B4E5, -- 最近のコンボ数
			knockback4   = 0x10B4E7, -- 1ならやられ中(投げ技は反映されない)
			key_hold     = 0x1041AE, -- キー入力 押しっぱなし
			key_on5f     = 0x1041AF, -- キー入力 押し5F有効
			key_on1f     = 0x1041B0, -- キー入力 押し1F有効
		},
		{
			base         = 0x100500,
			char         = 0x107BA7,
			color        = 0x107BAD,
			stun_limit   = 0x10B856,
			stun         = 0x10B858,
			stun_timer   = 0x10B85C,
			combo_count  = 0x10B4E0, -- 1P と並びが逆になる
			last_combo   = 0x10B4E4, -- 1P と並びが逆になる
			knockback4   = 0x10B4E8,
			key_hold     = 0x1041B2,
			key_on5f     = 0x1041B3,
			key_on1f     = 0x1041B4,
		},
	},
	-- プレイヤー構造体の先頭からのオフセット
	obj       = {
		x           = 0x20, -- X座標
		y           = 0x24, -- Y座標
		z           = 0x28, -- Z座標
		dir         = 0x58, -- 向き
		cmd_side    = 0x86, -- コマンド入力でのキャラ向きチェック用 00:左側 80:右側
		sway_status = 0x89, -- ライン状態 80:奥ライン 1:奥へ移動中 82:手前へ移動中 0:手前
		life        = 0x8B, -- 体力
	},
	stage     = {
		base = 0x100E00, -- ステージの構造体の先頭
		x    = 0x100E20, -- ステージ X
		y    = 0x100E24, -- ステージ Y
		z    = 0x100E28, -- ステージ Z
		w2c  = 0x100E2C, -- 要確認
		w30  = 0x100E30, -- 要確認
		w34  = 0x100E34, -- 要確認
		w38  = 0x100E38, -- 要確認
		w3c  = 0x100E3C, -- 要確認
		w7c  = 0x100E7C, -- 要確認
		b1a4 = 0x10B1A4, -- 要確認 記録機能がステージと一緒に保存する
	},
	game      = {
		control         = 0x100024, -- 要確認 1P 開始で 0x01010001、2P 開始で 0x02020002 を書く
		select_side     = 0x100026, -- 要確認 キャラクター選択中の操作側
		c027            = 0x100027, -- 要確認 control と一緒に 3 を書く
		scene           = 0x100701, -- 22e 22f 対戦中、10B キャラクター選択中
		sub_scene       = 0x1041D0, -- 要確認 キャラクター選択中は 0xA
		freeze          = 0x1041D2, -- 0x00 で停止、0xFF で解除
		challenger      = 0x1041D3, -- 乱入フラグ
		vs_mode         = 0x1041D6, -- 対戦モード 3:対戦
		cpu_progress    = 0x107BA6, -- CPU戦の進行数。対戦モード以外では BGM の番号としても読む
		shadow          = 0x107BB0, -- 影消し or 双角ステージの反射→影化
		stage1          = 0x107BB1, -- ステージ
		bb5             = 0x107BB5, -- 要確認 キャラクター選択へ戻るときに 1 を書く
		stage2          = 0x107BB7, -- ステージ
		stage_variation = 0x107BB8, -- ステージのバリエーション。ラウンド番号としても読む
		skip_char_load  = 0x107C1F, -- キャラデータの読み込み無視フラグ
		round_phase     = 0x107C22, -- 11:白描画 22:黒描画 28:黒描画解除 29,33:オブジェクト表示 38:FIGHT表示 44:対戦中 77:KO
		fix_time        = 0x107C28, -- タイム固定
		frame_counter   = 0x107C2A, -- 0x176E で止まるフレームカウンタ
		skip_frame1     = 0x107EBE, -- 潜在能力強制停止
		skip_frame2     = 0x107EBF, -- 潜在能力強制停止
		ec6             = 0x107EC6, -- 要確認 キャラクター選択の操作の入れ替えに使う
		vs_bgm          = 0x10A8D4, -- 対戦モード3 BGM
		pushbox         = 0x10B862, -- 押し合い判定で使用
	},
	video     = {
		bg_layers     = 0x107762, -- 背景を消すときに 0 を書く
		sprite_layers = 0x107765, -- ビット0〜2で3つの帯の描画を切り替える
	},
	sound     = {
		request = 0x10D612, -- 要確認 カーソル音を鳴らすときに書く
		trigger = 0x10D713, -- 要確認 カーソル音を鳴らすときに書く
	},
	backup    = {
		debug_dip = 0x10E000, -- デバッグ DIP の先頭
		aes_time  = 0x10E024, -- 残タイム家庭用オプション 0x0:45 0x1:60 0x2:90 0x3:infinity
		pause     = 0x10E043, -- 手動でポーズしたときに00以外になる
	},
	bios      = {
		user_mode  = 0x10FDAF, -- 要確認 NEOGEO BIOS の BIOS_USER_MODE（2 でゲーム中）
		player_mod = 0x10FDB6, -- 要確認 NEOGEO BIOS の BIOS_PLAYER_MOD1（操作の設定）
		fe32       = 0x10FE32, -- 要確認 0 を書くと家庭用モードになる
	},
}

return ram
