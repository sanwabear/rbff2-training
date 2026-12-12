"""モックの上でプラグインを動かす場面の定義。

対戦中の場面は、ワーク RAM の数か所に値を書いて作った合成の状態であり、実機の対戦とは一致しない。
プレイヤー構造体のほとんどは 0 のままであり、描画命令はリファクタリングの前後の比較にだけ使う。
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

# 入力レジスタ。負論理であり、押したボタンのビットを 0 にする。
REG_P1CNT = 0x300000
REG_STATUS_B = 0x380000
IDLE = 0xFF
BUTTON = {"up": 0x01, "down": 0x02, "left": 0x04, "right": 0x08, "a": 0x10, "b": 0x20, "c": 0x40, "d": 0x80}
START1 = 0x01

# 合成する対戦中の状態。番地は rbff2training/ram.lua と同じである。
PLAYER_BASES = (0x100400, 0x100500)
OBJ_CHAR = 0x10
OBJ_ACT = 0x60
CHAR_IDS = (0x107BA5, 0x107BA7)
SYNTH_CHARS = (1, 2)  # テリー、アンディ
SYNTH_ACT = 0x0B      # data.lua の acts にある行動 ID（立ち）
MATCH_STATE = (
    (0x100701, 2, 0x022E),  # ram.game.scene: 対戦中
    (0x107C22, 1, 0x44),    # ram.game.round_phase: 対戦中
    (0x10FDAF, 1, 0x02),    # ram.bios.user_mode: ゲーム中
    (0x10FDB6, 2, 0x0101),  # ram.bios.player_mod
)

WARMUP_FRAMES = 5
MATCH_FRAMES = 60
HOLD_START_FRAMES = 45  # メニューを開くための START の長押し
PRESS_FRAMES = 3
SETTLE_FRAMES = 10  # プラグインは前の入力から12フレームを超えるまで次の入力を受け付けない
MENU_ROWS = 8
# サブメニューの行を移動する回数。最も行の多いサブメニュー（トレーニング設定）の行数以上にする。
# 行が少ないサブメニューではカーソルが先頭に戻り、同じ行の値をもう一度変える
SUBMENU_ROWS = 32


class Driver:
    """場面の手順を書くための薄い操作関数の集まり。"""

    def __init__(self, mock):
        self.mock = mock
        self.ctl = mock.ctl
        self.replay = None

    def poke(self, addr: int, size: int, value: int) -> None:
        self.ctl.poke(addr, size, value)

    def step(self, frames: int) -> None:
        self.mock.step(frames)

    def press(self, button: str, frames: int = PRESS_FRAMES, settle: int = SETTLE_FRAMES) -> None:
        self.poke(REG_P1CNT, 1, IDLE & ~BUTTON[button])
        self.step(frames)
        self.poke(REG_P1CNT, 1, IDLE)
        self.step(settle)

    def hold_start(self, frames: int = HOLD_START_FRAMES) -> None:
        self.poke(REG_STATUS_B, 1, IDLE & ~START1)
        self.step(frames)
        self.poke(REG_STATUS_B, 1, IDLE)
        self.step(SETTLE_FRAMES)


def boot(d: Driver) -> None:
    d.step(MATCH_FRAMES)


def match(d: Driver) -> None:
    for base, char_addr, char in zip(PLAYER_BASES, CHAR_IDS, SYNTH_CHARS):
        d.poke(char_addr, 1, char)
        d.poke(base + OBJ_CHAR, 1, char)
        d.poke(base + OBJ_ACT, 2, SYNTH_ACT)
    d.step(WARMUP_FRAMES)
    for addr, size, value in MATCH_STATE:
        d.poke(addr, size, value)
    d.step(MATCH_FRAMES)


def _walk_menu(d: Driver, submenu_rows: int) -> None:
    """メインメニューを開き、各行のサブメニューに入って、submenu_rows 行の値を1つずつ変えてから戻る。"""
    match(d)
    d.hold_start()
    for _ in range(MENU_ROWS):
        d.press("a")
        for _ in range(submenu_rows):
            d.press("right")
            d.press("down")
        d.press("b")
        d.press("down")


def menu(d: Driver) -> None:
    """メインメニューを開き、各行のサブメニューに入って戻る。"""
    _walk_menu(d, 0)


def menu_rows(d: Driver) -> None:
    """メインメニューの各行のサブメニューに入り、全行の値を1つずつ変えてから戻る。

    サブメニューの全行の描画と、値を変えた設定の反映（B で戻るときの処理）を通す。
    """
    _walk_menu(d, SUBMENU_ROWS)


@dataclass(frozen=True)
class Scenario:
    name: str
    run: Callable[[Driver], None]
    prepare: Callable[[Driver], None] | None = None  # プラグインの起動前に呼ぶ


SCENARIOS = (Scenario("boot", boot), Scenario("match", match), Scenario("menu", menu), Scenario("menu_rows", menu_rows))

REC_DIR_ENV = "RBFF2_REC_DIR"
DEFAULT_REC_DIR = Path(__file__).resolve().parents[2] / "game" / "rec"
REC_SUFFIX = ".rbrec"


def replay_scenario(path: Path) -> Scenario:
    """rbff2training/rec/recorder.lua の記録を再生する場面。再生の忠実度は Driver.replay に残る。"""

    def prepare(d: Driver) -> None:
        d.replay = d.mock.lua.eval("function(ctl, data) return require('replay').new(ctl, data) end")(d.ctl, path.read_bytes())

    def run(d: Driver) -> None:
        for _ in range(d.replay.total_frames):
            d.mock.step(on_cpu=d.replay.apply_frame)
            d.replay.check()

    return Scenario(f"rec:{path.stem}", run, prepare)


def recorded_scenarios() -> tuple[Scenario, ...]:
    rec_dir = Path(os.environ.get(REC_DIR_ENV, DEFAULT_REC_DIR))
    return tuple(replay_scenario(p) for p in sorted(rec_dir.glob(f"*{REC_SUFFIX}"))) if rec_dir.is_dir() else ()


def play(mock, scenario: Scenario) -> Driver:
    """プラグインを起動して場面を動かす。起動前の準備がある場面は先に準備する。"""
    driver = Driver(mock)
    if scenario.prepare:
        scenario.prepare(driver)
    mock.boot()
    scenario.run(driver)
    return driver


def all_scenarios() -> tuple[Scenario, ...]:
    return SCENARIOS + recorded_scenarios()
