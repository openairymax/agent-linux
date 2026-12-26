# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
"""tools/flash 单元与端到端用例。

全部用例不要求 root、不触碰真实块设备：块设备分支用临时 sysfs 树 + 假
stat 模式走通，写入/回读用普通文件当靶子（--allow-file 的测试用途）。
"""

from __future__ import annotations

import errno
import hashlib
import io
import json
import re
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

import airy_flash as af
from flash_types import (
    EXIT_CHECK,
    EXIT_IO,
    EXIT_OK,
    EXIT_USAGE,
    Check,
    DeviceFacts,
    FlashError,
    ImageFacts,
    Mount,
)


# ─── 夹具 ───────────────────────────────────────────────────────────────────


def make_sysfs(
    root: Path,
    *,
    disks: tuple[str, ...] = ("sdb",),
    partitions: tuple[tuple[str, str], ...] = (("sdb", "sdb1"),),
    sectors: int = 2048000,
) -> Path:
    """搭一棵最小 sysfs：<root>/sys/class/block/<name> → <root>/devices/.../block/<name>。"""
    sys_block = root / "sys" / "class" / "block"
    sys_block.mkdir(parents=True)
    devices = root / "devices" / "block"

    for disk in disks:
        real = devices / disk
        real.mkdir(parents=True)
        (real / "size").write_text(f"{sectors}\n", encoding="utf-8")
        (real / "removable").write_text("1\n", encoding="utf-8")
        (real / "ro").write_text("0\n", encoding="utf-8")
        (real / "device").mkdir()
        (real / "device" / "model").write_text("Airy USB 3.0\n", encoding="utf-8")
        (real / "device" / "serial").write_text("DEADBEEF\n", encoding="utf-8")
        (sys_block / disk).symlink_to(real)

    for disk, part in partitions:
        real = devices / disk / part
        real.mkdir()
        (real / "partition").write_text("1\n", encoding="utf-8")
        (real / "size").write_text(f"{sectors // 2}\n", encoding="utf-8")
        (sys_block / part).symlink_to(real)

    return sys_block


class FakeMode:
    """把 stat.S_ISBLK/S_ISREG 替成常量判定，免去 root 下 mknod 的需求。"""

    def __init__(self, *, block: bool) -> None:
        self.block = block

    def S_ISBLK(self, _mode: int) -> bool:  # noqa: N802 - 对齐 stat 模块命名
        return self.block

    def S_ISREG(self, _mode: int) -> bool:  # noqa: N802
        return not self.block


def make_image(tmp_path: Path, payload: bytes = b"AirymaxOS" * 512) -> tuple[Path, str]:
    """造一个镜像与配套 .sha256 侧车文件。"""
    image = tmp_path / "AirymaxOS-0.0.3-x86_64.iso"
    image.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    image.with_suffix(image.suffix + ".sha256").write_text(
        f"{digest}  {image.name}\n", encoding="utf-8"
    )
    return image, digest


def make_target(tmp_path: Path, size: int) -> Path:
    target = tmp_path / "usb.img"
    target.write_bytes(b"\0" * size)
    return target


# ─── 人读格式化 ─────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("value", "expect"),
    [
        (0, "0 B"),
        (512, "512 B"),
        (1024, "1.00 KiB"),
        (3 * 1024**3, "3.00 GiB"),
        (3680174080, "3.43 GiB"),
    ],
)
def test_human_bytes(value: int, expect: str) -> None:
    assert af.human_bytes(value) == expect


@pytest.mark.parametrize(
    ("value", "expect"),
    [
        (0, "0.0s"),
        (0.4, "0.4s"),
        (9.94, "9.9s"),
        (42, "42s"),
        (66, "1m06s"),
        (3720, "1h02m"),
    ],
)
def test_human_duration(value: float, expect: str) -> None:
    assert af.human_duration(value) == expect


def test_cjk_padding_is_display_width_aware() -> None:
    assert af.display_width("预检") == 4
    assert af.display_width("校验镜像") == 8
    assert af.pad("预检", 6) == "预检  "
    assert af.pad("abc", 6) == "abc   "
    # pad 后右侧仍按两列对齐
    assert af.display_width(af.pad("校验镜像", 10)) == 10


def test_short_digest_keeps_short_values_whole() -> None:
    digest = "0123456789abcdef" * 4
    assert af.short_digest(digest) == "01234567…89abcdef"
    assert af.short_digest("deadbeef") == "deadbeef"


def test_non_tty_progress_is_quarter_step_and_ansi_free() -> None:
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False)
    renderer.stage_start(af.Stage(1, 4, "写入设备", af.FAIL))
    for step in range(101):
        renderer.stage_progress(step, 100, 1024.0, 0.0)
    renderer.stage_end(af.Stage(1, 4, "写入设备", af.OK, "1.00 KiB"))
    text = stream.getvalue()
    assert re.findall(r"(\d+)%", text) == ["0", "25", "50", "75"]
    assert "\x1b" not in text and "\r" not in text
    # 结束行是阶段的唯一总结，必须落在最后一行。
    assert text.splitlines()[-1].strip().endswith("1.00 KiB")


def test_non_tty_progress_keeps_emitting_with_readings() -> None:
    """同一刻度内也要有读数行，否则写盘两分钟静默与卡死无法区分。"""
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False)
    renderer.BEAT = 0.0
    renderer.stage_start(af.Stage(1, 4, "写入设备", af.FAIL))
    renderer.stage_progress(10, 100, 1024.0, 3.0)
    renderer.stage_progress(12, 100, 1024.0, 3.0)
    lines = [line for line in stream.getvalue().splitlines() if "%" in line]
    assert len(lines) == 2
    assert "10%" in lines[0] and "12%" in lines[1]
    assert "/s ETA" in lines[0] and "1.00 KiB" in lines[0]
    assert re.search(r"已用 \d+(?:\.\d+)?s", lines[0])


def test_non_tty_progress_reports_stage_time() -> None:
    """读数行带本阶段已用时长：翻日志时能区分刚开始与磨了很久。"""
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False)
    renderer.stage_start(af.Stage(1, 4, "写入设备", af.FAIL))
    renderer._stage_at -= 65
    renderer.stage_progress(10, 100, 1024.0, 3.0)
    line = stream.getvalue().splitlines()[0]
    assert "已用 1m05s" in line


def test_tty_progress_stays_on_one_line() -> None:
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=True)
    renderer.stage_start(af.Stage(1, 4, "写入设备", af.FAIL))
    for step in range(101):
        renderer.stage_progress(step, 100, 1024.0, 0.0)
    renderer.stage_end(af.Stage(1, 4, "写入设备", af.OK, "1.00 KiB"))
    text = stream.getvalue()
    assert text.count("\n") == 1 and text.endswith("\n")


# ─── 校验和 ─────────────────────────────────────────────────────────────────


