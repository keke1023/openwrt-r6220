#!/bin/bash
# DIY-P2: 在 make defconfig 之后、make 之前运行（当前位于 openwrt 源码根目录）
# 作用：修改固件默认行为（管理地址、主机名、时区等）。

# ---------------------------------------------------------------------------
# K2P 同名 config 的分支分叉（与 diy-part1.sh 完全相同的判定，见该文件说明）：
#   config-18.06/k2p.config → IS_K2P_1806=1（闭源 mt7615d + luci-app-mtwifi）
#   config/k2p.config       → IS_K2P_2305=1（开源 mt7615e + fw4 + iptables-legacy）
# build.yml 的 DIY-P2 / diy-strip / 校验步骤都注入了 SOURCE_BRANCH；
# 本地手工跑本脚本时务必 `SOURCE_BRANCH=openwrt-23.05 TARGET_CONFIG=k2p.config bash …`。
# ---------------------------------------------------------------------------
SRC_BRANCH="${SOURCE_BRANCH:-openwrt-23.05}"
IS_K2P_1806=0
IS_K2P_2305=0
case "${TARGET_CONFIG:-}" in
  k2p.config)
    case "$SRC_BRANCH" in
      openwrt-18.06*|18.06-k*) IS_K2P_1806=1 ;;
      *)                       IS_K2P_2305=1 ;;
    esac
    ;;
esac

# 1) 修改默认管理地址为 192.168.6.1（替换 OpenWrt 默认的 192.168.1.1）
echo "==> 设置默认管理地址为 192.168.6.1"
sed -i 's/192.168.1.1/192.168.6.1/g' package/base-files/files/bin/config_generate

# 2) 可选：设置默认时区为 CST-8（取消注释生效）
# sed -i "s/'UTC'/'CST-8'/g" package/base-files/files/bin/config_generate

# 3) 可选：设置默认主机名（取消注释生效）
# sed -i "s/'OpenWrt'/'R6220'/g" package/base-files/files/bin/config_generate

# 4) 可选：设置默认 root 密码（取消注释，把 YOUR_PASSWORD 换成你自己的）
# sed -i 's/$1$V4UetPzk$CYXluq4wUazHjmCDBCqXF.//YOUR_PASSWORD_HASH/g' package/base-files/files/etc/shadow

# 6/7/8) ramips/mt7621 设备 USB（及 A3004NS 无线）剔除
#    这些设备的 USB/无线包写在 DEVICE_PACKAGES 里（.config 删不掉），必须改源码 mk。
#    ⚠️ 旧实现用全局 sed/replace，会跨块误伤其他设备（尤其 tab 续行且 USB 包紧邻 endef 的设备，
#       会把续行反斜杠或 endef 前的换行破坏 → "missing 'endef', unterminated 'define'"）。
#    现改用【块级解析】：精确配对 define Device/<x> ... endef，只在目标块内剔除指定包，
#    绝不碰 endef，也不影响其他设备；最后做 define/endef 数量自检。
MT7621_MK="target/linux/ramips/image/mt7621.mk"
if [ -f "$MT7621_MK" ]; then
  echo "==> 块级剔除 mt7621 设备默认 USB/无线包（行级 token 删除，保留 define/endef，不影响其他设备）"
  python3 - "$MT7621_MK" <<'PYEOF'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()

jobs = [
    # dev, [要剔除的包]  —— 保留各自无线/父类包
    ("youhua_wr1200js",     ["kmod-usb3", "kmod-usb-ledtrig-usbport"]),                 # 续行格式，保留 mt7603/mt76x2
    ("dlink_dir-882-a1",    ["kmod-usb3", "kmod-usb-ledtrig-usbport"]),                 # 单行 +=，保留 mt7615e(父类)
    ("iptime_a3004ns-dual", ["kmod-usb3", "kmod-mt76x2", "kmod-usb-ledtrig-usbport"]),  # 单行 :=，去 USB+无线，纯有线
]

def remove_pkg(ln, pkg):
    # 朴素字符串删除：覆盖 "pkg" / "pkg \" (续行) / " pkg" / "\tpkg" 等形态
    for variant in [pkg, pkg + " \\", pkg + "\\", " " + pkg, "\t" + pkg]:
        ln = ln.replace(variant, "")
    # 清掉行尾可能残留的孤立续行反斜杠
    return ln.rstrip().rstrip("\\").rstrip()

# 续行安全：先把块内以 \ 结尾的续行合并成逻辑单行，再删包，避免留下悬挂 TAB 行。
# 旧实现逐行删包：若 "DEVICE_PACKAGES := usb-pkg \" 在续行上一行、保留包在下一行，
# 删 usb 后上一行变空被丢弃、下一行残留 TAB 包 -> eval 时报
# "recipe commences before first target"（正是 Makefile:234 那类错）。
for dev, pkgs in jobs:
    key = "define Device/%s" % dev
    if key not in s:
        print("  (skip %s: 不在 mt7621.mk)" % dev); continue
    lines = s.split("\n")
    in_block = False; start = end = -1
    for i, ln in enumerate(lines):
        if ln.startswith(key):
            in_block = True; start = i; continue
        if in_block and ln == "endef":
            end = i; break
    if start < 0 or end < 0:
        print("  (skip %s: 块边界未找到)" % dev); continue
    # 1) 合并续行：把以 \ 结尾的行的下一行并入（去掉上一行尾部 \，拼接本行内容）
    buf = []
    for j in range(start, end):
        ln = lines[j]
        if buf and buf[-1].rstrip().endswith("\\"):
            prev = buf[-1].rstrip()[:-1].rstrip()
            buf[-1] = prev + " " + ln.strip()
        else:
            buf.append(ln)
    # 2) 在逻辑单行上删包，丢弃变空的行（不再产生悬挂 TAB 行）
    out = []
    for ln in buf:
        new = ln
        for pkg in pkgs:
            new = remove_pkg(new, pkg)
        if new.strip() in ("", "\t", "\\", "DEVICE_PACKAGES", "DEVICE_PACKAGES :="):
            continue
        out.append(new)
    lines[start:end] = out
    s = "\n".join(lines)
    print("  patched %s: 移除 %s" % (dev, ", ".join(pkgs)))

open(p, "w", encoding="utf-8").write(s)

# 自检：所有 define 类型与 endef 必须配对（mk 语法硬性要求）
all_define = len(re.findall(r"^define ", s, re.M))
all_endef  = len(re.findall(r"^endef", s, re.M))
print("SELFCHECK define=%d endef=%d" % (all_define, all_endef))
if all_define != all_endef:
    print("!! 警告: define/endef 数量不匹配（可能原文件本就不等，或确有损坏）")
    print("!! 若 make 仍报 missing endef 请检查 mt7621.mk；此处不再自杀式中止")
PYEOF
fi

# ===========================================================================
# 9) KST-WF3000A (mt7981b, SPI-NAND, NMBM stock layout) 设备移植注入
#    仅在 immortalwrt 23.05（含 target/linux/mediatek/image/filogic.mk）时生效；
#    18.06 等无此文件则整段跳过，不影响其它分支/其它架构。
#    注入三件套：DTS 文件、filogic.mk 设备定义、board.d/02_network WAN/LAN 分支。
#    （时机：本脚本在 make defconfig 之前运行，设备定义注入后 defconfig 才能识别到它）
# ===========================================================================
FIL="target/linux/mediatek/image/filogic.mk"
if [ -f "$FIL" ] && ! grep -q "define Device/kst_wf3000a" "$FIL"; then
  echo "==> 注入 KST-WF3000A 设备定义到 $FIL"

  # --- 9.1 filogic.mk 设备定义（stock NMBM 布局：整片 ubi + KERNEL_IN_UBI）---
  cat >> "$FIL" <<'MKEOF'

define Device/kst_wf3000a
  DEVICE_VENDOR := KST
  DEVICE_MODEL := WF3000A
  DEVICE_DTS := mt7981-kst-wf3000a
  DEVICE_DTS_DIR := ../dts
  DEVICE_PACKAGES := kmod-mt7915e kmod-mt7981-firmware mt7981-wo-firmware
  UBINIZE_OPTS := -E 5
  BLOCKSIZE := 128k
  PAGESIZE := 2048
  KERNEL_IN_UBI := 1
  IMAGE_SIZE := 116736k
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
endef
TARGET_DEVICES += kst_wf3000a
MKEOF

  # --- 9.2 拷贝 DTS 到源码 dts 目录 ---
  DTS_SRC="../scripts/mt7981-kst-wf3000a.dts"
  if [ -f "$DTS_SRC" ]; then
    echo "==> 拷贝 DTS: $DTS_SRC -> target/linux/mediatek/dts/mt7981-kst-wf3000a.dts"
    cp "$DTS_SRC" "target/linux/mediatek/dts/mt7981-kst-wf3000a.dts"
  else
    echo "!! 警告: 未找到 $DTS_SRC，KST-WF3000A 将无法编译（DTS 缺失）"
  fi

  # --- 9.3 注入 board.d/02_network：WAN/LAN 分支（定位真实文件，避免路径硬编码）---
  N2=$(ls target/linux/mediatek/*/base-files/etc/board.d/02_network \
           target/linux/mediatek/base-files/etc/board.d/02_network 2>/dev/null | head -1)
  if [ -n "$N2" ] && ! grep -q "kst,wf3000a)" "$N2"; then
    echo "==> 注入 02_network WAN/LAN 分支到 $N2"
    python3 - "$N2" <<'PYEOF'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
case = ('\n'
        '\tkst,wf3000a)\n'
        '\t\tucidef_set_interfaces_lan_wan "lan1 lan2 lan3" "wan"\n'
        '\t\t;;\n')
# 关键：接口分配必须写进 mediatek_setup_interfaces()，且在 '*' 默认分支之前。
# 否则会命中 '*' 兜底（lan1 lan2 lan3 lan4）并叠加，导致多出一个不存在的 lan4、且端口重复。
# 先清除任何已存在的 kst 块（避免重复或错插到 macs 函数）。
s = re.sub(r'\n\tkst,wf3000a\)\n(?:\t\t[^\n]*\n)*\t\t;;\n', '\n', s)
fn = s.index('mediatek_setup_interfaces()')
star = s.index('\t*)', fn)
s = s[:star] + case + s[star:]
open(p, "w", encoding="utf-8").write(s)
print("patched 02_network (interfaces case, before '*') for kst,wf3000a")
PYEOF
  else
    echo "==> 02_network 未找到或已含 kst,wf3000a，跳过网络分支注入"
  fi
else
  echo "==> filogic.mk 不存在或已含 kst_wf3000a，跳过 KST 设备注入"
fi

# ===========================================================================
# 10) NanoPi R2S 网络接口绑定修正 (rockchip/armv8)
#     上游默认把 r2s 与 r2c/r4s/r4se 等共享同一行:
#       ucidef_set_interfaces_lan_wan 'eth1' 'eth0'   => lan=eth1, wan=eth0
#     用户要求 WAN 绑 eth1(USB RTL8153), LAN 绑 eth0(板载 RTL8211)，恰好相反。
#     处理：给 r2s 拆出独立 case 分支(只改它)，不动共享行里的 r2c/r4s 等其它设备。
#     仅在 rockchip 平台(02_network 文件存在)时生效，其它架构整段跳过。
# ===========================================================================
R2S_N2="target/linux/rockchip/armv8/base-files/etc/board.d/02_network"
if [ -f "$R2S_N2" ] && ! grep -q "friendlyarm,nanopi-r2s)" "$R2S_N2"; then
  echo "==> 修正 NanoPi R2S 网络绑定: WAN=eth1, LAN=eth0"
  python3 - "$R2S_N2" <<'PYEOF'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
# 1) 从共享 case 列表独占移除 r2s 那一行(匹配到行尾，吃掉整行含续行反斜杠，最鲁棒)
s = re.sub(r"\s*friendlyarm,nanopi-r2s[^\n]*\n", "", s)
# 2) 在 rockchip_setup_interfaces 的 case "$board" in 之后插入 r2s 独立分支
anchor = 'case "$board" in\n'
idx = s.index(anchor) + len(anchor)
ins = ('\tfriendlyarm,nanopi-r2s)\n'
       '\t\tucidef_set_interfaces_lan_wan \'eth0\' \'eth1\'\n'
       '\t\t;;\n')
s = s[:idx] + ins + s[idx:]
open(p, "w", encoding="utf-8").write(s)
print("patched 02_network: r2s lan=eth0 wan=eth1")
PYEOF
elif [ -f "$R2S_N2" ]; then
  echo "==> 02_network 已含 r2s 独立分支，跳过"
else
  echo "==> 非 rockchip 平台，跳过 R2S 网络注入"
fi

# ===========================================================================
# 11) Qihoo 360T6GS (mt7621, NAND, 128MB) 设备移植注入
#     仅在 immortalwrt 23.05（target/linux/ramips/image/mt7621.mk 存在）时生效；
#     18.06 等无此文件则整段跳过，不影响其它分支/架构。
#     注入三件套：DTS、mt7621.mk 设备定义、board.d/02_network 的 interfaces/macs 分支。
#     上游源码：ByteArray0/openwrt-device-expand @9af7bb9（ramips/mt7621，23.05 兼容：
#     DTS 用 nvmem-layout/fixed-layout 风格，已比对 jdcloud_re-sp-01b 确认兼容；
#     mt7915 驱动由 DEVICE_PACKAGES 的 kmod-mt7915-firmware(DEPENDS kmod-mt7915e) 自动带）
# ===========================================================================
RAMIPS_MK="target/linux/ramips/image/mt7621.mk"
if [ -f "$RAMIPS_MK" ] && ! grep -q "define Device/qihoo_360t6gs" "$RAMIPS_MK"; then
  echo "==> 注入 Qihoo 360T6GS 设备定义到 $RAMIPS_MK"

  # --- 11.1 mt7621.mk 设备定义（NAND + uimage-lzma-loader，append-ubi 固件）---
  cat >> "$RAMIPS_MK" <<'MKEOF'

define Device/qihoo_360t6gs
  $(Device/nand)
  $(Device/uimage-lzma-loader)
  DEVICE_VENDOR := Qihoo
  DEVICE_MODEL := 360T6GS
  DEVICE_DTS := mt7621_qihoo_360t6gs
  DEVICE_DTS_DIR := ../dts
  IMAGE_SIZE := 128512k
  IMAGES += firmware.bin
  IMAGE/firmware.bin := append-kernel | pad-to $$(KERNEL_SIZE) | append-ubi | check-size
  DEVICE_PACKAGES += kmod-mt7915-firmware
endef
TARGET_DEVICES += qihoo_360t6gs
MKEOF

  # --- 11.2 拷贝 DTS 到源码 dts 目录 ---
  DTS_SRC="../scripts/mt7621-qihoo-360t6gs.dts"
  if [ -f "$DTS_SRC" ]; then
    echo "==> 拷贝 DTS: $DTS_SRC -> target/linux/ramips/dts/mt7621_qihoo_360t6gs.dts"
    cp "$DTS_SRC" "target/linux/ramips/dts/mt7621_qihoo_360t6gs.dts"
  else
    echo "!! 警告: 未找到 $DTS_SRC，360T6GS 将无法编译（DTS 缺失）"
  fi

  # --- 11.3 注入 board.d/02_network：interfaces + macs 分支 ---
  N2=$(ls target/linux/ramips/*/base-files/etc/board.d/02_network 2>/dev/null | head -1)
  if [ -n "$N2" ] && ! grep -q "qihoo,360t6gs)" "$N2"; then
    echo "==> 注入 02_network 分支到 $N2"
    python3 - "$N2" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()

def ins_at(func):
    # 在 func() 内的第一个 'case $board in' 之后插入（首个匹配优先，避免被 * 默认分支吃掉）
    i = s.index(func + "()")
    ci = s.index('case $board in', i)
    return ci + len('case $board in\n')

iface = ('\tqihoo,360t6gs)\n'
        '\t\tucidef_set_interfaces_lan_wan "lan1 lan2 lan3" "wan"\n'
        '\t\t;;\n')
macs = ('\tqihoo,360t6gs)\n'
        '\t\tlan_mac=$(cat /sys/class/net/eth0/address)\n'
        '\t\twan_mac=$(macaddr_add "$lan_mac" 1)\n'
        '\t\tlabel_mac=$wan_mac\n'
        '\t\t;;\n')
ai = ins_at('ramips_setup_interfaces')
am = ins_at('ramips_setup_macs')
# 先插索引较大的（macs 在后），再插较小的（interfaces），避免位置偏移
if am > ai:
    s = s[:am] + macs + s[am:]
    s = s[:ai] + iface + s[ai:]
else:
    s = s[:ai] + iface + s[ai:]
    s = s[:am] + macs + s[am:]
open(p, "w", encoding="utf-8").write(s)
print("patched 02_network for qihoo,360t6gs (interfaces + macs)")
PYEOF
  else
    echo "==> 02_network 未找到或已含 qihoo,360t6gs，跳过网络分支注入"
  fi
else
  echo "==> mt7621.mk 不存在或已含 qihoo_360t6gs，跳过 360T6GS 设备注入"
fi

# ===========================================================================
# 12) mt7621.mk 语法自检（只读诊断：捕获 "recipe commences before first target" 的两类根因）
#     ① define/endef 未配对；② 续行反斜杠 \ 后紧跟 define/endef/空行(悬挂续行)，
#     会使后续 define 被误判为 recipe。并把 200-260 行打印到日志，便于云端排错。
# ===========================================================================
if [ -f "$RAMIPS_MK" ]; then
  echo "==> [自检] mt7621.mk 语法校验"
  python3 - "$RAMIPS_MK" <<'PYEOF'
import sys, re
p = sys.argv[1]
lines = open(p, encoding="utf-8").read().split("\n")
depth = 0
for i, l in enumerate(lines, 1):
    if re.match(r'^define ', l):
        depth += 1
    elif l == 'endef':
        depth -= 1
        if depth < 0:
            print("!! 第 %d 行 endef 多余（define/endef 不匹配）" % i)
    if l.rstrip().endswith('\\'):
        nxt = lines[i] if i < len(lines) else ''
        if nxt.strip().startswith(('define', 'endef')) or nxt.strip() == '':
            print("!! 第 %d 行悬挂续行反斜杠 -> 下一行 %r" % (i, nxt))
if depth != 0:
    print("!! define/endef 最终未配对: 差 %d" % depth)
else:
    print("OK: define/endef 配对平衡 (%d 对)" % depth)
print("=== mt7621.mk 第 200-260 行（排错用）===")
for i in range(199, min(260, len(lines))):
    print("%d: %r" % (i+1, lines[i]))
PYEOF
fi

