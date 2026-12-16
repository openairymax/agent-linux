Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `ci/suites/services/` — services 子模块 CI 归属

> **services** 叶子子模块的 CI 资产归属说明，属于管理仓
> [agent-linux (AirymaxOS)](https://atomgit.com/openairymax/agent-linux) 的统一 CI 目录。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

---

## 定位

services 子模块的 CI 已全部集中到主仓 `ci/`：跨模块判据与门禁在
`ci/gates/`、`ci/checks/`、`ci/lib/`、`ci/baseline/` 与 `ci/tests/`，
模块专属编排与夹具落本目录。管理仓流水线负责治理完整性与编排
（`file-integrity`、叶子 CI 聚合、夜间验证、发布 SBOM 与 SSoT 校验）；
本目录登记 services 的 CI 归属、关联流水线与开发约定，不再在叶子仓维护
独立的 `.github/`。

## 目录内容

```text
ci/suites/services/
└── README.md    # 本文件：归属、关联流水线与开发约定
```

## 关联的管理仓流水线

| 流水线 | 作业 | 与 services 的关系 |
|----------|------|------------------------|
| `mgmt-verify.yml` | `file-integrity` + `orchestrate-leaf-ci` | Verifies the `services/` submodule dir exists; aggregates this repo's CI status into the management gate |
| `nightly.yml` | `nightly-test-suite` + `nightly-revert-or-budget` | 72h soak and chaos suites exercise the 12 daemons and io_uring IPC paths |
| `release.yml` | `ten-gates` + `build-and-sign` + `publish-release` | `ten-gates` reruns the ten quality gates on the release tag before any build; `syft services/` generates the SPDX SBOM fragment for this repo |
| `ssot-verify.yml` | `ssot-syntax-and-rules` + `doc-links` | Validates rule IDs referenced in services documentation |

## 开发约定

- 模块专属 CI 套件（脚本与夹具）落本目录，覆盖守护进程单测、`shellcheck`
  与 systemd 单元静态检查；跨模块判据落主仓 `ci/gates/` 与 `ci/checks/`。
- 流水线统一在主仓 `.github/workflows/`，单个作业保留薄壳（检出 →
  `ci/ci.sh <gate>` → 上传产物），不再在叶子仓新建 `workflows`。
- Daemon↔kernel IPC uses io_uring with ABI magic `0x41524531` (`'ARE1'`).
- Daemon functions use the `airy_*` prefix (not legacy `airymaxos_*`).
- Reference authority: `docs/docs-linux/70-build-system/03-ci-cd-pipeline.md`.

## 许可

Dual-licensed under **AGPL v3 + Apache 2.0** (SPDX: `AGPL-3.0-or-later OR Apache-2.0`).
See the repository root [LICENSE](../../../LICENSE) and [NOTICE](../../../NOTICE).

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
