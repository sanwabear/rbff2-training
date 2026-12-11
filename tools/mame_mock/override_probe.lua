-- ut.hash_add_all で既存のキーを別の値に上書きした箇所を記録する。
--
-- プラグインは tap の定義表を ut.hash_add_all でまとめる。同じキーがあると後の定義が前の定義を黙って消す。
-- 本モジュールは ut.hash_add_all を、上書きを記録してから元の処理を呼ぶ関数に置き換える。
-- 記録は「呼び出し元 key=キー old=消えた定義 new=残った定義」の文字列で、関数は定義した「ファイル名:行番号」で示す。

local file_of = function(src) return src:match("[^/]+$") end

local describe_value = function(v)
	if type(v) ~= "function" then return tostring(v) end
	local info = debug.getinfo(v, "S")
	return string.format("%s:%d", file_of(info.short_src), info.linedefined)
end

local describe_key = function(k)
	if math.type(k) == "integer" then return string.format("0x%X", k) end
	if type(k) == "table" and math.type(k.addr) == "integer" then return string.format("{addr=0x%X}", k.addr) end
	return tostring(k)
end

return function(ut, records)
	local raw = ut.hash_add_all
	ut.hash_add_all = function(t1, t2, pre_add)
		if t1 and t2 then
			for k, v in next, t2 do
				if t1[k] ~= nil and t1[k] ~= v then
					local caller = debug.getinfo(2, "Sl")
					table.insert(records, string.format("%s:%d key=%s old=%s new=%s",
						file_of(caller.short_src), caller.currentline, describe_key(k), describe_value(t1[k]), describe_value(v)))
				end
			end
		end
		return raw(t1, t2, pre_add)
	end
end