# ===========================================================================
# 13) RAISECOM MSG1500 X.00 (ramips/mt7621, MT7615DN) — 5G 发射功率 + 吞吐双修复
#     已用源码(factory 备份 + immortalwrt 23.05 锁定的 mt76 commit 1e336a8)实证根因：
#
#     (a) 999-mt7615-extpa-empty-fallback.patch —— 修复 5G 功率被压到 7dBm
#         factory 中 NIC_CONF_1+1 (0x037) 的 TSSI_5G 位(bit6)=0 → 驱动
#         mt7615_ext_pa_enabled(5G) 返回 true → 走 "external PA" 分支去读
#         MT_EE_EXT_PA_5G_TARGET_POWER(0x0f3)；而该设备 0x0f3 整段为 0(空校准)，
#         5G TX 功率塌到固件地板值 7dBm。补丁在 EXT_PA 校准区为空(全0)时回退到
#         正常目标功率表(0x070=23dBm)，5G 功率恢复到 ~18-19dBm。
#
#     (b) 998-mt7615-disable-precal.patch —— 修复 5G 吞吐卡 ~20Mbps(mt76/issues#880)
#         本机 factory 的 5G 预校准(precal)数据不完整/被改写，驱动套用无效 TX DPD/RX
#         校准 → 5G TX 的 EVM 恶化 → 客户端掉到极低 MCS → 下载(路由器 TX)卡 20Mbps；
#         闭源驱动能到 ~300Mbps 正是因它不走这套坏 precal。补丁清掉 MT_EE_CALDATA_FLASH
#         低5位，强制驱动放弃 flash 预校准、改走运行时在线校准。本机走 flash_eeprom 分支，
#         该补丁必然生效。两补丁协同：999 解决"功率够不够"，998 解决"信号干不干净"。
#
#     补丁文件随仓库发布在 patches/mt76/ ，此处把该目录全部 *.patch 复制到 mt76 包的
#     patches/ 由构建期应用(loop 拷贝，后续加补丁只丢文件即可，无需改本段)。
# ===========================================================================
MSG_PATCH_DIR="$(dirname "$0")/../patches/mt76"
if [ -d "$MSG_PATCH_DIR" ]; then
  MT76_PKG=""
  for d in package/kernel/mt76 package/feeds/*/kernel/mt76 feeds/*/kernel/mt76; do
    [ -f "$d/Makefile" ] && MT76_PKG="$d" && break
  done
  if [ -n "$MT76_PKG" ]; then
    mkdir -p "$MT76_PKG/patches"
    cnt=0
    for p in "$MSG_PATCH_DIR"/*.patch; do
      [ -f "$p" ] || continue
      cp "$p" "$MT76_PKG/patches/"
      cnt=$((cnt+1))
    done
    if [ "$cnt" -gt 0 ]; then
      echo "==> 已注入 MT7615 修复补丁($cnt 个) -> $MT76_PKG/patches/"
    else
      echo "==> $MSG_PATCH_DIR 下无 *.patch，跳过 MT7615 补丁"
    fi
  else
    echo "==> 未找到 mt76 包(请确认 feeds 已安装)，跳过 MT7615 补丁"
  fi
else
  echo "==> 未找到 $MSG_PATCH_DIR，跳过 MT7615 补丁"
fi

# ===========================================================================
# 14) Phicomm K2P 32M (ramips/mt7621, 32MB SPI-NOR) 设备移植注入
#     上游只内置标准 16MB 版 phicomm_k2p（IMAGE_SIZE 15744k），没有 32MB 变体。
#     本段注入：DTS(mt7621_phicomm_k2p_32m.dts) + mt7621.mk 设备定义。
#     分区：u-boot/u-boot-env/factory 保持不变，删掉原厂 permanent_config，
#           firmware 前移到 0x50000 并扩为 0x50000+0x1fb0000（正好到 32MB 末尾）
#           → IMAGE_SIZE := 32448k（= 0x1fb0000 / 1024）。
#           即固件从 factory 之后紧接开始，与 Breed/常见 MT7621 布局一致。
#     网络：compatible "phicomm,k2p-32m" 无需单列 02_network 分支，
#           原生兜底 *) = ucidef_set_interfaces_lan_wan "lan1 lan2 lan3 lan4" "wan"，
#           与 K2P 的 4×LAN + 1×WAN 完全一致（已核实 23.05 的 02_network）。
#     仅在 immortalwrt（mt7621.mk 存在）时生效；18.06 等无此文件则整段跳过。
# ===========================================================================
if [ -f "$RAMIPS_MK" ] && ! grep -q "define Device/phicomm_k2p-32m" "$RAMIPS_MK"; then
  echo "==> 注入 Phicomm K2P 32M 设备定义到 $RAMIPS_MK"

  # --- 14.1 mt7621.mk 设备定义（SPI-NOR + dsa-migration；无线仅 MT7615）---
  cat >> "$RAMIPS_MK" <<'MKEOF'

define Device/phicomm_k2p-32m
  $(Device/dsa-migration)
  IMAGE_SIZE := 32448k
  DEVICE_VENDOR := Phicomm
  DEVICE_MODEL := K2P 32M
  DEVICE_ALT0_VENDOR := Phicomm
  DEVICE_ALT0_MODEL := KE 2P
  DEVICE_DTS := mt7621_phicomm_k2p_32m
  DEVICE_DTS_DIR := ../dts
  SUPPORTED_DEVICES += k2p-32m
  DEVICE_PACKAGES := kmod-mt7615-firmware -uboot-envtools
endef
TARGET_DEVICES += phicomm_k2p-32m
MKEOF

  # --- 14.2 拷贝 DTS 到源码 dts 目录 ---
  K2P_DTS_SRC="../scripts/mt7621_phicomm_k2p_32m.dts"
  if [ -f "$K2P_DTS_SRC" ]; then
    echo "==> 拷贝 DTS: $K2P_DTS_SRC -> target/linux/ramips/dts/mt7621_phicomm_k2p_32m.dts"
    cp "$K2P_DTS_SRC" "target/linux/ramips/dts/mt7621_phicomm_k2p_32m.dts"
  else
    echo "!! 警告: 未找到 $K2P_DTS_SRC，K2P 32M 将无法编译（DTS 缺失）"
  fi
else
  echo "==> mt7621.mk 不存在或已含 phicomm_k2p-32m，跳过 K2P 32M 设备注入"
fi

# ===========================================================================
# 15) Phicomm K2 32M (ramips/mt7620, MT7620A, 32MB SPI-NOR) 设备移植注入
#     上游只内置 8MB 版 phicomm_k2-v22.4（IMAGE_SIZE 7872k）/ phicomm_k2-v22.5（7552k）
#     与 phicomm_psg1218b，没有 32MB 变体。
#     本段注入三件套：
#       ① DTS  mt7620a_phicomm_k2_32m.dts（由 k2x.dtsi 派生，仅改 firmware 分区）
#          注意：23.05 与 18.06-k5.4 的 mt7620a.dtsi 不同 —— 18.06 只有 pa_pins、
#          没有 pa_gpio_pins，故准备了两个版本，脚本按 dtsi 里是否存在
#          pa_gpio_pins 自动挑选（见 15.2），两分支共用同一目标 DTS 名。
#       ② mt7620.mk 设备定义（SOC=mt7620a，显式 DEVICE_DTS 避免默认名带连字符）
#       ③ board.d/02_network 的 interfaces + macs 分支
#     分区：u-boot/u-boot-env/factory 不变，firmware 起始保持 0x50000
#           （与原厂 v22.4 一致，不设 permanent_config），
#           大小 0x50000+0x1fb0000（正好到 32MB 末尾）→ IMAGE_SIZE := 32448k。
#     重要：MT7620 是 swconfig 平台，不像 mt7621(DSA) 有 *) 兜底分支，
#           若不加 02_network 分支，开机后 LAN/WAN 全空、只能靠串口救。
#     仅在 immortalwrt（mt7620.mk 存在）时生效；openwrt-23.05 与 openwrt-18.06-k5.4
#     两者均内置该文件，故两个分支都会执行本站注入。
# ===========================================================================
MT7620_MK="target/linux/ramips/image/mt7620.mk"
if [ -f "$MT7620_MK" ] && ! grep -q "define Device/phicomm_k2-32m" "$MT7620_MK"; then
  echo "==> 注入 Phicomm K2 32M 设备定义到 $MT7620_MK"

  # --- 15.1 mt7620.mk 设备定义（SPI-NOR；无线 MT7612E 由 kmod-mt76x2 带）---
  cat >> "$MT7620_MK" <<'MKEOF'

define Device/phicomm_k2-32m
  SOC := mt7620a
  IMAGE_SIZE := 32448k
  DEVICE_VENDOR := Phicomm
  DEVICE_MODEL := K2
  DEVICE_VARIANT := 32M
  DEVICE_DTS := mt7620a_phicomm_k2_32m
  DEVICE_DTS_DIR := ../dts
  DEVICE_PACKAGES := kmod-mt76x2
  SUPPORTED_DEVICES += k2-32m
endef
TARGET_DEVICES += phicomm_k2-32m
MKEOF

  # --- 15.2 拷贝 DTS 到源码 dts 目录（按分支 dtsi 自动选版本）---
  #     23.05 的 mt7620a.dtsi 同时定义 pa_pins 与 pa_gpio_pins，DTS 可写双 pinctrl 状态；
  #     18.06-k5.4 只有 pa_pins，引用 pa_gpio_pins 会 dtc 报 label 找不到 → 整机编不出。
  #     故以目标 dtsi 是否含 pa_gpio_pins 为判据选择 DTS 源文件，目标文件名保持一致。
  if grep -q 'pa_gpio_pins' target/linux/ramips/dts/mt7620a.dtsi 2>/dev/null; then
    K2_DTS_SRC="../scripts/mt7620a_phicomm_k2_32m.dts"
    echo "==> 检测到 pa_gpio_pins（23.05 系），使用标准版 DTS"
  else
    K2_DTS_SRC="../scripts/mt7620a_phicomm_k2_32m_1806.dts"
    echo "==> 未检测到 pa_gpio_pins（18.06 系），使用仅 pa_pins 版 DTS"
  fi
  if [ -f "$K2_DTS_SRC" ]; then
    echo "==> 拷贝 DTS: $K2_DTS_SRC -> target/linux/ramips/dts/mt7620a_phicomm_k2_32m.dts"
    cp "$K2_DTS_SRC" "target/linux/ramips/dts/mt7620a_phicomm_k2_32m.dts"
  else
    echo "!! 警告: 未找到 $K2_DTS_SRC，K2 32M 将无法编译（DTS 缺失）"
  fi

  # --- 15.3 注入 board.d/02_network：interfaces + macs 分支 ---
  #     锚点：phicomm,k2-v22.4|\ 在 interfaces 与 macs 两个 case 分组里各出现一次，
  #     在它前面插入 phicomm,k2-32m|\ 即可复用 v22.4 的网口(0:lan:4..3:lan:1,4:wan,6@eth0)
  #     与 MAC 取址(factory 0x2e) 规则。
  K2_N2="target/linux/ramips/mt7620/base-files/etc/board.d/02_network"
  if [ -f "$K2_N2" ] && ! grep -q "phicomm,k2-32m" "$K2_N2"; then
    echo "==> 注入 02_network 分支到 $K2_N2"
    python3 - "$K2_N2" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
needle = "\tphicomm,k2-v22.4|\\\n"
ins = "\tphicomm,k2-32m|\\\n"
n = s.count(needle)
if n == 0:
    print("!! WARNING: 未找到 phicomm,k2-v22.4 锚点，02_network 未修改（网口/MAC 会缺分支）")
else:
    s = s.replace(needle, ins + needle)
    open(p, "w", encoding="utf-8").write(s)
    print("patched 02_network: phicomm,k2-32m inserted into %d case group(s)" % n)
PYEOF
  else
    echo "==> 02_network 未找到或已含 phicomm,k2-32m，跳过网络分支注入"
  fi
else
  echo "==> mt7620.mk 不存在或已含 phicomm_k2-32m，跳过 K2 32M 设备注入"
fi

# ===========================================================================
# 16) 18.06 系补 iptables-mod-socket 兼容元包（消除 luci-app-ssr-plus 的假警告）
#     现象：18.06-k5.4 固件启动 ssr-plus 后日志报
#           "警告：iptables 透明代理缺失基础依赖 iptables-mod-socket！"
#     根因（已核实，非真缺功能，是**包名代差**）：
#       helloworld master 的 luci-app-ssr-plus/root/etc/init.d/shadowsocksr 用
#       dep_list="iptables-mod-tproxy iptables-mod-socket iptables-mod-iprange
#                  iptables-mod-conntrack-extra kmod-ipt-nat"
#       逐个检查 /usr/lib/opkg/info/<pkg>.control 是否存在，缺一即告警（纯静态检测）。
#       而 18.06/18.06-k5.4 的 iptables 包**根本没有** iptables-mod-socket：
#         · package/network/utils/iptables/Makefile 无 Package/iptables-mod-socket，
#           socket match（libxt_socket.so）由 BuildPlugin(iptables-mod-tproxy,
#           $(IPT_TPROXY-m)) 一并拷进 iptables-mod-tproxy；
#         · include/netfilter.mk 的 IPT_TPROXY 组里就是 nf_add(...XT_MATCH_SOCKET,
#           $(P_XT)xt_socket)，即 xt_socket.ko / nf_socket_ipv4/ipv6 都在 kmod-ipt-tproxy；
#         · 23.05 起才拆成独立的 iptables-mod-socket + kmod-ipt-socket。
#       → 功能无恙，只是 18.06 把 socket match 合并进了 tproxy 包。
#     做法：补一个元包 iptables-mod-socket，DEPENDS:=+iptables-mod-tproxy，
#       安装后生成 /usr/lib/opkg/info/iptables-mod-socket.control，检测即通过；
#       **不复制 libxt_socket.so**，避免与 iptables-mod-tproxy 争抢同一文件
#       触发 opkg 的 check_data_file_clashes。
#       ⚠ install 段**不能留空**：include/package-ipkg.mk 用
#         `ifdef Package/<name>/install` 判定，空定义等价于未定义 →
#         打印 "WARNING: skipping <pkg> -- package has no install section"
#         且该包不会进镜像（ipk 照样编得出来，表现为「编译成功但固件里没这个包」）。
#       故 install 段必须真装至少一个文件（这里放一个无害的说明文件）。
#     判据：仅当主源 iptables Makefile 里没有 Package/iptables-mod-socket（=18.06 系）
#           时注入；23.05/master 自带真包，自动跳过，不产生重名冲突。
# ===========================================================================
IPT_MK="package/network/utils/iptables/Makefile"
if [ -f "$IPT_MK" ] && ! grep -q "Package/iptables-mod-socket" "$IPT_MK"; then
  COMPAT_DIR="package/network/utils/iptables-mod-socket-compat"
  if [ ! -f "$COMPAT_DIR/Makefile" ] || ! grep -q 'INSTALL_DIR' "$COMPAT_DIR/Makefile"; then
    echo "==> 注入 iptables-mod-socket 兼容元包（18.06 系：socket match 实际在 iptables-mod-tproxy 内）"
    mkdir -p "$COMPAT_DIR"
    cat > "$COMPAT_DIR/Makefile" <<'MKEOF'
# 兼容元包：18.06 系源码没有独立的 iptables-mod-socket 包。
# 真正的 socket match（libxt_socket.so）与内核 xt_socket.ko / nf_socket_ipv4/ipv6
# 都在 iptables-mod-tproxy / kmod-ipt-tproxy 里，本包只提供包名，不安装任何文件。
include $(TOPDIR)/rules.mk

PKG_NAME:=iptables-mod-socket
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/iptables-mod-socket
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Firewall
  TITLE:=Socket match iptables extensions (compat meta package)
  DEPENDS:=+iptables-mod-tproxy
  PKGARCH:=all
endef

define Package/iptables-mod-socket/description
Compatibility meta package for 18.06 based sources. The iptables socket
match (libxt_socket.so) and the xt_socket kernel modules are shipped
inside iptables-mod-tproxy / kmod-ipt-tproxy on this branch.
endef

define Build/Prepare
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/iptables-mod-socket/install
	$(INSTALL_DIR) $(1)/usr/share/iptables-mod-socket
	echo "compat meta package: on 18.06 the socket match (libxt_socket.so) and" \
		"xt_socket/nf_socket_* kernel modules are shipped by iptables-mod-tproxy" \
		"and kmod-ipt-tproxy." \
		> $(1)/usr/share/iptables-mod-socket/README
endef

$(eval $(call BuildPackage,iptables-mod-socket))
MKEOF
  else
    echo "==> iptables-mod-socket 兼容元包已存在，跳过"
  fi
else
  echo "==> 主源自带 iptables-mod-socket（23.05 系）或 iptables 目录缺失，跳过兼容元包注入"
fi

# 16) EZVIZ CS-W3-WD1200G (W3) —— ipq40xx / IPQ4018 + 128MB DDR3，32MB SPI-NOR 改造
#
#     背景：这台机器原厂只有 16MB SPI-NOR（Macronix MX25L12805D），
#           装不下 ssr-plus 依赖的 xray-core（精简版 UPX 后仍需 5.8MB，
#           而 16MB 布局下 overlay 只剩约 3MB），故硬件换 32MB 芯片。
#           换片后必须让 Linux 侧分区表同步扩容，否则多出来的 16MB 用不上。
#
#     本段做三件事（全部幂等，可重复执行）：
#       ① 改 DTS：firmware 分区从 0x180000+0xE80000(14.5MiB) 扩到 0x180000+0x1E80000(30.5MiB)
#          0x180000 + 0x1E80000 = 0x2000000 = 32MiB，正好吃掉芯片末尾
#       ② 改 generic.mk：IMAGE_SIZE 14848k -> 31232k
#          （0x1E80000 = 31981568 B = 31232 KiB，与 firmware 分区严格对齐；
#            不放开这个限制，即使 DTS 扩容了，编译期 check-size 仍会卡在 14.5MB）
#       ③ 注入 32MB zram swap（不用 zram-swap 包，因为它按 RAM/2=64MB 建盘，
#          对 128MB 机器反而挤占物理内存）
#
#     ⚠️ 分区前段（SBL1/MIBIB/QSEE/CDT/DDRPARAMS/APPSBLENV/APPSBL/ART）一律不动：
#        0x00000000 ~ 0x00180000 共 1.5MB，含 U-Boot、DDR 参数、MAC 地址和 Wi-Fi 校准
#        （ART 分区里的 precal_art_1000 / precal_art_5000 是 ath10k 的预校准数据）。
#        换芯片时必须把原片这 1.5MB 原样烧到新片同位置，否则砖且 Wi-Fi 无校准。
#
#     ⚠️ 设备名不能改：BOARD_NAME 决定 ipq-wifi BDF 包名，DTS 里
#        qcom,ath10k-calibration-variant = "ezviz-cs-w3-wd1200g-eup" 决定驱动找哪个
#        board-*-ezviz_cs-w3-wd1200g-eup 校准文件。一旦改设备名，BDF 找不到，Wi-Fi 退化。
#
#     ⚠️ Wi-Fi 驱动：上游 generic.mk 的 DEVICE_PACKAGES 已写死
#        `-kmod-ath10k-ct kmod-ath10k-ct-smallbuffers`，即 smallbuffers 变体是默认行为，
#        本段无需再改（config 里显式固化一次，防 defconfig 翻回 regular buffer）。
IPQ40XX_DTS=$(ls target/linux/ipq40xx/files*/arch/arm/boot/dts/qcom-ipq4018-cs-w3-wd1200g-eup.dts 2>/dev/null | head -1)
IPQ40XX_GMK="target/linux/ipq40xx/image/generic.mk"
# ⚠️ 只对「已换 32MB 芯片」的机型扩容（config/ 下的 ezviz_cs-w3-wd1200g-32m.config）。
#    18.06-k5.4 的 ipq40xx 同样带这个 DTS（79 个设备之一），而 config-18.06/ 下的
#    ezviz_cs-w3-wd1200g.config 走的是**原厂 16MB** —— 一旦误扩容到 0x1E80000，
#    16MiB 芯片写入越界，刷进去直接变砖。按 TARGET_CONFIG 精确区分两者。
if ! echo "${TARGET_CONFIG:-}" | grep -qE '^ezviz.*-32m\.config$'; then
  echo "==> [16] 非 32MB 改造机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 EZVIZ 分区扩容，保持原厂布局"
