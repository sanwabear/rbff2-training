-- pairs の列挙順を実行ごとに固定する。
--
-- Lua 5.4 は文字列のハッシュの種を起動時刻とアドレスから作るため、pairs の列挙順が実行ごとに変わる。
-- 本モジュールは pairs を、キーを決まった順に並べてから列挙する関数に置き換える。
-- 数値、文字列、真偽値はその値で並べ、表や関数は初めて列挙した順に振った番号で並べる。
-- reverse を真にすると逆順に列挙する。reverse に関数を渡すと、呼び出し元の「ファイル名:行番号」ごとに逆順にするかを決める。順序を変えて結果が変わるなら、プラグインは列挙順に依存している。
-- どちらの順でも、1 から連続する整数のキーは Lua の配列部と同じく先に昇順で列挙する。

local TYPE_RANK = { number = 1, string = 2, boolean = 3 }
local OTHER_RANK = 4

return function(reverse)
	local raw_next = next
	local ids, next_id = setmetatable({}, { __mode = "k" }), 0
	local id_of = function(v)
		if not ids[v] then
			next_id = next_id + 1
			ids[v] = next_id
		end
		return ids[v]
	end
	local less = function(a, b)
		local ta, tb = TYPE_RANK[type(a)] or OTHER_RANK, TYPE_RANK[type(b)] or OTHER_RANK
		if ta ~= tb then return ta < tb end
		if ta == TYPE_RANK.boolean then return (not a) and b end
		if ta == OTHER_RANK then return id_of(a) < id_of(b) end
		return a < b
	end
	local reversed = function(a, b) return less(b, a) end
	local order_at = function()
		if type(reverse) ~= "function" then return reverse and reversed or less end
		local info = debug.getinfo(3, "Sl")
		return reverse(string.format("%s:%d", info.short_src:match("[^/]+$"), info.currentline)) and reversed or less
	end
	local raw_pairs = pairs
	pairs = function(t)
		local mt = getmetatable(t)
		if mt and mt.__pairs then return raw_pairs(t) end
		local keys, rest = {}, {}
		local n = 0
		while rawget(t, n + 1) ~= nil do
			n = n + 1
			keys[n] = n
		end
		for k in raw_next, t do
			if not (math.type(k) == "integer" and k >= 1 and k <= n) then rest[#rest + 1] = k end
		end
		-- 表のキーは並べる前に番号を振り、比較の途中で番号が増えないようにする
		for _, k in ipairs(rest) do if not TYPE_RANK[type(k)] then id_of(k) end end
		table.sort(rest, order_at())
		table.move(rest, 1, #rest, n + 1, keys)
		local i = 0
		return function()
			i = i + 1
			local k = keys[i]
			if k ~= nil then return k, rawget(t, k) end
		end, t, nil
	end
	math.randomseed(0)
end
