"""二つの版の Lua ソースを同じ場面で動かし、MAME への出力が一致するかを比べる。

比べる出力は、フレームごとの描画命令、ログ（print と emu.print_*）、MAME への要求（リセット、入力の上書き）、
最後のワーク RAM と ROM の書き換えである。リファクタリングで動作が変わっていないことの確認に使う。
使い方は同じディレクトリの README.md を参照。差分が1件でもあれば終了コード1で終わる。
"""
from __future__ import annotations

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

from mock_runtime import DEFAULT_LUA_DIR, PAIRS_ORDERS, REPO_ROOT, SORTED, MockMame, load_p1, rom_zip_path
from scenarios import all_scenarios, play

PLUGIN_DIR = "rbff2training"
REPORT_LIMIT = 5
HOME_MARK = "<home>"


def _values(lua_seq) -> list:
    """Lua の配列（table.pack の結果を含む）を Python のリストにする。"""
    n = lua_seq["n"] if lua_seq["n"] is not None else len(lua_seq)
    return [lua_seq[i] for i in range(1, n + 1)]


def _strip_home(value, home: str):
    """実行ごとに変わる一時ディレクトリのパスを、比較のため固定の印に置き換える。"""
    return value.replace(home, HOME_MARK) if isinstance(value, str) else value


def run_scenario(lua_dir: Path, scenario, rom: bytes, pairs_order: str | None) -> dict:
    with MockMame(lua_dir=lua_dir, rom=rom, pairs_order=pairs_order) as mock:
        driver = play(mock, scenario)
        ctl = mock.ctl
        rom_patch, ram = ctl.memory_state()
        return {
            "draw": {frame: [tuple(_strip_home(v, mock.home) for v in _values(cmd)) for cmd in cmds.values()]
                     for frame, cmds in ctl.frames.items()},
            "log": [tuple(str(v).replace(mock.home, HOME_MARK) for v in _values(entry)) for entry in ctl.logs.values()],
            "errors": [entry["message"].replace(mock.home, HOME_MARK) for entry in ctl.errors.values()],
            "violations": list(ctl.violations.values()),
            "replay": None if driver.replay is None else {
                key: driver.replay[key] for key in ("total_frames", "read_mismatches", "checksum_mismatches", "first_mismatch_frame")},
            "request": [tuple(_values(entry)) for entry in ctl.requests.values()],
            "rom": dict(rom_patch.items()),
            "ram": dict(ram.items()),
        }


def _first_diff(a: list, b: list) -> tuple[int, object, object]:
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            return i, x, y
    return min(len(a), len(b)), a[len(b):][:1], b[len(a):][:1]


def diff_traces(base: dict, head: dict) -> list[str]:
    diffs = []
    for frame in sorted(set(base["draw"]) | set(head["draw"])):
        a, b = base["draw"].get(frame, []), head["draw"].get(frame, [])
        if a != b:
            i, x, y = _first_diff(a, b)
            diffs.append(f"描画 フレーム {frame}: {len(a)} 件 → {len(b)} 件、{i} 件目 {x} → {y}")
    for key, label in (("log", "ログ"), ("request", "要求")):
        if base[key] != head[key]:
            i, x, y = _first_diff(base[key], head[key])
            diffs.append(f"{label}: {i} 件目 {x} → {y}")
    for key, label in (("rom", "ROM"), ("ram", "ワーク RAM")):
        changed = sorted(addr for addr in set(base[key]) | set(head[key]) if base[key].get(addr) != head[key].get(addr))
        if changed:
            diffs.append(f"{label}: {len(changed)} バイトが異なる（先頭 {', '.join(f'${a:X}' for a in changed[:REPORT_LIMIT])}）")
    return diffs


def export_revision(rev: str, dest: Path) -> Path:
    """git の rev の時点の rbff2training/ を dest に展開する。"""
    archive = subprocess.run(["git", "-C", str(REPO_ROOT), "archive", "--format=tar", rev, PLUGIN_DIR],
                             check=True, capture_output=True).stdout
    subprocess.run(["tar", "-x", "-C", str(dest)], input=archive, check=True)
    return dest / PLUGIN_DIR


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", default="HEAD", help="比較元の git リビジョン（既定: HEAD）")
    parser.add_argument("--lua-dir", type=Path, default=DEFAULT_LUA_DIR, help="比較先の Lua ソース（既定: 作業ツリー）")
    parser.add_argument("--pairs-order", choices=[o for o in PAIRS_ORDERS if o], default=SORTED,
                        help="pairs の列挙順（既定: sorted）")
    args = parser.parse_args()

    image = load_p1(rom_zip_path(REPO_ROOT))
    if image is None:
        print(f"ROM がない: {rom_zip_path(REPO_ROOT)}")
        return 1
    failures = 0
    with tempfile.TemporaryDirectory(prefix="compare_runs_") as tmp:
        base_dir = export_revision(args.base, Path(tmp))
        print(f"比較元: {args.base}　比較先: {args.lua_dir}　pairs: {args.pairs_order}")
        for scenario in all_scenarios():
            base = run_scenario(base_dir, scenario, image.program, args.pairs_order)
            head = run_scenario(args.lua_dir, scenario, image.program, args.pairs_order)
            diffs = diff_traces(base, head)
            draws = sum(len(cmds) for cmds in head["draw"].values())
            print(f"[{scenario.name}] {len(head['draw']) - 1} フレーム、描画 {draws} 件、"
                  f"Lua エラー {len(head['errors'])} 件、差分 {len(diffs)} 件")
            if head["replay"]:
                r = head["replay"]
                print(f"  再生の忠実度: 読み出しの不一致 {r['read_mismatches']} 件、RAM のチェックサムの不一致 "
                      f"{r['checksum_mismatches']}/{r['total_frames']} フレーム（最初 {r['first_mismatch_frame']}）")
            for line in diffs[:REPORT_LIMIT]:
                print(f"  差分: {line}")
            for message in sorted(set(head["errors"]))[:REPORT_LIMIT]:
                print(f"  Lua エラー（比較先）: {message.splitlines()[0]}")
            for message in sorted(set(head["violations"])):
                print(f"  API 違反（比較先）: {message}")
            failures += len(diffs) + len(head["violations"])
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