elif [ -n "$IPQ40XX_DTS" ] && [ -f "$IPQ40XX_GMK" ]; then
  echo "==> [16] EZVIZ W3 32MB 闪存布局注入（DTS: $IPQ40XX_DTS）"
  python3 - "$IPQ40XX_DTS" "$IPQ40XX_GMK" <<'PYEOF'
import re, sys

dts_path, gmk_path = sys.argv[1], sys.argv[2]
FLASH_BYTES = 0x02000000          # 32MB

# ---- (1) DTS: firmware 分区扩容 ----
s = open(dts_path, encoding="utf-8").read()
pat = re.compile(
    r'(label\s*=\s*"firmware";\s*\n\s*reg\s*=\s*<)(0x[0-9a-fA-F]+)(\s+)(0x[0-9a-fA-F]+)(>;)'
)
m = pat.search(s)
if not m:
    print("  !! DTS: 未找到 firmware 分区的 label+reg 组合，放弃（请人工检查）")
    sys.exit(1)

start = int(m.group(2), 16)
size_old = int(m.group(4), 16)
size_new = FLASH_BYTES - start

if size_old == size_new:
    print("  DTS: firmware 已是目标布局（%.1fMiB），跳过" % (size_new / 1048576.0))
else:
    new_reg = "%s0x%08x%s0x%08x%s" % (
        m.group(1), start, m.group(3), size_new, m.group(5)
    )
    s = s[:m.start()] + new_reg + s[m.end():]
    # 节点名 partitionN@xxx 只是标签、不参与解析，顺手按真实起始地址修正，便于阅读
    s = re.sub(
        r'partition(\d+)@[0-9a-fA-F]+(\s*\{\s*\n\s*compatible\s*=\s*"denx,fit";)',
        lambda mm: "partition%s@%x%s" % (mm.group(1), start, mm.group(2)),
        s)
    open(dts_path, "w", encoding="utf-8").write(s)
    print("  DTS: firmware 0x%08x+0x%08x (%.1fMB) -> +0x%08x (%.1fMB)，止于 0x%08x"
          % (start, size_old, size_old / 1048576.0, size_new, size_new / 1048576.0,
             start + size_new))

# ---- (2) generic.mk: IMAGE_SIZE ----
DEV = "ezviz_cs-w3-wd1200g-eup"
OLD_ISZ, NEW_ISZ = "IMAGE_SIZE := 14848k", "IMAGE_SIZE := 31232k"
lines = open(gmk_path, encoding="utf-8").read().split("\n")
b_start = None
for i, ln in enumerate(lines):
    if ln.startswith("define Device/" + DEV):
        b_start = i
        break
if b_start is None:
    print("  !! generic.mk: 未找到 define Device/%s 块" % DEV)
else:
    b_end = None
    for j in range(b_start, len(lines)):
        if lines[j].rstrip() == "endef":
            b_end = j
            break
    if b_end is None:
        print("  !! generic.mk: %s 块缺少 endef" % DEV)
    else:
        seg = "\n".join(lines[b_start:b_end])
        if NEW_ISZ in seg:
            print("  generic.mk: IMAGE_SIZE 已是 31232k，跳过")
        elif OLD_ISZ in seg:
            lines[b_start:b_end] = seg.replace(OLD_ISZ, NEW_ISZ).split("\n")
            open(gmk_path, "w", encoding="utf-8").write("\n".join(lines))
            print("  generic.mk: %s  IMAGE_SIZE 14848k -> 31232k（14.5MiB -> 30.5MiB）" % DEV)
        else:
            print("  !! generic.mk: %s 块内未找到 IMAGE_SIZE := 14848k（上游可能已变更）" % DEV)

# ---- 自检：分区总长必须正好等于芯片容量 ----
end_max = 0
for ln in open(dts_path, encoding="utf-8").read().split("\n"):
    mm = re.search(r'reg\s*=\s*<\s*(0x[0-9a-fA-F]+)\s+(0x[0-9a-fA-F]+)\s*>;', ln)
    if mm:
        end_max = max(end_max, int(mm.group(1), 16) + int(mm.group(2), 16))
print("  自检: 全部分区末端 = 0x%08x (%dMB)，芯片容量 = 0x%08x (%dMB)  %s"
      % (end_max, end_max // 0x100000, FLASH_BYTES, FLASH_BYTES // 0x100000,
         "OK" if end_max == FLASH_BYTES else "!! 不匹配，请检查分区表"))
PYEOF

  # ---- (3) 32MB zram swap（自定义 init，绕开 zram-swap 包的 RAM/2 逻辑）----
  # 注意：diy-part2.sh 在 workflow 里于 `cp .config` 之前执行，此时拿不到矩阵中的
  # 机型名，因此本脚本会随 files/ 打包进【所有机型】的固件。没有 kmod-zram 的机型
  # modprobe 失败即 return 0，不建盘、不占内存，实测无副作用；
  # 只有本 config 选了 CONFIG_PACKAGE_kmod-zram=y 的机型（即本机型）才真正生效。
  mkdir -p files/etc/init.d files/etc/uci-defaults
  cat > files/etc/init.d/zramswap <<'ZRAMEOF'
#!/bin/sh /etc/rc.common
# 32MB zram swap —— 128MB 内存机型的应急缓冲
# 由 r6220 云编译 diy-part2.sh 第 16 段注入。
# 若系统中已有 zram 在用（例如同时装了 zram-swap 包），本脚本检测后直接退出。
START=11

start() {
	[ -e /sys/block/zram0/disksize ] || modprobe zram 2>/dev/null || return 0
	# disksize 非 0 说明已有盘在用，不重复建
	[ "$(cat /sys/block/zram0/disksize 2>/dev/null)" = "0" ] || return 0
	echo 33554432 > /sys/block/zram0/disksize 2>/dev/null || return 0
	mkswap /dev/zram0 >/dev/null 2>&1
	swapon -p 10 /dev/zram0 2>/dev/null
}

stop() {
	swapoff /dev/zram0 2>/dev/null
	echo 1 > /sys/block/zram0/reset 2>/dev/null
}
ZRAMEOF
  chmod +x files/etc/init.d/zramswap
  # rc.d 的启动链接交给 OpenWrt 自己的 `enable` 生成：
  # 直接在构建机上 ln -s 会因宿主平台不同而失败（Windows/无符号链接权限报
  # "Operation not permitted"，且会留下 0 字节垃圾文件）。
  # uci-defaults 脚本在固件首次启动时执行一次后自动删除，跨平台且符合 OpenWrt 规范。
  cat > files/etc/uci-defaults/99-enable-zramswap <<'UCIEOF'
#!/bin/sh
/etc/init.d/zramswap enable
exit 0
UCIEOF
  chmod +x files/etc/uci-defaults/99-enable-zramswap
  echo "  已注入 /etc/init.d/zramswap（32MB，swap 优先级 10）+ uci-defaults 自动 enable"
else
  echo "==> [16] 未找到 ipq40xx 的 ezviz DTS 或 generic.mk，跳过 W3 32MB 注入"
fi

# ---------------------------------------------------------------------------
# [16b] xray 内存保险 + zram 应急缓冲（128MB 内存、跑 xray 的机型）
#   背景（2026-11-03 ezviz 实测 / 2026-11-04 K2P 实测）：MemTotal 118MB，
#   xray(1.8.24) RSS ~15MB + 双频 wifi（K2P 闭源 mt_wifi 另吃 20MB 不可回收
#   slab），MemAvailable 仅 ~17-20MB，测速高峰存在 OOM 风险（victim 按 RSS
#   排序，几乎必是 xray）。
#   两道保险（都只对选了 kmod-zram 的机型真正生效）：
#   ① GOGC=75 + GOMEMLIMIT=32MiB：Go 堆软上限 + 更积极的 GC。
#      xray 由 /etc/init.d/ssr-plus 顶部的 ln_start_bin 以普通子进程 & 拉起，
#      不走 procd，无法用 procd_set_param env —— 在 init 脚本第 2 行插
#      export 即可被子进程继承。32MiB ≈ 当前 Go 堆的 2.5 倍，平时不触发，
#      峰值时 GC 提前介入防失控；GOMEMLIMIT 需 Go ≥1.19（本机型 Go 22.x）。
#   ② 32MB zram swap（lz4/lzo 压缩，disksize 不预占内存，用到才吃）：
#      复用与 [16] 相同的 init 脚本，但 [16] 的注入被门控在 -32m 改造机型，
#      原厂 16M 配置（本段）单独注入一份；kmod-zram 由各自 config 提供。
#   门控机型：ezviz_cs-w3-wd1200g（2026-11-03）、k2p（2026-11-04，同 118MB
#   内存 + 16MB 闪存 + xray，实测同款风险）、wr1200js（2026-11-05，128MB +
#   开源 mt76 无闭源 slab，zram/GOMEMLIMIT 作为零成本保险对齐）、小米 4A 千兆版
#   （2026-12-21，与 wr1200js 同 SoC/同无线组合，对齐）。其它机型要
#   加：改本段正则 + 在对应 config 里加 CONFIG_PACKAGE_kmod-zram=y。
# ---------------------------------------------------------------------------
if echo "${TARGET_CONFIG:-}" | grep -qE '^(ezviz_cs-w3-wd1200g|k2p|wr1200js|zte_e8821|xiaomi_mi-router-4a-gigabit)\.config$'; then
  echo "==> [16b] ${TARGET_CONFIG%%.config}：注入 xray 内存保险 + zram"
  mkdir -p files/etc/init.d files/etc/uci-defaults
  cat > files/etc/init.d/zramswap <<'ZRAMEOF'
#!/bin/sh /etc/rc.common
# 32MB zram swap —— 128MB 内存机型的应急缓冲（原厂 16MB 闪存版注入）
# 由 r6220 云编译 diy-part2.sh 第 16b 段注入。
START=11

start() {
	[ -e /sys/block/zram0/disksize ] || modprobe zram 2>/dev/null || return 0
	[ "$(cat /sys/block/zram0/disksize 2>/dev/null)" = "0" ] || return 0
	echo 33554432 > /sys/block/zram0/disksize 2>/dev/null || return 0
	mkswap /dev/zram0 >/dev/null 2>&1
	swapon -p 10 /dev/zram0 2>/dev/null
}

stop() {
	swapoff /dev/zram0 2>/dev/null
	echo 1 > /sys/block/zram0/reset 2>/dev/null
}
ZRAMEOF
  chmod +x files/etc/init.d/zramswap
  cat > files/etc/uci-defaults/99-enable-zramswap <<'UCIEOF'
#!/bin/sh
/etc/init.d/zramswap enable
exit 0
UCIEOF
  chmod +x files/etc/uci-defaults/99-enable-zramswap
  cat > files/etc/uci-defaults/99-xray-memopt <<'UCIEOF'
#!/bin/sh
# xray 内存保险：在 ssr-plus 的 init 脚本顶部注入 Go 运行时环境变量（幂等）
# ❗ 脚本名是 /etc/init.d/shadowsocksr（ssr-plus 包内 root/etc/init.d/shadowsocksr），
#   早期版本误写成 /etc/init.d/ssr-plus，导致这段一直没生效（2026-12-18 修正）；
#   两个候选都处理，兼容其它 helloworld 版本改名。
for f in /etc/init.d/shadowsocksr /etc/init.d/ssr-plus; do
  [ -f "$f" ] || continue
  grep -q GOMEMLIMIT "$f" && continue
  sed -i '1a export GOGC=75 GOMEMLIMIT=32MiB' "$f"
done
exit 0
UCIEOF
  chmod +x files/etc/uci-defaults/99-xray-memopt
  echo "  已注入 zramswap(32MB) + 99-xray-memopt（GOGC=75 GOMEMLIMIT=32MiB）"
else
  echo "==> [16b] 非 ezviz/k2p/wr1200js/zte_e8821/小米4A千兆 机型，跳过内存保险注入"
fi

# ---------------------------------------------------------------------------
# [16c] xray 每连接缓冲瘦身（policy.levels[0].bufferSize 512KB → 16KB；18.06 K2P 保守 4KB）
#   背景：xray 默认每个连接预留 512KB 读缓冲（policy.levels[0].bufferSize=512），
#   20 个并发连接 ≈ 10MB RSS —— 在 128MB 内存机型上是比版本差异更大的内存项。
#   改法（落 ssr-plus 配置生成层 gen_config.lua，符合"只改脚本不整包"策略）：
#     - bufferSize：开源 mt76 机型（wr1200js / 小米4A千兆 / 23.05 K2P mt7615e / ezviz /
#         zte_e8821）512→16（每连接缓冲 512KB→16KB，RSS 大降且留足吞吐余量）；
#         **18.06 K2P（闭源 mt7615d / mt_wifi）维持 512→4**：实测该驱动另吃 ~20MB
#         不可回收 slab，MemAvailable 仅 17~20MB，先保守、待实测确认余量后再放开；
#     - connIdle：开源 mt76 机型保持默认 300（避免 SSH/WS/游戏心跳等长连接被误断）；
#         18.06 K2P 维持 120（更快回收空闲连接，省得很紧的余量）；
#     - handshake 4 / uplinkOnly 2 / downlinkOnly 5：维持默认或更紧。
#   代价：吞吐略降（CPU 换内存），家用无感；mux/多连接场景收益最大。
#   兼容性：helloworld master 与 pin 的 a201839 两个版本的 gen_config.lua 均
#   含 "local Xray = {" 且均无 policy 字段（2026-11-04 逐一核实），注入点稳定。
#   兜底：已含 bufferSize 则跳过（幂等）；找不到锚点则报错退出，绝不瞎写。
#   门控机型：128MB 内存 + 跑 xray 的机型（ezviz / k2p / wr1200js / 小米4A千兆 / zte_e8821）。
#   分支分叉：k2p.config 由 IS_K2P_1806 判定（SOURCE_BRANCH=openwrt-18.06* → 4KB/120s；
#   23.05 → 16KB/300s），同一 config 名不会串。
# ---------------------------------------------------------------------------
if echo "${TARGET_CONFIG:-}" | grep -qE '^(ezviz_cs-w3-wd1200g|k2p|wr1200js|zte_e8821|xiaomi_mi-router-4a-gigabit)\.config$'; then
  echo "==> [16c] ${TARGET_CONFIG%%.config}：注入 xray bufferSize 内存瘦身"
  GEN="package/helloworld/luci-app-ssr-plus/root/usr/share/shadowsocksr/gen_config.lua"
  if [ ! -f "$GEN" ]; then
    echo "  !! 错误：找不到 $GEN（helloworld clone/pin 失败？）"; exit 1
  fi
  # 分支差异化：18.06 K2P 闭源 mt7615d（mt_wifi）不可回收 slab 大、余量紧，暂维持 4KB/120s；
  # 其余（含 23.05 K2P 开源 mt7615e）跟随 16KB/300s。
  if [ "$IS_K2P_1806" = "1" ]; then
    XRAY_BUF=4; XRAY_IDLE=120
    echo "  分支策略：18.06 K2P（闭源 mt7615d，内存余量紧）→ bufferSize=4KB connIdle=120s（保守，待实测后再放开）"
  else
    XRAY_BUF=16; XRAY_IDLE=300
    echo "  分支策略：开源 mt76 机型（含 23.05 K2P mt7615e）→ bufferSize=16KB connIdle=300s"
  fi
  python3 - "$GEN" "$XRAY_BUF" "$XRAY_IDLE" <<'PYEOF'
import sys
p, buf, idle = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(p, encoding="utf-8").read()
if "bufferSize" in s:
    print("  gen_config.lua 已含 bufferSize，跳过注入")
    sys.exit(0)
anchor = "local Xray = {"
if s.count(anchor) != 1:
    print("  !! 错误：锚点 'local Xray = {' 出现 %d 次（预期 1），放弃写入" % s.count(anchor))
    sys.exit(1)
policy = """local Xray = {
	-- 内存保险（r6220 云编译 [16c] 注入）：每连接缓冲 512KB→%sKB，空闲连接 %ss
	policy = {
		levels = {
			["0"] = {
				handshake = 4,
				connIdle = %s,
				uplinkOnly = 2,
				downlinkOnly = 5,
				bufferSize = %s
			}
		}
	},""" % (buf, idle, idle, buf)
s2 = s.replace(anchor, policy, 1)
open(p, "w", encoding="utf-8").write(s2)
print("  patched %s: policy.levels[0].bufferSize=%s connIdle=%s" % (p, buf, idle))
PYEOF
  [ $? -ne 0 ] && { echo "  !! 错误：gen_config.lua 补丁失败"; exit 1; }
  grep -n -A 3 "bufferSize" "$GEN" | head -12 | sed 's/^/     /'
else
  echo "==> [16c] 非 ezviz/k2p/wr1200js/zte_e8821/小米4A千兆 机型，跳过 xray bufferSize 注入"
fi

# ---------------------------------------------------------------------------
# [16d] 启用 BBR 拥塞控制（kmod-tcp-bbr 由各自 config 提供）
#   代理链路（xray → VPS）的 TCP 提质：BBR 抗丢包/跨洋链路明显优于 cubic。
#   差异化下发（按机型内核条件）：
#     k2p      —— default_qdisc=fq + bbr（NET_SCH_FQ 已由 mt7615d KCONFIG 强制内建）
#     wr1200js —— 仅 bbr（MT7621 双核，qdisc 保持默认 fq_codel；内核未必编了
#                 纯 fq，不写 default_qdisc 避免指向不存在的 qdisc；BBR 自带
#                 pacing，不依赖 fq）；小米 4A 千兆版同（同 SoC/同开源 mt76）。
#   双保险下发：
#     a) files/etc/sysctl.d/99-bbr.conf —— /etc/init.d/sysctl 每次开机加载
#     b) files/etc/uci-defaults/99-tcp-bbr —— 首启追加到 /etc/sysctl.conf
#        （grep 幂等，重复执行无害）
if echo "${TARGET_CONFIG:-}" | grep -qE '^(k2p|wr1200js|xiaomi_mi-router-4a-gigabit)\.config$'; then
  echo "==> [16d] ${TARGET_CONFIG%%.config}：注入 BBR sysctl"
  mkdir -p files/etc/sysctl.d files/etc/uci-defaults
  if [ "$IS_K2P_1806" = "1" ]; then
    # 18.06-k5.4：闭源 mt7615d 的 KCONFIG 强制 NET_SCH_FQ 内建，fq qdisc 一定在 → 一起开
    BBR_LINES="net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr"
    BBR_TAG="fq + bbr"
  else
    # 23.05 开源 mt76 / wr1200js：不保证内核编了 fq qdisc，只写 bbr（BBR 自带 pacing，
    # 4.13+ 不依赖 fq；写 default_qdisc=fq 会在缺 fq 时开机 sysctl 失败、qdisc 回落默认）
    BBR_LINES="net.ipv4.tcp_congestion_control=bbr"
    BBR_TAG="bbr only (qdisc stays default)"
  fi
  printf '# BBR for proxy throughput (r6220 云编译 [16d] 注入)\n%b\n' "$BBR_LINES" > files/etc/sysctl.d/99-bbr.conf
  cat > files/etc/uci-defaults/99-tcp-bbr <<BBR_UCI
