Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `ci/suites/tests-linux/` — tests-linux 子模块 CI 归属

> **tests-linux** 叶子子模块的 CI 资产归属说明，属于管理仓
> [agent-linux (AirymaxOS)](https://atomgit.com/openairymax/agent-linux) 的统一 CI 目录。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

---

## 定位

tests-linux 子模块的 CI 已全部集中到主仓 `ci/`：跨模块判据与门禁在
`ci/gates/`、`ci/checks/`、`ci/lib/`、`ci/baseline/` 与 `ci/tests/`，
模块专属编排与夹具落本目录。管理仓流水线负责治理完整性与编排
（`file-integrity`、叶子 CI 聚合、夜间验证、发布 SBOM 与 SSoT 校验）；
本目录登记 tests-linux 的 CI 归属、关联流水线与开发约定，不再在叶子仓维护
独立的 `.github/`。

## 目录内容

```text
ci/suites/tests-linux/
└── README.md    # 本文件：归属、关联流水线与开发约定
```

## 关联的管理仓流水线

| 流水线 | 作业 | 与 tests-linux 的关系 |
|----------|------|---------------------------|
| `kernel-verify.yml` | `kernel-build` + `kernel-verify` | `kernel-verify` runs KUnit on UML (OS-TEST-001~012) and kselftest on QEMU (OS-TEST-013~022); TAP output parsed by `tools/tap/kunit_tap_diff.py` and `tools/tap/parse_tap.py` |
| `nightly.yml` | `nightly-test-suite` + `nightly-revert-or-budget` | seL4-style formal verification, 72h soak (`soak-runner.py`), chaos (`chaos-runner.py`); auto-revert via `auto-bisect.py`; 60-min CI budget check (OS-STD-TEST-011) |
| `mgmt-verify.yml` | `file-integrity` + `orchestrate-leaf-ci` | Verifies the `tests-linux/` submodule dir exists; aggregates this repo's CI status |
| `release.yml` | `build-and-sign` + `publish-release` | `syft tests-linux/` SBOM fragment |

## 开发约定

- 模块专属 CI 套件（脚本与夹具）落本目录，覆盖 TAP 解析器单测、夹具校验
  与 LTP/PCTS 执行器冒烟；跨模块判据落主仓 `ci/gates/` 与 `ci/checks/`。
- 流水线统一在主仓 `.github/workflows/`，单个作业保留薄壳（检出 →
  `ci/ci.sh <gate>` → 上传产物），不再在叶子仓新建 `workflows`。
- All test suites must emit TAP for machine parsing by the management CI tools.
- Every OS-STD-TEST-* rule change must add or update a corresponding test case.
- Test harness code: Python (PEP 8 / `ruff`), shell (`shellcheck`), C test code
  (tab-8, 80 cols).

## 许可

Dual-licensed under **AGPL v3 + Apache 2.0** (SPDX: `AGPL-3.0-or-later OR Apache-2.0`).
See the repository root [LICENSE](../../../LICENSE) and [NOTICE](../../../NOTICE).

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
