# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
"""release_manifest 单元测试。

覆盖四块能力：清单 schema 门禁、清单 ↔ 发布流水线双向一致、生成命令记录
可复算（`produce`）与 `--replay` 重放，以及 `--checksums` / `--notes` /
`--channel` 三个发布辅助模式；并用合成仓库做端到端验证，避免任何桩路径。

Author:
    SPHARX Ltd. - Airymax Team

Version:
    1.4.0
"""

from __future__ import annotations

import hashlib
import re
from datetime import date

import pytest

import release_manifest as rm

GOOD_MANIFEST = """\
version: "1.0.0"
notes:
  summary:
    - 更新说明示例
  remarks:
    - 其他说明示例
materials:
  - id: kernel-rpm
    name: 内核 RPM
    format: .rpm
    signature: gpg
    authority: docs/x.md §1
    delivery: active
    evidence:
      - dist/rpm/**/*.rpm
    produce:
      - ["ci/ci.sh", "release-kernel", "build"]
  - id: source-tarball
    name: 源码 tarball
    format: .tar.xz
    signature: gpg
    authority: docs/x.md §2
    delivery: deferred
    defer_reason: 待补齐
    defer_target: "0.0.4"
"""

GOOD_RELEASE = """\
name: release
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            dist/rpm/**/*.rpm
"""

RELEASE_ONLY_OTHER = """\
name: release
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            other/**/*.rpm
"""

DIAG_RELEASE = """\
name: release
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            dist/rpm/**/*.rpm
            ${{ runner.temp }}/gates/**/gate.log
"""

# ─── Fixtures / helpers ────────────────────────────────────────────────────


def load_manifest_text(text):
    """把清单文本解析为 dict（绕过文件系统）。"""
    return rm.yaml.safe_load(text)


def write_gates(tmp_path, manifest_text):
    """按清单登记的 produce 建出同名门禁，模拟真实仓库的门禁目录。"""
    doc = load_manifest_text(manifest_text)
    gates = tmp_path / "ci" / "gates"
    gates.mkdir(parents=True, exist_ok=True)
    (tmp_path / "ci" / "ci.sh").write_text("#!/bin/sh\nexit 0\n",
                                           encoding="utf-8")
    for entry in doc.get("materials", []):
        for argv in entry.get("produce") or []:
            (gates / f"{argv[1]}.sh").write_text("", encoding="utf-8")


def write_repo(tmp_path, manifest_text=GOOD_MANIFEST,
               release_text=GOOD_RELEASE):
    """在合成仓库写入清单、门禁与发布流水线，返回清单路径。"""
    tool = tmp_path / "tools" / "release-engineering"
    tool.mkdir(parents=True, exist_ok=True)
    manifest = tool / "manifest.yaml"
    manifest.write_text(manifest_text, encoding="utf-8")
    write_gates(tmp_path, manifest_text)
    wf_dir = tmp_path / ".github" / "workflows"
    wf_dir.mkdir(parents=True, exist_ok=True)
    (wf_dir / "release.yml").write_text(release_text, encoding="utf-8")
    return manifest


def write_release(tmp_path, text):
    """只写发布流水线（用于一致性反向用例）。"""
    wf_dir = tmp_path / ".github" / "workflows"
    wf_dir.mkdir(parents=True, exist_ok=True)
    path = wf_dir / "release.yml"
    path.write_text(text, encoding="utf-8")
    return path


def active_material(mid, *globs):
    """构造一条 active 物料记录。"""
    return {"id": mid, "name": mid, "format": ".bin", "signature": "gpg",
            "authority": "docs/x.md §1", "delivery": "active",
            "evidence": list(globs),
            "produce": [["ci/ci.sh", "release-kernel", "build"]]}


def manifest_dict(materials, version="1.0.0", notes=None):
    """构造顶层清单结构（notes 缺省为合法披露段）。"""
    if notes is None:
        notes = {"summary": [], "remarks": []}
    return {"version": version, "materials": materials, "notes": notes}