#!/bin/sh
# 兜底：把 BBR sysctl 追加进 /etc/sysctl.conf（幂等；$BBR_TAG）
if ! grep -q "tcp_congestion_control=bbr" /etc/sysctl.conf 2>/dev/null; then
  printf '\n# BBR for proxy throughput (diy [16d])\n${BBR_LINES}\n' >> /etc/sysctl.conf
fi
exit 0
BBR_UCI
  chmod +x files/etc/uci-defaults/99-tcp-bbr
  echo "  已注入 files/etc/sysctl.d/99-bbr.conf + files/etc/uci-defaults/99-tcp-bbr（$BBR_TAG）"
  echo "  --- 99-bbr.conf 内容 ---"
  sed 's/^/     /' files/etc/sysctl.d/99-bbr.conf
else
  echo "==> [16d] 非 k2p/wr1200js/小米4A千兆 机型，跳过 BBR sysctl 注入"
fi

# ---------------------------------------------------------------------------
# [17] A3004NS-dual：启用 MT7621 PPE 硬件 offload（nf_flow_table 硬件卸载路径）
#   只对本机型生效：TARGET_CONFIG 由 workflow 的 DIY-P2 步骤注入矩阵机型名，
#   为空或不含 a3004ns 时整段跳过，绝不污染其它机型（其它机型可能没有
#   xt_FLOWOFFLOAD，硬写 flow_offloading 会让 fw3 启动时报 target 不存在）。
#
#   内核侧前提（config 已保证）：
#     kmod-ipt-offload=y → 提供 xt_FLOWOFFLOAD（含 --hw 参数）
#     kmod-nf-flow=y    → KCONFIG 同时置位 CONFIG_NF_FLOW_TABLE 与
#                         CONFIG_NF_FLOW_TABLE_HW，缺 NF_FLOW_TABLE_HW 时
#                         fw3 的 --hw 会退化/报错，硬件卸载不成立
#   驱动侧前提（本分支默认即有）：
#     CONFIG_NET_RALINK_OFFLOAD=y（Kconfig 里 def_bool NET_RALINK_SOC +
#     depends on NET_RALINK_MT7621），实现见 ralink/mtk_offload.c
#
#   下发侧落两处，互为备份：
#     a) files/etc/uci-defaults/99-a3004ns-hw-offload —— 首次启动写 uci，
#        sysupgrade 保留旧 /etc/config 时也能补齐（脚本执行后自动删除）
#     b) 直接补丁 firewall 包的默认 firewall.config —— 首次刷入即带好选项，
#        不依赖 uci-defaults 的执行时机
#   23.05 的 K2P（IS_K2P_2305）不走这条线：23.05 的 ramips 内核树里没有
#   ralink/mtk_offload.c（只有 gsw/mtk_eth_soc，无 PPE flowtable offload 钩子），
#   硬写 flow_offloading_hw 会让 nft flowtable 的 offload 标志初始化失败 → fw4 整体
#   起不来。改走下方 elif 分支：只开软件 flow offloading（nf_flow_table + nft flowtable），
#   经 uci-defaults 写 firewall4 的 @defaults[0].flow_offloading=1（不碰 fw3 的
#   firewall.config —— 23.05 那棵树里该文件属于 firewall3 包，不是实际生效的配置）。
# ---------------------------------------------------------------------------
if { echo "${TARGET_CONFIG:-}" | grep -qiE 'a3004ns|wr1200js|xiaomi_mi-router-4a-gigabit'; } || [ "$IS_K2P_1806" = "1" ]; then
  echo "==> [17] 注入硬件 offload（$TARGET_CONFIG）：fw3 flow_offloading_hw=1"

  FW_CONF="package/network/config/firewall/files/firewall.config"
  if [ -f "$FW_CONF" ]; then
    python3 - "$FW_CONF" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
if "flow_offloading" in s:
    print("  firewall.config 已含 flow_offloading，跳过补丁")
else:
    lines = s.split("\n")
    out, done = [], False
    for ln in lines:
        out.append(ln)
        if not done and ln.strip() == "config defaults":
            out.append("\toption flow_offloading\t\t1")
            out.append("\toption flow_offloading_hw\t1")
            done = True
    if not done:
        print("  !! 未找到 'config defaults' 段，firewall.config 未修改")
        sys.exit(0)
    open(p, "w", encoding="utf-8").write("\n".join(out))
    print("  patched %s: defaults 段加入 flow_offloading / flow_offloading_hw" % p)
PYEOF
  else
    echo "  (skip firewall.config 补丁：未找到 $FW_CONF，可能不是 firewall3 分支)"
  fi

  mkdir -p files/etc/uci-defaults
  cat > files/etc/uci-defaults/99-a3004ns-hw-offload <<'UCIEOF'
#!/bin/sh
# A3004NS-dual 首次启动：启用 MT7621 PPE 硬件 offload
# 由 r6220 云编译 diy-part2.sh 第 17 段注入，执行一次后自动删除。
# 说明：flow_offloading 是 flow_offloading_hw 的前置开关，两个都必须写。
# 校验：只有内核真的带 nf_flow_table_hw（内建或 .ko）才启用，
#       否则 fw3 下发 `-j FLOWOFFLOAD --hw` 会失败并让防火墙启动报错。
#       判据用 modules.builtin / modules.dep —— 比 /sys/module 可靠
#       （内建模块不一定有 /sys/module 项，误判会导致功能静默不生效）。
_KV=$(uname -r)
if ! grep -q "nf_flow_table_hw" "/lib/modules/$_KV/modules.builtin" 2>/dev/null && \
   ! grep -q "nf_flow_table_hw" "/lib/modules/$_KV/modules.dep" 2>/dev/null; then
	logger -t hw-offload "内核未带 nf_flow_table_hw，跳过硬件 offload（不影响正常上网）"
	exit 0
fi
uci -q get firewall.@defaults[0] >/dev/null 2>&1 || exit 0
uci -q set firewall.@defaults[0].flow_offloading='1'
uci -q set firewall.@defaults[0].flow_offloading_hw='1'
uci -q commit firewall
logger -t hw-offload "已启用 flow_offloading + flow_offloading_hw"
exit 0
UCIEOF
  chmod +x files/etc/uci-defaults/99-a3004ns-hw-offload
  echo "  已注入 /etc/uci-defaults/99-a3004ns-hw-offload（首次启动写入 uci 并 commit）"
elif [ "$IS_K2P_2305" = "1" ]; then
  # ---------------------------------------------------------------------------
  # 23.05 的 K2P：fw4 + 软件 flow offloading（nft flowtable，不带 offload 标志）
  #   - 内核侧由 23.05 默认的 kmod-nft-offload（firewall4 DEPENDS）保证：
  #       CONFIG_NF_FLOW_TABLE + CONFIG_NF_FLOW_TABLE_INET + CONFIG_NFT_FLOW_OFFLOAD
  #     （nf_flow_table 模块随 firewall4 必然存在，故本脚本不做模块探测）
  #   - 只写 flow_offloading=1，**不写** flow_offloading_hw：
  #     23.05 ramips 没有 PPE offload 钩子，offload 标志会让 nft 规则加载失败。
  #   - 落 uci-defaults（首启执行一次后自动删除）；sysupgrade 保留 /etc/config 时
  #     若用户没关 flow_offloading，本脚本因值已为 1 而幂等。
  # ---------------------------------------------------------------------------
  echo "==> [17] 23.05 K2P：注入 fw4 软件 flow offloading（不启用硬件 offload）"
  mkdir -p files/etc/uci-defaults
  cat > files/etc/uci-defaults/99-k2p-flowoffload <<'UCIEOF'
#!/bin/sh
# K2P（openwrt-23.05 / firewall4）首次启动：启用软件 flow offloading
# 由 r6220 云编译 diy-part2.sh 第 17 段注入，执行一次后由 OpenWrt 自动删除。
# 只开软件 flowtable（nf_flow_table + nft flowtable）。**不要**加
# flow_offloading_hw：23.05 的 ramips 内核没有 ralink PPE offload 钩子，
# offload 标志会让 nft 的 flowtable 规则加载失败，导致防火墙整体起不来。
uci -q get firewall.@defaults[0] >/dev/null 2>&1 || exit 0
uci -q set firewall.@defaults[0].flow_offloading='1'
uci -q delete firewall.@defaults[0].flow_offloading_hw 2>/dev/null
uci -q commit firewall
logger -t flowoffload "已启用 fw4 软件 flow offloading（不启用 hw offload）"
exit 0
UCIEOF
  chmod +x files/etc/uci-defaults/99-k2p-flowoffload
  echo "  已注入 /etc/uci-defaults/99-k2p-flowoffload（首启写入 firewall.@defaults[0].flow_offloading=1）"
else
  echo "==> [17] 非 16MB 有线/开源自带无线机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过硬件 offload 注入"
fi

# ---------------------------------------------------------------------------
# [18] K2P：把 DEVICE_PACKAGES 从 MTK 闭源 mt_wifi 换成开源 mt76（mt7615e）
# ---------------------------------------------------------------------------
# 背景：本分支 mt7621.mk 里 K2P 的定义是
#     define Device/phicomm_k2p
#       IMAGE_SIZE := 15744k
#       DEVICE_PACKAGES := kmod-mt7615d luci-app-mtwifi -wpad-openssl
#     endef
# kmod-mt7615d 是 MTK 闭源 mt_wifi.ko（wireless-extensions 私有 ioctl）：
#   - 体积：mt_wifi.ko 源码 271 个 .c/12.6MB，编出来约 3.5MB，进 squashfs ≈1.05MB，
#     再加内嵌 firmware 0.58MB，比开源方案多 ~0.85MB；
#   - 配网：不进 cfg80211，LuCI 原生「无线」页是空的，只能用 luci-app-mtwifi 私有页；
#   - 维护：升内核/换分支即失效。
# 开源方案：DTS 里本来就写好了 mt76 节点（mt7621_phicomm_k2p.dts:97-101）
#     &pcie0 { mt76@0,0 { compatible="mediatek,mt76";
#                          mediatek,mtd-eeprom = <&factory 0x0>; }; };
#   与 21.02 官方 K2P 支持逐字节相同，DEVICE_PACKAGES 也就是
#     kmod-mt7615e kmod-mt7615-firmware
# 保留 -wpad-openssl：K2P 家里只需要 WPA2-PSK，由 config 里显式选 wpad-basic（更省）。
#
# ⚠️ 为什么改 mt7621.mk 而不是在 config 里压 =n：
#   DEVICE_PACKAGES 会被 include/target.mk 并入 DEFAULT_PACKAGES，最终以
#   「默认 y」的身份参与 kconfig 求解；config 里的 =n 在 defconfig 阶段会被翻回，
#   只有改掉源头（这一行）才彻底。
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# ⚠️ 2026-11-04 实机结论：开源 mt76（2021-10-23.1 树）对 MT7615D 单芯片 DBDC 的
#   热重启处理有 bug —— 首启无线正常，系统内 reboot 后 radio1 的 phy 消失、
#   radio0 hostapd 起超时（HOSTAPD_START_FAILED），只能断电冷启动恢复。
#   故本段【默认停用】，K2P 回到上游闭源 kmod-mt7615d（mt_wifi 5.1.0.0，
#   热重启处理成熟）。需要切回开源方案时：CI 触发时带 K2P_OPEN_MT76=1。
#
# 23.05 分支（IS_K2P_2305）：上游 K2P 本来就是开源 mt7615e（mt76 2024-04-03，
#   DEVICE_PACKAGES := kmod-mt7615-firmware -uboot-envtools），不需要换驱动；这里
#   只补 **`-wpad-openssl`**：
#     mt7621 subtarget 的 target.mk 有 DEFAULT_PACKAGES += wpad-openssl，
#     那是「默认 y」身份，config 里写 wpad-openssl=n 会被 defconfig 翻回，
#     与 config 选的 wpad-basic-openssl 撞同一个 PROVIDES（wpad）→ 打包期冲突。
#     OpenWrt 的 include/target.mk 会把 DEVICE_PACKAGES 里的 `-pkg` 从默认列表
#     filter-out，所以给设备块补一个 -wpad-openssl 才是源头解法。
# ---------------------------------------------------------------------------
if [ "$IS_K2P_2305" = "1" ]; then
  echo "==> [18] K2P(23.05)：DEVICE_PACKAGES 补 -wpad-openssl（把默认 wpad-openssl 换成 wpad-basic-openssl）"
  MK="target/linux/ramips/image/mt7621.mk"
  if [ ! -f "$MK" ]; then
    echo "  !! 错误：找不到 $MK"
    exit 1
  fi
  python3 - "$MK" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
key = "define Device/phicomm_k2p\n"
i = s.find(key)
if i < 0:
    print("  !! 错误：%s 里找不到 %s（23.05 应有该设备块）" % (p, key.strip())); sys.exit(1)
j = s.find("\nendef", i)
if j < 0:
    print("  !! 错误：phicomm_k2p 块未闭合（缺 endef）"); sys.exit(1)
block = s[i:j]
# 上游必须是开源 firmware 写法；不是就终止（说明分支结构变了，不能盲改）
if "kmod-mt7615-firmware" not in block:
    print("  !! 错误：23.05 的 phicomm_k2p 设备块里没有 kmod-mt7615-firmware —— 分支结构变了"); sys.exit(1)
m = re.search(r"^(\s*DEVICE_PACKAGES\s*:?=.*)$", block, re.M)
if not m:
    print("  !! 错误：phicomm_k2p 块内找不到 DEVICE_PACKAGES 行"); sys.exit(1)
line = m.group(1)
if "-wpad-openssl" in line.split():
    print("  已含 -wpad-openssl，跳过（幂等）：%s" % line.strip())
else:
    newline = line.rstrip() + " -wpad-openssl"
    block2 = block[:m.start(1)] + newline + block[m.end(1):]
    s = s[:i] + block2 + s[j:]
    # 自检：define/endef 数量不变（不能把 mk 语法改坏）
    d1, e1 = len(re.findall(r"^define ", s, re.M)), len(re.findall(r"^endef", s, re.M))
    if d1 != e1:
        print("  !! 错误：define/endef 数量不平衡 %s/%s，放弃写入" % (d1, e1)); sys.exit(1)
    open(p, "w", encoding="utf-8").write(s)
    print("  patched %s: %s -> %s" % (p, line.strip(), newline.strip()))
PYEOF
  [ $? -ne 0 ] && { echo "  !! 错误：23.05 K2P 的 DEVICE_PACKAGES 补丁失败"; exit 1; }
  echo "  当前 K2P 定义："
  grep -n -A 8 "define Device/phicomm_k2p$" "$MK" | sed 's/^/     /'
elif [ "${K2P_OPEN_MT76:-0}" = "1" ] && [ "$IS_K2P_1806" = "1" ]; then
  echo "==> [18] K2P：DEVICE_PACKAGES 换成开源 mt76（kmod-mt7615e + firmware）"
  MK="target/linux/ramips/image/mt7621.mk"
  if [ ! -f "$MK" ]; then
    echo "  !! 错误：找不到 $MK"
    exit 1
  fi
  # 只改 K2P 那一块里的那一行（该行的旧值在全文件里唯一，故直接全局替换是安全的）
  if grep -q "DEVICE_PACKAGES := kmod-mt7615d luci-app-mtwifi -wpad-openssl" "$MK"; then
    python3 - "$MK" <<'PYEOF'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = "DEVICE_PACKAGES := kmod-mt7615d luci-app-mtwifi -wpad-openssl"
new = "DEVICE_PACKAGES := kmod-mt7615e kmod-mt7615-firmware -wpad-openssl"
n = s.count(old)
s = s.replace(old, new)
open(p, "w", encoding="utf-8").write(s)
print("  patched %s: %d 处 DEVICE_PACKAGES 改为开源 mt76" % (p, n))
PYEOF
  elif grep -q "DEVICE_PACKAGES := kmod-mt7615e kmod-mt7615-firmware" "$MK"; then
    echo "  mt7621.mk 已是开源 mt76 写法，跳过"
  else
    echo "  !! 警告：K2P 的 DEVICE_PACKAGES 既不是闭源也不含开源写法，请人工核对："
    grep -n -A 6 "define Device/phicomm_k2p" "$MK" | sed 's/^/     /'
  fi
  echo "  当前 K2P 定义："
  grep -n -A 6 "define Device/phicomm_k2p" "$MK" | sed 's/^/     /'
else
  echo "==> [18] 跳过开源 mt76 替换（K2P 默认走闭源 mt7615d；要切回开源请带 K2P_OPEN_MT76=1）"
fi

# ===========================================================================
# 19) K2P(16M)：firmware 起点 0xa0000 -> 0x50000（弃用原厂 permanent_config）
# ---------------------------------------------------------------------------
# 上游 mt7621_phicomm_k2p.dts 的分区表：
#   0x00000 u-boot(192K) | 0x30000 u-boot-env(64K) | 0x40000 factory(64K)
#   0x50000 permanent_config(320K, read-only) | 0xa0000 firmware(15744K)
# 本机已不是原厂固件、不再回原厂，permanent_config 没有用途，把这段并入 firmware：
#   0x50000 firmware(16064K)，0x50000 + 0xfb0000 = 0x1000000(16MiB)
# IMAGE_SIZE 必须同步 15744k -> 16064k，且与 DTS 精确一致（写大会 check-size 失败，
# 镜像静默不产出；写小则白丢空间）。
#
# ⚠️ 前提：bootloader 认的 firmware 起始偏移也必须是 0x50000。若 bootloader 固定从
#    0xa0000 加载，本固件刷入后起不来（用 bootloader 的 web 恢复回滚即可，不会变砖）。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^k2p\.config$'; then
  echo "==> [19] K2P(16M)：firmware 起点 0xa0000 -> 0x50000，IMAGE_SIZE -> 16064k"
  K2P_DTS="target/linux/ramips/dts/mt7621_phicomm_k2p.dts"
  K2P_MK="target/linux/ramips/image/mt7621.mk"
  for f in "$K2P_DTS" "$K2P_MK"; do
    if [ ! -f "$f" ]; then
      echo "  !! 错误：找不到 $f"
      exit 1
    fi
  done

  if [ "$IS_K2P_2305" = "1" ]; then
    # 23.05 的 K2P DTS 是 **DSA 形态**（&gmac0 / &gmac1 / &mdio ethphy4 / &switch0 ports /
    # wifi@0,0 nvmem-cells），仓库里的 scripts/mt7621_phicomm_k2p_noperm.dts 是 18.06 的
    # **swconfig 形态**，整文件覆盖会让 23.05 的网口/交换机全废 —— 只能在原文件里改分区表。
    python3 - "$K2P_DTS" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
