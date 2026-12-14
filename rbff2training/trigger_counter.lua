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
-- 「N 回ガード（やられ）で発動」の回数の管理。ブレイクショットとリバーサルで使う。
-- 数えた回数が設定の回数に達したら発動できる状態にし、条件が解けたら発動できない状態に戻す。
local M = {}

-- count は数えた回数（-1 は数え始める前）、enabled は発動できる状態のときに true
M.new = function()
	return { count = -1, enabled = false }
end

-- 1フレーム分を更新する。発動できない状態で on_count が真なら1回数え、required 回に達したら発動できる状態にして数え直す。
-- 発動できる状態で on_break が真なら、発動できない状態に戻す
M.update = function(counter, required, on_count, on_break)
	if not counter.enabled and on_count then
		counter.count = (counter.count < 1) and 1 or counter.count + 1
		if required <= counter.count then counter.enabled, counter.count = true, -1 end
	elseif counter.enabled and on_break then
		counter.enabled = false
	end
end

-- 数えた回数を捨てる。発動できる状態は変えない
M.reset = function(counter)
	counter.count = -1
end

-- 発動できる状態になるまでの残りの回数（表示用）
M.remaining = function(counter, required)
	return counter.enabled and 0 or required - math.max(counter.count, 0)
end

return M