def make_repo(path):
    """创建一个仅含目录结构的最小仓库根（供 resolve_paths 校验）。"""
    path.mkdir(parents=True, exist_ok=True)
    return path


# ─── Schema ────────────────────────────────────────────────────────────────


class TestManifestSchema:
    def test_good_manifest_passes(self):
        assert rm.check_schema(load_manifest_text(GOOD_MANIFEST)).passed

    def test_unknown_top_key(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")], version="")
        manifest["extra"] = 1
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "顶层未知字段" in result.details

    def test_missing_version(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")], version="")
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "version" in result.details

    def test_materials_must_be_non_empty_list(self):
        result = rm.check_schema(manifest_dict([]))
        assert not result.passed
        assert "materials 必须是非空列表" in result.details

    def test_duplicate_id(self):
        materials = [active_material("dup", "a/*.rpm"),
                     active_material("dup", "b/*.rpm")]
        result = rm.check_schema(manifest_dict(materials))
        assert not result.passed
        assert "重复" in result.details

    def test_active_requires_evidence(self):
        item = active_material("m")
        item["evidence"] = []
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "非空 evidence" in result.details

    def test_active_rejects_defer_fields(self):
        item = active_material("m", "a/*.rpm")
        item["defer_reason"] = "x"
        item["defer_target"] = "0.0.4"
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "不得登记 defer_reason" in result.details

    def test_deferred_requires_reason_and_target(self):
        item = {"id": "m", "name": "m", "format": ".rpm", "signature": "gpg",
                "authority": "docs/x.md §1", "delivery": "deferred"}
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "defer_reason" in result.details
        assert "defer_target" in result.details

    def test_deferred_rejects_evidence(self):
        item = {"id": "m", "name": "m", "format": ".rpm", "signature": "gpg",
                "authority": "docs/x.md §1", "delivery": "deferred",
                "defer_reason": "x", "defer_target": "0.0.4",
                "evidence": ["a/*.rpm"]}
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "不得登记 evidence" in result.details

    def test_bad_delivery_value(self):
        item = active_material("m", "a/*.rpm")
        item["delivery"] = "pending"
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "delivery" in result.details

    def test_unknown_material_field(self):
        item = active_material("m", "a/*.rpm")
        item["bogus"] = "x"
        result = rm.check_schema(manifest_dict([item]))
        assert not result.passed
        assert "未知字段" in result.details

    def test_missing_notes_section(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")])
        del manifest["notes"]
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "notes" in result.details

    def test_notes_requires_both_keys(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")],
                                 notes={"summary": []})
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "notes.remarks" in result.details

    def test_notes_rejects_blank_entry(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")],
                                 notes={"summary": [" "], "remarks": []})
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "notes.summary" in result.details

    def test_notes_rejects_unknown_key(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")],
                                 notes={"summary": [], "remarks": [],
                                        "bogus": []})
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "notes 未知字段" in result.details

    def test_notes_rejects_too_many_lines(self):
        manifest = manifest_dict(
            [active_material("m", "a/*.rpm")],
            notes={"summary": ["一", "二", "三", "四"], "remarks": []})
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "notes.summary 至多 3 条" in result.details

    def test_diagnostics_unknown_key(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")])
        manifest["diagnostics"] = [{"glob": "*/gates/**/gate.log",
                                    "reason": "排障", "bogus": 1}]
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "diagnostics[0] 未知字段" in result.details

    def test_diagnostics_glob_must_be_normalized(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")])
        manifest["diagnostics"] = [
            {"glob": "${{ runner.temp }}/gates/x.log", "reason": "排障"}]
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "已规范化的 glob" in result.details

    def test_diagnostics_requires_reason(self):
        manifest = manifest_dict([active_material("m", "a/*.rpm")])
        manifest["diagnostics"] = [{"glob": "*/gates/x.log", "reason": " "}]
        result = rm.check_schema(manifest)
        assert not result.passed
        assert "reason 必须是非空字符串" in result.details


# ─── Pipeline extraction ───────────────────────────────────────────────────


class TestPipelineExtraction:
    def test_upload_and_release_globs_normalized(self, tmp_path):
        wf = write_release(tmp_path, """\
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            dist/rpm/**/*.rpm
            sbom-agent-linux-${{ steps.ver.outputs.ver }}.spdx.json
  publish:
    steps:
      - uses: softprops/action-gh-release@v2
        with:
          files: |
            dist/rpm/**/*.rpm
            agent-linux-sdk-*.tar.gz
""")
        assert rm.pipeline_globs(wf) == {
            "dist/rpm/**/*.rpm",
            "sbom-agent-linux-*.spdx.json",
            "agent-linux-sdk-*.tar.gz",
        }

    def test_missing_jobs_raises(self, tmp_path):
        wf = tmp_path / "release.yml"
        wf.write_text("name: x\n", encoding="utf-8")
        with pytest.raises(rm.ToolError):
            rm.pipeline_globs(wf)

    def test_no_declared_output_raises(self, tmp_path):
        wf = write_release(tmp_path, "jobs:\n  build:\n    steps: []\n")
        with pytest.raises(rm.ToolError):
            rm.pipeline_globs(wf)

    def test_pipeline_parts_split(self, tmp_path):
        wf = write_release(tmp_path, """\
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            dist/rpm/**/*.rpm
  publish:
    steps:
      - uses: softprops/action-gh-release@v2
        with:
          files: |
            agent-linux-*.tar.xz
""")
        uploaded, released = rm.pipeline_parts(wf)
        assert uploaded == {"dist/rpm/**/*.rpm"}
        assert released == {"agent-linux-*.tar.xz"}
        assert rm.pipeline_globs(wf) == uploaded | released


# ─── Pipeline consistency ──────────────────────────────────────────────────


class TestPipelineConsistency:
    def test_consistent_passes(self, tmp_path):
        write_repo(tmp_path)
        manifest = load_manifest_text(GOOD_MANIFEST)
        assert rm.check_pipeline(manifest, tmp_path).passed

    def test_active_evidence_missing_from_pipeline(self, tmp_path):
        write_repo(tmp_path)
        manifest = manifest_dict([active_material(
            "kernel-rpm", "dist/rpm/**/*.rpm", "extra/**/*.zip")])
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "extra/**/*.zip 未在 release.yml 声明" in result.details

    def test_unregistered_pipeline_output(self, tmp_path):
        write_repo(tmp_path, release_text=GOOD_RELEASE.replace(
            "dist/rpm/**/*.rpm", "rogue/**/*.pkg"))
        manifest = manifest_dict([active_material("kernel-rpm",
                                                  "dist/rpm/**/*.rpm")])
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "rogue/**/*.pkg 未在清单登记" in result.details

    def test_missing_pipeline_file(self, tmp_path):
        manifest = manifest_dict([active_material("m", "a/*.rpm")])
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "不存在" in result.details

    def test_diagnostics_archived_and_listed(self, tmp_path):
        write_repo(tmp_path, release_text=DIAG_RELEASE)
        manifest = manifest_dict(
            [active_material("kernel-rpm", "dist/rpm/**/*.rpm")])
        manifest["diagnostics"] = [{"glob": "*/gates/**/gate.log",
                                    "reason": "排障"}]
        assert rm.check_pipeline(manifest, tmp_path).passed

    def test_diagnostics_without_listing_fails(self, tmp_path):
        write_repo(tmp_path, release_text=DIAG_RELEASE)
        manifest = manifest_dict(
            [active_material("kernel-rpm", "dist/rpm/**/*.rpm")])
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "*/gates/**/gate.log 未在清单登记" in result.details

    def test_diagnostics_missing_from_upload(self, tmp_path):
        write_repo(tmp_path)
        manifest = manifest_dict(
            [active_material("kernel-rpm", "dist/rpm/**/*.rpm")])
        manifest["diagnostics"] = [{"glob": "*/gates/**/gate.log",
                                    "reason": "排障"}]
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "未在 release.yml 的 upload-artifact 声明" in result.details

    def test_diagnostics_must_not_be_released(self, tmp_path):
        write_repo(tmp_path, release_text="""\
name: release
jobs:
  build:
    steps:
      - uses: actions/upload-artifact@v4
        with:
          path: |
            dist/rpm/**/*.rpm
            */gates/**/gate.log
      - uses: softprops/action-gh-release@v2
        with:
          files: |
            */gates/**/gate.log
""")
        manifest = manifest_dict(
            [active_material("kernel-rpm", "dist/rpm/**/*.rpm")])
        manifest["diagnostics"] = [{"glob": "*/gates/**/gate.log",
                                    "reason": "排障"}]
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "不得进入发布附件" in result.details

    def test_diagnostics_must_not_overlap_material(self, tmp_path):
        write_repo(tmp_path)
        manifest = manifest_dict(
            [active_material("kernel-rpm", "dist/rpm/**/*.rpm")])
        manifest["diagnostics"] = [{"glob": "dist/rpm/**/*.rpm",
                                    "reason": "排障"}]
        result = rm.check_pipeline(manifest, tmp_path)
        assert not result.passed
        assert "与物料 evidence 重叠" in result.details


# ─── Checksums ─────────────────────────────────────────────────────────────


class TestChecksums:
    def test_deterministic_sorted_output(self, tmp_path):
        (tmp_path / "b.bin").write_bytes(b"world")
        (tmp_path / "a.bin").write_bytes(b"hello")
        text = rm.build_sums(
            [tmp_path / "b.bin", tmp_path / "a.bin"])
        lines = text.splitlines()
        assert lines[0] == f"{hashlib.sha256(b'hello').hexdigest()}  a.bin"
        assert lines[1] == f"{hashlib.sha256(b'world').hexdigest()}  b.bin"

    def test_missing_file_raises(self, tmp_path):
        with pytest.raises(rm.ToolError):
            rm.build_sums([tmp_path / "nope.bin"])

    def test_empty_input_raises(self):
        with pytest.raises(rm.ToolError):
            rm.build_sums([])


# ─── Release notes ─────────────────────────────────────────────────────────


NOTES_SAMPLE = {"summary": ["甲", "乙"], "remarks": ["丙"]}
NOTES_EMPTY = {"summary": [], "remarks": []}


class TestReleaseNotes:
    def test_sections_in_order(self):
        notes = rm.render_notes("0.0.3", NOTES_SAMPLE)
        assert notes.index("## 概述") < notes.index("## 说明")
        assert notes.index("## 说明") < notes.index("## 其他")

    def test_overview_carries_version_and_date(self):
        notes = rm.render_notes("0.0.3", NOTES_EMPTY)
        assert "- 版本号 v0.0.3" in notes
        assert f"- 发布日期 {date.today():%Y%m}" in notes
        assert re.search(r"- 发布日期 \d{6}$", notes, re.M)

    def test_disclosures_rendered_as_bullets(self):
        notes = rm.render_notes("0.0.3", NOTES_SAMPLE)
        assert "- 甲" in notes
        assert "- 乙" in notes
        assert "- 丙" in notes

    def test_empty_disclosure_marked(self):
        notes = rm.render_notes("0.0.3", NOTES_EMPTY)
        assert "## 说明\n（无）" in notes
        assert "## 其他\n（无）" in notes

    def test_missing_disclosure_defaults_to_marker(self):
        notes = rm.render_notes("0.0.3")
        assert "## 说明\n（无）" in notes
        assert "## 其他\n（无）" in notes

    def test_total_lines_within_budget(self):
        notes = rm.render_notes("0.0.3", {
            "summary": ["一", "二", "三"],
            "remarks": ["甲", "乙", "丙"],
        })
        assert len([line for line in notes.splitlines() if line.strip()]) <= 12


# ─── CLI ───────────────────────────────────────────────────────────────────


class TestCli:
    def test_check_pass(self, tmp_path, capsys):
        manifest = write_repo(tmp_path)
        rc = rm.main(["--check", "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_PASS
        assert "RELEASE-MANIFEST: PASS" in capsys.readouterr().out

    def test_check_fail_on_pipeline_mismatch(self, tmp_path, capsys):
        manifest = write_repo(tmp_path, release_text=RELEASE_ONLY_OTHER)
        rc = rm.main(["--check", "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_FAIL
        assert "RELEASE-MANIFEST: FAIL" in capsys.readouterr().out

    def test_verbose_report_is_default(self, tmp_path, capsys):
        manifest = write_repo(tmp_path)
        rc = rm.main(["--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_PASS
        assert "RESULT: PASS" in capsys.readouterr().out

    def test_checksums_mode(self, tmp_path, capsys):
        target = tmp_path / "x.bin"
        target.write_bytes(b"data")
        rc = rm.main(["--checksums", str(target)])
        assert rc == rm.EXIT_PASS
        assert "x.bin" in capsys.readouterr().out

    def test_checksums_missing_file_usage_error(self, tmp_path, capsys):
        rc = rm.main(["--checksums", str(tmp_path / "nope")])
        assert rc == rm.EXIT_USAGE
        assert "不存在" in capsys.readouterr().err

    def test_checksums_writes_output_file(self, tmp_path, capsys):
        target = tmp_path / "x.bin"
        target.write_bytes(b"data")
        out = tmp_path / "sums.txt"
        rc = rm.main(["--checksums", "--output", str(out), str(target)])
        assert rc == rm.EXIT_PASS
        assert "x.bin" in out.read_text(encoding="utf-8")

    def test_output_dir_usage_error(self, tmp_path, capsys):
        target = tmp_path / "x.bin"
        target.write_bytes(b"data")
        rc = rm.main(["--checksums", "--output", str(tmp_path), str(target)])
        assert rc == rm.EXIT_USAGE
        assert "无法写入" in capsys.readouterr().err

    def test_notes_requires_version(self, capsys):
        assert rm.main(["--notes"]) == rm.EXIT_USAGE
        assert "--version" in capsys.readouterr().err

    def test_notes_generates_file(self, tmp_path, capsys):
        repo = make_repo(tmp_path / "repo")
        tool = repo / "tools" / "release-engineering"
        tool.mkdir(parents=True, exist_ok=True)
        (tool / "manifest.yaml").write_text(GOOD_MANIFEST, encoding="utf-8")
        out = tmp_path / "notes.md"
        rc = rm.main(["--notes", "--version", "0.0.3",
                      "--repo-root", str(repo), "--output", str(out)])
        assert rc == rm.EXIT_PASS
        text = out.read_text(encoding="utf-8")
        assert "## 概述" in text
        assert "- 更新说明示例" in text
        assert "- 其他说明示例" in text

    def test_notes_requires_ssot_section(self, tmp_path, capsys):
        repo = make_repo(tmp_path / "repo")
        tool = repo / "tools" / "release-engineering"
        tool.mkdir(parents=True, exist_ok=True)
        manifest = manifest_dict([active_material("kernel-rpm", "a/*.rpm")])
        del manifest["notes"]
        (tool / "manifest.yaml").write_text(
            rm.yaml.safe_dump(manifest, allow_unicode=True), encoding="utf-8")
        rc = rm.main(["--notes", "--version", "0.0.3",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_USAGE
        assert "notes" in capsys.readouterr().err

    def test_missing_manifest_usage_error(self, tmp_path, capsys):
        rc = rm.main(["--check", "--repo-root", str(tmp_path),
                      "--manifest", str(tmp_path / "no.yaml")])
        assert rc == rm.EXIT_USAGE
        assert "不存在" in capsys.readouterr().err

    def test_repo_root_missing_usage_error(self, tmp_path, capsys):
        rc = rm.main(["--check", "--repo-root", str(tmp_path / "ghost")])
        assert rc == rm.EXIT_USAGE
        assert "仓库根不存在" in capsys.readouterr().err


def write_channel_repo(tmp_path, release="3"):
    """构造含 ISO、iso-oci.txt 与两枚 RPM 的合成发布仓库。"""
    repo = make_repo(tmp_path / "repo")
    iso_dir = repo / "desktop" / "iso"
    iso_dir.mkdir(parents=True)
    iso = iso_dir / "airymaxos-0.0.4.iso"
    iso.write_bytes(b"iso-payload")

    kernel_dir = repo / "dist" / "rpm" / "x86_64"
    kernel_dir.mkdir(parents=True)
    kernel = kernel_dir / f"airymaxos-kernel-0.0.4-{release}.x86_64.rpm"
    kernel.write_bytes(b"kernel-payload")

    rel_dir = repo / "dist" / "rpm" / "noarch"
    rel_dir.mkdir(parents=True)
    rel = rel_dir / f"airymaxos-release-0.0.4-{release}.noarch.rpm"
    rel.write_bytes(b"release-payload")

    # part= 行带的是分块摘要，必须被 read_ledger 忽略。
    (iso_dir / "iso-oci.txt").write_text(
        "ref=quay.io/airymax/iso\n"
        "tag=0.0.4\n"
        f"name={iso.name}\n"
        f"sha256={rm.sha256_of(iso)}\n"
        f"size={iso.stat().st_size}\n"
        "chunk_size=1048576\n"
        "chunks=1\n"
        "part=0 sha256=" + "0" * 64 + " size=11 name=x.iso.part0000\n"
        "pull=oras pull quay.io/airymax/iso:0.0.4 -o .\n",
        encoding="utf-8")
    return repo


# ─── Channel ───────────────────────────────────────────────────────────────


class TestChannel:
    def test_payload_fields(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        rc = rm.main(["--channel", "--version", "0.0.4", "--build", "3",
                      "--released-at", "2026-11-20T00:00:00Z",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_PASS
        payload = rm.json.loads(capsys.readouterr().out)
        assert list(payload) == ["schema_version", "channel", "version",
                                 "build", "released_at", "iso", "kernel",
                                 "notes_url"]
        assert payload["schema_version"] == rm.CHANNEL_SCHEMA
        assert payload["channel"] == rm.CHANNEL_NAME
        assert payload["version"] == "0.0.4"
        assert payload["build"] == 3
        assert payload["released_at"] == "2026-11-20T00:00:00Z"
        assert payload["iso"]["name"] == "airymaxos-0.0.4.iso"
        assert payload["iso"]["size"] == len(b"iso-payload")
        assert payload["kernel"]["nevra"] == \
            "airymaxos-kernel-0.0.4-3.x86_64"
        assert payload["notes_url"].startswith(rm.CHANNEL_DOMAIN)

    def test_iso_digest_mismatch_fails_without_output(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        (repo / "desktop" / "iso"
         / "airymaxos-0.0.4.iso").write_bytes(b"ISO-PAYLOAD")
        out = tmp_path / "channel.json"
        rc = rm.main(["--channel", "--version", "0.0.4",
                      "--repo-root", str(repo), "--output", str(out)])
        assert rc == rm.EXIT_FAIL
        assert "摘要" in capsys.readouterr().err
        assert not out.exists()

    def test_build_mismatch_fails(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        rc = rm.main(["--channel", "--version", "0.0.4", "--build", "9",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_FAIL
        assert "构建号" in capsys.readouterr().err

    def test_version_mismatch_fails(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        rc = rm.main(["--channel", "--version", "0.0.5",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_FAIL
        assert "版本号" in capsys.readouterr().err

    def test_missing_ledger_usage_error(self, tmp_path, capsys):
        repo = make_repo(tmp_path / "repo")
        rc = rm.main(["--channel", "--version", "0.0.4",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_USAGE
        assert "账本不存在" in capsys.readouterr().err

    def test_requires_version(self, tmp_path, capsys):
        rc = rm.main(["--channel", "--repo-root", str(tmp_path)])
        assert rc == rm.EXIT_USAGE
        assert "--version" in capsys.readouterr().err

    def test_notes_url_outside_domain_usage_error(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        rc = rm.main(["--channel", "--version", "0.0.4",
                      "--repo-root", str(repo),
                      "--notes-url", "https://evil.example/x"])
        assert rc == rm.EXIT_USAGE
        assert "notes_url" in capsys.readouterr().err

    def test_ambiguous_kernel_rpm_usage_error(self, tmp_path, capsys):
        repo = write_channel_repo(tmp_path)
        (repo / "dist" / "rpm" / "x86_64"
         / "airymaxos-kernel-0.0.5-4.x86_64.rpm").write_bytes(b"x")
        rc = rm.main(["--channel", "--version", "0.0.4",
                      "--repo-root", str(repo)])
        assert rc == rm.EXIT_USAGE
        assert "恰好一份" in capsys.readouterr().err


class TestNevra:
    def test_parse_splits_on_anchored_suffix(self):
        nevra = rm.parse_nevra(
            rm.Path("airymaxos-kernel-core-0.0.4-3.oe2403.x86_64.rpm"))
        assert (nevra.name, nevra.version) == (
            "airymaxos-kernel-core", "0.0.4")
        assert nevra.build == 3
        assert nevra.text() == \
            "airymaxos-kernel-core-0.0.4-3.oe2403.x86_64"

    def test_reject_non_rpm(self):
        with pytest.raises(rm.ToolError):
            rm.parse_nevra(rm.Path("kernel-0.0.4-3.x86_64.tar"))

    def test_reject_non_numeric_release(self):
        with pytest.raises(rm.ChannelMismatch):
            rm.parse_nevra(rm.Path("pkg-1.0-rc1.x86_64.rpm")).build


# ─── Recipe record / replay ────────────────────────────────────────────────


REPLAY_MANIFEST = """\
version: "1.0.0"
notes:
  summary: []
  remarks: []
materials:
  - id: notes
    name: 发行说明
    format: Markdown
    signature: gpg
    authority: docs/x.md §1
    delivery: active
    evidence:
      - out/notes-*.md
    produce:
      - ["ci/ci.sh", "fake", "--ver", "${version}"]
"""

REPLAY_CI = """\
#!/bin/sh
ver=""
while [ $# -gt 0 ]; do
    case "$1" in
    --ver) shift; ver=$1 ;;
    esac
    shift
done
mkdir -p out
printf '%s\\n' "$ver" > "out/notes-$ver.md"
"""


def write_replay_repo(tmp_path, ci_text=REPLAY_CI):
    """写入登记了可重放生成命令的合成仓库，返回清单路径。"""
    manifest = write_repo(tmp_path, REPLAY_MANIFEST, "name: release\n")
    ci = tmp_path / "ci" / "ci.sh"
    ci.write_text(ci_text, encoding="utf-8")
    ci.chmod(0o755)
    return manifest


class TestRecipes:
    def test_active_without_produce_rejected(self):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry.pop("produce")
        result = rm.check_schema(manifest_dict([entry]))
        assert not result.passed
        assert "produce" in result.details

    def test_empty_produce_rejected(self):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry["produce"] = []
        assert not rm.check_schema(manifest_dict([entry])).passed

    def test_empty_argv_rejected(self):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry["produce"] = [[]]
        assert not rm.check_schema(manifest_dict([entry])).passed

    def test_deferred_with_produce_rejected(self):
        entry = {"id": "src", "name": "src", "format": ".tar.xz",
                 "signature": "gpg", "authority": "docs/x.md §1",
                 "delivery": "deferred", "defer_reason": "待补齐",
                 "defer_target": "0.0.4",
                 "produce": [["ci/ci.sh", "fake"]]}
        result = rm.check_schema(manifest_dict([entry]))
        assert not result.passed
        assert "produce" in result.details

    def test_ghost_gate_rejected(self, tmp_path):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry["produce"] = [["ci/ci.sh", "ghost", "build"]]
        (tmp_path / "ci" / "gates").mkdir(parents=True)
        result = rm.check_recipes(manifest_dict([entry]), tmp_path)
        assert not result.passed
        assert "ghost" in result.details

    def test_unknown_placeholder_rejected(self, tmp_path):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry["produce"] = [["ci/ci.sh", "release-kernel", "${build}"]]
        gates = tmp_path / "ci" / "gates"
        gates.mkdir(parents=True)
        (gates / "release-kernel.sh").write_text("", encoding="utf-8")
        result = rm.check_recipes(manifest_dict([entry]), tmp_path)
        assert not result.passed
        assert "build" in result.details

    def test_non_dispatch_command_rejected(self, tmp_path):
        entry = active_material("kernel-rpm", "dist/**/*.rpm")
        entry["produce"] = [["make", "kernel"]]
        (tmp_path / "ci" / "gates").mkdir(parents=True)
        result = rm.check_recipes(manifest_dict([entry]), tmp_path)
        assert not result.passed
        assert "ci/ci.sh" in result.details


class TestReplay:
    def test_replay_runs_command_and_verifies(self, tmp_path):
        manifest = write_replay_repo(tmp_path)
        rc = rm.main(["--replay", "notes", "--version", "0.0.4",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_PASS
        assert (tmp_path / "out" / "notes-0.0.4.md").read_text() == "0.0.4\n"

    def test_replay_without_evidence_fails(self, tmp_path, capsys):
        manifest = write_replay_repo(tmp_path, "#!/bin/sh\nexit 0\n")
        rc = rm.main(["--replay", "notes", "--version", "0.0.4",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_FAIL
        assert "无产物" in capsys.readouterr().err

    def test_replay_command_failure_exit_code(self, tmp_path, capsys):
        manifest = write_replay_repo(tmp_path, "#!/bin/sh\nexit 7\n")
        rc = rm.main(["--replay", "notes", "--version", "0.0.4",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_FAIL
        assert "退出码 7" in capsys.readouterr().err

    def test_replay_dry_run_skips_execution(self, tmp_path, capsys):
        manifest = write_replay_repo(tmp_path)
        rc = rm.main(["--replay", "notes", "--version", "0.0.4", "--dry-run",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_PASS
        assert not (tmp_path / "out").exists()
        assert "--ver 0.0.4" in capsys.readouterr().out

    def test_replay_tag_and_repo_placeholders(self, tmp_path, capsys):
        text = REPLAY_MANIFEST.replace(
            '"--ver", "${version}"]',
            '"--ver", "${version}", "--tag", "${tag}",\n'
            '         "--repo", "${repo}"]')
        manifest = write_repo(tmp_path, text, "name: release\n")
        rc = rm.main(["--replay", "notes", "--version", "0.0.4", "--dry-run",
                      "--tag", "v0.0.4-rc1", "--repo", "acme/linux",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        out = capsys.readouterr().out
        assert rc == rm.EXIT_PASS
        assert "v0.0.4-rc1" in out
        assert "acme/linux" in out

    def test_replay_deferred_usage_error(self, tmp_path, capsys):
        manifest = write_repo(tmp_path)
        rc = rm.main(["--replay", "source-tarball", "--version", "0.0.4",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_USAGE
        assert "deferred" in capsys.readouterr().err

    def test_replay_unknown_material_usage_error(self, tmp_path, capsys):
        manifest = write_repo(tmp_path)
        rc = rm.main(["--replay", "ghost", "--version", "0.0.4",
                      "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_USAGE
        assert "物料未登记" in capsys.readouterr().err

    def test_replay_missing_version_usage_error(self, tmp_path, capsys):
        manifest = write_replay_repo(tmp_path)
        rc = rm.main(["--replay", "notes", "--repo-root", str(tmp_path),
                      "--manifest", str(manifest)])
        assert rc == rm.EXIT_USAGE
        assert "version" in capsys.readouterr().err


# ─── Real repository ───────────────────────────────────────────────────────


class TestRealRepo:
    def test_real_repo_passes(self, repo_root, capsys):
        rc = rm.main(["--check", "--repo-root", str(repo_root)])
        assert rc == rm.EXIT_PASS
        assert "RELEASE-MANIFEST: PASS" in capsys.readouterr().out