def test_parse_sums_accepts_binary_marker_and_dot_prefix() -> None:
    digest = "a" * 64
    other = "b" * 64
    text = "\n".join(
        [
            "# sha256sum 生成",
            f"{digest}  AirymaxOS-0.0.3-x86_64.iso",
            f"{other} *./nested/rebuild.iso",
            "",
            "not-a-digest  skip.iso",
            "lonely-token",
        ]
    )
    table = af.parse_sums(text)
    assert table == {
        "AirymaxOS-0.0.3-x86_64.iso": digest,
        "rebuild.iso": other,
    }


def test_resolve_expected_prefers_explicit_sha256(tmp_path: Path) -> None:
    image, digest = make_image(tmp_path)
    expected, source = af.resolve_exp(image, sha256=digest.upper())
    assert expected == digest
    assert source == "--sha256"


def test_resolve_expected_rejects_malformed_sha256(tmp_path: Path) -> None:
    image, _ = make_image(tmp_path)
    with pytest.raises(FlashError) as excinfo:
        af.resolve_exp(image, sha256="xyz")
    assert excinfo.value.code == EXIT_USAGE


def test_resolve_expected_reads_sidecar(tmp_path: Path) -> None:
    image, digest = make_image(tmp_path)
    expected, source = af.resolve_exp(image)
    assert expected == digest
    assert source.endswith(".iso.sha256")


def test_resolve_expected_reads_sums_file(tmp_path: Path) -> None:
    image, digest = make_image(tmp_path)
    image.with_suffix(image.suffix + ".sha256").unlink()
    sums = tmp_path / "SHA256SUMS"
    sums.write_text(f"{digest}  {image.name}\n", encoding="utf-8")
    expected, source = af.resolve_exp(image)
    assert (expected, source) == (digest, str(sums))


def test_resolve_expected_single_entry_sums_file_is_used(tmp_path: Path) -> None:
    image, digest = make_image(tmp_path)
    sums = tmp_path / "peer.sha256"
    sums.write_text(f"{digest}  other-name.iso\n", encoding="utf-8")
    expected, source = af.resolve_exp(image, sums=str(sums))
    assert (expected, source) == (digest, str(sums))


def test_resolve_expected_multi_entry_sums_without_match_fails(tmp_path: Path) -> None:
    image, _ = make_image(tmp_path)
    sums = tmp_path / "peer.sha256"
    sums.write_text(f"{'a' * 64}  x.iso\n{'b' * 64}  y.iso\n", encoding="utf-8")
    with pytest.raises(FlashError) as excinfo:
        af.resolve_exp(image, sums=str(sums))
    assert excinfo.value.code == EXIT_CHECK


def test_resolve_expected_without_any_source_returns_empty(tmp_path: Path) -> None:
    image = tmp_path / "plain.iso"
    image.write_bytes(b"x")
    assert af.resolve_exp(image) == ("", "")


def test_write_sidecar_uses_local_filename(tmp_path: Path) -> None:
    image = tmp_path / "local.iso"
    image.write_bytes(b"x")
    digest = "a" * 64
    ledger = SimpleNamespace(sha256=digest, name="remote.iso", size=1)
    status, _ = af._write_sidecar(ledger, image, lambda done, total: None)
    assert status is af.OK
    assert af.resolve_exp(image) == (digest, str(image) + ".sha256")


def test_sha256_file_reports_full_progress(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"0123456789" * 100)
    seen: list[tuple[int, int]] = []
    digest = af.sha256_file(image, chunk=100, progress=lambda d, t: seen.append((d, t)))
    assert digest == hashlib.sha256(image.read_bytes()).hexdigest()
    assert seen[-1] == (1000, 1000)
    assert all(total == 1000 for _, total in seen)


# ─── 设备探测 ───────────────────────────────────────────────────────────────


def test_read_mounts_parses_and_tolerates_missing(tmp_path: Path) -> None:
    table = tmp_path / "mounts"
    table.write_text(
        "/dev/sdb1 /boot/efi vfat rw 0 0\n"
        "proc /proc proc rw 0 0\n"
        "broken-line\n",
        encoding="utf-8",
    )
    mounts = af.read_mounts(table)
    assert mounts == [Mount("/dev/sdb1", "/boot/efi"), Mount("proc", "/proc")]
    assert af.read_mounts(tmp_path / "absent") == []


def test_system_disks_resolves_partition_to_parent(tmp_path: Path) -> None:
    sys_block = make_sysfs(tmp_path)
    mounts = [
        Mount("/dev/sdb1", "/"),
        Mount("/dev/sdb1", "/boot"),
        Mount("/dev/sdc1", "/data"),
        Mount("tmpfs", "/run"),
    ]
    assert af.system_disks(mounts, sys_block) == ("sdb",)


def test_parent_disk_strips_partition_suffix(tmp_path: Path) -> None:
    sys_block = make_sysfs(
        tmp_path, disks=("nvme0n1",), partitions=(("nvme0n1", "nvme0n1p2"),)
    )
    assert af._parent_disk("nvme0n1p2", sys_block) == "nvme0n1"
    assert af._parent_disk("nvme0n1", sys_block) == "nvme0n1"


def test_partitions_lists_existing_children(tmp_path: Path) -> None:
    # 写入连同分区表一起覆盖，产出的分区清单必须来自 sysfs 而不是猜测。
    sys_block = make_sysfs(
        tmp_path, partitions=(("sdb", "sdb1"), ("sdb", "sdb2"))
    )
    names, total = af._partitions(sys_block / "sdb", "sdb")
    assert names == ("sdb1", "sdb2")
    assert total == 2048000 * 512
    assert af._partitions(sys_block / "sdz", "sdz") == ((), 0)


def test_probe_image_facts_and_errors(tmp_path: Path) -> None:
    image, _ = make_image(tmp_path, b"payload")
    facts = af.probe_image(image)
    assert facts.size == 7
    assert facts.path == Path(str(image))

    with pytest.raises(FlashError) as missing:
        af.probe_image(tmp_path / "absent.iso")
    assert missing.value.code == EXIT_USAGE

    with pytest.raises(FlashError) as directory:
        af.probe_image(tmp_path)
    assert directory.value.code == EXIT_USAGE

    empty = tmp_path / "empty.iso"
    empty.write_bytes(b"")
    with pytest.raises(FlashError) as blank:
        af.probe_image(empty)
    assert blank.value.code == EXIT_CHECK


def test_probe_device_file_requires_allow_file(tmp_path: Path) -> None:
    target = make_target(tmp_path, 4096)
    with pytest.raises(FlashError) as excinfo:
        af.probe_device(target, mounts=[])
    assert excinfo.value.code == EXIT_CHECK

    facts = af.probe_device(target, mounts=[], allow_file=True)
    assert facts.kind == "file"
    assert facts.size == 4096
    assert "普通文件" in facts.note
    assert not facts.is_system_disk


def test_probe_device_missing_target(tmp_path: Path) -> None:
    with pytest.raises(FlashError) as excinfo:
        af.probe_device(tmp_path / "absent", mounts=[], allow_file=True)
    assert excinfo.value.code == EXIT_CHECK