if "reg = <0x50000 0xfb0000>" in s and "permanent_config" not in s:
    print("  DTS 已是 noperm 布局，跳过（幂等）")
    sys.exit(0)
pat = re.compile(
    r'\n\t+partition@50000 \{\n\t+label = "permanent_config";\n\t+reg = <0x50000 0x50000>;\n\t+read-only;\n\t+\};\n\n'
    r'\t+partition@a0000 \{\n\t+compatible = "denx,uimage";\n\t+label = "firmware";\n\t+reg = <0xa0000 0xf60000>;\n\t+\};')
new = ('\n\t\t\tpartition@50000 {\n'
       '\t\t\t\tcompatible = "denx,uimage";\n'
       '\t\t\t\tlabel = "firmware";\n'
       '\t\t\t\treg = <0x50000 0xfb0000>;\n'
       '\t\t\t};')
s2, n = pat.subn(new, s, count=1)
if n != 1:
    print("  !! 错误：23.05 DTS 的分区片段与预期不符（匹配 %d 处），请人工核对" % n)
    sys.exit(1)
if "permanent_config" in s2 or "reg = <0x50000 0xfb0000>" not in s2:
    print("  !! 错误：改写后 DTS 自检失败（permanent_config 残留或 firmware 分区未生效）")
    sys.exit(1)
# 顺带确认 DSA 锚点仍在（防整文件被换错）
for must in ("&gmac0 {", "&gmac1 {", "&switch0 {", "mediatek,mt76"):
    if must not in s2:
        print("  !! 错误：改写后 DTS 缺少 DSA/mt76 锚点 %r" % must)
        sys.exit(1)
open(p, "w", encoding="utf-8").write(s2)
print("  patched %s: permanent_config 删除，firmware -> reg <0x50000 0xfb0000>（DSA/mt76 原样保留）" % p)
PYEOF
    [ $? -ne 0 ] && { echo "  !! 错误：23.05 K2P 的 DTS 分区改写失败"; exit 1; }
  else
    cp ../scripts/mt7621_phicomm_k2p_noperm.dts "$K2P_DTS"
    echo "  已覆盖 $K2P_DTS（删除 permanent_config，firmware reg = <0x50000 0xfb0000>）"
  fi

  python3 - "$K2P_MK" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
m = re.search(r'(define Device/phicomm_k2p\n.*?^endef)', s, re.S | re.M)
if not m:
    print("  !! 错误：mt7621.mk 里找不到 define Device/phicomm_k2p 块")
    sys.exit(1)
blk = m.group(1)
if "IMAGE_SIZE := 16064k" in blk:
    print("  IMAGE_SIZE 已是 16064k，跳过")
elif "IMAGE_SIZE := 15744k" in blk:
    s = s.replace(blk, blk.replace("IMAGE_SIZE := 15744k", "IMAGE_SIZE := 16064k"), 1)
    open(p, "w", encoding="utf-8").write(s)
    print("  patched %s: IMAGE_SIZE 15744k -> 16064k" % p)
else:
    print("  !! 错误：phicomm_k2p 块里的 IMAGE_SIZE 既不是 15744k 也不是 16064k")
    print(blk)
    sys.exit(1)
PYEOF

  echo "  DTS 分区校验："
  grep -n -B 1 -A 4 'partition@50000' "$K2P_DTS" | sed 's/^/     /'
  echo "  设备定义校验："
  grep -n -A 6 'define Device/phicomm_k2p$' "$K2P_MK" | sed 's/^/     /'
else
  echo "==> [19] 非 K2P 16M 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 firmware 起点调整"
fi

# ===========================================================================
# 20) K2P(16M) 体积瘦身：给 luci-app-ngrokc 腾地方
# ---------------------------------------------------------------------------
# 加 ngrokc 的真实成本不止它自己：DEPENDS 有 +libstdcpp +libopenssl +zlib，
#   其中 libstdcpp 当前不在镜像里（≈700K 安装 / ≈300K squashfs），这才是大头。
# 空间从下面四处挤，都可逆、都能在日志里逐条核对：
#
#   ① 【不做任何 ssr-plus 依赖改动】—— 三轮实测对比得出的结论，别再动它
#        2026-11-01 事故链（都是 k2p 这一轮瘦身引起的，记录防复发）：
#          · run 41278586363（c1db76d，ssr-plus 依赖原样，vssr 在树里，无 ngrokc）
#              → 日志 0 次 recursive dependency，ssr-plus 正常进镜像 ✅
#          · run 41283679493（加了 ngrokc，**同时 sed 删掉了 +coreutils**）
#              → kconfig 报环，`CONFIG_PACKAGE_luci-app-ssr-plus` symbol 整个消失，
#                前端 + curl + libsodium + shadowsocks-libev-* 等 19 个包全丢，
#                镜像「瘦」768K，体积检查还报 OK —— 典型假成功 ❌
#          · run 41288545484（去掉 +coreutils 后重跑）
#              → **同一处仍报环**，证明删 +coreutils 根本没拆掉那条边 ❌
#        结论：环的**元凶就是「删掉 +coreutils」这个动作本身**，与 ngrokc 无关
#        （ngrokc 依赖只有 libstdcpp/libopenssl/zlib，不碰 iptables/coreutils）。
#        根因：coreutils 主包 `MENU:=1`、`install` 段只有 `true`，属子菜单容器型包；
#        metadata.pl 对它的处理方式会让 `+coreutils` 与 `+coreutils-base64`
#        组合出一条 `depends on PACKAGE_coreutils` 边，而 vssr 那边有
#        `select PACKAGE_coreutils` + `depends on PACKAGE_iptables`，一旦这条边
#        存在，`ssr-plus → coreutils ← vssr → iptables ← ssr-plus` 就闭合成环。
#        正确策略：**恢复上游 LUCI_DEPENDS 原样**（`+coreutils +coreutils-base64`），
#        让图退回到 run 41278586363 那个已验证成功的形状。
#        ❗ 也**不要**去删 luci-app-vssr 包目录：那是另一个方向的赌注 —— 删掉后
#          coreutils 可能失去唯一 select 来源，ssr-plus 反而因依赖不满足被丢弃。
#          已验证成功的形状不要动，这是最省事的确定性。
#   ② ssr-plus 的 +ip-full 改成 +ip-tiny（已实证安全，不是拍脑袋）
#        · 功能够用：`package/network/utils/iproute2/patches/170-ip_tiny.patch` 里
#            { "route",  do_iproute },
#            { "rule",   do_iprule  },
#          这两行**不在** `#ifndef IPROUTE2_TINY` 保护范围内，tiny 版原样保留 ——
#          正好是 tproxy 唯一要用的两条（ip rule add fwmark / ip route add local ... table）。
#          被裁掉的是 addrlabel / ntable / ntbl / netconf / nexthop / fou / l2tp / tap 等。
#        · 不会文件冲突：ip-tiny 与 ip-full 都用 ALTERNATIVES
#            ALTERNATIVES:=200:/sbin/ip:/usr/libexec/ip-tiny
#            ALTERNATIVES:=300:/sbin/ip:/usr/libexec/ip-full
#          真身装在 /usr/libexec，/sbin/ip 是 alternatives 符号链接 → 两者共存也不会
#          触发 check_data_file_clashes；只装 tiny 时 /sbin/ip 直接指向 ip-tiny。
#        · 收益：ip-full 独占的 libbpf0 + libelf1 一并消失（LIBBPF_FORCE=off）。
#        → 省 ≈130K squashfs（ip 二进制本身只差 ~110K，libbpf0+libelf1 约 ~80K）
#   ③ mt7621 target.mk 的 FEATURES 去掉 nand
#        FEATURES+=nand 会让 include/target.mk 把 ubi-utils 塞进 DEFAULT_PACKAGES，
#        所以 .config 写 CONFIG_PACKAGE_ubi-utils=n 会被 select 覆盖回 =y（上一版实测确认）。
#        K2P 是 16MB SPI NOR、没有 UBI 卷，去掉无副作用。
#        → 省 ≈50K squashfs
#   ④ kmod-mppe 显式关掉（PPPoE 不需要 MPPE，那是 PPTP/VPN 的加密）
#        → 省 ≈12K squashfs
#
# ⚠️ ②③④ 合起来只有 ≈190K，**不够覆盖 ngrokc 的 ≈400K**（libstdcpp 是大头）。
#    差额靠 k2p.config 里的 squashfs 块大小 256k→1024k 补（预期省 500~1200K，
#    见 config-18.06/k2p.config 的「镜像」段），这一项零功能代价、不砍任何包。
#    ❗ 注意：run 41283679493 报出的「镜像 14592K / overlay 1471K」**不是真实瘦身成果**，
#       那轮因为上面的 kconfig 环丢了整个 ssr-plus（19 个包），数字虚高。
#       真实数字必须等本刀修好、ssr-plus 回到镜像之后再取。
#    ❗ kmod-mppe 写 =n 目前仍未生效（镜像里还在），说明它被 kmod-ppp/pppoe 侧 select
#       拉回；只有 ≈12K，暂不为它折腾，等体积实在不够再动。
# ⚠️ 顺序前提：本段必须在 `make defconfig` 之前跑（diy-part2 正好在 feeds install
#    之后、defconfig 之前），否则依赖变更不生效。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^(k2p|ezviz_cs-w3-wd1200g|wr1200js|zte_e8821|xiaomi_mi-router-4a-gigabit)\.config$'; then
  echo "==> [20] 小闪存 16M 机型体积瘦身（${TARGET_CONFIG}）：为 luci-app-ngrokc 腾空间"
  SSRP_MK="package/helloworld/luci-app-ssr-plus/Makefile"
  MT7621_TMK="target/linux/ramips/mt7621/target.mk"

  if [ -f "$SSRP_MK" ]; then
    # ① 不动 ssr-plus 的 coreutils 依赖（见上方 ① 的三轮实测对比）
    #    这里只做一件事：确认它仍是上游原样，防止将来上游改了我们还蒙在鼓里。
    if grep -q '+coreutils +coreutils-base64' "$SSRP_MK"; then
      echo "  ① ssr-plus 依赖保持上游原样（+coreutils +coreutils-base64），kconfig 图与成功轮一致"
    else
      echo "  ① !! 警告：$SSRP_MK 的 coreutils 依赖与预期不同，请人工核对："
      grep -nE '\+coreutils' "$SSRP_MK" | sed 's/^/       /'
    fi

    # ② ip-full -> ip-tiny（tproxy 只用 ip rule / ip route，tiny 版保留）
    sed -i 's/+ip-full /+ip-tiny /' "$SSRP_MK"

    echo "  已改 $SSRP_MK 依赖，结果："
    grep -nE '\+coreutils|\+ip-tiny|\+ip-full' "$SSRP_MK" | head -4 | sed 's/^/     /'
    # 硬校验：coreutils-base64 必须在（订阅解析要用 base64），ip-full 必须已被换掉
    grep -q '+coreutils-base64' "$SSRP_MK" \
      || { echo "  !! 失败：+coreutils-base64 丢了，订阅解析会缺 base64 命令"; exit 1; }
    if grep -qE '\+ip-full(\s|$)' "$SSRP_MK"; then
      echo "  !! 失败：+ip-full 仍存在（sed 未生效）"; exit 1
    fi
    echo "  OK：coreutils 依赖保持上游原样、+ip-tiny 已替换 +ip-full"
  else
    echo "  !! 错误：找不到 $SSRP_MK"
    exit 1
  fi

  if [ -f "$MT7621_TMK" ]; then
    if grep -q '^FEATURES+=nand ramdisk rtc usb minor' "$MT7621_TMK"; then
      sed -i 's/^FEATURES+=nand ramdisk rtc usb minor/FEATURES+=ramdisk rtc usb minor/' "$MT7621_TMK"
      echo "  $MT7621_TMK：FEATURES 去掉 nand（避免 DEFAULT_PACKAGES 拉入 ubi-utils）"
    else
      echo "  $MT7621_TMK：FEATURES 行与预期不符，跳过（需人工核对）"
    fi
    grep -n '^FEATURES+=' "$MT7621_TMK" | sed 's/^/     /'
  fi
  # 注：ipq40xx 的 nand 特性 / 强制包剔除不在这里做 —— 18.06 的 ipq40xx 用的是
  #     target/linux/ipq40xx/Makefile（旧布局，没有 target.mk），
  #     由本文件后面的第[21]段调用 scripts/patch-ipq40xx-slim.py 统一处理。
else
  echo "==> [20] 非小闪存 16M 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过体积瘦身"
fi

# ===========================================================================
# [21] ipq40xx 强制包瘦身 —— 专供萤石 CS-W3-WD1200G **原厂 16MB**
# ---------------------------------------------------------------------------
# target/linux/ipq40xx/Makefile 用 target 级 DEFAULT_PACKAGES 把一批包硬塞进
# 每台 ipq40xx 设备的镜像，这些包不在设备块的 DEVICE_PACKAGES 里，所以
# .config 里写 =n 是删不掉的（defconfig 之后依然并入镜像包列表）：
#   kmod-usb3 / kmod-usb-dwc3 / kmod-usb-dwc3-qcom  本机无 USB 口
#   e2fsprogs                                      本机不挂外置存储
#   wpad-openssl 与本 config 的 wpad-basic 互斥      不换会直接撞包
#   外加 FEATURES:=... nand                          SPI NOR 无 UBI 卷
# 详见 scripts/patch-ipq40xx-slim.py 头部注释。
#
# ⚠️ 只对**原厂 16MB** 那个 config 生效；23.05 的 -32m 机型不受影响。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^ezviz_cs-w3-wd1200g\.config$'; then
  IPQ_SLIM_PY="../scripts/patch-ipq40xx-slim.py"
  if [ -f "$IPQ_SLIM_PY" ]; then
    echo "==> [21] ipq40xx 强制包瘦身（萤石 W3 原厂 16MB）"
    python3 "$IPQ_SLIM_PY" || { echo "  !! 错误：ipq40xx 精简失败"; exit 1; }
  else
    echo "  !! 警告：缺少 $IPQ_SLIM_PY，跳过 ipq40xx 精简（镜像可能超分区或撞 wpad 包）"
  fi
else
  echo "==> [21] 非萤石 W3 原厂 16MB 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 ipq40xx 强制包瘦身"
fi

# ===========================================================================
# [22] 摘掉 opkg —— 专供萤石 CS-W3-WD1200G **原厂 16MB**
# ---------------------------------------------------------------------------
# opkg 在 18.06 是 include/target.mk 里 DEFAULT_PACKAGES 的硬编码项。
# 在 .config 里写 CONFIG_PACKAGE_opkg=n 没用：defconfig 会按默认值翻回 =y，
# 然后触发后面的 kconfig 反向校验（任何 =n 被翻回 =y 即判失败）。
# 所以只能从 target.mk 层面摘。
#
# 已用固件内的 opkg 元数据核实：
#   176 个包的 Depends 里没有任何一个依赖 opkg
#   luci-lib-ipkg 只依赖 libc + luci-base，不会把它拉回来
#   镜像组装走宿主侧 opkg-cl，摘掉目标端 opkg 不影响打包
# 收益：/bin/opkg 129.7 KiB + info 元数据，压缩后约 75 KiB
# 副作用：LuCI「软件包」页面失效（overlay 只有 ~150 KiB，本来也装不了东西）
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^ezviz_cs-w3-wd1200g\.config$'; then
  DROP_OPKG_PY="../scripts/patch-drop-opkg.py"
  if [ -f "$DROP_OPKG_PY" ]; then
    echo "==> [22] 摘除 opkg（萤石 W3 原厂 16MB，overlay 空间不足以装包）"
    python3 "$DROP_OPKG_PY" include/target.mk || { echo "  !! 错误：opkg 摘除失败"; exit 1; }
  else
    echo "  !! 警告：缺少 $DROP_OPKG_PY，opkg 将保留（多占约 75 KiB）"
  fi
elif echo "${TARGET_CONFIG:-}" | grep -qE '^wr1200js\.config$'; then
  # WR1200JS：用户明确要求「不要 dropbear、不要 opkg」，两者都在 DEFAULT_PACKAGES 里，
  # 只能从 target.mk 层面摘（.config 的 =n 会被 defconfig 翻回，触发反向校验失败）。
  # 代价：
  #   - 无 opkg   → 运行期装不了包，LuCI「软件包」页面失效（overlay 够用但无 CLI）
  #   - 无 dropbear → 无 SSH，只走 LuCI(uhttpd) 管理；failsafe 仅剩串口登录
  # 已核：luci 元包 LUCI_DEPENDS 不含这两者；18.06 无 luci-app-dropbear。
  DROP_OPKG_PY="../scripts/patch-drop-opkg.py"
  if [ -f "$DROP_OPKG_PY" ]; then
    echo "==> [22] 摘除 opkg + dropbear（WR1200JS，按用户要求只要 LuCI 管理）"
    DROP_DEFAULT_PKGS="opkg dropbear" python3 "$DROP_OPKG_PY" include/target.mk \
      || { echo "  !! 错误：默认包摘除失败"; exit 1; }
  else
    echo "  !! 警告：缺少 $DROP_OPKG_PY，opkg/dropbear 将保留（多占约 160 KiB 安装）"
  fi
