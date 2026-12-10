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
-- ランダム抽出システム（完全仕様準拠版）
-- rbff2.lua から new(deps) で生成する。deps.ut に util を渡す。
local M = {}

M.new = function(deps)
	local ut = assert(deps.ut, "rnd_picker.new: deps.ut is required")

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

	return rnd_picker
end

return M
