Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.

# AirymaxOS 极境智能体操作系统

本仓库是 AirymaxOS 的管理仓库，也是 [airymaxhub](https://atomgit.com/openairymax/airymaxhub) 下的五个管理仓库之一。

**语言：** [English](README.md) | 简体中文

[![AtomGit](https://atomgit.com/openairymax/agent-linux/star/badge.svg)](https://atomgit.com/openairymax/agent-linux)
[![GitHub](https://img.shields.io/github/stars/openairymax/agent-linux?style=flat&logo=github)](https://github.com/openairymax/agent-linux)
[![Version](https://img.shields.io/github/v/release/openairymax/agent-linux)](https://github.com/openairymax/agent-linux/releases)
[![Linux](https://img.shields.io/badge/Linux-6.6-FCC624?logo=linux&logoColor=black)](https://www.kernel.org)
[![GHCR](https://img.shields.io/badge/GHCR-airymaxos--iso-2496ED)](https://github.com/openairymax/agent-linux/pkgs/container/airymaxos-iso)
[![CI](https://github.com/openairymax/agent-linux/actions/workflows/kernel-verify.yml/badge.svg)](https://github.com/openairymax/agent-linux/actions/workflows/kernel-verify.yml)

---

## 概述

AirymaxOS 极境智能体操作系统，**ALK**（Airymax Linux Kernel）是基于Linux 6.6 进行微内化改造的kernel：  

- **微内核化**：Airymax 进行 seL4 形式的改造，主线文件保持跟进上游。
- **原生架构**：x86_64、aarch64、riscv64、loongarch64。
- **对齐欧拉**：基底使用 openEuler 24.03 LTS；使用 UKUI 桌面。

配套的智能体运行时是 [agentrt](https://atomgit.com/openairymax/agentrt)。

## 快速开始

用 SSH 克隆并拉取全部九个子模块（AtomGit 是主托管平台）：

```bash
git clone git@atomgit.com:openairymax/agent-linux.git
cd agent-linux
git submodule update --init --recursive
```

分支：本仓库 `main`；kernel 子模块 `ALK-6.6-dev`；`system` 与 `distro` 子模块 `main`；其余六个子模块 `dev/hubs-01`。

## 安装 AirymaxOS（ISO）

桌面 ISO 约 3.4 GB（x86_64 支持 BIOS / UEFI，aarch64 为 UEFI）以 OCI 制品发布在
[GHCR x86_64](https://github.com/openairymax/agent-linux/pkgs/container/airymaxos-iso) 与
[GHCR aarch64](https://github.com/openairymax/agent-linux/pkgs/container/airymaxos-iso-aarch64)；
`airy-flash` 按 tag 拉取并校验摘要。`airy-flash-0.0.5.pyz` 与通道清单请从
GitHub 发行页下载；AtomGit 与 Gitee 发行页只挂源码归档。

```bash
# 1. 下载发行页工具（单文件，仅依赖 Python 标准库；fetch 取件还需 PATH 中有 oras）
curl -fsSLO https://github.com/openairymax/agent-linux/releases/download/v0.0.5/airy-flash-0.0.5.pyz

# 2. 按 tag 拉取 ISO（分块、可续传、摘要校验）
python3 airy-flash-0.0.5.pyz fetch \
  --ref ghcr.io/openairymax/airymaxos-iso:v0.0.5 \
  --out releases/v0.0.5

# 3. 读取本架构的发行镜像摘要
SHA=$(curl -fsSL \
  https://github.com/openairymax/agent-linux/releases/download/v0.0.5/channel.json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["iso"]["sha256"])')

# 4. 预检：显示目标设备，拒绝只读/已挂载/系统盘整盘等危险情况
sudo python3 airy-flash-0.0.5.pyz plan \
  --image releases/v0.0.5/airymaxos-0.0.5-x86_64.iso \
  --device /dev/sdb --sha256 "$SHA"

# 5. 烧录 + 回读校验（需 root；只接受整盘节点，不接受分区）
sudo python3 airy-flash-0.0.5.pyz write \
  --image releases/v0.0.5/airymaxos-0.0.5-x86_64.iso \
  --device /dev/sdb --sha256 "$SHA" --yes
```

aarch64 将仓库、镜像名与清单换成
`ghcr.io/openairymax/airymaxos-iso-aarch64:v0.0.5`、
`airymaxos-0.0.5-aarch64.iso` 与 `channel-aarch64.json`。

v0.0.5 发行页附件中的 `airy-flash-0.0.5.pyz` 不写 `.iso.sha256` 侧车，
因此必须像上面这样显式传 `--sha256`；当前 `main` 构建的版本会在
`fetch` 结束时自动写入侧车，届时可省略 `--sha256`。AtomGit 与 Gitee 发行页
不附 `channel.json`；若 GitHub 发行页的下载不可达，可从所取 tag 的 OCI 清单
注解读出同一摘要：

```bash
SHA=$(oras manifest fetch ghcr.io/openairymax/airymaxos-iso:v0.0.5 \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["annotations"]["org.openairymax.iso.sha256"])')
```

同一附件也早于分区节点拒绝逻辑：请自行确认目标是整盘（`/dev/sdb`、
`/dev/nvme0n1`，而不是 `/dev/sdb1` 或 `/dev/nvme0n1p1`）；当前 `main`
构建的版本会在预检阶段拒绝分区节点。

也可以直接用 `dd` 或 Rufus 的 DD 模式写入，但 `write` 会在写入后回读校验整段 ISO。
之后：

1. 关机，开机从 U 盘启动（`F12` / `F11` / `Esc`）；安装器按 kickstart
   无人值守执行，会清空所选内置盘，完成后自动重启。
2. 安装后检查：`uname -r` 以 `-alk` 结尾；
   `journalctl -b | grep AIRYMAX-DESKTOP-READY` 能看到桌面就绪。

故障排查与登录策略见 [tools/flash/README.md](tools/flash/README.md)。

## 仓库结构

```text
agent-linux/             # 管理仓（本仓库）
├── kernel/              # ALK 6.6
├── security/            # 安全态
├── memory/              # 内存管理
├── cognition/           # 认知层
├── services/            # 服务态
├── system/              # 系统层
├── cloudnative/         # 云原生
├── distro/              # 发行版组装层
├── tests-linux/         # 测试
└── tools/flash/    # ISO 烧录与校验工具
```

## 叶子仓库

九个叶子仓库聚合在本仓库中，各自独立构建与发布：

| 模块 | 仓库 |
|------|------|
| kernel | [openairymax/kernel](https://github.com/openairymax/kernel) |
| memory | [openairymax/memory](https://github.com/openairymax/memory) |
| security | [openairymax/security](https://github.com/openairymax/security) |
| cognition | [openairymax/cognition](https://github.com/openairymax/cognition) |
| services | [openairymax/services](https://github.com/openairymax/services) |
| system | [openairymax/system](https://github.com/openairymax/system) |
| cloudnative | [openairymax/cloudnative](https://github.com/openairymax/cloudnative) |
| tests-linux | [openairymax/tests-linux](https://github.com/openairymax/tests-linux) |
| distro | [openairymax/distro](https://github.com/openairymax/distro) |

## 架构

```text
┌──────────────────────────────────────────────────────────────────────────┐
│                                AirymaxRT                                 │
│                            智能体编排与运行时层                            │
├──────────────────────────────────────────────────────────────────────────┤
│                     POSIX-ABI  兼容层 + airymicro API                     │
├──────────────────────────────────────────────────────────────────────────┤
│  ┌───────────┐ ┌───────────┐ ┌───────────┐ ┌───────────┐ ┌───────────┐   │
│  │ security  │ │  memory   │ │ services  │ │ cognition │ │  system   │   │
│  │   (LSM)   │ │ (CXL/PM)  │ │ (daemons) │ │   (LLM)   │ │   (pkg)   │   │
│  └───────────┘ └───────────┘ └───────────┘ └───────────┘ └───────────┘   │
├──────────────────────────────────────────────────────────────────────────┤
│         ┌──────────────────────────────────────────────────────┐         │
│         │  ALK（Airymax Linux Kernel，基于 Linux 6.6 ）         │         │
│         │  airy_defconfig: x86_64 / arm64 / riscv / loongarch  │         │
│         └──────────────────────────────────────────────────────┘         │
└──────────────────────────────────────────────────────────────────────────┘
```

Airy 内核模块安装在 ISO 镜像的 `/lib/modules/$(uname -r)/` 下，开机时加载；
用户态工具通过 `airymicro` API 调用微内核服务。

## 持续集成

所有提交均需通过 GitHub Actions 门禁校验（构建、静态分析与测试），
最新状态见 [Actions 页面](https://github.com/openairymax/agent-linux/actions)。

## 参与贡献

- 分支：`main` 为稳定集成分支；功能分支用 `feature/<name>`、`fix/<name>` 或 `refactor/<name>`。
- 提交信息：小写子系统前缀（`kernel:`、`mgmt:`、`ci:`），祈使句，不用 emoji，结尾不加句号。
- 代码风格：遵循各叶子仓库惯例；提交前用 `make -n build` 检查构建完整性。
- 签名（DCO）：所有提交必须附带 `Signed-off-by: Your Name <email@example.com>`。
- SSoT：架构、安全与发布相关的变更必须可追溯至 `ssot-registry.yaml`。

详见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

本仓库及其子模块（`kernel/` 除外）为双许可，可任选其一：
[AGPL-3.0-or-later](LICENSE) 或 [Apache-2.0](LICENSE)。
`kernel/` 子树为 [GPL-2.0-only](kernel/COPYING)，与上游 Linux 内核保持兼容。