elif [ "$IS_K2P_2305" = "1" ]; then
  # 23.05 K2P：用户明确要求全摘 dropbear + opkg（2026-12-23）。
  # 23.05 的 immortalwrt 在 include/target.mk 里把默认包分两块：
  #   DEFAULT_PACKAGES       → dropbear / opkg
  #   DEFAULT_PACKAGES.tweak → luci（元包）+ luci-app-opkg（「软件包」页）
  # 而 luci 元包 LUCI_DEPENDS 写死 +luci-app-opkg，后者 DEPENDS +opkg：
  # 只要留着 luci 元包，opkg 就一定会被依赖拉回来。因此三件一起处理：
  #   1) 摘 DEFAULT_PACKAGES 的 dropbear / opkg
  #   2) 摘 DEFAULT_PACKAGES.tweak 的 luci / luci-app-opkg
  #   3) config 里改选 luci-light（= luci-base + firewall + mod-admin-full +
  #      theme-bootstrap + proto-ppp + uhttpd ...，不依赖 opkg / luci-app-opkg）
  # ⚠️ luci-lib-ipkg 必须留着：luci-app-ssr-plus 的 subscribe.lua 开头
  #    `require "luci.model.ipkg"`，删了订阅功能直接报错；它只依赖 luci-base，
  #    不会把 opkg 拉回来。
  # 代价：无 SSH（只走 LuCI + 串口 failsafe）、无 opkg / 软件包页（运行期装不了包）。
  DROP_OPKG_PY="../scripts/patch-drop-opkg.py"
  if [ -f "$DROP_OPKG_PY" ]; then
    echo "==> [22] 摘除 dropbear + opkg + luci 元包/luci-app-opkg（23.05 K2P，按用户要求全摘）"
    DROP_DEFAULT_PKGS="opkg dropbear luci luci-app-opkg" python3 "$DROP_OPKG_PY" include/target.mk \
      || { echo "  !! 错误：默认包摘除失败"; exit 1; }
  else
    echo "  !! 警告：缺少 $DROP_OPKG_PY，opkg/dropbear/luci 将保留（多占约 180 KiB）"
  fi

  # 3) default-settings / default-settings-chn 的 Makefile 里写死 `DEPENDS:=+luci`：
  #    default-settings-chn 在 DEFAULT_PACKAGES.tweak 里，会经由
  #    default-settings(+luci) → luci 元包 → luci-app-opkg → opkg 把三者全拉回来
  #    （2026-12-23 首轮实测：target.mk 摘干净了，kconfig 解析后 opkg/luci/
  #     luci-app-opkg 仍是 =y）。改成 +luci-base（luci-light 已含，不会带 opkg）。
  DS_MK="package/emortal/default-settings/Makefile"
  if [ -f "$DS_MK" ]; then
    if grep -q 'DEPENDS:=+luci$' "$DS_MK"; then
      sed -i 's|DEPENDS:=+luci$|DEPENDS:=+luci-base|' "$DS_MK"
      echo "  default-settings Makefile: DEPENDS:=+luci → +luci-base（阻止把 luci 元包/opkg 拉回）"
    fi
    if grep -q 'DEPENDS:=+luci$' "$DS_MK"; then
      echo "  !! 错误：$DS_MK 里仍有 DEPENDS:=+luci，会拉回 luci 元包 → opkg"
      exit 1
    fi
  else
    echo "  !! 警告：未找到 $DS_MK（default-settings-chn 可能仍会拉回 luci 元包）"
  fi
else
  echo "==> [22] 非 ezviz/WR1200JS/23.05-K2P 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），保留 opkg/dropbear"
fi

# ===========================================================================
# [23] WR1200JS / 小米 4A 千兆版：DEVICE_PACKAGES 补 -wpad-openssl（把默认 wpad-openssl 换成 wpad-basic）
# ---------------------------------------------------------------------------
# 为什么必须改源码 mk 而不能只写 config：
#   target/linux/ramips/mt7621/target.mk 里有
#       DEFAULT_PACKAGES += kmod-crypto-hw-eip93 wpad-openssl swconfig
#   wpad-openssl 是「默认 y」身份；config 里写 wpad-openssl=n 会被 defconfig 翻回 =y，
#   与本 config 选中的 wpad-basic 撞同一个 PROVIDES（wpad），opkg 安装期报
#   check_data_file_clashes / 镜像里出现两份 hostapd。
#   小米 4A 千兆版与 WR1200JS 同属 mt7621，同样吃这个默认项，所以两台一起打。
#
# 手法：OpenWrt 的 include/target.mk 会把 DEFAULT_PACKAGES 里 "-pkg" 形式的项
#   用 filter-out 从最终列表中剔掉，所以只要在**设备块**的 DEVICE_PACKAGES 里出现
#   -wpad-openssl，默认列表里那个就会被摘掉 —— K2P 上游本来就是这么写的
#   （DEVICE_PACKAGES := kmod-mt7615d luci-app-mtwifi -wpad-openssl）。
#
# 与前面第 [6/7/8] 段的关系：那段已经把 youhua_wr1200js 的 kmod-usb3 /
#   kmod-usb-ledtrig-usbport 剔掉并把续行合并成单行，所以这里拿到的通常是
#   "  DEVICE_PACKAGES := kmod-mt7603 kmod-mt76x2" 这样一行；本段仍按「逻辑行」
#   处理（吃掉续行再拼），避免那段没跑时留下悬挂反斜杠。
# 小米 4A 千兆版上游 DEVICE_PACKAGES 就是单行 "kmod-mt7603 kmod-mt76x2"（无 USB 包）。
# 幂等：已含 -wpad-openssl 就跳过。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^(wr1200js|xiaomi_mi-router-4a-gigabit)\.config$'; then
  MK="target/linux/ramips/image/mt7621.mk"
  if [ -f "$MK" ]; then
    echo "==> [23] ${TARGET_CONFIG%.config}：DEVICE_PACKAGES 补 -wpad-openssl（换用 wpad-basic）"
    python3 - "$MK" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
devs = ["youhua_wr1200js", "xiaomi_mi-router-4a-gigabit"]
d1, e1 = len(re.findall(r"^define ", s, re.M)), len(re.findall(r"^endef", s, re.M))
for dev in devs:
    key = "define Device/" + dev
    i = s.find(key)
    if i < 0:
        print("  !! 错误：%s 里找不到 %s" % (p, key))
        sys.exit(1)
    j = s.find("\nendef", i)
    if j < 0:
        print("  !! 错误：%s 块未闭合（缺 endef）" % key)
        sys.exit(1)
    block = s[i:j]
    lines = block.split("\n")
    hit = False
    for idx, ln in enumerate(lines):
        if not re.match(r"^\s*DEVICE_PACKAGES\s*:?=", ln):
            continue
        hit = True
        end = idx
        while lines[end].rstrip().endswith("\\") and end + 1 < len(lines):
            end += 1
        merged = " ".join(x.rstrip().rstrip("\\").strip() for x in lines[idx:end + 1])
        merged = re.sub(r"\s+", " ", merged).strip()
        if "-wpad-openssl" in merged.split():
            print("  [%s] 已含 -wpad-openssl，跳过（幂等）：%s" % (dev, merged))
            break
        newline = "  " + merged + " -wpad-openssl"
        lines[idx:end + 1] = [newline]
        print("  [%s] before: %s" % (dev, merged))
        print("  [%s] after : %s" % (dev, newline.strip()))
        break
    if not hit:
        lines.insert(1, "  DEVICE_PACKAGES := -wpad-openssl")
        print("  [%s] 块内无 DEVICE_PACKAGES 行，已插入：DEVICE_PACKAGES := -wpad-openssl" % dev)
    s = s[:i] + "\n".join(lines) + s[j:]

d2, e2 = len(re.findall(r"^define ", s, re.M)), len(re.findall(r"^endef", s, re.M))
if (d1, e1) != (d2, e2):
    print("  !! 错误：define/endef 数量变化 %s -> %s，放弃写入" % ((d1, e1), (d2, e2)))
    sys.exit(1)
for dev in devs:
    key = "define Device/" + dev
    k = s.find(key)
    if "-wpad-openssl" not in s[k:s.find("\nendef", k)]:
        print("  !! 错误：写入后 %s 块内仍无 -wpad-openssl" % dev)
        sys.exit(1)

open(p, "w", encoding="utf-8").write(s)
print("  patched %s: %s 均已排除 wpad-openssl" % (p, " / ".join(devs)))
PYEOF
    [ $? -ne 0 ] && { echo "  !! 错误：${TARGET_CONFIG%.config} 的 DEVICE_PACKAGES 补丁失败"; exit 1; }
    grep -n -A 7 'define Device/youhua_wr1200js' "$MK" | sed 's/^/     /'
    grep -n -A 7 'define Device/xiaomi_mi-router-4a-gigabit' "$MK" | sed 's/^/     /'
  else
    echo "  !! 错误：找不到 $MK"
    exit 1
  fi
else
  echo "==> [23] 非 WR1200JS/小米4A千兆 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 wpad-openssl 排除"
fi

# [24] K2P：闭源 mt_wifi 开机自动拉起接口（修复"重启后无线回到 disabled"）
# ---------------------------------------------------------------------------
# 根因（2026-11-04 实机确认）：
#   immortalwrt openwrt-18.06-k5.4 的 K2P 闭源驱动链（kmod-mt7615d + mt_wifi 胶水 +
#   luci-app-mtwifi）天生缺"开机自动起无线"这一环：
#     - 91_load_wifi.sh（preinit）只 modprobe mt_wifi；probe 成功后 ra0/rax0/rai0
#       接口被创建，但全是 DOWN 状态；
#     - mt_wifi 不走 cfg80211/netifd（CFG80211_SUPPORT=n），18.06 的 netifd wifi up
#       对它完全无效；
#     - 唯一能拉起接口的是 /lib/wifi/mt7615.lua 的 mt7615_up()，只有 LuCI「MTK WiFi」
#       页点启用才触发。
#   结果：刷入后 LuCI 显示 rax0 "Wireless is disabled or not associated"，
#   手动启用后正常（驱动/EEPROM/ePAeLNA 均无问题，仅是接口没人 up），重启又回到 down。
#
# 修复：注入 /etc/init.d/mtwifi-up（START=99，仅开机 boot() 执行一次），
#   等价于 mt7615_up()：ifconfig up + brctl addif br-lan。
#   SSID/加密等持久化由 dat profile（/etc/wireless/mt7615/*.dat）+ mtknvram 承担，
#   不受本脚本影响；用户手动 down 掉的无线在本次运行内不会被重新拉起。
#   其它机型不受影响（files/ 注入仅在本 TARGET_CONFIG=k2p.config 且 18.06 分支的构建里生效）。
#   ❗ 23.05 分支（IS_K2P_2305）走开源 mt7615e + mac80211/netifd：无线由 netifd 按
#     /etc/config/wireless 自动拉起，**不需要**也没有这套 ra0/rai0/acli0 私有接口，
#     绝不能注入 mtwifi-up（brctl addif 不存在的接口只是空转，但会误导排查）。
if [ "$IS_K2P_1806" = "1" ]; then
  echo "==> [24] K2P(18.06)：注入闭源 mt_wifi 开机自动拉起 init 脚本"
  INIT_DIR="files/etc/init.d"
  mkdir -p "$INIT_DIR"
  cat > "$INIT_DIR/mtwifi-up" <<'MTWIFI_EOF'
#!/bin/sh /etc/rc.common
# K2P closed-source mt_wifi: bring ra0/rax0/rai0 up and bridge into br-lan at boot.
# The immortalwrt 18.06-k5.4 glue never does this automatically (netifd cannot
# manage the wext-based mt_wifi driver), so radios sit DOWN after every reboot.
START=99
STOP=10

boot() {
	# wait for mt_wifi probe to create the DBDC interfaces (usually instant;
	# module is loaded from preinit_main via 91_load_wifi.sh)
	local n=0
	while [ "$n" -lt 15 ] && [ ! -d /sys/class/net/rax0 ]; do
		sleep 1
		n=$((n+1))
	done

	# main AP vifs + apcli vifs (same set as /lib/wifi/mt7615.lua mt7615_up)
	for i in ra0 apcli0 rax0 apclix0 rai0 apclii0; do
		[ -d /sys/class/net/$i ] || continue
		ifconfig "$i" up 2>/dev/null
	done

	# bridge the three main AP vifs into br-lan (same as mt7615_up)
	[ -d /sys/class/net/br-lan ] || return 0
	for i in ra0 rax0 rai0; do
		[ -d /sys/class/net/$i ] || continue
		brctl addif br-lan "$i" 2>/dev/null
	done
}
MTWIFI_EOF
  chmod 755 "$INIT_DIR/mtwifi-up"
  echo "    已写入 files/etc/init.d/mtwifi-up："
  sed 's/^/       /' "$INIT_DIR/mtwifi-up"
  echo "==> [24] K2P mtwifi-up 注入完成"
elif [ "$IS_K2P_2305" = "1" ]; then
  # ---------------------------------------------------------------------------
  # [24b] 23.05 K2P（开源 mt7615e）：关机前先 rmmod mt7615e —— MT7615D DBDC 热重启兜底
  #   背景：openwrt/mt76#316 —— MT7615D 单芯片 DBDC 在部分板子上「系统内 reboot」
  #   后第二个 radio 的 phy 不再出现 / firmware init 失败（冷断电才恢复）。2024-10
  #   还有 23.05.4 的 TOTOLINK A7000R 复现记录；社区验证的缓解法（issue 里 22.03/23.05
  #   均有人回报有效）就是加一个 init 脚本：
  #       STOP=52 ; stop() { rmmod mt7615e ; }
  #   关机时 procd 停服务会调 stop() → 先卸驱动，下次开机就是干净的首次加载。
  #   代价：仅在「关机/重启」那一秒卸载无线驱动（正常发重启命令前无线照常工作）。
  #   若不生效（个别板子仍丢 radio），断电冷启动可恢复，不影响 sysupgrade 回滚。
  #   注：这不是「重启后接口 down」问题（那是闭源 mt_wifi 链的 [24]），
  #   开源 mt76 的接口由 netifd 自动拉起，不需要 mtwifi-up。
  # ---------------------------------------------------------------------------
  echo "==> [24b] K2P(23.05)：注入 /etc/init.d/mt7615e（关机前 rmmod，DBDC 热重启兜底）"
  INIT_DIR="files/etc/init.d"
  mkdir -p "$INIT_DIR"
  cat > "$INIT_DIR/mt7615e" <<'MT7615E_EOF'
#!/bin/sh /etc/rc.common
# K2P (immortalwrt 23.05, open-source mt76): unload mt7615e before shutdown/reboot.
# MT7615D DBDC occasionally fails to bring up the second radio after a warm reboot
# (openwrt/mt76#316). rmmod'ing the driver on shutdown makes the next boot a clean
# first-time probe. Harmless if the module is built-in or not loaded.
START=52
STOP=52

start() {
	return 0
}

stop() {
	rmmod mt7615e 2>/dev/null
	return 0
}
MT7615E_EOF
  chmod 755 "$INIT_DIR/mt7615e"
  # rc.d 链接交给首启的 uci-defaults 生成（跨平台，别在构建机上 ln -s）
  mkdir -p files/etc/uci-defaults
  cat > files/etc/uci-defaults/99-enable-mt7615e-stop <<'UCIEOF'
#!/bin/sh
# 让 /etc/init.d/mt7615e 生成 /etc/rc.d 链接，关机时才会被调到 stop()
[ -x /etc/init.d/mt7615e ] && /etc/init.d/mt7615e enable
exit 0
UCIEOF
  chmod 755 files/etc/uci-defaults/99-enable-mt7615e-stop
  echo "    已写入 files/etc/init.d/mt7615e（STOP=52 → rmmod mt7615e）+ uci-defaults enable"
else
  echo "==> [24] 非 K2P 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 mtwifi/电源关机钩子注入"
fi

# ===========================================================================
# [25] ZTE E8821（ath79/qca9563，16MB SPI NOR）设备移植注入
# ---------------------------------------------------------------------------
# 上游 openwrt-18.06-k5.4 的 ath79 里**没有这台机器**，需要四处落地：
#   ① DTS       scripts/qca9563_zte_e8821.dts → target/linux/ath79/dts/
#   ② 设备定义  ath79/image/generic.mk 追加 define Device/zte_e8821
#   ③ 端口映射  ath79/generic/base-files/etc/board.d/02_network 追加 zte,e8821 分支
#   ④ 5G 校准   ath79/generic/base-files/etc/hotplug.d/firmware/11-ath10k-caldata
#               把 zte,e8821 并进 asus,rp-ac66 / yuncore,a770 那一组（art 0x5000 / 0x844）
#
# 为什么 DTS 抄 XD3200 而不是 XD4200（两者在 OpenWrt master 里是 dtsi 继承关系）：
#   XD3200 只覆盖 4 处，其中决定性的一处是把 5G 校准源从 pre-calibration(0x2f20)
#   换成 calibration(0x844)——因为它的 5G 是 9880/9882（固件包 ath10k-firmware-qca988x-ct），
#   而 XD4200 是 9886/9888（qca9888-ct）。E8821 的 5G 是 **QCA9882**，属前者。
#   校准长度搞错（0x844 vs 0x2f20）的后果是 5G 起不来或功率异常，而编译完全不报错。
#
# ④ 为什么不能并进 yuncore,a782|yuncore,xd4200 那一组：那组是 pre-cal + 0x2f20，
#   还会给 QCA9888/hw2.0/board.bin 建符号链接，9882 按那套加载必失败。
#
# 全部操作幂等；任何一处锚点不唯一或写后自检失败即 exit 1，
# 避免产出「能开机、5G 没有 / 网口全不通」却表面正常的固件。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^zte_e8821\.config$'; then
  echo "==> [25] ZTE E8821：注入 DTS / generic.mk / 02_network / 11-ath10k-caldata"

  DTS_SRC="../scripts/qca9563_zte_e8821.dts"
  DTS_DST="target/linux/ath79/dts/qca9563_zte_e8821.dts"
  if [ ! -f "$DTS_SRC" ]; then
    echo "  !! 错误：缺少 $DTS_SRC"; exit 1
  fi
  if [ ! -d "target/linux/ath79/dts" ]; then
    echo "  !! 错误：target/linux/ath79/dts 不存在 —— 本分支不是 ath79 结构？"; exit 1
  fi
  cp "$DTS_SRC" "$DTS_DST"
  echo "  ① DTS: $DTS_SRC -> $DTS_DST（$(grep -c '' "$DTS_DST") 行）"

  python3 - <<'PYEOF'
import sys, re

def rd(p):
    return open(p, encoding="utf-8").read()

def wr(p, s):
    open(p, "w", encoding="utf-8").write(s)

# ---------------- ② image/generic.mk ----------------
MK = "target/linux/ath79/image/generic.mk"
s = rd(MK)
d0 = len(re.findall(r"^define ", s, re.M))
e0 = len(re.findall(r"^endef", s, re.M))
if "define Device/zte_e8821" in s:
    print("  ② generic.mk: 已存在 Device/zte_e8821，跳过（幂等）")
else:
    if not s.endswith("\n"):
        s += "\n"
    s += (
        "\ndefine Device/zte_e8821\n"
        "  SOC := qca9563\n"
        "  DEVICE_VENDOR := ZTE\n"
        "  DEVICE_MODEL := E8821\n"
        "  DEVICE_PACKAGES := kmod-ath10k-ct-smallbuffers ath10k-firmware-qca988x-ct -uboot-envtools\n"
        "  IMAGE_SIZE := 16000k\n"
        "endef\n"
        "TARGET_DEVICES += zte_e8821\n"
    )
    wr(MK, s)
    print("  ② generic.mk: 已追加 define Device/zte_e8821（IMAGE_SIZE 16000k）")

s = rd(MK)
d1 = len(re.findall(r"^define ", s, re.M))
e1 = len(re.findall(r"^endef", s, re.M))
if (d1 - d0) not in (0, 1) or (e1 - e0) != (d1 - d0):
    print("  !! 错误：generic.mk define/endef 增量异常 %d/%d -> %d/%d" % (d0, e0, d1, e1))
    sys.exit(1)