def test_probe_device_block_reads_sysfs(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    sys_block = make_sysfs(tmp_path)
    node = tmp_path / "sdb"
    node.write_bytes(b"")
    monkeypatch.setattr(af, "stat", FakeMode(block=True))

    facts = af.probe_device(node, mounts=[], sys_block=sys_block)
    assert facts.kind == "block"
    assert facts.size == 2048000 * 512
    assert facts.model == "Airy USB 3.0"
    assert facts.serial == "DEADBEEF"
    assert facts.removable is True
    assert facts.read_only is False
    assert facts.mountpoints == ()
    assert facts.system_disks == ()
    assert facts.is_system_disk is False


def test_probe_device_block_collects_mountpoints(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    sys_block = make_sysfs(tmp_path)
    node = tmp_path / "sdb"
    node.write_bytes(b"")
    monkeypatch.setattr(af, "stat", FakeMode(block=True))

    facts = af.probe_device(
        node, mounts=[Mount(f"{node}1", "/media/usb")], sys_block=sys_block
    )
    assert facts.mountpoints == ("/media/usb",)


def test_mount_points_resolves_device_mapper_symlink(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    table = [Mount("/dev/mapper/vg-data", "/data")]
    real = {"/dev/mapper/vg-data": "/dev/dm-0"}
    realpath = af.os.path.realpath
    monkeypatch.setattr(
        af.os.path,
        "realpath",
        lambda path: real.get(str(path), realpath(path)),
    )
    assert af._mount_points(table, "/dev/dm-0") == ("/data",)


def test_probe_device_rejects_partition_node(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    sys_block = make_sysfs(tmp_path)
    node = tmp_path / "sdb1"
    node.write_bytes(b"")
    monkeypatch.setattr(af, "stat", FakeMode(block=True))

    with pytest.raises(FlashError) as excinfo:
        af.probe_device(node, mounts=[], sys_block=sys_block)
    assert excinfo.value.code == EXIT_CHECK
    assert "分区节点" in excinfo.value.message
    assert str(tmp_path / "sdb") in excinfo.value.hint


# ─── 预检 ───────────────────────────────────────────────────────────────────


def _image(size: int = 4096, expected: str = "") -> ImageFacts:
    return ImageFacts(path=Path("x.iso"), size=size, expected=expected)


def _device(**kwargs: object) -> DeviceFacts:
    base: dict[str, object] = {
        "path": Path("/dev/sdb"),
        "kind": "block",
        "size": 8192,
        "system_disks": (),
    }
    base.update(kwargs)
    return DeviceFacts(**base)  # type: ignore[arg-type]


def test_preflight_passes_on_clean_device() -> None:
    checks = af.preflight(
        _image(), _device(), expected="a" * 64, source="x.iso.sha256"
    )
    assert all(c.ok for c in checks)
    assert not any(c.skipped for c in checks)


def test_preflight_rejects_system_disk() -> None:
    checks = af.preflight(
        _image(),
        _device(system_disks=("sdb",)),
        expected="a" * 64,
        source="x.iso.sha256",
    )
    failed = [c.name for c in checks if not c.ok]
    assert failed == ["非系统盘"]


def test_preflight_rejects_mounted_and_read_only_and_small() -> None:
    checks = af.preflight(
        _image(65536),
        _device(mountpoints=("/media/usb",), read_only=True),
        expected="a" * 64,
        source="x.iso.sha256",
    )
    failed = {c.name for c in checks if not c.ok}
    assert failed == {"未挂载", "非只读", "容量充足"}


def test_failed_checks_carry_a_remedy() -> None:
    """每条可能失败的预检都要带处置动作，否则建议行只剩条目名。"""
    checks = af.preflight(
        _image(65536),
        _device(system_disks=("sdb",), mountpoints=("/media/usb",), read_only=True),
        expected="",
        source="",
    )
    failed = [c for c in checks if not c.ok]
    assert [c.name for c in failed] == ["非系统盘", "未挂载", "非只读", "容量充足", "校验和来源"]
    assert all(c.fix for c in failed)
    sum_check = next(c for c in failed if c.name == "校验和来源")
    assert "channel.json" in sum_check.fix and "--sha256" in sum_check.fix
    advice = af._advice(failed)
    assert advice.startswith("非系统盘：")
    assert all(f"{c.name}：" in advice for c in failed)


def test_single_failure_advice_drops_the_label() -> None:
    """只有一条失败时，「建议」直接给动作，不再重复条目名。"""
    assert af._advice([Check("非只读", False, "ro", fix="关闭写保护开关")]) == (
        "关闭写保护开关"
    )


def test_preflight_requires_digest_unless_allowed() -> None:
    strict = af.preflight(_image(), _device(), expected="", source="")
    assert [c.name for c in strict if not c.ok] == ["校验和来源"]

    relaxed = af.preflight(
        _image(), _device(), expected="", source="", allow_unverified=True
    )
    skipped = [c for c in relaxed if c.skipped]
    assert [c.name for c in skipped] == ["校验和来源"]


def test_preflight_marks_file_target_as_skipped_not_failed() -> None:
    checks = af.preflight(
        _image(),
        _device(path=Path("/tmp/usb.img"), kind="file"),
        expected="a" * 64,
        source="x.iso.sha256",
    )
    assert [c.name for c in checks if c.skipped] == [
        "目标是块设备",
        "非系统盘",
        "非只读",
    ]
    assert all(c.ok for c in checks)


# ─── 写入与回读 ─────────────────────────────────────────────────────────────


def test_sample_ranges_small_image_is_whole() -> None:
    assert af.sample_ranges(48, window=16) == [(0, 48)]
    assert af.sample_ranges(47, window=16) == [(0, 47)]


def test_sample_ranges_large_image_is_head_middle_tail() -> None:
    size = 1000
    ranges = af.sample_ranges(size, window=16)
    assert len(ranges) == 3
    assert ranges[0] == (0, 16)
    assert ranges[2] == (size - 16, size)
    middle_start, middle_end = ranges[1]
    assert middle_end - middle_start == 16
    assert abs((middle_start + middle_end) // 2 - size // 2) <= 1
    assert all(0 <= start < end <= size for start, end in ranges)


def test_write_image_copies_and_reports_progress(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"payload" * 1000)
    target = make_target(tmp_path, 8192)
    seen: list[tuple[int, int]] = []

    written = af.write_image(
        image,
        target,
        chunk=1024,
        progress=lambda d, t: seen.append((d, t)),
        file_target=True,
    )
    assert written == 7000
    assert target.stat().st_size == 7000
    assert target.read_bytes() == image.read_bytes()
    assert seen[-1] == (7000, 7000)


def test_flush_device_syncs_file_target(tmp_path: Path) -> None:
    af.flush_device(make_target(tmp_path, 512))


class _DropMidWrite:
    """只在第二次写入时掉线，复现 U 盘写到手一半脱离总线的形态。"""

    def __init__(self) -> None:
        self.calls = 0

    def write(self, block: bytes) -> int:
        self.calls += 1
        if self.calls > 1:
            raise OSError(errno.ENOSPC, "No space left on device")
        return len(block)


def test_copy_stream_maps_drop_to_actionable_hint(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"payload" * 10)
    with open(image, "rb") as src:
        with pytest.raises(af.FlashError) as caught:
            af._copy_stream(src, _DropMidWrite(), 16, None, 70)
    assert caught.value.code == af.EXIT_IO
    assert "写入失败于偏移" in caught.value.message
    assert "掉线" in caught.value.hint


def test_readback_full_matches_and_detects_tamper(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"0123456789" * 100)
    good = tmp_path / "good.img"
    good.write_bytes(image.read_bytes())

    same, detail, ranges = af.readback(image, good, "full")
    assert same is True
    assert ranges == [(0, 1000)]
    assert "1000" in detail or "1000 B" in detail

    bad = tmp_path / "bad.img"
    payload = bytearray(image.read_bytes())
    payload[42] ^= 0xFF
    bad.write_bytes(bytes(payload))
    same, detail, _ = af.readback(image, bad, "full")
    assert same is False
    assert "偏移 42" in detail


def test_readback_sample_mode_uses_windows(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"\x5a" * 200)
    target = tmp_path / "t.img"
    target.write_bytes(image.read_bytes())
    same, detail, ranges = af.readback(image, target, "sample", chunk=32, window=16)
    assert same is True
    assert len(ranges) == 3
    assert "3 段" in detail


# ─── CLI ────────────────────────────────────────────────────────────────────


def test_cli_plan_does_not_touch_target(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    image, digest = make_image(tmp_path)
    target = make_target(tmp_path, 16384)
    before = target.read_bytes()

    code = af.main(
        [
            "plan",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_OK
    assert target.read_bytes() == before
    assert f"AIRY-FLASH-PASS" in out
    assert digest[:8] in out
    # plan 通过不等于已写入：下一步必须把 --yes 摆到操作者眼前。
    assert "下一步" in out and "--yes" in out


def test_cli_marker_is_last_line(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    """标记行固定收尾：排障与 CI 都按尾部一行取发布物与设备身份。"""
    image, _ = make_image(tmp_path)
    target = make_target(tmp_path, 32768)

    code = af.main(
        [
            "write",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_OK
    lines = [line for line in out.splitlines() if line.strip()]
    assert lines[-1].startswith("AIRY-FLASH-PASS ")
    assert out.count("判定") == 1 and out.count("用时") == 1


def test_cli_write_then_verify(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    image, _ = make_image(tmp_path)
    target = make_target(tmp_path, 32768)
    report_path = tmp_path / "reports" / "flash.json"

    code = af.main(
        [
            "write",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--no-progress",
            "--report",
            str(report_path),
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_OK
    assert "阶段" in out and "下一步" in out
    assert target.read_bytes() == image.read_bytes()

    report = json.loads(report_path.read_text(encoding="utf-8"))
    assert report["tool"] == "airy-flash"
    assert report["result"] == "pass"
    assert report["command"] == "write"
    assert report["image"]["sha256"] == report["image"]["sha256_expected"]
    assert [s["name"] for s in report["stages"]] == [
        "校验镜像",
        "写入设备",
        "刷盘同步",
        "回读校验",
    ]
    assert all(s["status"] == "ok" for s in report["stages"])

    code = af.main(
        [
            "verify",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--no-progress",
        ]
    )
    assert code == EXIT_OK
    assert "AIRY-FLASH-PASS" in capsys.readouterr().out


def test_cli_verify_detects_tampered_device(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    image, _ = make_image(tmp_path)
    target = make_target(tmp_path, 8192)
    target.write_bytes(image.read_bytes() + b"\0" * 4096)
    payload = bytearray(target.read_bytes())
    payload[7] ^= 0xFF
    target.write_bytes(bytes(payload))

    code = af.main(
        [
            "verify",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--verify",
            "full",
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_IO
    assert "AIRY-FLASH-FAIL" in out
    assert "偏移 7" in out


def test_cli_missing_digest_blocks_write(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    image = tmp_path / "AirymaxOS-0.0.3-x86_64.iso"
    image.write_bytes(b"AirymaxOS" * 512)
    target = make_target(tmp_path, 16384)
    before = target.read_bytes()

    code = af.main(
        [
            "write",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "校验和来源" in out
    assert target.read_bytes() == before


def test_cli_allow_unverified_skips_hash_stage(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    image = tmp_path / "AirymaxOS-0.0.3-x86_64.iso"
    image.write_bytes(b"AirymaxOS" * 512)
    target = make_target(tmp_path, 16384)

    code = af.main(
        [
            "plan",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--allow-unverified",
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_OK
    assert "[SKIP]" in out


def test_cli_sha256_mismatch_stops_before_write(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    image, _ = make_image(tmp_path)
    target = make_target(tmp_path, 16384)
    before = target.read_bytes()

    code = af.main(
        [
            "write",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--sha256",
            "b" * 64,
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "摘要不符" in out
    assert target.read_bytes() == before


def test_cli_json_is_the_only_stdout(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    image, digest = make_image(tmp_path)
    target = make_target(tmp_path, 16384)

    code = af.main(
        [
            "plan",
            "--image",
            str(image),
            "--device",
            str(target),
            "--allow-file",
            "--json",
        ]
    )
    payload = json.loads(capsys.readouterr().out)
    assert code == EXIT_OK
    assert payload["result"] == "pass"
    assert payload["image"]["sha256"] == digest
    assert payload["device"]["kind"] == "file"
    assert [c["name"] for c in payload["checks"]][0] == "目标是块设备"


def test_cli_json_error_payload(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    code = af.main(["plan", "--image", str(tmp_path / "absent.iso"), "--device", "/dev/null", "--json"])
    payload = json.loads(capsys.readouterr().out)
    assert code == EXIT_USAGE
    assert payload["result"] == "fail"
    assert "镜像不可读" in payload["error"]


def test_cli_requires_image_and_device() -> None:
    with pytest.raises(SystemExit) as excinfo:
        af.main(["plan"])
    assert excinfo.value.code == EXIT_USAGE


def test_cli_check_human_and_json(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert af.main(["check", "--no-progress"]) == EXIT_OK
    out = capsys.readouterr().out
    assert "AirymaxOS 烧录工具" in out
    # check 与烧录同源：同样以标记收尾，CI 只按尾部一行取证。
    lines = [line for line in out.splitlines() if line.strip()]
    assert lines[-1].startswith("AIRY-FLASH-PASS command=check ")

    assert af.main(["check", "--json"]) == EXIT_OK
    payload = json.loads(capsys.readouterr().out)
    assert payload["command"] == "check"
    assert {c["name"] for c in payload["checks"]} >= {"python", "/proc/mounts"}

    absent = tmp_path / "absent-oras"
    assert af.main(["check", "--oras", str(absent), "--json"]) == EXIT_OK
    payload = json.loads(capsys.readouterr().out)
    item = next(c for c in payload["checks"] if c["name"] == "oras")
    assert item["ok"] is False and item["skipped"] is True
    assert str(absent) in item["detail"]
    assert "安装 oras" in item["detail"]


def test_cli_fetch_reports_oras_prerequisite(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    oci = write_oci(tmp_path, payload=b"R" * 200, chunk=200)
    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(tmp_path / "absent-oras"),
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "安装 oras" in out


def test_cli_fetch_ref_without_oras_is_structured(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code = af.main(
        [
            "fetch",
            "--ref",
            "ghcr.io/openairymax/airymaxos-iso:v0.0.5",
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(tmp_path / "absent-oras"),
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_USAGE
    assert "无法执行取件程序" in out
    assert "安装 oras" in out
    assert out.strip().splitlines()[-1].startswith("AIRY-FLASH-FAIL command=fetch ")


def test_cli_failure_lands_in_report(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """早抛的错误也必须进报告与标记：排障只认这一份证据。"""
    report = tmp_path / "flash-report.txt"
    code = af.main(
        [
            "plan",
            "--image",
            str(tmp_path / "absent.iso"),
            "--device",
            "/dev/null",
            "--report",
            str(report),
            "--no-progress",
        ]
    )
    text = report.read_text(encoding="utf-8")
    out = capsys.readouterr().out
    assert code == EXIT_USAGE
    assert "result=fail" in text
    assert "镜像不可读" in text and "error=" in text
    assert "hint=" in text
    assert "原因" in out and "建议" in out
    # 未探测到的事实不写空字段：标记行只保留 command 与 host。
    last = [line for line in out.splitlines() if line.strip()][-1]
    assert last.startswith("AIRY-FLASH-FAIL command=plan ")
    assert "image=" not in last


def test_readback_progress_counts_bytes(tmp_path: Path) -> None:
    image, _ = make_image(tmp_path)
    target = tmp_path / "usb.img"
    target.write_bytes(image.read_bytes())

    seen: list[tuple[int, int]] = []
    same, detail, ranges = af.readback(
        image, target, "sample", progress=lambda done, total: seen.append((done, total))
    )
    assert same
    assert ranges == [(0, image.stat().st_size)]
    assert "比对 1 段" in detail
    assert seen and seen[-1][0] == seen[-1][1]
    assert {total for _done, total in seen} == {image.stat().st_size}


def test_heartbeat_keeps_idle_stage_visible() -> None:
    """无字节计数的阶段（fsync）也必须持续刷新，不能停在屏幕上一动不动。"""
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False, pulse=True)
    stage = af.Stage(3, 4, "刷盘同步", af.OK)

    renderer.stage_start(stage)
    with af.Ticker(renderer, stage, period=0.05):
        time.sleep(0.3)

    assert "已等待" in stream.getvalue()


def test_banner_words_partition_fate_by_mode(tmp_path: Path) -> None:
    """verify 不回写，分区行不能写成「写入后不可恢复」。"""
    image = af.ImageFacts(path=tmp_path / "x.iso", size=1 << 20)
    device = af.DeviceFacts(
        path=Path("/dev/sdb"), kind="block", size=1 << 32,
        parts=("sdb1",), parts_bytes=1 << 20,
    )
    texts = {}
    for command in ("write", "verify"):
        stream = io.StringIO()
        af._banner(image, device, command, af.Renderer(stream=stream, tty=False))
        texts[command] = stream.getvalue()
    assert "写入后不可恢复" in texts["write"]
    assert "本次只回读" in texts["verify"]


def test_heartbeat_reports_position_and_delta() -> None:
    """心跳要说清停在哪、期间动没动：只有「已等待」时慢与死是同一种日志。"""
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False)
    stage = af.Stage(2, 4, "写入设备", af.OK)
    renderer.stage_start(stage)
    renderer.stage_progress(512, 1024, 0.0, 0.0)
    renderer.heartbeat(stage, 5.0)
    renderer.heartbeat(stage, 10.0)

    lines = [ln for ln in stream.getvalue().splitlines() if "已等待" in ln]
    assert "位置 512 B/1.00 KiB" in lines[0]
    assert "期间 +0 B" in lines[-1]


def test_heartbeat_without_reading_stays_short() -> None:
    """还没有任何进度读数时（fsync 前），心跳不编造位置字段。"""
    stream = io.StringIO()
    renderer = af.Renderer(stream=stream, tty=False)
    stage = af.Stage(3, 4, "刷盘同步", af.OK)
    renderer.stage_start(stage)
    renderer.heartbeat(stage, 5.0)

    line = stream.getvalue().strip()
    assert line.endswith("已等待 5.0s")
    assert "位置" not in line


def test_readback_full_detail_says_whole_image(tmp_path: Path) -> None:
    image = tmp_path / "x.iso"
    image.write_bytes(b"0123456789" * 100)
    target = tmp_path / "usb.img"
    target.write_bytes(image.read_bytes())

    same, detail, _ = af.readback(image, target, "full")
    assert same is True
    assert detail.startswith("全量回读一致")


def test_write_hints_writeback_per_chunk(tmp_path: Path, monkeypatch) -> None:
    """按块把窗口交给内核起刷：脏页攒满后单次 write 会静默阻塞数分钟。"""
    image = tmp_path / "x.iso"
    image.write_bytes(b"payload" * 1000)
    target = make_target(tmp_path, 8192)
    calls: list[tuple[int, int, int]] = []

    def hint(_fd: int, start: int, length: int, flags: int) -> None:
        calls.append((start, length, flags))

    monkeypatch.setattr(af.os, "sync_file_range", hint, raising=False)
    monkeypatch.setattr(af.os, "SYNC_FILE_RANGE_WRITE", 2, raising=False)
    assert af.write_image(image, target, chunk=1024, file_target=True) == 7000
    assert calls[0][:2] == (0, 1024)
    assert calls[-1][0] + calls[-1][1] == 7000
    assert {flags for _start, _len, flags in calls} == {2}


def test_write_survives_writeback_hint_failure(tmp_path: Path, monkeypatch) -> None:
    """回写提示只是优化，失败不得让正常写入失败。"""
    image = tmp_path / "x.iso"
    image.write_bytes(b"payload" * 100)
    target = make_target(tmp_path, 8192)

    def boom(_fd: int, _start: int, _length: int, _flags: int) -> None:
        raise OSError(errno.EINVAL, "Invalid argument")

    monkeypatch.setattr(af.os, "sync_file_range", boom, raising=False)
    assert af.write_image(image, target, chunk=256, file_target=True) == 700


# ─── 发布清单与取回 ─────────────────────────────────────────────────────────


def write_oci(root: Path, *, payload: bytes, chunk: int, name: str = "airymaxos.iso") -> Path:
    """按 iso-publish.sh 的格式写一份清单，分块落在 root/fixtures/。"""
    fixtures = root / "fixtures"
    fixtures.mkdir(exist_ok=True)
    lines = [
        "ref=ghcr.io/openairymax/airymaxos-iso",
        "tag=v0.0.3",
        f"name={name}",
        f"sha256={hashlib.sha256(payload).hexdigest()}",
        f"size={len(payload)}",
        f"chunk_size={chunk}",
        f"chunks={(len(payload) + chunk - 1) // chunk}",
    ]
    for index, start in enumerate(range(0, len(payload), chunk)):
        blob = payload[start : start + chunk]
        part = f"{name}.part{index:04d}"
        (fixtures / part).write_bytes(blob)
        digest = hashlib.sha256(blob).hexdigest()
        lines.append(
            f"part={index:04d} sha256={digest} size={len(blob)} name={part}"
        )
    lines.append("pull=oras pull ghcr.io/openairymax/airymaxos-iso:v0.0.3 -o .")
    lines.append(f"join=cat {name}.part* > {name}")
    oci = root / "iso-oci.txt"
    oci.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return oci


def stub_oras(
    root: Path, *, code: int = 0, ledger: bool = True, stall: bool = False
) -> Path:
    """假 oras：按清单把单个 blob 写到 --output；code≠0 模拟全链路失败。

    `ledger=False` 模拟早于账本制品的发布物：拉 -ledger 后缀的那次直接
    失败，取件侧应回落到清单注解，而不是把整个取件判死。
    `stall=True` 模拟「连接建立但零字节」：只创建空文件不落内容，用于断言
    停滞判定不会无限等待。每次调用都记一行到 called，供「续传不重取」断言。
    """
    script = root / "oras-stub"
    script.write_text(
        "#!/bin/sh\n"
        'here=$(dirname "$0")\n'
        'out=""\n'
        'prev=""\n'
        'last=""\n'
        'for arg in "$@"; do\n'
        '    [ "$prev" = "-o" ] && out="$arg"\n'
        '    [ "$prev" = "--output" ] && out="$arg"\n'
        '    prev="$arg"\n'
        '    last="$arg"\n'
        "done\n"
        'digest="${last##*@}"\n'
        'digest="${digest#sha256:}"\n'
        'name=$(awk -v d="$digest" \'index($0, "sha256=" d " ")'
        ' { sub(/^.*name=/, ""); print; exit }\' "$here/iso-oci.txt")\n'
        'echo "$1 $2 $name" >> "$here/called"\n'
        f"exit_code={code}\n"
        'if [ "$exit_code" -ne 0 ]; then\n'
        '    echo "pull failed" >&2\n'
        '    exit "$exit_code"\n'
        "fi\n"
        f"ledger_hit={1 if ledger else 0}\n"
        'case "$1" in\n'
        "pull)\n"
        '    case "$*" in\n'
        "    *-ledger*)\n"
        '        if [ "$ledger_hit" -eq 0 ]; then\n'
        '            echo "not found" >&2\n'
        "            exit 1\n"
        "        fi\n"
        '        cp "$here/iso-oci.txt" "$out"/\n'
        "        ;;\n"
        '    *) cp "$here"/fixtures/* "$out"/ ;;\n'
        "    esac\n"
        "    ;;\n"
        "blob)\n"
        f"    stall={1 if stall else 0}\n"
        '    if [ "$stall" -eq 1 ]; then : > "$out"; sleep 30; exit 0; fi\n'
        '    if [ -z "$name" ]; then echo "blob not found: $digest" >&2; exit 1; fi\n'
        '    cp "$here/fixtures/$name" "$out"\n'
        "    ;;\n"
        "esac\n",
        encoding="utf-8",
    )
    script.chmod(0o755)
    return script


def drop_line(text: str, key: str) -> str:
    return "".join(row for row in text.splitlines(True) if not row.startswith(f"{key}="))


def test_parse_oci_reads_ledger(tmp_path: Path) -> None:
    oci = write_oci(tmp_path, payload=b"0123456789" * 60, chunk=200)
    ledger = af.parse_oci(oci)
    assert ledger.target == "ghcr.io/openairymax/airymaxos-iso:v0.0.3"
    assert ledger.name == "airymaxos.iso"
    assert (ledger.size, ledger.chunk_size, ledger.chunks) == (600, 200, 3)
    assert [part.index for part in ledger.parts] == [0, 1, 2]
    assert ledger.parts[0].name.endswith("part0000")
    assert ledger.as_dict()["parts"][2]["bytes"] == 200


def test_parse_oci_rejects_missing_file(tmp_path: Path) -> None:
    with pytest.raises(FlashError) as excinfo:
        af.parse_oci(tmp_path / "absent.txt")
    assert excinfo.value.code == EXIT_USAGE


@pytest.mark.parametrize("key", ["ref", "name", "sha256", "size", "chunk_size"])
def test_parse_oci_requires_every_field(tmp_path: Path, key: str) -> None:
    oci = write_oci(tmp_path, payload=b"x" * 400, chunk=200)
    oci.write_text(drop_line(oci.read_text(encoding="utf-8"), key), encoding="utf-8")
    with pytest.raises(FlashError) as excinfo:
        af.parse_oci(oci)
    assert excinfo.value.code == EXIT_CHECK
    assert key in str(excinfo.value)


def test_parse_oci_rejects_part_count_mismatch(tmp_path: Path) -> None:
    oci = write_oci(tmp_path, payload=b"x" * 400, chunk=200)
    text = "".join(
        row for row in oci.read_text(encoding="utf-8").splitlines(True)
        if not row.startswith("part=0001")
    )
    oci.write_text(text, encoding="utf-8")
    with pytest.raises(FlashError) as excinfo:
        af.parse_oci(oci)
    assert excinfo.value.code == EXIT_CHECK
    assert "声明 2 块却列出 1 块" in str(excinfo.value)


def test_parse_oci_rejects_size_sum_mismatch(tmp_path: Path) -> None:
    oci = write_oci(tmp_path, payload=b"x" * 400, chunk=200)
    text = oci.read_text(encoding="utf-8").replace("size=400\n", "size=401\n")
    oci.write_text(text, encoding="utf-8")
    with pytest.raises(FlashError) as excinfo:
        af.parse_oci(oci)
    assert excinfo.value.code == EXIT_CHECK
    assert "分块合计" in str(excinfo.value)


def test_parse_oci_rejects_out_of_order_parts(tmp_path: Path) -> None:
    oci = write_oci(tmp_path, payload=b"x" * 400, chunk=200)
    text = oci.read_text(encoding="utf-8").replace("part=0001", "part=0002")
    oci.write_text(text, encoding="utf-8")
    with pytest.raises(FlashError) as excinfo:
        af.parse_oci(oci)
    assert excinfo.value.code == EXIT_CHECK
    assert "序号" in str(excinfo.value)


def test_cli_fetch_assembles_and_cleans_parts(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    payload = b"A" * 200 + b"B" * 200 + b"C" * 50
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    out = tmp_path / "iso"
    report = tmp_path / "fetch.json"

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(out),
            "--oras",
            str(stub_oras(tmp_path)),
            "--report",
            str(report),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    assert code == EXIT_OK
    assert (out / "airymaxos.iso").read_bytes() == payload
    assert not list(out.glob("*.part*"))
    sidecar = out / "airymaxos.iso.sha256"
    assert af.resolve_exp(out / "airymaxos.iso") == (
        hashlib.sha256(payload).hexdigest(),
        str(sidecar),
    )
    assert text.splitlines()[-1].startswith("AIRY-FLASH-PASS command=fetch ")

    payload_json = json.loads(report.read_text(encoding="utf-8"))
    assert [s["name"] for s in payload_json["stages"]] == [
        "拉取分块",
        "校验分块",
        "拼接镜像",
        "校验镜像",
        "写入摘要",
    ]
    assert payload_json["oci"]["chunks"] == 3
    assert payload_json["oci"]["parts"][2]["bytes"] == 50
    assert payload_json["image"]["sha256"] == payload_json["oci"]["sha256"]


def test_cli_fetch_skips_pull_when_image_is_complete(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    payload = b"Z" * 400
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    out = tmp_path / "iso"
    out.mkdir()
    (out / "airymaxos.iso").write_bytes(payload)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(out),
            "--oras",
            str(tmp_path / "absent-oras"),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    assert code == EXIT_OK
    assert "已存在且字节数一致" in text
    assert "[SKIP] oras" in text
    assert "拉取分块" not in text


def test_cli_fetch_corrupt_existing_hints_force(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    oci = write_oci(tmp_path, payload=b"Z" * 400, chunk=200)
    out = tmp_path / "iso"
    out.mkdir()
    (out / "airymaxos.iso").write_bytes(b"X" * 400)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(out),
            "--oras",
            str(tmp_path / "absent-oras"),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "摘要不符" in text
    assert "--force" in text


def test_cli_fetch_force_repulls(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    payload = b"Y" * 400
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    out = tmp_path / "iso"
    out.mkdir()
    (out / "airymaxos.iso").write_bytes(payload)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(out),
            "--oras",
            str(stub_oras(tmp_path)),
            "--force",
            "--no-progress",
        ]
    )
    assert code == EXIT_OK
    assert (tmp_path / "called").is_file()
    assert (out / "airymaxos.iso").read_bytes() == payload
    capsys.readouterr()


def test_cli_fetch_surfaces_oras_failure(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    oci = write_oci(tmp_path, payload=b"Q" * 400, chunk=200)
    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(stub_oras(tmp_path, code=4)),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    assert code == EXIT_IO
    assert "第 0 块取回失败" in text
    assert "AIRY-FLASH-FAIL command=fetch " in text


def test_part_ref_prefixes_digest_algo() -> None:
    """账本的块 digest 不带算法前缀：拼 blob 地址时必须补齐，否则 oras 判非法。"""
    part = af.OciPart(index=14, digest="ab" * 32, size=1, name="x.part0014")
    ledger = af.OciLedger(
        ref="ghcr.io/openairymax/airymaxos-iso",
        tag="v0.0.4",
        name="x",
        sha256="cd" * 32,
        size=1,
        chunk_size=1,
        parts=(part,),
    )
    assert af._part_ref(ledger, part) == (
        "ghcr.io/openairymax/airymaxos-iso@sha256:" + "ab" * 32
    )


def test_meter_skips_resume_baseline(monkeypatch: pytest.MonkeyPatch) -> None:
    """续传的存量块只立基线：速率与 ETA 只算本次真正取回的字节。"""
    ticks = iter([10.0, 11.0])
    monkeypatch.setattr(af.time, "monotonic", lambda: next(ticks))
    meter = af._meter()
    assert meter(1000, 2000) == (0.0, 0.0)
    rate, eta = meter(1100, 2000)
    assert rate == pytest.approx(100.0)
    assert eta == pytest.approx(9.0)


def test_meter_accumulates_across_short_intervals(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """哈希回调间隔只有几毫秒：窗口须跨多次回调累计，否则读数恒为 0 B/s。"""
    ticks = iter([0.0, 0.001, 0.060])
    monkeypatch.setattr(af.time, "monotonic", lambda: next(ticks))
    meter = af._meter()
    assert meter(1024, 4096) == (0.0, 0.0)
    assert meter(2048, 4096) == (0.0, 0.0)
    rate, eta = meter(3072, 4096)
    assert rate == pytest.approx(2048 / 0.060)
    assert eta == pytest.approx(1024 / rate)


def test_cli_fetch_keeps_complete_parts(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """续传判据是块级字节数：本轮重跑只补缺块，已完整的块不再走网络。"""
    payload = b"A" * 200 + b"B" * 200 + b"C" * 50
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    out = tmp_path / "iso"
    out.mkdir()
    (out / "airymaxos.iso.part0000").write_bytes(b"A" * 200)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(out),
            "--oras",
            str(stub_oras(tmp_path)),
            "--no-progress",
        ]
    )
    called = (tmp_path / "called").read_text(encoding="utf-8")
    assert code == EXIT_OK
    assert (out / "airymaxos.iso").read_bytes() == payload
    assert "part0000" not in called
    assert "part0001" in called and "part0002" in called
    capsys.readouterr()


def test_cli_fetch_fails_stalled_block(
    tmp_path: Path, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    """零字节连接必须判负：三次尝试后退出 IO，不留半块，也不无限等待。"""
    oci = write_oci(tmp_path, payload=b"S" * 400, chunk=200)
    monkeypatch.setattr(af, "STALL_SECS", 0.05)
    monkeypatch.setattr(af, "POLL_SECS", 0.02)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(stub_oras(tmp_path, stall=True)),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    attempts = (tmp_path / "called").read_text(encoding="utf-8").count("blob fetch")
    assert code == EXIT_IO
    assert "无字节增长" in text and "第 0 块" in text
    assert attempts == af.PART_TRIES
    assert not list((tmp_path / "iso").glob("*.part*"))


def test_cli_fetch_rejects_tampered_part(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    payload = b"T" * 200 + b"U" * 200
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    tampered = tmp_path / "fixtures" / "airymaxos.iso.part0001"
    tampered.write_bytes(b"X" * 200)

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(stub_oras(tmp_path)),
            "--no-progress",
        ]
    )
    text = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "第 1 块 sha256 不符" in text
    assert not (tmp_path / "iso" / "airymaxos.iso").exists()


def test_cli_fetch_rejects_inconsistent_chunk_size(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    payload = b"W" * 400
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    text = oci.read_text(encoding="utf-8").replace("chunk_size=200\n", "chunk_size=100\n")
    oci.write_text(text, encoding="utf-8")

    code = af.main(
        [
            "fetch",
            "--oci",
            str(oci),
            "--out",
            str(tmp_path / "iso"),
            "--oras",
            str(stub_oras(tmp_path)),
            "--no-progress",
        ]
    )
    out = capsys.readouterr().out
    assert code == EXIT_CHECK
    assert "预检未通过" in out and "分块尺寸" in out


def test_cli_fetch_requires_ledger_source(capsys: pytest.CaptureFixture[str]) -> None:
    """两个取件入口必须二选一：都不给走报告路径，判 FAIL 并退出 2。"""
    code = af.main(["fetch", "--no-progress"])
    assert code == EXIT_USAGE
    assert "AIRY-FLASH-FAIL command=fetch" in capsys.readouterr().out


def test_cli_fetch_rejects_both_ledger_sources(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    oci = write_oci(tmp_path, payload=b"x" * 300, chunk=200)
    code = af.main(
        ["fetch", "--oci", str(oci), "--ref", "ghcr.io/o/i:v1", "--no-progress"]
    )
    assert code == EXIT_USAGE
    assert "--oci 与 --ref 必须且只能给一个" in capsys.readouterr().out


def test_cli_fetch_uses_ref_as_ledger(
    tmp_path: Path, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    """账本制品不存在时按清单注解重建，并在报告里标出「未命中」。"""
    payload = b"R" * 200 + b"S" * 200 + b"T" * 50
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    ledger = af.parse_oci(oci)
    text = _manifest_text(
        [(part.size, part.digest) for part in ledger.parts],
        name=ledger.name,
        **{"org.openairymax.iso.sha256": ledger.sha256},
    )
    monkeypatch.setattr(
        af, "ledger_from_ref", lambda _ref, _oras: af.ledger_of("ghcr.io/o/i:v1", text)
    )
    out = tmp_path / "iso"
    code = af.main(
        [
            "fetch",
            "--ref",
            "ghcr.io/openairymax/airymaxos-iso:v0.0.3",
            "--out",
            str(out),
            "--oras",
            str(stub_oras(tmp_path, ledger=False)),
            "--no-progress",
        ]
    )
    assert code == EXIT_OK
    assert (out / ledger.name).read_bytes() == payload
    printed = capsys.readouterr().out
    assert "账本未命中" in printed
    assert printed.splitlines()[-1].startswith("AIRY-FLASH-PASS command=fetch ")


def test_cli_fetch_prefers_ledger_artifact(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """账本制品在时直接用它：块表由发布侧写死，不再由用户从注解重建。"""
    payload = b"L" * 200 + b"M" * 200 + b"N" * 50
    oci = write_oci(tmp_path, payload=payload, chunk=200)
    ledger = af.parse_oci(oci)
    out = tmp_path / "iso"
    code = af.main(
        [
            "fetch",
            "--ref",
            "ghcr.io/openairymax/airymaxos-iso:v0.0.3",
            "--out",
            str(out),
            "--oras",
            str(stub_oras(tmp_path)),
            "--no-progress",
        ]
    )
    assert code == EXIT_OK
    assert (out / ledger.name).read_bytes() == payload
    printed = capsys.readouterr().out
    assert "账本命中" in printed
    assert printed.splitlines()[-1].startswith("AIRY-FLASH-PASS command=fetch ")


def test_write_report_key_value_format(tmp_path: Path) -> None:
    image, digest = make_image(tmp_path)
    report = af.Report(
        command="plan",
        result="pass",
        started="2026-10-25T00:00:00Z",
        finished="2026-10-25T00:00:01Z",
        image=ImageFacts(
            path=image, size=image.stat().st_size, digest=digest, expected=digest
        ),
        device=DeviceFacts(path=Path("/dev/sdb"), kind="block", size=1 << 30),
        checks=[Check("非系统盘", True, "系统盘: sda")],
        stages=[],
        host="b50",
    )
    out = tmp_path / "report.txt"
    af.write_report(report, out)
    text = out.read_text(encoding="utf-8")
    assert "airymax-flash-report v1" in text
    assert "result=pass" in text
    assert f"image.sha256={digest}" in text
    assert "check.非系统盘=pass" in text


def _manifest_text(parts, *, name: str = "demo.iso", **extra):
    """按 iso-publish.sh 的注解键造清单，供 --ref 纯函数路径的用例使用。"""
    ann = {
        "org.openairymax.iso.name": name,
        "org.openairymax.iso.sha256": "a" * 64,
        "org.openairymax.iso.size": str(sum(size for size, _ in parts)),
        "org.openairymax.iso.chunk-size": str(parts[0][0]),
        "org.openairymax.iso.chunks": str(len(parts)),
    }
    ann.update(extra)
    layers = [
        {
            "digest": "sha256:" + digest,
            "size": size,
            "annotations": {
                "org.opencontainers.image.title": f"{name}.part{index:04d}"
            },
        }
        for index, (size, digest) in enumerate(parts)
    ]
    return json.dumps({"annotations": ann, "layers": layers})


def test_ledger_of_reads_annotations_and_layers():
    text = _manifest_text([(10, "b" * 64), (4, "c" * 64)])
    ledger = af.ledger_of("ghcr.io/openairymax/airymaxos-iso:v0.0.3", text)
    assert (ledger.ref, ledger.tag) == (
        "ghcr.io/openairymax/airymaxos-iso",
        "v0.0.3",
    )
    assert (ledger.size, ledger.chunk_size) == (14, 10)
    assert [part.size for part in ledger.parts] == [10, 4]
    assert ledger.parts[1].digest == "c" * 64


def test_ledger_of_accepts_oras_envelope():
    """oras 1.2 的 --format json 把注解与 layers 放进 content 信封。"""
    inner = json.loads(_manifest_text([(10, "b" * 64), (4, "c" * 64)]))
    text = json.dumps({"reference": "ghcr.io/o/i@sha256:" + "d" * 64, "content": inner})
    ledger = af.ledger_of("ghcr.io/openairymax/airymaxos-iso:v0.0.3", text)
    assert [part.size for part in ledger.parts] == [10, 4]
    assert ledger.parts[0].digest == "b" * 64


def test_ledger_of_rejects_missing_chunks():
    text = _manifest_text([(10, "b" * 64)], **{"org.openairymax.iso.chunks": ""})
    with pytest.raises(af.FlashError, match="org.openairymax.iso.chunks"):
        af.ledger_of("ghcr.io/openairymax/airymaxos-iso:v1", text)


def test_ledger_of_rejects_short_chunk_before_last():
    text = _manifest_text([(10, "b" * 64), (4, "c" * 64)])
    doc = json.loads(text)
    doc["layers"][0]["size"] = 9
    doc["annotations"]["org.openairymax.iso.size"] = "13"
    with pytest.raises(af.FlashError, match="chunk-size"):
        af.ledger_of("ghcr.io/openairymax/airymaxos-iso:v1", json.dumps(doc))
