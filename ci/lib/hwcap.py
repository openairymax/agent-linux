#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# hwcap.py — 五类硬件能力判定与按能力选机（V-10 / HW-01、HW-02）
#
# 目标机是任意在册实机（x86_64/ARM64/RISC-V 的笔记本、台式机等），判定不
# 按机型名、机号或品牌白名单。机型名只能说明厂商怎么命名，说明不了这台
# 机器上有没有可用的无线网卡、声卡、键盘与背光。本模块只读 sysfs/procfs
# 的能力节点，五类各给一个结论：
#
#   display    KMS 驱动 + 已连接连接器 + 可枚举模式 + 非空 EDID
#   wireless   注册了 ieee80211 PHY 且有挂在其下的网络接口
#   audio      有 sound card 且至少一个 PCM 节点
#   input      有输入设备且至少一个是键盘（capabilities/key 含 KEY_A）
#   backlight  屏幕背光节点 max_brightness 为正、brightness 可读；键盘背光只作
#              附属计数，不能顶替屏幕背光——两者的用户可观测面不同（亮度键
#              调的是屏幕，键盘灯亮不代表能调屏幕），用键盘灯报 pass 会把
#              「无屏幕背光」这件事藏起来
#
# 每类结论只有三种：pass、n/a、fail。n/a 必须带 note，说明是「本机无此
# 硬件」还是「硬件在但缺内核能力」；后者要写明顺延版本。fail 表示硬件
# 在位但判据不成立。任何一类都不允许静默跳过——缺证据也要落一行。
#
# 选机只看这五个结论：--require 列出的类必须全部 pass，任一 n/a 或 fail
# 即拒绝。判定链里没有 DMI、机型名或品牌白名单，换机器不改代码。
#
#   hwcap.py [--root DIR] [--class LIST] [--require LIST] [--json]
#
# 退出码：0 无 fail 且选机通过；1 有 fail 或选机拒绝；5 参数不满足。
# ===========================================================================

import argparse
import json
import os
import sys
from pathlib import Path

EINVAL = 5
CLASSES = ("display", "wireless", "audio", "input", "backlight")
KEY_A = 30


class Parser(argparse.ArgumentParser):
    """参数错误统一退 5，与各门禁的 EINVAL 约定一致。"""

    def error(self, message):
        sys.stderr.write("参数错误: %s\n" % message)
        raise SystemExit(EINVAL)


def read(path):
    """读一个 sysfs/procfs 文本节点；不可读按空串处理，由判据决定含义。"""
    try:
        return Path(path).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""


def nodes(base, pattern):
    try:
        return sorted(Path(base).glob(pattern))
    except OSError:
        return []


def drv_name(card):
    """取 DRM 卡绑定的驱动名；无绑定返回空串。"""
    try:
        link = os.path.realpath(str(Path(card) / "device" / "driver"))
        return Path(link).name
    except OSError:
        return ""


def gpu_bus(root):
    """PCI 基类 0x03 表示显示设备，用于区分「无显示硬件」与「未绑定驱动」。"""
    return any(read(dev / "class").startswith("0x03")
               for dev in nodes(root / "sys/bus/pci/devices", "*"))


def drm_nodes(root):
    """卡节点与连接器节点；Writeback 不是可扫描输出，卡节点名不含短横。"""
    drm = root / "sys/class/drm"
    cards = [p for p in nodes(drm, "card[0-9]*") if "-" not in p.name]
    conns = [p for p in nodes(drm, "card*-*") if "Writeback" not in p.name]
    return cards, conns


def no_display(root, cards):
    """无 card 节点不足以判「本机无显示硬件」：驱动未绑定时同样缺卡节点。

    只有 PCI 显示类设备与 fb0 都不存在，才说明硬件不在位；否则结论必须
    落在 fail，让「硬件在但缺能力」与「没有这类硬件」分得开。
    """
    if cards:
        return False
    return not gpu_bus(root) and not (root / "sys/class/graphics/fb0").exists()


def kms_drivers(cards):
    """已绑定的 KMS 驱动名；simpledrm 只搬帧缓冲，不提供 KMS 能力。"""
    return sorted(d for d in {drv_name(c) for c in cards}
                  if d and d != "simple-framebuffer")


