#!/bin/bash
# ==============================================================================
#  UFI003 Debian rootfs 构建(in CI / 本地 root 环境运行)
#    - 发行版 : Debian 13 trixie, arm64
#    - apt 源 : 仅阿里云
#    - 变体   : VARIANT=nomodem(默认:去 modem/GPS + 1.2GHz)
#               VARIANT=modem  (带基带,rootfs 配套 boot-modem / boot-oc-modem 镜像)
#    - 定制   : 见 ../overlay/ 与 chroot.sh
#  用法: VARIANT=nomodem|modem ./build.sh
#  同一工作目录可连跑两个变体:debootstrap 只做一次(存 debian-base),之后每次 cp -a 再定制
# ==============================================================================
set -e
set -o pipefail

VARIANT="${VARIANT:-modem}"          # nomodem | modem
BOARD="${BOARD:-ufi003}"              # ufi003 | jz02
case "$BOARD" in
    ufi003) DTB_NAME=msm8916-thwc-ufi003 ;;
    jz02)   DTB_NAME=msm8916-thwc-jz02v10 ;;
    *) echo "未知 BOARD: $BOARD(ufi003 | jz02)"; exit 1 ;;
esac
DIST=trixie
# 构建期用 Debian 官方源:CI runner 在海外,debootstrap 是"一个包一次 wget",
# 从阿里云拉会慢到离谱。★ 成品系统里的 apt 源仍然是「只有阿里云」,
# 由 overlay/etc/apt/sources.list 覆盖,与这里无关。
BOOTSTRAP_MIRROR="http://deb.debian.org/debian"

KERNEL_TAG="${KERNEL_TAG:-kernel-ch343-1}"
KERNEL_BASE="https://github.com/PCAM00/ufi003-kernel/releases/download/${KERNEL_TAG}"
BOOT_OC_URL="${KERNEL_BASE}/boot-no-modem-oc.img"   # 无基带 + 1.2GHz(ufi003)
BOOT_MODEM_URL="${KERNEL_BASE}/boot.img"            # 带基带(原频)
K_DEV_URL="https://github.com/PCAM00/ufi003-kernel/releases/tag/${KERNEL_TAG}"
UUID=62ae670d-01b7-4c7d-8e72-60bcd00410b7

BASE="debian-base"            # 只做一次 debootstrap 的干净底
WORK="debian-${VARIANT}"      # 本次定制的工作目录
IMG_OUT="rootfs.img"                                   # 带基带
[ "$VARIANT" = "nomodem" ] && IMG_OUT="rootfs-nomodem.img"   # 无基带

if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root"
    exit 1
fi

cd "$(dirname "$0")"

echo "=============================================================="
echo "[1/7] 内核 boot 镜像与内核 deb"
echo "=============================================================="
mkdir -p ../kernel
rm -rf build "${WORK}" "${IMG_OUT}" debian-ufi003.img
# 两种变体都用同一个内核 base boot(带 modem 的 boot.img 只作 Image/ramdisk 来源)
if [ ! -s ../kernel/boot-base.img ]; then
    rm -f ../kernel/boot-modem.img
    wget -q -O ../kernel/boot-base.img "$BOOT_MODEM_URL"
fi
if [ ! -f ../kernel/linux-image-*.deb ]; then
    # 同 .github/build-oc-modem.sh:走 release 页 HTML,避开 API 的 403 限流
    DEB=$(curl -fsSL --retry 3 --retry-all-errors \
        "https://github.com/PCAM00/ufi003-kernel/releases/expanded_assets/${KERNEL_TAG}" \
        | grep -oE 'linux-image-[^"<>/]+_arm64\.deb' | sed -n '1p')
    [ -n "$DEB" ] || { echo "!! 取不到内核 deb 名" >&2; exit 1; }
    echo "    内核 deb:$DEB"
    wget -q -P ../kernel "${KERNEL_BASE}/$DEB"
fi
# 按 板子+变体 生成 boot(原频 + 1.2GHz)
BOOT_SUF="$BOARD"
[ "$VARIANT" = "nomodem" ] && BOOT_SUF="${BOARD}-nomodem"
if [ ! -f "../kernel/boot-${BOOT_SUF}-oc.img" ]; then
    NM=0; [ "$VARIANT" = "nomodem" ] && NM=1
    BOARD="$BOARD" DTB_NAME="$DTB_NAME" NOMODEM="$NM" KERNEL_TAG="$KERNEL_TAG" \
        bash ../.github/build-oc-modem.sh
fi

echo "=============================================================="
echo "[2/7] 项目自带 deb"
echo "=============================================================="
if [ "$VARIANT" = "nomodem" ]; then
    bash ../deb-pkgs/repack-nomodem.sh ../deb-pkgs
fi

echo "=============================================================="
echo "[3/7] debootstrap $DIST/arm64(只做一次,存 ${BASE})"
echo "=============================================================="
# debootstrap 必须能校验 Release 签名,否则基础系统是"未经验证"下载来的
KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
if [ ! -s "$KEYRING" ]; then
    echo "!! 缺少 $KEYRING,debootstrap 无法校验签名,拒绝构建" >&2
    exit 1
