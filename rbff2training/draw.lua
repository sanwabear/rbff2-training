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
-- 画面への文字と枠の描画。rbff2.lua の startplugin から new(deps) で生成する。
local M = {}

M.new = function(deps)
	local scr, screen = ut.take_deps("draw", deps,
		"scr", "screen")
	local shadow = false -- 文字に影を付けるか。切り替える手段はない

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
			if shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_rtext_with_shadow               = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "right") do
			if shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
			scr:draw_text(xx, yy, s, fgcol or 0xFFFFFFFF, bgcol or 0x00000000)
		end
	end

	local draw_ctext_with_shadow               = function(x, y, str, fgcol, bgcol)
		if not str then return end
		for _, s, xx, yy in draw_text_helper(x, y, str, "center") do
			if shadow then scr:draw_text(xx + 0.5, yy + 0.5, s, shadow_col, bgcol or 0x00000000) end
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
			if shadow then scr:draw_text(xx + 0.5, y + 0.5, c, 0xFF000000) end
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

	return {
		string_width         = get_string_width,
		line_height          = get_line_height,
		btn_col              = btn_col,
		text_col             = text_col,
		text                 = draw_text,
		rtext                = draw_rtext,
		ctext                = draw_ctext,
		text_with_shadow     = draw_text_with_shadow,
		rtext_with_shadow    = draw_rtext_with_shadow,
		ctext_with_shadow    = draw_ctext_with_shadow,
		cmd_text_with_shadow = draw_cmd_text_with_shadow,
		border_box           = border_box,
		border_waku          = border_waku,
	}
end

return M
