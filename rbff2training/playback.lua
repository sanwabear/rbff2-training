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
local db = require("rbff2training/data")
-- 記録スロットの入力の再生器。通常のリプレイと、リバーサルの記録スロットの再生で使う。
-- 再生器は、スロットと次に流すフレームの位置と、再生を始めたフレームを持つ。
local M = {}

-- 記録した1フレーム分の入力をフックに変換する。入力時と向きが変わっている場合は、各バイトのレバーの左右を入れ替える
local to_hook = function(p, store)
	if p.cmd_side == store.cmd_side then
		return { cmd = store.reg_pcnt, on1f = store.on1f, on5f = store.on5f, hold = store.hold }
	end
	local mirror = db.mirror_lr
	return { cmd = mirror(store.reg_pcnt), on1f = mirror(store.on1f), on5f = mirror(store.on5f), hold = mirror(store.hold) }
end

-- 最後まで流し終えたときに true を返す
M.finished = function(playback)
	return playback.slot.store[playback.count] == nil
end

-- slot の入力を最初から流す再生器を作る。start_frame は再生を始めたフレーム
M.new = function(slot, start_frame)
	return { slot = slot, count = 1, start_frame = start_frame }
end

-- 次の1フレーム分の入力をフックにして返し、位置を1つ進める。
-- 最後まで流し終えたときと、stop_on_hit が真で再生を始めた後に攻撃を受けたときは nil を返す
M.next_hook = function(playback, p, stop_on_hit)
	if M.finished(playback) then return nil end
	if stop_on_hit and p.on_hit and p.on_hit > playback.start_frame then return nil end
	local store = playback.slot.store[playback.count]
	playback.count = playback.count + 1
	return to_hook(p, store)
end

-- 残りのフレーム数（リプレイ中の残り時間の表示用）。次に流すフレームは数えない
M.remaining = function(playback)
	return #playback.slot.store - playback.count
end

return M