fi
if [ ! -x "${BASE}/usr/bin/apt" ]; then
    rm -rf "${BASE}"
    mkdir -p "${BASE}"
    debootstrap --arch=arm64 --foreign "$DIST" "${BASE}" "$BOOTSTRAP_MIRROR" 2>&1 | tee /tmp/debootstrap.log
    if grep -q "Cannot check Release signature" /tmp/debootstrap.log; then
        echo "!! debootstrap 未能校验 Release 签名,拒绝继续" >&2
        exit 1
    fi
    LANG=C LANGUAGE=C LC_ALL=C chroot "${BASE}" /debootstrap/debootstrap --second-stage
fi

echo "=============================================================="
echo "[4/7] 复制干净底 + 塞入 deb / overlay"
echo "=============================================================="
rm -rf "${WORK}"
cp -a "${BASE}" "${WORK}"
if [ "$VARIANT" = "nomodem" ]; then
    cp ../deb-pkgs/out/*.deb "${WORK}/tmp/"
else
    cp ../deb-pkgs/firmware-ufi003.deb ../deb-pkgs/openstick-utils-all.deb "${WORK}/tmp/"
fi
cp ../kernel/linux-image-*.deb chroot.sh "${WORK}/tmp/"
rsync -a --chown=root:root ../overlay/ "${WORK}/"
# 护栏:Debian 的 /lib /bin /sbin 都是指向 usr/* 的软链,overlay 里绝不能出现 lib/、bin/、sbin/ 目录,
# 否则 rsync 会把软链替换成真目录,/lib/ld-linux-aarch64.so.1 消失,chroot 直接起不来(曾白跑 55 分钟)
for d in lib bin sbin lib64; do
    if [ -e "${WORK}/$d" ] && [ ! -L "${WORK}/$d" ]; then
        echo "!! overlay 破坏了 /$d(应是指向 usr/$d 的软链,却成了真目录),拒绝继续" >&2
        exit 1
    fi
done
[ -e "${WORK}/lib/ld-linux-aarch64.so.1" ] || { echo "!! 动态加载器丢失:${WORK}/lib/ld-linux-aarch64.so.1" >&2; exit 1; }
# diag-router 用仓库里的 prebuilt(不在 chroot 里现场编)
if [ -f ../prebuilt/diag-router ]; then
    install -D -m 755 ../prebuilt/diag-router "${WORK}/usr/local/bin/diag-router"
    echo "    diag-router(prebuilt) 已拷入"
fi
chmod 600 "${WORK}"/etc/NetworkManager/system-connections/*.nmconnection
chmod 755 "${WORK}/root/usb-mode.sh" "${WORK}/root/imei.sh" \
          "${WORK}/usr/bin/rpmsgexport" "${WORK}/usr/local/share/diag-tools/"*.py
chmod 700 "${WORK}/root"

echo "=============================================================="
echo "[5/7] chroot 内定制(VARIANT=${VARIANT} BOARD=${BOARD} DTB=${DTB_NAME})"
echo "=============================================================="
for d in proc dev dev/pts sys; do mount --bind "/$d" "${WORK}/$d"; done
trap 'for d in proc dev/pts dev sys; do umount "${WORK}/$d" 2>/dev/null || true; done' EXIT
VARIANT="$VARIANT" LANG=C LANGUAGE=C LC_ALL=C chroot "${WORK}" /tmp/chroot.sh
for d in proc dev/pts dev sys; do umount "${WORK}/$d"; done
trap - EXIT

echo "=============================================================="
echo "[6/7] 收集构建信息"
echo "=============================================================="
cp "${WORK}/etc/debian_version" ./
mv -f "${WORK}/tmp/info.md"    "./info-${VARIANT}.md"
mv -f "${WORK}/tmp/verify.txt" "./verify-${VARIANT}.txt"
echo >> "info-${VARIANT}.md"
echo "🔗 [linux-headers & linux-libc-dev]($K_DEV_URL)" >> "info-${VARIANT}.md"
rm -rf "${WORK}"/tmp/* "${WORK}/root/.bash_history"

echo "=============================================================="
echo "[7/7] 生成 ext4 / sparse 镜像"
echo "=============================================================="
SIZE=$(( $(du -ms "${WORK}" | cut -f1) + 100 ))
echo "    ${WORK} $(du -ms "${WORK}" | cut -f1)MB -> 镜像 ${SIZE}MB"
dd if=/dev/zero of=debian-ufi003.img bs=1M count="$SIZE"
# -m 0:不保留 root 专用块。默认 5% 在 4GB eMMC 上白占约 180MB,
# 本机只有 root 用,留着没意义。
# -O ^metadata_csum_seed 之外不动的部分保持上游一致。
mkfs.ext4 -q -m 0 -L rootfs -U "$UUID" debian-ufi003.img
mkdir -p build
mount debian-ufi003.img build
rsync -aH "${WORK}/" build/
umount build
img2simg debian-ufi003.img "${IMG_OUT}"
rm -rf debian-ufi003.img build
ls -lh "${IMG_OUT}"
echo "==> 构建完成(BOARD=${BOARD} VARIANT=${VARIANT})"
