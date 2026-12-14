"""rbff2training/playback.lua（記録スロットの再生器）の振る舞いを確かめる。

再生器は通常のリプレイと、リバーサルの記録スロットの再生で共用する。ROM は使わない。
"""
from __future__ import annotations

import unittest

from mock_runtime import MockMame

FAKE_ROM = bytes(256)
SIDE_LEFT, SIDE_RIGHT = 1, -1


class PlaybackTest(unittest.TestCase):
    def setUp(self):
        self.mock = MockMame(rom=FAKE_ROM, strict=True).__enter__()
        self.lua = self.mock.lua
        playback = self.lua.eval('(require("rbff2training/playback"))')
        self.next_hook, self.finished, self.remaining = playback.next_hook, playback.finished, playback.remaining
        self.new_playback = playback.new
        self.cmd = self.lua.eval('require("rbff2training/data").cmd_bytes')

    def tearDown(self):
        self.mock.__exit__(None, None, None)

    def slot(self, *frames):
        """各フレームを (reg_pcnt, on1f) で受け取り、記録時の向きを左にしたスロットを作る。"""
        rows = ", ".join(f"{{ reg_pcnt = {r}, on1f = {o}, on5f = {o}, hold = {r}, cmd_side = {SIDE_LEFT} }}" for r, o in frames)
        return self.lua.eval(f"{{ store = {{ {rows} }} }}")

    def player(self, cmd_side: int = SIDE_LEFT, on_hit: int = 0):
        return self.lua.eval(f"{{ cmd_side = {cmd_side}, on_hit = {on_hit} }}")

    def play_all(self, playback, p, stop_on_hit: bool = False) -> list[tuple[int, int]]:
        hooks = []
        while True:
            hook = self.next_hook(playback, p, stop_on_hit)
            if hook is None:
                return hooks
            hooks.append((hook["cmd"], hook["on1f"]))

    def new(self, slot, start_frame: int = 100):
        return self.new_playback(slot, start_frame)

    def test_plays_every_frame_in_order_then_finishes(self):
        a, b = self.cmd["_A"], self.cmd["_B"]
        pb = self.new(self.slot((a, a), (0, 0), (b, b)))
        self.assertEqual(self.play_all(pb, self.player()), [(a, a), (0, 0), (b, b)])
        self.assertTrue(self.finished(pb))

    def test_remaining_excludes_next_frame(self):
        pb = self.new(self.slot((0, 0), (0, 0), (0, 0)))
        self.assertEqual(self.remaining(pb), 2)
        self.next_hook(pb, self.player(), False)
        self.assertEqual(self.remaining(pb), 1)

    def test_opposite_side_mirrors_each_byte_independently(self):
        _4, _6, _a = self.cmd["_4"], self.cmd["_6"], self.cmd["_A"]
        # 4 を押し続けている2フレーム目は on1f に 4 がない。反転しても on1f に 6 は立たない
        pb = self.new(self.slot((_4, _4), (_4 | _a, _a)))
        self.assertEqual(self.play_all(pb, self.player(SIDE_RIGHT)), [(_6, _6), (_6 | _a, _a)])

    def test_same_side_is_not_mirrored(self):
        _4 = self.cmd["_4"]
        pb = self.new(self.slot((_4, _4)))
        self.assertEqual(self.play_all(pb, self.player(SIDE_LEFT)), [(_4, _4)])

    def test_stops_when_hit_after_start_if_enabled(self):
        pb = self.new(self.slot((0, 0), (0, 0)), start_frame=100)
        self.assertEqual(self.play_all(pb, self.player(on_hit=101), stop_on_hit=True), [])

    def test_hit_before_start_does_not_stop(self):
        pb = self.new(self.slot((0, 0), (0, 0)), start_frame=100)
        self.assertEqual(len(self.play_all(pb, self.player(on_hit=100), stop_on_hit=True)), 2)

    def test_hit_is_ignored_when_disabled(self):
        pb = self.new(self.slot((0, 0), (0, 0)), start_frame=100)
        self.assertEqual(len(self.play_all(pb, self.player(on_hit=101), stop_on_hit=False)), 2)


if __name__ == "__main__":
    unittest.main()