for need in ["define Device/zte_e8821", "TARGET_DEVICES += zte_e8821",
             "IMAGE_SIZE := 16000k", "kmod-ath10k-ct-smallbuffers",
             "ath10k-firmware-qca988x-ct", "-uboot-envtools"]:
    if need not in s:
        print("  !! 错误：generic.mk 写入后仍缺 '%s'" % need)
        sys.exit(1)

# ---------------- ③ 02_network ----------------
NET = "target/linux/ath79/generic/base-files/etc/board.d/02_network"
s = rd(NET)
if "zte,e8821)" in s:
    print("  ③ 02_network: 已存在 zte,e8821 分支，跳过（幂等）")
else:
    anchor = '\t*)\n\t\tucidef_set_interfaces_lan_wan "eth0" "eth1"'
    n = s.count(anchor)
    if n != 1:
        print("  !! 错误：02_network 的 ath79_setup_interfaces 兜底锚点出现 %d 次（预期 1）" % n)
        sys.exit(1)
    block = (
        "\tzte,e8821)\n"
        '\t\tucidef_add_switch "switch0" \\\n'
        '\t\t\t"0@eth0" "1:lan" "2:lan" "3:lan" "4:lan" "5:wan"\n'
        "\t\t;;\n"
    )
    s = s.replace(anchor, block + anchor, 1)
    wr(NET, s)
    print("  ③ 02_network: 已插入 zte,e8821 → 5 口 QCA8337N（0@eth0 + PHY1~5）")

# 自检：分支必须落在 ath79_setup_interfaces 里，且 switch0 行完整
s = rd(NET)
i = s.find("\tzte,e8821)")
j = s.find("\n\t\t;;", i)
if i < 0 or j < 0:
    print("  !! 错误：02_network 写入后找不到 zte,e8821 分支边界")
    sys.exit(1)
frag = s[i:j]
# 0@eth0（CPU/SGMII 口）+ PHY1~5 共五个物理口，缺任何一个都会导致对应网口不通
for need in ['"0@eth0"', '"1:lan"', '"2:lan"', '"3:lan"', '"4:lan"', '"5:wan"']:
    if need not in frag:
        print("  !! 错误：02_network 的 zte,e8821 分支缺 %s" % need)
        sys.exit(1)

# ---------------- ④ 11-ath10k-caldata ----------------
CAL = "target/linux/ath79/generic/base-files/etc/hotplug.d/firmware/11-ath10k-caldata"
s = rd(CAL)
if "zte,e8821" in s:
    print("  ④ 11-ath10k-caldata: 已存在 zte,e8821，跳过（幂等）")
else:
    anchor = "\tyuncore,a770)\n"
    n = s.count(anchor)
    if n != 1:
        print("  !! 错误：11-ath10k-caldata 里 'yuncore,a770)' 出现 %d 次（预期 1）" % n)
        sys.exit(1)
    # 插在该组成员列表末尾：把 "yuncore,a770)" 变成 "zte,e8821|\n\tyuncore,a770)"
    s = s.replace(anchor, "\tzte,e8821|\\\n" + anchor, 1)
    wr(CAL, s)
    print("  ④ 11-ath10k-caldata: zte,e8821 已并入 0x844 组（art 0x5000）")

# 自检：必须位于 ath10k/cal-pci-0000:00:00.0.bin 那个 case 内，且不得出现在 pre-cal 组
s = rd(CAL)
i = s.find("\tzte,e8821|\\\n")
if i < 0:
    print("  !! 错误：11-ath10k-caldata 写入后找不到 zte,e8821 行")
    sys.exit(1)
head = s[:i]
cur_case = head.rfind('"ath10k/')
case_name = head[cur_case:cur_case + 60].split("\n")[0]
if "cal-pci-0000:00:00.0.bin" not in case_name:
    print("  !! 错误：zte,e8821 被插到了错误的 case 块：%s" % case_name)
    print("     必须是 ath10k/cal-pci-0000:00:00.0.bin（9880/9882 的 cal 格式）")
    sys.exit(1)
if "0x2f20" in s[i:i + 400]:
    print("  !! 错误：zte,e8821 所在分组用了 0x2f20（那是 9886/9888 的 pre-cal）")
    sys.exit(1)
print("  自检通过：zte,e8821 位于 %s 的 0x844 分组" % case_name.strip())
PYEOF
  [ $? -ne 0 ] && { echo "  !! 错误：E8821 设备移植注入失败"; exit 1; }

  echo "  --- 落地结果 ---"
  grep -n -A 7 'define Device/zte_e8821' target/linux/ath79/image/generic.mk | sed 's/^/     /'
  grep -n -A 4 'zte,e8821)' target/linux/ath79/generic/base-files/etc/board.d/02_network | sed 's/^/     /'
  grep -n -B 1 -A 3 'zte,e8821' \
    target/linux/ath79/generic/base-files/etc/hotplug.d/firmware/11-ath10k-caldata | sed 's/^/     /'
  echo "==> [25] E8821 注入完成"
else
  echo "==> [25] 非 E8821 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 ath79 设备移植注入"
fi

# 26) NanoPi R2S：rtl8153b-2 的 NIC patch 固件回退到 2019-10-23 的 v1
#     ⚠️ 先纠正一个极易误判的点：`rtl8153b-2 v2 04/27/23` **不是驱动版本**。
#     驱动本体是内核树内 drivers/net/usb/r8152.c（本分支 = v1.12.13，
#     ko 里 strings 可见），ethtool -i / dmesg 里那个带日期的串来自固件文件
#     /lib/firmware/rtl_nic/rtl8153b-2.fw —— r8152 在 probe 时把这份 patch
#     写进 RTL8153B 的 RAM：
#       v2 04/27/23 = 1880B：usb_patch_code_20220823 + plamcu_patch_code_20220609
#       v1 10/23/19 = 1088B：usb_patch_code_20190906 + plamcu_patch_code_20190408_0
#     23.05 的 linux-firmware(20230804) 带的是 v2；友善 R2S 官方固件长期用 v1。
#     部分 RTL8153B 在 v2 patch 下会出现链路掉线 / 大流量断流，故按官方基线回退。
#     来源：linux-firmware b27d12383e「rtl_nic: add firmware files for RTL8153」
#           （2019-10-23）；v2 是 e88bdbe4b5「update firmware of USB devices」
#           （2023-04-27）那次更新。
#     落地两处（缺一不可）：
#       ① files/lib/firmware/rtl_nic/ —— rootfs overlay，最后覆盖，opkg 重装也压得住
#       ② package/firmware/linux-firmware/{files/,realtek.mk} —— 让 r8152-firmware
#          这个 opkg 包自身装的就是旧版，opkg 数据库与磁盘内容一致
if echo "${TARGET_CONFIG:-}" | grep -qE '^friendlyarm_nanopi-r2s\.config$'; then
  echo "==> [26] NanoPi R2S：rtl8153b-2 固件回退到 v1(2019/10/23)"
  FW_SRC="../scripts/firmware/rtl8153b-2.fw"
  if [ ! -f "$FW_SRC" ]; then
    echo "  !! 错误：缺少 $FW_SRC（旧版 rtl8153b-2 固件）"; exit 1
  fi
  FW_SIZE=$(wc -c < "$FW_SRC" | tr -d ' ')
  if [ "$FW_SIZE" != "1088" ]; then
    echo "  !! 错误：$FW_SRC 应为 1088 字节（v1 10/23/19），实际 $FW_SIZE"; exit 1
  fi
  if ! grep -aq 'rtl8153b-2 v1 10/23/19' "$FW_SRC"; then
    echo "  !! 错误：$FW_SRC 里找不到版本串 'rtl8153b-2 v1 10/23/19'"; exit 1
  fi
  if grep -aq '04/27/23' "$FW_SRC"; then
    echo "  !! 错误：$FW_SRC 里出现了 v2 的 '04/27/23'，拿错文件了"; exit 1
  fi

  # ① rootfs overlay
  mkdir -p files/lib/firmware/rtl_nic
  cp -f "$FW_SRC" files/lib/firmware/rtl_nic/rtl8153b-2.fw
  chmod 644 files/lib/firmware/rtl_nic/rtl8153b-2.fw
  echo "  ① files/lib/firmware/rtl_nic/rtl8153b-2.fw（${FW_SIZE}B）"

  # ② 让 r8152-firmware 包自身安装旧版
  FW_RTK="package/firmware/linux-firmware/realtek.mk"
  if [ -f "$FW_RTK" ]; then
    mkdir -p package/firmware/linux-firmware/files
    cp -f "$FW_SRC" package/firmware/linux-firmware/files/rtl8153b-2.fw
    chmod 644 package/firmware/linux-firmware/files/rtl8153b-2.fw
    python3 - "$FW_RTK" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p).read()
if "rtl8153b-2.fw" in s:
    print("  ② realtek.mk: 已含 rtl8153b-2.fw 覆盖行，跳过（幂等）")
    sys.exit(0)
m = re.search(r"(define Package/r8152-firmware/install\n)(.*?)(\nendef)", s, re.S)
if not m:
    print("  !! 错误：realtek.mk 里找不到 'define Package/r8152-firmware/install ... endef'")
    sys.exit(1)
ins = ("\n\t$(INSTALL_DATA) $(CURDIR)/files/rtl8153b-2.fw "
       "$(1)/lib/firmware/rtl_nic/rtl8153b-2.fw")
s = s[:m.end(2)] + ins + s[m.end(2):]
open(p, "w").write(s)
blk = re.search(r"define Package/r8152-firmware/install(.*?)\nendef",
                open(p).read(), re.S).group(1)
if "rtl8153b-2.fw" not in blk:
    print("  !! 错误：插入后 r8152-firmware install 段里没有 rtl8153b-2.fw")
    sys.exit(1)
if blk.count("$(1)/lib/firmware/rtl_nic") < 2:
    print("  !! 错误：插入位置异常，安装目标路径数量不对")
    sys.exit(1)
print("  ② realtek.mk: r8152-firmware 的 install 段已追加旧版 fw 覆盖")
PYEOF
    [ $? -ne 0 ] && { echo "  !! 错误：realtek.mk 注入失败"; exit 1; }
  else
    echo "  !! 警告：未找到 $FW_RTK，仅靠 files/ 覆盖（opkg 重装 r8152-firmware 会回退到 v2）"
  fi

  echo "  --- 落地结果 ---"
  ls -l files/lib/firmware/rtl_nic/rtl8153b-2.fw | sed 's/^/     /'
  grep -ao 'rtl8153b-2 v[0-9] [0-9/]*' files/lib/firmware/rtl_nic/rtl8153b-2.fw \
    | sed 's/^/     版本串: /'
  grep -ao 'u[sS][bB]_patch_code_[0-9]*' files/lib/firmware/rtl_nic/rtl8153b-2.fw \
    | sed 's/^/     /'
  echo "==> [26] R2S rtl8153b-2 固件回退完成"
else
  echo "==> [26] 非 R2S 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 rtl8153b-2 固件回退"
fi

# 27) NanoPi R2S：USB 网口守护（掉线取证 + 分级恢复）
#     背景：R2S 的 eth1（WAN）是 USB3 上的 RTL8153B（0bda:8153）。这颗芯片偶发
#     「整个接口消失」，且软重启救不回、必须拔电。从镜像 DTB 核实到两条硬事实：
#       - dwc3 节点已带 snps,dis_u2_susphy_quirk / dis_u3_susphy_quirk /
#         dis_enblslpm_quirk → SoC 侧 PHY suspend 与 LPM 本就关闭
#       - 板上没有任何可控 USB VBUS regulator（regulator 全 always-on，
#         dwc3 无 vbus-supply）→ 软重启时 VBUS 不掉，芯片内部状态原样存活，
#         这就是「软重启无效、必须断电」的成因
#     要让下一次偶发故障可定性，只靠人守着抓现场不现实，故随固件带上守护：
#       ① 掉线瞬间落证到 /root/usbnic-log（持久，重启不丢）：等效 lsusb 全量、
#          usb 省电状态、platform 驱动绑定、dmesg 尾部 300 行
#       ② 按力度递增三步恢复并记录哪步生效：
#          authorized 0/1 → xhci-hcd unbind/bind → dwc3 unbind/bind
#          三步全失败即判定芯片硬锁死（需断电），退避 600s 防日志刷爆
#     判读：故障瞬间 lsusb 里还能看到 0bda:8153 → 卡在 probe/patch 装载层（可救，
#           fw 回退可能有效）；看不到 → 芯片掉总线硬锁死（patch 轮不到执行，fw
#           回退无法解决，只能靠不再触发）
#     可用 uci 关掉：uci set usbnic-watch.main.enabled='0' && uci commit
if echo "${TARGET_CONFIG:-}" | grep -qE '^friendlyarm_nanopi-r2s\.config$'; then
  echo "==> [27] NanoPi R2S：USB 网口守护（掉线取证 + 三步恢复）"
  UNW_SRC="../scripts/r2s-usbnic-watch"
  for f in usbnic-watch usbnic-watch.init 99-usbnic-watch; do
    if [ ! -f "$UNW_SRC/$f" ]; then
      echo "  !! 错误：缺少 $UNW_SRC/$f"; exit 1
    fi
  done
  mkdir -p files/usr/sbin files/etc/init.d files/etc/uci-defaults
  cp -f "$UNW_SRC/usbnic-watch"          files/usr/sbin/usbnic-watch
  cp -f "$UNW_SRC/usbnic-watch.init"     files/etc/init.d/usbnic-watch
  cp -f "$UNW_SRC/99-usbnic-watch"       files/etc/uci-defaults/99-usbnic-watch
  chmod 755 files/usr/sbin/usbnic-watch files/etc/init.d/usbnic-watch \
            files/etc/uci-defaults/99-usbnic-watch

  # 语法自检 + 关键锚点自检（改坏了就别出固件）
  for f in files/usr/sbin/usbnic-watch files/etc/init.d/usbnic-watch \
           files/etc/uci-defaults/99-usbnic-watch; do
    if ! sh -n "$f" 2>/dev/null; then
      echo "  !! 错误：$f 语法不通过"; exit 1
    fi
  done
  for k in 'NIC_ID=0bda:8153' 'dwc3/unbind' 'xhci-hcd/unbind' \
           'usbnic-log' 'authorized'; do
    if ! grep -qF "$k" files/usr/sbin/usbnic-watch; then
      echo "  !! 错误：usbnic-watch 缺少关键实现 '$k'"; exit 1
    fi
  done
  # 必须是「设备不在才动手」，绝不能无条件 unbind
  if ! sed -n '/^while :; do/,/^done/p' files/usr/sbin/usbnic-watch | grep -q 'nic_up && continue'; then
    echo "  !! 错误：主循环缺少 'nic_up && continue' 保护，可能出现无条件复位"; exit 1
  fi

  echo "  ① /usr/sbin/usbnic-watch（取证 + authorized→xhci→dwc3 三级恢复）"
  echo "  ② /etc/init.d/usbnic-watch + /etc/uci-defaults/99-usbnic-watch（首启自动启用）"
  ls -l files/usr/sbin/usbnic-watch files/etc/init.d/usbnic-watch \
        files/etc/uci-defaults/99-usbnic-watch | sed 's/^/     /'
  echo "==> [27] R2S USB 网口守护注入完成"
else
  echo "==> [27] 非 R2S 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 USB 网口守护"
fi

# 28) NanoPi R2S：回移 r8152「TX 队列假超时」修复（upstream 833dcd75d54f，2 行）
#     实机日志（2026-11-24 13:34，uptime 30855s）的顺序很能说明问题：
#       NETDEV WATCHDOG: eth1 (r8152): transmit queue 0 timed out
#       → r8152 "Tx timeout" ×6（每 5s 一次）
#       → "Tx status -2" ×4（URB 被 unlink，-ENOENT）
#       → r8152-cfgselector "Device not responding to setup address" / -71
#       → usb4-port1 "Cannot enable" → 掉总线 → "attempt power cycle"（空转）
#     对照 pristine linux-5.15.198 的 drivers/net/usb/r8152.c 三条硬事实：
#       · 全文 netif_trans_update 出现 0 次（没有这处刷新）
#       · usb_queue_reset_device 全文件只有一处调用，就在 rtl8152_tx_timeout()
#       · 队列被 netif_stop_queue() 后，write_bulk_callback → tx_bottom 仍会
#         持续 submit URB，而 trans_start 只在 ndo_start_xmit 路径刷新
#     ⇒ 满载时队列达阈值被 stop、URB 仍在飞，5s 后 watchdog 误判「发送卡死」，
#       驱动唯一的自动复位路径被这个假告警触发，而 RTL8153B 扛不住这次 USB 复位
#       （板上无 VBUS 开关，复位后重新枚举失败就再也回不来 → 必须拔电）
#     补丁：r8152_tx_agg_fill() 里 URB 提交成功后补 netif_trans_update()
#     已在干净 5.15.198 源上 patch -p1 验证通过；与 hack-5.15 的
#     760-net-usb-r8152-add-LED-configuration-from-OF.patch（只改 init 函数）
#     无冲突
if echo "${TARGET_CONFIG:-}" | grep -qE '^friendlyarm_nanopi-r2s\.config$'; then
  echo "==> [28] R2S：回移 r8152 TX 队列假超时修复（upstream 833dcd75d54f）"
  KP_SRC="../scripts/kernel-patches/990-r8152-tx-timeout-netif-trans-update.patch"
  if [ ! -f "$KP_SRC" ]; then
    echo "  !! 错误：缺少 $KP_SRC"; exit 1
  fi
  if ! grep -q 'netif_trans_update(tp->netdev)' "$KP_SRC"; then
    echo "  !! 错误：补丁里缺少 netif_trans_update 插入行"; exit 1
  fi
  if ! grep -q 'usb_autopm_put_interface_async(tp->intf)' "$KP_SRC"; then
    echo "  !! 错误：补丁里缺少上下文行（usb_autopm_put_interface_async）"; exit 1
  fi
  if ! grep -q 'drivers/net/usb/r8152.c' "$KP_SRC"; then
    echo "  !! 错误：补丁头部路径不是 drivers/net/usb/r8152.c"; exit 1
  fi

  KP_DIR="target/linux/generic/pending-5.15"
  if [ -d "$KP_DIR" ]; then
    KP_DEST="$KP_DIR/990-r8152-tx-timeout-netif-trans-update.patch"
    if [ -f "$KP_DEST" ]; then
      echo "  已存在 $KP_DEST，跳过（幂等）"
    else
      cp -f "$KP_SRC" "$KP_DEST"
      chmod 644 "$KP_DEST"
      echo "  已注入 $KP_DEST"
    fi
    ls -l "$KP_DEST" | sed 's/^/     /'
    grep -n 'netif_trans_update' "$KP_DEST" | sed 's/^/     /'
  else
    echo "  !! 警告：未找到 $KP_DIR（内核不是 5.15？），跳过该补丁"
  fi
  echo "==> [28] R2S r8152 假超时修复注入完成"
else
  echo "==> [28] 非 R2S 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 r8152 补丁"
fi

