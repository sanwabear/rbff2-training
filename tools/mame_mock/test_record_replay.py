"""rbff2training/rec/recorder.lua で記録し、replay.lua で再生する一巡をモックの上で確かめる。

実機の代わりに、モックで合成の対戦中の状態を作り、CPU のアクセスを毎フレーム起こす。
プラグインを起動するため ROM が必要であり、ROM がなければ飛ばす。
"""
from __future__ import annotations

import os
import struct
import tempfile
import unittest
from collections import Counter
from pathlib import Path
from unittest import mock as umock

from mock_runtime import REPO_ROOT, MockMame, load_p1, rom_zip_path
from scenarios import Driver, match, play, replay_scenario

RECORDER = REPO_ROOT / "rbff2training" / "rec" / "recorder.lua"
RECORD_FRAMES = 20
EXTRA_FRAMES = 3  # 記録を始めるフレームと、記録の終了を越えるフレーム
ACTS = (0x0B, 0x0C, 0x0D, 0x0E)  # data.lua の acts にある行動 ID
EVENT_FRAME = 3
EVENT_HEAD = "<BIIHHB"
FRAME_HEAD = "<BIBBBI"
HEADER = "<HIB"
MAGIC_SIZE = 6

IMAGE = load_p1(rom_zip_path(REPO_ROOT))


def synthetic_cpu(ctl):
    def on_cpu(frame):
        ctl.set_reg("A4", 0x100400)
        ctl.cpu_write(0x11000, 0x100420, 2, 100 + frame)
        ctl.cpu_write(0x11010, 0x100460, 2, ACTS[frame % len(ACTS)])
        ctl.cpu_write(0x11020, 0x100520, 2, 200 - frame)
        ctl.cpu_read(0x11030, 0x10048E, 1)
    return on_cpu


def events(path: Path) -> Counter:
    """記録の (種類, PC, 番地) ごとの件数を数える。"""
    data = path.read_bytes()
    pos = MAGIC_SIZE
    _, ram_size, reg_count = struct.unpack_from(HEADER, data, pos)
    pos += struct.calcsize(HEADER)
    for _ in range(reg_count):
        pos += 1 + data[pos]
    pos += ram_size
    counts = Counter()
    while pos < len(data):
        if data[pos] == EVENT_FRAME:
            pos += struct.calcsize(FRAME_HEAD) + 4 * reg_count
            continue
        kind, pc, offset, _, _, with_regs = struct.unpack_from(EVENT_HEAD, data, pos)
        pos += struct.calcsize(EVENT_HEAD) + 4 * reg_count * with_regs
        counts[(kind, pc, offset)] += 1
    return counts


@unittest.skipIf(IMAGE is None, "ROM がない")
class RecordReplayTest(unittest.TestCase):
    def setUp(self):
        self.out = tempfile.TemporaryDirectory()
        env = {"RBFF2_REC_DIR": self.out.name, "RBFF2_REC_FRAMES": str(RECORD_FRAMES)}
        with umock.patch.dict(os.environ, env), MockMame(rom=IMAGE.program) as m:
            m.boot()
            match(Driver(m))
            m.lua.execute(f'dofile("{RECORDER.as_posix()}")')
            m.step(RECORD_FRAMES + EXTRA_FRAMES, on_cpu=synthetic_cpu(m.ctl))
        self.path = next(Path(self.out.name).glob("*.rbrec"))

    def tearDown(self):
        self.out.cleanup()

    def test_records_only_cpu_accesses_once(self):
        counts = events(self.path)
        # プラグイン自身の書き込みは記録せず、同じワードに tap が二つあっても1回の読み出しは1件にする
        self.assertEqual(set(counts.values()), {RECORD_FRAMES})
        self.assertEqual({(kind, pc) for kind, pc, _ in counts},
                         {(1, 0x11000), (1, 0x11010), (1, 0x11020), (2, 0x11030)})

    def test_replay_reproduces_ram(self):
        with MockMame(rom=IMAGE.program) as m:
            replay = play(m, replay_scenario(self.path)).replay
            self.assertEqual(replay.total_frames, RECORD_FRAMES)
            self.assertEqual(replay.read_mismatches, 0)
            self.assertEqual(replay.checksum_mismatches, 0)
            self.assertEqual(len(m.ctl.errors), 0)


if __name__ == "__main__":
    unittest.main()
