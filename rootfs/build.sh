#!/bin/bash
# ==============================================================================
#  UFI003 Debian rootfs 构建(in CI / 本地 root 环境运行)
#    - 发行版 : Debian 13 trixie, arm64
#    - apt 源 : 仅阿里云
#    - 变体   : 只有一种 —— 无基带(去 modem/GPS)+ 1.2GHz + Adreno 306 headless GPU
#    - 定制   : 见 ../overlay/ 与 chroot.sh
#  用法: BOARD=ufi003|jz02 ./build.sh
# ==============================================================================
set -e
set -o pipefail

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
BOOT_MODEM_URL="${KERNEL_BASE}/boot.img"           # 只作 Image/ramdisk 来源
K_DEV_URL="https://github.com/PCAM00/ufi003-kernel/releases/tag/${KERNEL_TAG}"
UUID=62ae670d-01b7-4c7d-8e72-60bcd00410b7

BASE="debian-base"            # debootstrap 的干净底
WORK="debian-rootfs"
IMG_OUT="rootfs.img"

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
if [ ! -s ../kernel/boot-base.img ]; then
    wget -q -O ../kernel/boot-base.img "$BOOT_MODEM_URL"
fi
if [ ! -f ../kernel/linux-image-*.deb ]; then
    # 走 release 页 HTML,避开 api.github.com 的 403 限流
    DEB=$(curl -fsSL --retry 3 --retry-all-errors \
        "https://github.com/PCAM00/ufi003-kernel/releases/expanded_assets/${KERNEL_TAG}" \
        | grep -oE 'linux-image-[^"<>/]+_arm64\.deb' | sed -n '1p')
    [ -n "$DEB" ] || { echo "!! 取不到内核 deb 名" >&2; exit 1; }
    echo "    内核 deb:$DEB"
    wget -q -P ../kernel "${KERNEL_BASE}/$DEB"
fi
# 生成 boot(原频 + 1.2GHz),两份都是无基带
if [ ! -f "../kernel/boot-${BOARD}-oc.img" ]; then
    BOARD="$BOARD" DTB_NAME="$DTB_NAME" KERNEL_TAG="$KERNEL_TAG" \
        bash ../.github/build-boot.sh
fi

echo "=============================================================="
echo "[2/7] 项目自带 deb(精简版)"
echo "=============================================================="
bash ../deb-pkgs/repack.sh ../deb-pkgs

echo "=============================================================="
echo "[3/7] debootstrap $DIST/arm64(存 ${BASE})"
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
cp ../deb-pkgs/out/*.deb "${WORK}/tmp/"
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
chmod 600 "${WORK}"/etc/NetworkManager/system-connections/*.nmconnection
chmod 755 "${WORK}/root/usb-mode.sh"
chmod 700 "${WORK}/root"

echo "=============================================================="
echo "[5/7] chroot 内定制(BOARD=${BOARD} DTB=${DTB_NAME})"
echo "=============================================================="
for d in proc dev dev/pts sys; do mount --bind "/$d" "${WORK}/$d"; done
trap 'for d in proc dev/pts dev sys; do umount "${WORK}/$d" 2>/dev/null || true; done' EXIT
LANG=C LANGUAGE=C LC_ALL=C chroot "${WORK}" /tmp/chroot.sh
for d in proc dev/pts dev sys; do umount "${WORK}/$d"; done
trap - EXIT

echo "=============================================================="
echo "[6/7] 收集构建信息"
echo "=============================================================="
cp "${WORK}/etc/debian_version" ./
mv -f "${WORK}/tmp/info.md"    ./info.md
mv -f "${WORK}/tmp/verify.txt" ./verify.txt
echo >> "info.md"
echo "🔗 [linux-headers & linux-libc-dev]($K_DEV_URL)" >> "info.md"
rm -rf "${WORK}"/tmp/* "${WORK}/root/.bash_history"

echo "=============================================================="
echo "[7/7] 生成 btrfs(zstd) / sparse 镜像"
echo "=============================================================="
SIZE=$(( $(du -ms "${WORK}" | cut -f1) + 100 ))
echo "    ${WORK} $(du -ms "${WORK}" | cut -f1)MB -> 镜像 ${SIZE}MB"
dd if=/dev/zero of=debian-ufi003.img bs=1M count="$SIZE"
# 根文件系统 = btrfs + zstd 压缩:整个 rootfs 透明压缩(挂载级开关,不用逐文件打标记)
# fstab 里也带 compress=zstd:15(见 overlay/etc/fstab),以后写的新文件同样压缩
mkfs.btrfs -f -L rootfs -U "$UUID" debian-ufi003.img >/dev/null
mkdir -p build
mount -o compress=zstd:15 debian-ufi003.img build
rsync -aH "${WORK}/" build/
sync
# du 在 btrfs 上不反映压缩后的实际占用,用 btrfs filesystem usage 看
echo "    压缩后占用: $(btrfs filesystem usage -b build 2>/dev/null | awk -F: '/Used:/{print $2+0; exit}' || true) B  (原始 ${SIZE}MB)"
umount build
# 构建期自检:btrfs 镜像必须能通过 btrfs check,别把坏镜像上传
BCHK=$(mktemp)
if ! btrfs check --readonly debian-ufi003.img >"$BCHK" 2>&1; then
    cat "$BCHK"; echo "!! btrfs check 失败" >&2; exit 1
fi
grep -E 'file data blocks allocated|referenced' "$BCHK"
rm -f "$BCHK"
img2simg debian-ufi003.img "${IMG_OUT}"
rm -rf debian-ufi003.img build
ls -lh "${IMG_OUT}"
echo "==> 构建完成(BOARD=${BOARD},无基带)"
