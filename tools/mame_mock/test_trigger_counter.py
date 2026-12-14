"""rbff2training/trigger_counter.lua（「N 回ガードで発動」の回数の管理）の振る舞いを確かめる。

ブレイクショットとリバーサルが同じ部品で回数を数える。ROM は使わない。
"""
from __future__ import annotations

import unittest

from mock_runtime import MockMame

FAKE_ROM = bytes(256)


class TriggerCounterTest(unittest.TestCase):
    def setUp(self):
        self.mock = MockMame(rom=FAKE_ROM, strict=True).__enter__()
        counter = self.mock.lua.eval('(require("rbff2training/trigger_counter"))')
        self.new, self.update, self.reset, self.remaining = counter.new, counter.update, counter.reset, counter.remaining

    def tearDown(self):
        self.mock.__exit__(None, None, None)

    def test_enables_after_required_counts(self):
        c = self.new()
        for left in (3, 2, 1):
            self.assertEqual(self.remaining(c, 3), left)
            self.assertFalse(c["enabled"])
            self.update(c, 3, True, False)
        self.assertTrue(c["enabled"])
        self.assertEqual(self.remaining(c, 3), 0)

    def test_does_not_count_while_enabled_and_restarts_after_break(self):
        c = self.new()
        self.update(c, 2, True, False)
        self.update(c, 2, True, False)
        self.update(c, 2, True, False)  # 発動できる状態のあいだは数えない
        self.assertTrue(c["enabled"])
        self.update(c, 2, False, True)
        self.assertFalse(c["enabled"])
        self.assertEqual(self.remaining(c, 2), 2)

    def test_break_is_ignored_while_counting(self):
        c = self.new()
        self.update(c, 3, True, False)
        self.update(c, 3, False, True)
        self.assertEqual(self.remaining(c, 3), 2)

    def test_reset_discards_counts_but_keeps_enabled(self):
        c = self.new()
        self.update(c, 3, True, False)
        self.reset(c)
        self.assertEqual(self.remaining(c, 3), 3)
        self.update(c, 1, True, False)
        self.reset(c)
        self.assertTrue(c["enabled"])

    def test_required_one_enables_on_first_count(self):
        c = self.new()
        self.update(c, 1, True, False)
        self.assertTrue(c["enabled"])


if __name__ == "__main__":
    unittest.main()