# 29) NanoPi R2S：USB 网口 offload 调优（从源头降低 r8152 TX 卡死概率）
#     实机现场（2026-11-25 08:01，uptime 9267s）把链条走完了：
#       9267.5 NETDEV WATCHDOG transmit queue 0 timed out（前 5s 没有任何 USB 错误）
#       9267.5 xhci bad transfer trb length 16761596 in event trb  ×2（完成描述符已不可信）
#       9267.5 Tx status -2 ×4（URB 被 unlink）
#       9269.7 reset SuperSpeed USB device number 2 —— 这次复位成功，恢复了 243s
#       9512~  Tx timeout 再次刷屏 → 9544 第二次复位 → SET_ADDRESS 超时 → error -71
#       9552~ Cannot enable ×5 → USB disconnect → attempt power cycle（板上无 VBUS，空转）
#     结论：① 990 的 netif_trans_update 没能阻止这一次——所以这次是**真卡死**，
#           不是纯假告警；② 真正致命的不是卡死本身，而是 tx_timeout 里那个
#           usb_queue_reset_device()：这颗芯片对 USB 复位耐受很差，第二次就再也
#           枚举不回来（守护脚本三级恢复全失败也印证了这一点）。
#     社区在 R2S / RTL8153 软路由上的一致经验：sg 打开时 r8152 的 TX 聚合在大流量
#     下最易卡死，sg off 后基本不再复现。故随固件带 hotplug 调优：
#       /etc/hotplug.d/net/25-usbnic-tune  按驱动名匹配 r8152 网口
#       /etc/uci-defaults/99-usbnic-tune   首启生成 /etc/config/usbnic-tune
#     【2026-11-25 修正】vendor 2.20.1 有两条 TX 路径：
#       tx_bottom(): if (tp->sg_use) r8152_tx_agg_sg_fill()  ← scatterlist 零拷贝，
#                                                            URB 完成前 skb 必须存活
#                    else           r8152_tx_agg_fill()     ← skb_copy_bits 拷贝
#     `tp->sg_use` **不受** `ethtool -K sg off` 控制（那只改 netdev->features），
#     由 USB core probe 时按 usb_device_no_sg_constraint() 决定，真开关是驱动导出的
#     sysfs `/sys/class/net/<if>/rtl_adv/sg_en`（写 disable）。所以脚本优先写 sg_en，
#     仅在内树驱动（无 rtl_adv 目录）时退回 ethtool。
#     同时把 TSO/GSO 拆成独立项并**默认保留**：关它会让 1Gbps 下 skb 数量涨 45 倍，
#     是 CPU 开销大头；代理场景（xray/ss 已吃满 RK3328）会明显掉速。
#     默认策略 = 最小必要干预：只关 SG。仍卡死再 `uci set usbnic-tune.main.tsogso='1'`。
if echo "${TARGET_CONFIG:-}" | grep -qE '^friendlyarm_nanopi-r2s\.config$'; then
  echo "==> [29] NanoPi R2S：USB 网口 offload 调优注入"
  TUNE_SRC="../scripts/r2s-usbnic-tune"
  for f in 25-usbnic-tune 99-usbnic-tune; do
    if [ ! -f "$TUNE_SRC/$f" ]; then
      echo "  !! 错误：缺少 $TUNE_SRC/$f"; exit 1
    fi
  done
  mkdir -p files/etc/hotplug.d/net files/etc/uci-defaults
  cp -f "$TUNE_SRC/25-usbnic-tune"    files/etc/hotplug.d/net/25-usbnic-tune
  cp -f "$TUNE_SRC/99-usbnic-tune"    files/etc/uci-defaults/99-usbnic-tune
  chmod 755 files/etc/hotplug.d/net/25-usbnic-tune files/etc/uci-defaults/99-usbnic-tune

  for f in files/etc/hotplug.d/net/25-usbnic-tune files/etc/uci-defaults/99-usbnic-tune; do
    if ! sh -n "$f" 2>/dev/null; then
      echo "  !! 错误：$f 语法不通过"; exit 1
    fi
  done
  # 关键实现自检：按驱动名匹配 / 真开关 rtl_adv/sg_en / 内树兜底 ethtool / 可 uci 关掉
  for k in '/sys/class/net/$INTERFACE/device/driver' '*/r8152)' \
           '/rtl_adv/sg_en' 'echo disable > "$SG_SYS"' \
           'ethtool -K "$INTERFACE" sg off' 'usbnic-tune.main.'; do
    if ! grep -qF "$k" files/etc/hotplug.d/net/25-usbnic-tune; then
      echo "  !! 错误：25-usbnic-tune 缺少关键实现 '$k'"; exit 1
    fi
  done
  # TSO/GSO 必须默认保留（关掉是 CPU 开销大头），只有 uci 显式打开才执行
  if ! grep -qF 'cfg tsogso 0' files/etc/hotplug.d/net/25-usbnic-tune; then
    echo "  !! 错误：tsogso 默认值必须是 0（默认保留 TSO/GSO）"; exit 1
  fi
  if ! grep -qF "set usbnic-tune.main.tsogso='0'" files/etc/uci-defaults/99-usbnic-tune; then
    echo "  !! 错误：99-usbnic-tune 生成配置里 tsogso 默认必须是 0"; exit 1
  fi
  ls -l files/etc/hotplug.d/net/25-usbnic-tune files/etc/uci-defaults/99-usbnic-tune | sed 's/^/     /'
  echo "  ethtool 在本镜像内由 config 的 CONFIG_PACKAGE_ethtool=y 提供（脚本已在无 ethtool 时安全退出）"
  echo "==> [29] R2S USB 网口 offload 调优注入完成"
else
  echo "==> [29] 非 R2S 机型（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 offload 调优"
fi

# ===========================================================================
# 30) luci-app-autoreboot：修好「配了定时重启，到点不动」的隐性失效
#     背景（22.03/23.05 通用，非本机型特有）：
#       luci-app-autoreboot 不带任何 LUCI_DEPENDS，功能完全自包含 ——
#       root/etc/init.d/autoreboot 用 procd + crontab 写 /etc/crontabs/root。
#       但 busybox 提供的 /etc/init.d/cron 开头就是：
#           [ -z "$(ls /etc/crontabs/)" ] && return 1
#       而 base-files 并不预置 /etc/crontabs/root（busybox 只 INSTALL_DIR 建空目录）：
#         → 空目录 → crond 根本不启动 → autoreboot 后来写进去的规则没人读 → 永不重启。
#       这个故障是「静默」的：UI 上保存成功、/etc/config/autoreboot 也对、crontab -l 也有内容，
#       就是不会重启。只有 ps | grep crond 为空才看得出。
#     做法（构建期落文件 + 首启 uci-defaults 兜底，不改任何上游脚本）：
#       ① files/etc/crontabs/root：放一行格式说明当占位，让 ls 非空，crond 能启动
#       ② files/etc/uci-defaults/99-autoreboot-cron：确认目录非空 + enable + restart
#       判定条件：优先看已生成的 .config；但 workflow 里 DIY-P2 跑在「加载 config」之前，
#       此时 .config 还不存在（2026-12-18 23.05 K2P 日志实测：这里永远走 else）→
#       回退到仓库里的机型 config 源文件（../config*/<TARGET_CONFIG>）。
#       只有真正选了 luci-app-autoreboot 的机型才注入，其余机型一字不动。
# ===========================================================================
AUTOREBOOT_ON=0
if [ -f .config ]; then
  grep -q '^CONFIG_PACKAGE_luci-app-autoreboot=y' .config && AUTOREBOOT_ON=1
else
  for cf in "../config/${TARGET_CONFIG:-}" "../config-18.06/${TARGET_CONFIG:-}" "../config-hnat/${TARGET_CONFIG:-}"; do
    [ -f "$cf" ] || continue
    grep -q '^CONFIG_PACKAGE_luci-app-autoreboot=y' "$cf" && AUTOREBOOT_ON=1
    break
  done
fi
if [ "$AUTOREBOOT_ON" = "1" ]; then
  echo "==> [30] luci-app-autoreboot：注入 crontabs 占位 + cron 首启启用"
  mkdir -p files/etc/crontabs files/etc/uci-defaults

  cat > files/etc/crontabs/root <<'CRONEOF'
# min   hour   day   month   weekday   command
# 本文件由 luci-app-autoreboot 维护（/etc/init.d/autoreboot 会整份重写）。
# 保留这一行占位是刻意的：busybox 的 /etc/init.d/cron 在 /etc/crontabs/ 为空时
# 直接 return 1 不启动 crond，导致 autoreboot 写入的定时任务永远不生效。
# 手动改这里的内容会在下次在 Luci 里保存 autoreboot 时被覆盖。
CRONEOF

  cat > files/etc/uci-defaults/99-autoreboot-cron <<'UCIEOF'
#!/bin/sh
# 首启兜底：确保 /etc/crontabs 非空（否则 busybox cron 不启动）并让 cron 开机自启。
# luci-app-autoreboot 依赖 crontab 实现定时重启，缺了这一步就是「配好不生效」。

mkdir -p /etc/crontabs

if [ ! -s /etc/crontabs/root ]; then
	printf '# min   hour   day   month   weekday   command\n' > /etc/crontabs/root
fi

if [ -x /etc/init.d/cron ]; then
	/etc/init.d/cron enable
	/etc/init.d/cron restart
fi

exit 0
UCIEOF

  chmod 755 files/etc/uci-defaults/99-autoreboot-cron
  chmod 600 files/etc/crontabs/root

  # 语法自检（uci-defaults 是 /bin/sh，Linux 侧 sh -n 足够）
  if ! sh -n files/etc/uci-defaults/99-autoreboot-cron; then
    echo "  !! 错误：99-autoreboot-cron 语法不通过"; exit 1
  fi
  # 关键实现自检：少任一条这一段就没有意义
  for k in 'mkdir -p /etc/crontabs' '/etc/crontabs/root' '/etc/init.d/cron enable' '/etc/init.d/cron restart' 'exit 0'; do
    if ! grep -qF "$k" files/etc/uci-defaults/99-autoreboot-cron; then
      echo "  !! 错误：99-autoreboot-cron 缺少关键实现 '$k'"; exit 1
    fi
  done
  # conf 目录非空（这是整段的目的，落盘后必须复核）
  if [ ! -s files/etc/crontabs/root ]; then
    echo "  !! 错误：files/etc/crontabs/root 为空，crond 仍不会启动"; exit 1
  fi
  echo "     占位文件：$(wc -l < files/etc/crontabs/root) 行 / $(wc -c < files/etc/crontabs/root) B"
  echo "     首启脚本：$(wc -c < files/etc/uci-defaults/99-autoreboot-cron) B（已 enable + restart cron）"
  echo "==> [30] autoreboot cron 修复注入完成"
else
  echo "==> [30] 未选 luci-app-autoreboot（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过 cron 修复"
fi

# ===========================================================================
# [31] 小米 4A 千兆版：DTS 分区改为 Breed 布局 + IMAGE_SIZE 对齐
# ---------------------------------------------------------------------------
# 背景：上游 mt7621_xiaomi_mi-router-4a-gigabit.dts 只 include 共享的
#   mt7621_xiaomi_mi-router-4a-3g-v2.dtsi，里面是**原厂固件**分区表：
#     factory@0x50000、crash@0x60000、cfg_bak@0x70000、overlay@0x80000(1M)，
#     firmware@0x180000（0xe80000 = 14848K），中间还夹着 Bdata@0x40000。
#   刷了 Breed 的机器实际是标准 16MB Breed 分区表：
#     u-boot@0x0(0x30000) | u-boot-env@0x30000(0x10000)
#     factory(eeprom)@0x40000(0x10000) | firmware@0x50000(0xfb0000 = 16064K)
#   两者对不上：DTS 会在 0x50000 找 factory（实际是固件区）→ eeprom 读不到、
#   校准/MAC 全错（无线异常），而 Breed 把固件写到 0x50000 后内核却按 0x180000
#   找 rootfs → 直接起不来。
# 做法：
#   1) 用 scripts/mt7621_xiaomi_mi-router-4a-gigabit_breed.dts 整体覆盖 gigabit 的
#      DTS（自带完整节点、不再 include 共享 dtsi，3G v2 不受影响）；
#   2) mt7621.mk 设备块 IMAGE_SIZE 14848k -> 16064k（= 0xfb0000/1024），与分区一致，
#      同时 check-size 上限放宽到实际可用的 16064K（overlay 余量相应变大）。
# 幂等：dts 直接 cp 覆盖；mk 里已含 16064k 则跳过，失败则 exit 1。
# ===========================================================================
if echo "${TARGET_CONFIG:-}" | grep -qE '^xiaomi_mi-router-4a-gigabit\.config$'; then
  echo "==> [31] 小米 4A 千兆版：DTS 分区改为 Breed 布局（factory@0x40000 / firmware@0x50000 0xfb0000）"
  DTS_DST="target/linux/ramips/dts/mt7621_xiaomi_mi-router-4a-gigabit.dts"
  DTS_SRC="$(dirname "$0")/mt7621_xiaomi_mi-router-4a-gigabit_breed.dts"
  MK="target/linux/ramips/image/mt7621.mk"
  [ -f "$DTS_SRC" ] || { echo "  !! 错误：缺少 DTS 源文件 $DTS_SRC"; exit 1; }
  [ -f "$DTS_DST" ] || { echo "  !! 错误：找不到目标 DTS $DTS_DST（上游 dts 目录结构变了？）"; exit 1; }
  cp "$DTS_SRC" "$DTS_DST"

  # 分区表复核：新布局必须在，原厂旧分区必须全部消失
  for pat in \
    'reg = <0x0 0x30000>;' \
    'partition@30000' \
    'factory: partition@40000' \
    'reg = <0x40000 0x10000>;' \
    'firmware: partition@50000' \
    'reg = <0x50000 0xfb0000>;' \
    'mediatek,mtd-eeprom = <&factory 0x8000>;' \
    'mediatek,mtd-eeprom = <&factory 0x0000>;' \
    'macaddr_factory_e000' \
    'macaddr_factory_e006'; do
    grep -qF "$pat" "$DTS_DST" || { echo "  !! 错误：$DTS_DST 缺少 '$pat'"; exit 1; }
  done
  for badpat in 'partition@180000' 'reg = <0x180000' 'reg = <0xe80000' 'label = "Bdata"' 'label = "crash"' 'label = "cfg_bak"' 'label = "overlay"'; do
    if grep -qF "$badpat" "$DTS_DST"; then
      echo "  !! 错误：$DTS_DST 仍残留原厂旧分区内容 '$badpat'"; exit 1
    fi
  done
  # 分区必须首尾相接、恰好铺满 16MB（0x1000000）：防止 size 算错把固件写穿
  python3 - "$DTS_DST" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
# 只解析 flash 节点里的 partitions 块，避免别处的同名片段干扰
m = re.search(r'partitions\s*\{(.*?)\n\t\t\};', s, re.S)
if not m:
    print("  !! 错误：没找到 flash 的 partitions 节点"); sys.exit(1)
parts = re.findall(r'partition@([0-9a-fA-F]+)\s*\{(.*?)\};', m.group(1), re.S)
if not parts:
    print("  !! 错误：没解析到任何 partition@ 节点"); sys.exit(1)
layout = []
for addr, body in parts:
    r = re.search(r'reg\s*=\s*<\s*0x([0-9a-fA-F]+)\s+0x([0-9a-fA-F]+)\s*>', body)
    if not r:
        print("  !! 错误：partition@%s 缺 reg" % addr); sys.exit(1)
    a, sz = int(r.group(1), 16), int(r.group(2), 16)
    if a != int(addr, 16):
        print("  !! 错误：partition@%s 与 reg 起始 0x%x 不一致" % (addr, a)); sys.exit(1)
    lab = re.search(r'label\s*=\s*"([^"]+)"', body)
    layout.append((a, sz, lab.group(1) if lab else "?"))
layout.sort()
# 期望布局（Breed）
want = [(0x0, 0x30000, "u-boot"), (0x30000, 0x10000, "u-boot-env"),
        (0x40000, 0x10000, "factory"), (0x50000, 0xfb0000, "firmware")]
if layout != want:
    print("  !! 错误：分区布局与 Breed 期望不符：")
    for a, sz, lab in layout:
        print("     %-12s @0x%06x +0x%x" % (lab, a, sz))
    sys.exit(1)
cur = 0
for a, sz, lab in layout:
    if a != cur:
        print("  !! 错误：分区 %s 起始 0x%x != 上一区末尾 0x%x" % (lab, a, cur)); sys.exit(1)
    cur = a + sz
if cur != 0x1000000:
    print("  !! 错误：分区总和 0x%x != 16MB(0x1000000)" % cur); sys.exit(1)
print("  DTS 分区自检 OK：" + " | ".join("%s@0x%x+0x%x" % (lab, a, sz) for a, sz, lab in layout))
PYEOF
  [ $? -ne 0 ] && { echo "  !! 错误：DTS 分区表自检失败"; exit 1; }

  if [ -f "$MK" ]; then
    python3 - "$MK" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
key = "define Device/xiaomi_mi-router-4a-gigabit\n"
i = s.find(key)
if i < 0:
    print("  !! 错误：%s 找不到 %s 块" % (p, key.strip())); sys.exit(1)
j = s.find("\nendef", i)
if j < 0:
    print("  !! 错误：%s 块未闭合" % key.strip()); sys.exit(1)
block = s[i:j]
if "IMAGE_SIZE := 16064k" in block:
    print("  mt7621.mk：xiaomi IMAGE_SIZE 已是 16064k，跳过（幂等）")
    sys.exit(0)
if "IMAGE_SIZE := 14848k" not in block:
    print("  !! 错误：mt7621.mk 的 %s 块里既不是 14848k 也不是 16064k，无法自动改" % key.strip()); sys.exit(1)
newblock = block.replace("IMAGE_SIZE := 14848k", "IMAGE_SIZE := 16064k", 1)
s2 = s[:i] + newblock + s[j:]
if s.count("IMAGE_SIZE := 14848k") != s2.count("IMAGE_SIZE := 14848k") + 1:
    print("  !! 错误：IMAGE_SIZE 替换次数异常，放弃写入"); sys.exit(1)
open(p, "w", encoding="utf-8").write(s2)
print("  patched %s: xiaomi_mi-router-4a-gigabit IMAGE_SIZE 14848k -> 16064k（= 0xfb0000，与 firmware 分区对齐）" % p)
PYEOF
    [ $? -ne 0 ] && { echo "  !! 错误：mt7621.mk IMAGE_SIZE 调整失败"; exit 1; }
    grep -n -A 7 'define Device/xiaomi_mi-router-4a-gigabit' "$MK" | sed 's/^/     /'
  else
    echo "  !! 错误：找不到 $MK"
    exit 1
  fi
  echo "  [31] 完成：DTS 已覆盖（共享 dtsi 不动，3G v2 不受影响），Breed 布局 factory@0x40000 / firmware@0x50000+0xfb0000"
else
  echo "==> [31] 非 小米 4A 千兆版（TARGET_CONFIG='${TARGET_CONFIG:-}'），跳过分区调整"
fi
