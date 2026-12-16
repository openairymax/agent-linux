Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# `ci/suites/` — 子模块 CI 集中区

> 除 `kernel` 外，AirymaxOS 各子模块的 CI 资产全部集中在管理仓 `ci/`
> 的 `suites/` 下。本目录承载模块专属的编排脚本、夹具与基线数据；
> 跨模块判据、检查器、共享库与取证工具留在 `ci/` 上层（`gates/`、
> `checks/`、`lib/`、`tools/`、`baseline/`、`tests/`）。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

---

## 1. 归属与布局

```text
ci/suites/
├── README.md                 # 本文件：集中区总览与映射表
├── distro/                   # distro 子模块完整 CI 套件
│   ├── README.md             # 冒烟矩阵与验收 ISO 说明
│   ├── run-image-ci.sh       # 镜像主门禁（构建 → ISO → 装机验收）
│   ├── run-lint.sh           # 静态门禁入口
│   ├── run-smoke.sh          # 会话内冒烟矩阵（T1–T31）
│   ├── run-field.sh          # 现场诊断取证驱动
│   ├── rt-accept.sh          # 实时性验收门禁
│   ├── fw-preflight.sh       # 固件扁平入口预演
│   ├── par_tests.py          # 工具回归并行执行器
│   ├── baseline/             # err-budget、session-baseline.txt
│   ├── fixtures/             # 验收 ISO 夹具与服务单元
│   └── kickstart/            # acceptance.part 验收片段
├── memory/README.md          # 以下六个模块当前仅有归属说明
├── security/README.md
├── cognition/README.md
├── services/README.md
├── cloudnative/README.md
└── tests-linux/README.md
```

`kernel` 子模块不在此列：内核树自管 CI，由主仓 `ci/gates/kernel-*.sh`
调用，不迁入本目录。`system` 当前没有模块专属 CI 资产，由主仓门禁
（如 `system-inventory.sh`）直接覆盖。

## 2. 模块映射表

| 子模块 | 集中区 | 现有资产 | 入口 / 说明 |
|--------|--------|----------|-------------|
| `distro` | `suites/distro/` | 完整套件（脚本、基线、夹具、命名空间片段） | `run-image-ci.sh`、`run-lint.sh`；由 `ci/gates/{assemble,distro-lint,rt-accept,fw-preflight,build-provenance}.sh` 消费 |
| `memory` | `suites/memory/` | 归属说明 | 关联 `mgmt-verify.yml`、`sc-verify.yml`、`nightly.yml`、`release.yml` |
| `security` | `suites/security/` | 归属说明 | 关联 `mgmt-verify.yml`、`sc-verify.yml`、`nightly.yml`、`release.yml` |
| `cognition` | `suites/cognition/` | 归属说明 | 关联 `mgmt-orchestrator.yml`、`sc-dual-ci.yml`、`nightly.yml`、`release.yml` |
| `services` | `suites/services/` | 归属说明 | 关联 `mgmt-verify.yml`、`nightly.yml`、`release.yml`、`ssot-verify.yml` |
| `cloudnative` | `suites/cloudnative/` | 归属说明 | 关联 `mgmt-orchestrator.yml`、`release.yml`、`nightly.yml`、`ssot-validate.yml` |
| `tests-linux` | `suites/tests-linux/` | 归属说明 | 关联 `kernel-verify.yml`、`nightly.yml`、`mgmt-verify.yml`、`release.yml` |
| `system` | 无 | 无 | 由主仓门禁直接覆盖 |
| `kernel` | 不迁入 | 内核树自管 | 由主仓 `ci/gates/kernel-*.sh` 调用 |

## 3. 编写约定

- 路径解析：套件脚本以 `SUITE_DIR`（当前目录）、`CI_ROOT`（`ci/`）、
  `REPO_ROOT`（仓库根）、`DISTRO_ROOT`（`${REPO_ROOT}/distro`）自定位，
  不写死仓库绝对路径，也不假设 `ci/` 嵌在子模块内。
- 共享实现：套件使用主仓 `ci/lib/`、`ci/tools/` 时只经 `CI_ROOT` 引用；
  子模块产品脚本与配方经 `DISTRO_ROOT` 引用。
- 流水线：所有 workflow 位于主仓 `.github/workflows/`，作业保持薄壳
  （检出 → `ci/ci.sh <gate>` → 上传产物）；子模块仓不再新建 `.github/`。
- 新增子模块 CI：先在 `suites/<模块>/` 建目录与 `README.md` 登记归属，
  再落脚本与夹具；新判据同时按 `ci/README.md` §5 落 `gates/` 与 `tests/`。

## 4. 许可

双许可 **AGPL v3 + Apache 2.0**（SPDX：`AGPL-3.0-or-later OR Apache-2.0`）。
详见仓库根目录的 [LICENSE](../../LICENSE) 与 [NOTICE](../../NOTICE)。

Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
