Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `ci/suites/cloudnative/` — cloudnative 子模块 CI 归属

> **cloudnative** 叶子子模块的 CI 资产归属说明，属于管理仓
> [agent-linux (AirymaxOS)](https://atomgit.com/openairymax/agentrt-linux) 的统一 CI 目录。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

---

## 定位

cloudnative 子模块的 CI 已全部集中到主仓 `ci/`：跨模块判据与门禁在
`ci/gates/`、`ci/checks/`、`ci/lib/`、`ci/baseline/` 与 `ci/tests/`，
模块专属编排与夹具落本目录。管理仓流水线负责治理完整性与编排
（`file-integrity`、叶子 CI 聚合、夜间验证、发布 SBOM 与 SSoT 校验）；
本目录登记 cloudnative 的 CI 归属、关联流水线与开发约定，不再在叶子仓维护
独立的 `.github/`。

## 目录内容

```text
ci/suites/cloudnative/
└── README.md    # 本文件：归属、关联流水线与开发约定
```

## 关联的管理仓流水线

| 流水线 | 作业 | 与 cloudnative 的关系 |
|----------|------|---------------------------|
| `mgmt-orchestrator.yml` | `file-integrity` + `orchestrate-leaf-ci` | Verifies the `cloudnative/` submodule dir exists; aggregates this repo's CI status |
| `release.yml` | `build-and-sign` + `publish-release` | `syft cloudnative/` SBOM; OCI image built, signed with cosign, pushed to `ghcr.io/spharx/airymaxos:<tag>` |
| `nightly.yml` | `nightly-test-suite` + `nightly-revert-or-budget` | Chaos injection (net partition) validates hyper-node interconnect resilience |
| `ssot-validate.yml` | `ssot-syntax-and-rules` + `ssot-cross-ref` | Validates rule IDs referenced in cloud-native documentation |

## 开发约定

- 模块专属 CI 套件（脚本与夹具）落本目录，覆盖 Go CRD/控制器单测与 e2e、
  Rust containerd shim 测试、OCI 镜像构建与检查；跨模块判据落主仓
  `ci/gates/` 与 `ci/checks/`。
- 流水线统一在主仓 `.github/workflows/`，单个作业保留薄壳（检出 →
  `ci/ci.sh <gate>` → 上传产物），不再在叶子仓新建 `workflows`。
- Release OCI images must be signed with cosign — the signing key is the CI secret
  `COSIGN_KEY` (passphrase `COSIGN_PASSWORD`); never log these.
- Kernel-adjacent helpers use the `airy_*` prefix; Go follows `gofmt`, Rust
  follows `cargo fmt`.

## 许可

Dual-licensed under **AGPL v3 + Apache 2.0** (SPDX: `AGPL-3.0-or-later OR Apache-2.0`).
See the repository root [LICENSE](../../../LICENSE) and [NOTICE](../../../NOTICE).

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
