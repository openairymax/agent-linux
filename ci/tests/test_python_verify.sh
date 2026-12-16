#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_python_verify.sh — python-verify 门禁回归夹具
#
# 钉住的判据：
#   正向：预置仓库外假 venv 后不再建环境；abi 装 1 份依赖并跑 pytest 与
#         漂移检查；dsl 复用 codegen 的依赖清单；oschk 收齐 18 个工具目录、
#         2 份依赖清单、system/tests 与 tools/tests 并跑统一入口。
#   负向：用法错退 5；虚拟环境落源码树/相对路径、缺依赖清单、pip/pytest/
#         漂移检查失败、缺工具目录均退 1 并给出定位串。
#
# 用法: bash ci/tests/test_python_verify.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
STUB="${tmp}/stub"
VENV="${tmp}/venv"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${STUB}" "${VENV}/bin"
cp "${ROOT}/ci/gates/python-verify.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
cp "${ROOT}/ci/lib/pyenv.sh" "${FX}/ci/lib/"

cat >"${STUB}/python3" <<'EOF'
#!/usr/bin/env bash
printf 'py %s\n' "$*" >>"${STUB_LOG}"
if [ "${1:-}" = "-m" ]; then
    case "${2:-}" in
        pip)
            [ "${3:-}" != "--version" ] || exit 0
            [ "${PIP_FAIL:-0}" = "0" ] || exit 1
            exit 0
            ;;
        pytest)
            [ "${PYTEST_FAIL:-0}" = "0" ] || exit 1
            exit 0
            ;;
        venv)
            printf 'venv-should-not-run\n' >>"${STUB_LOG}"
            exit 1
            ;;
    esac
fi
exec /usr/bin/python3 "$@"
EOF
chmod +x "${STUB}/python3"
cp "${STUB}/python3" "${VENV}/bin/python"

mkdir -p "${FX}/tools/abi-check/tests"
cat >"${FX}/tools/abi-check/abi_check.py" <<'EOF'
import os
import sys

if os.environ.get("ABICHECK_FAIL") == "1":
    sys.stderr.write("ABI drift detected\n")
    sys.exit(1)
print("abi check ok")
EOF

OS_TOOLS=(os-chk governance codegen abi-check dsl sc-tri-compile qemu-farm
          checkpatch defconfig-matrix ci-matrix btf-integration kbuild-version
          release-engineering nightly repo-scaffold rollback flash osaccrt)
for tool in "${OS_TOOLS[@]}"; do
    mkdir -p "${FX}/tools/${tool}"
done
mkdir -p "${FX}/tools/codegen/tests" "${FX}/tools/dsl/tests" \
    "${FX}/system/tests" "${FX}/tools/tests"
printf 'pytest\n' >"${FX}/tools/abi-check/requirements-dev.txt"
printf 'pytest\n' >"${FX}/tools/codegen/requirements-dev.txt"
cat >"${FX}/tools/dsl/dsl_compile.py" <<'EOF'
print("dsl compile ok")
EOF
cat >"${FX}/tools/os-chk/os_chk.py" <<'EOF'
import os
import sys

if os.environ.get("OSCHK_FAIL") == "1":
    sys.stderr.write("OS-CHK failed\n")
    sys.exit(1)
print("os-chk ok")
EOF

export STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"
export AIRYMAX_VENV="${VENV}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/python-verify.sh "$@" ) 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"
    if [ "${got}" -ne "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# 正向：abi 全链路
: >"${LOG}"
out="$(run --kind abi)"; rc=$?
check "abi 正向退 0" 0 "${rc}" "${out}" "通过：syscall ABI 漂移（OS-IRON-001）"
grep -qF 'py -m pip install -q -r tools/abi-check/requirements-dev.txt' "${LOG}" &&
    ok "abi 安装声明依赖" || bad "abi pip 参数不符"
grep -qF 'py -m pytest tools/abi-check/tests/ -q' "${LOG}" &&
    ok "abi 跑指定用例目录" || bad "abi pytest 参数不符"
grep -qF 'py tools/abi-check/abi_check.py --check' "${LOG}" &&
    ok "abi 跑漂移检查" || bad "abi 未跑漂移检查"
grep -qF 'venv-should-not-run' "${LOG}" &&
    bad "已有 venv 不应重建" || ok "跳过虚拟环境创建"

# 正向：dsl 复用 codegen 依赖清单
: >"${LOG}"
out="$(run --kind dsl)"; rc=$?
check "dsl 正向退 0" 0 "${rc}" "${out}" "通过：策略 DSL 产物漂移（IRON-9）"
grep -qF 'py -m pip install -q -r tools/codegen/requirements-dev.txt' "${LOG}" &&
    ok "dsl 复用 codegen 依赖" || bad "dsl 依赖清单不符"
grep -qF 'py tools/dsl/dsl_compile.py --check' "${LOG}" &&
    ok "dsl 跑漂移检查" || bad "dsl 未跑漂移检查"

# 正向：oschk 收齐全部工具目录与 system/tools 用例
: >"${LOG}"
out="$(run --kind oschk)"; rc=$?
check "oschk 正向退 0" 0 "${rc}" "${out}" "通过：OS-CHK 统一门禁"
case "${out}" in
*"已安装 2 份依赖清单"*) ok "oschk 装 2 份依赖清单" ;;
*) bad "oschk 依赖清单计数不符" ;;
esac
grep -qF 'py -m pip install -q -r tools/codegen/requirements-dev.txt' "${LOG}" &&
    ok "oschk 含 codegen 依赖" || bad "oschk 缺 codegen 依赖"
grep -qF 'py -m pip install -q -r tools/abi-check/requirements-dev.txt' "${LOG}" &&
    ok "oschk 含 abi-check 依赖" || bad "oschk 缺 abi-check 依赖"
pyline="$(grep '^py -m pytest' "${LOG}" || true)"
for dir in tools/codegen/tests/ tools/abi-check/tests/ \
           system/tests/ tools/tests/; do
    case "${pyline}" in
    *"${dir}"*) ok "oschk pytest 含 ${dir}" ;;
    *) bad "oschk pytest 缺 ${dir}" ;;
    esac
done
grep -qF 'py tools/os-chk/os_chk.py --check' "${LOG}" &&
    ok "oschk 跑统一入口" || bad "oschk 未跑统一入口"

# 负向：用法与参数
out="$(run)"; rc=$?
check "缺 --kind 退 5" 5 "${rc}" "${out}" "用法:"
out="$(run --kind bogus)"; rc=$?
check "非法 kind 退 5" 5 "${rc}" "${out}" "--kind 只接受 abi|codegen|dsl|farm|oschk"
out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数: --bogus"
out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：虚拟环境守卫
out="$(AIRYMAX_VENV="${FX}/venv" run --kind abi)"; rc=$?
check "venv 落源码树判负" 1 "${rc}" "${out}" "拒绝在源码树内创建虚拟环境"
out="$(AIRYMAX_VENV="relvenv" run --kind abi)"; rc=$?
check "venv 相对路径判负" 1 "${rc}" "${out}" "虚拟环境路径必须是绝对路径"

# 负向：依赖清单缺失与安装失败
mv "${FX}/tools/abi-check/requirements-dev.txt" \
    "${FX}/tools/abi-check/requirements-dev.txt.bak"
out="$(run --kind abi)"; rc=$?
check "缺依赖清单判负" 1 "${rc}" "${out}" "缺少依赖清单: tools/abi-check/requirements-dev.txt"
mv "${FX}/tools/abi-check/requirements-dev.txt.bak" \
    "${FX}/tools/abi-check/requirements-dev.txt"
out="$(PIP_FAIL=1 run --kind abi)"; rc=$?
check "pip 失败判负" 1 "${rc}" "${out}" "依赖安装失败: tools/abi-check/requirements-dev.txt"

# 负向：pytest 与漂移检查失败
out="$(PYTEST_FAIL=1 run --kind abi)"; rc=$?
check "pytest 失败判负" 1 "${rc}" "${out}" "pytest 失败（abi）"
out="$(ABICHECK_FAIL=1 run --kind abi)"; rc=$?
check "漂移检查失败判负" 1 "${rc}" "${out}" "syscall ABI 漂移"

# 负向：oschk 缺工具目录
mv "${FX}/tools/rollback" "${FX}/tools/rollback.bak"
out="$(run --kind oschk)"; rc=$?
check "缺工具目录判负" 1 "${rc}" "${out}" "工具目录缺失: tools/rollback"
mv "${FX}/tools/rollback.bak" "${FX}/tools/rollback"

if [ "${fails}" -ne 0 ]; then
    printf 'test_python_verify: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_python_verify: 全部通过\n'