def tied_outputs(conns):
    """status 为 connected 的连接器。"""
    return [c for c in conns if read(c / "status") == "connected"]


def _screen_ready(tied, driver):
    """已连接输出里找到一个同时具备模式与 EDID 的即通过。"""
    both = [c for c in tied if read(c / "modes") and read(c / "edid")]
    if both:
        return ("pass", "driver=%s,connector=%s,edid=1" % (driver, both[0].name), "")
    return None


def screen_state(conns, driver):
    """连通性之上的证据链：pass 需要连接器、模式与 EDID 同时成立。"""
    tied = tied_outputs(conns)
    if not tied:
        return ("fail", "no-output", "无已连接输出")
    ok = _screen_ready(tied, driver)
    if ok:
        return ok
    if not any(read(c / "modes") for c in tied):
        return ("fail", "no-mode", "已连接输出无可枚举模式")
    return ("fail", "no-edid", "已连接输出 EDID 为空")


def class_display(root):
    """显示类按「硬件在位 → 连接器 → KMS 绑定 → 输出证据」四段判定。"""
    cards, conns = drm_nodes(root)
    if no_display(root, cards):
        return ("n/a", "no-display-hardware", "本机无显示硬件")
    if not conns:
        return ("fail", "no-connector", "有显示设备但无连接器节点")
    kms = kms_drivers(cards)
    if not kms:
        return ("fail", "no-kms", "仅 simpledrm 或未绑定 KMS 驱动")
    return screen_state(conns, kms[0])


def _has_phy(node):
    return (node / "phy80211").exists() or (node / "wireless").exists()


def class_wireless(root):
    phys = nodes(root / "sys/class/ieee80211", "phy*")
    if not phys:
        return ("n/a", "no-ieee80211", "本机无无线硬件")
    nets = list(map(lambda p: p.name, filter(
        _has_phy, nodes(root / "sys/class/net", "*"))))
    if nets:
        return ("pass", "phy=%d,net=%s" % (len(phys), nets[0]), "")
    return ("fail", "phy-without-netdev", "无线 PHY 已注册但无网络接口")


def class_audio(root):
    cards = nodes(root / "sys/class/sound", "card[0-9]*")
    if not cards:
        return ("n/a", "no-sound-card", "本机无音频硬件")
    for card in cards:
        pcm = nodes(card, "pcm*")
        if pcm:
            return ("pass", "card=%s,pcm=%d" % (card.name, len(pcm)), "")
    return ("fail", "card-without-pcm", "声卡无 PCM 节点")


def key_set(text, bit):
    """按内核 %*pb 的打印顺序取位：最后一个 64 位字是最低位。"""
    words = text.split()
    idx = len(words) - 1 - bit // 64
    if idx < 0:
        return False
    try:
        word = int(words[idx], 16)
    except ValueError:
        return False
    return bool(word >> (bit % 64) & 1)


def class_input(root):
    devs = nodes(root / "sys/class/input", "input[0-9]*")
    if not devs:
        return ("n/a", "no-input-device", "本机无输入设备")
    keys = [d for d in devs if key_set(read(d / "capabilities/key"), KEY_A)]
    if keys:
        return ("pass", "devices=%d,keyboards=%d" % (len(devs), len(keys)), "")
    return ("fail", "input-without-keyboard", "有输入设备但无键盘")


def usable(node):
    mx = read(node / "max_brightness")
    return mx.isdigit() and int(mx) > 0 and (node / "brightness").exists()


def class_backlight(root):
    """屏幕背光决定结论，键盘背光只计数。

    屏幕背光节点由显示驱动导出：KMS 未绑定时该类节点整体不存在，此前若把
    键盘背光当成通过条件，「只有键盘灯、亮度键无效」的机器会被判 pass，
    与 I-25「无背光必须如实报 degraded」相反。屏幕节点在但不可读写仍判
    fail——硬件在位而判据不成立，与「本机根本无屏幕背光」分开。
    """
    scr = nodes(root / "sys/class/backlight", "*")
    kbd = nodes(root / "sys/class/leds", "*kbd_backlight*")
    if not scr:
        if kbd:
            return ("n/a", "no-screen-backlight",
                    "无屏幕背光节点（显示驱动未绑定 KMS），仅键盘背光可用")
        return ("n/a", "no-backlight", "本机无背光设备")
    good = list(map(lambda p: p.name, filter(usable, scr)))
    if good:
        return ("pass", "node=%s,kbd=%d" % (good[0], len(kbd)), "")
    return ("fail", "backlight-unusable", "屏幕背光节点不可读写")


CLASS_FN = {
    "display": class_display,
    "wireless": class_wireless,
    "audio": class_audio,
    "input": class_input,
    "backlight": class_backlight,
}


def pick(text):
    """解析能力类列表；空串表示「未指定」，由调用方决定缺省语义。"""
    if not text:
        return []
    want = _names(text)
    _reject(want)
    return [c for c in CLASSES if c in want]


def _names(text):
    """逗号分隔的能力类名，去掉空白与空项。"""
    return [p.strip() for p in text.split(",") if p.strip()]


def _reject(names):
    """未知能力类直接按用法错误退出，不静默丢弃。"""
    bad = [p for p in names if p not in CLASSES]
    if bad:
        sys.stderr.write("参数错误: 未知能力类: %s\n" % ",".join(bad))
        raise SystemExit(EINVAL)


def evaluate(root, only):
    return [(cid,) + CLASS_FN[cid](root) for cid in only]


def as_json(rows, summary, need, accept, missing):
    """JSON 形态：判定行、汇总与选机结论一次交齐。"""
    return json.dumps({
        "classes": [{"id": r[0], "verdict": r[1],
                     "evidence": r[2], "note": r[3]} for r in rows],
        "summary": summary,
        "select": {"require": need, "accept": accept, "missing": missing},
    }, ensure_ascii=False)


def _class_line(cid, verdict, evidence, note):
    label = "N/A" if verdict == "n/a" else verdict.upper()
    line = "CLASS %s %s %s" % (cid, label, evidence)
    if note:
        line += " note=%s" % note
    return line


def _select_line(accept, missing):
    if accept:
        return "SELECT machine accept"
    return "SELECT machine reject missing=" + ",".join(missing)


def as_text(rows, summary, need, accept, missing):
    """行式形态：每类一行，末尾两行为汇总与选机结论。"""
    for cid, verdict, evidence, note in rows:
        print(_class_line(cid, verdict, evidence, note))
    print("HW-MATRIX pass=%d na=%d fail=%d"
          % (summary["pass"], summary["n/a"], summary["fail"]))
    if need:
        print(_select_line(accept, missing))


def _tally(rows):
    """按结论计数；汇总行与退出判定共用这一份计数。"""
    summary = {"pass": 0, "n/a": 0, "fail": 0}
    for row in rows:
        summary[row[1]] += 1
    return summary


def _missing(rows, need):
    """选机所需能力里未通过的全部类名。"""
    return [r[0] for r in rows if r[0] in need and r[1] != "pass"]


def emit(rows, need, as_json_mode):
    """输出两类形态之一并给出退出码；墙钟与判定无关，只由 fail 与选机决定。"""
    summary = _tally(rows)
    missing = _missing(rows, need)
    accept = not missing
    if as_json_mode:
        print(as_json(rows, summary, need, accept, missing))
    else:
        as_text(rows, summary, need, accept, missing)
    ok = summary["fail"] == 0 and accept
    return 0 if ok else 1


def main(argv):
    ap = Parser(prog="hwcap.py")
    ap.add_argument("--root", default="/")
    ap.add_argument("--class", dest="only", default="")
    ap.add_argument("--require", default="")
    ap.add_argument("--json", action="store_true")
    ns = ap.parse_args(argv)
    root = Path(ns.root)
    if not root.is_dir():
        sys.stderr.write("参数错误: --root 目录不存在: %s\n" % ns.root)
        return EINVAL
    rows = evaluate(root, pick(ns.only) or list(CLASSES))
    return emit(rows, pick(ns.require), ns.json)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
