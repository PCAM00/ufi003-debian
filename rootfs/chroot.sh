#!/bin/bash
# ==============================================================================
#  在 chroot 内以 root 运行:UFI003 Debian rootfs 的全部定制
#    - 只有一种形态:无基带(去 modem/GPS)+ Adreno 306 headless GPU
#    - apt 只用阿里云源(见 overlay/etc/apt/sources.list)
#    - 精简:不装推荐包 + 不落 doc/man/locale
#    - network-manager 装上;ssh 开机就开;WiFi 默认开着
#    - gadget RNDIS = 静态 10.42.0.1/24(对端 10.42.0.2/24,不做 NAT)
#    - 热点 ufi(10.42.0.1/24,DHCP,不做 NAT)
#    - /root/usb-mode.sh 切换 USB 主从模式
# ==============================================================================
set -e
export DEBIAN_FRONTEND=noninteractive
export LANG=C LANGUAGE=C LC_ALL=C

DIST=trixie
LANG_TARGET=en_US.UTF-8
PASSWORD=1234
NAME=ufi003

echo "=============================================================="
echo "[1/8] apt update(阿里云源)"
echo "=============================================================="
apt-get update

echo "=============================================================="
echo "[2/8] 精简安装核心组件"
echo "=============================================================="
apt-get -y install --no-install-recommends \
    locales ca-certificates tzdata \
    network-manager wpasupplicant iw rfkill nftables net-tools \
    openssh-server \
    zram-tools fake-hwclock systemd-timesyncd \
    iproute2 iputils-ping curl nano less usbutils rsync \
    libdrm-freedreno1 libgbm1 libegl1 libegl-mesa0 libgles2 libgl1-mesa-dri python3 \
    dnsmasq btrfs-progs

echo "=============================================================="
echo "[3/8] 安装项目自带 deb(精简固件/工具)+ 内核"
echo "=============================================================="
apt-get -y install /tmp/*.deb

# openstick 自带的扩容脚本只认 ext3/ext4;换成支持 btrfs 的版本
# (deb 刚装完会把 overlay 里的文件覆盖掉,所以必须在这里写)
cat > /usr/sbin/openstick-expanddisk-startup.sh <<'EOS'
#!/bin/sh
# 根分区首启自动扩到整块 eMMC(支持 btrfs / ext4)
get_root_mount_block() {
  awk '{if ($2 == "/") { print $1, $3; exit; }}' /proc/mounts
}
main() {
  set -- $(get_root_mount_block)
  BLOCK="$1"
  FSTYPE="$2"
  case "$FSTYPE" in
    btrfs)     logger "Resizing root $BLOCK(btrfs): btrfs filesystem resize max /"; btrfs filesystem resize max / ;;
    ext3|ext4) logger "Resizing root $BLOCK($FSTYPE): resize2fs"; resize2fs "$BLOCK" ;;
    *)         logger "rootfs is $FSTYPE, skip auto resize" ;;
  esac
}
main
EOS
chmod 755 /usr/sbin/openstick-expanddisk-startup.sh

echo "=============================================================="
echo "[4/8] locale / 时区"
echo "=============================================================="
sed -i -e "s/# $LANG_TARGET UTF-8/$LANG_TARGET UTF-8/" /etc/locale.gen
sed -i -e "s/# zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/" /etc/locale.gen
locale-gen
update-locale LANG=$LANG_TARGET LC_ALL=$LANG_TARGET LANGUAGE=$LANG_TARGET
ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
echo "Asia/Shanghai" > /etc/timezone

echo "=============================================================="
echo "[5/8] root 密码 / SSH"
echo "=============================================================="
echo -e "$PASSWORD\n$PASSWORD" | passwd
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
sed -i 's/^#\?UseDNS.*/UseDNS no/' /etc/ssh/sshd_config
rm -f /etc/ssh/ssh_host_*

echo "=============================================================="
echo "[6/8] zram(300%,lzo-rle)/ journal 上限 / resolv.conf / dnsmasq"
echo "=============================================================="
sed -i 's/^#\?ALGO=.*/ALGO=lzo-rle/' /etc/default/zramswap
sed -i 's/^#\?PERCENT=.*/PERCENT=300/' /etc/default/zramswap
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=32M\n' > /etc/systemd/journald.conf.d/10-size.conf
echo -n > /etc/resolv.conf

# dnsmasq 只当热点的 DHCP 服务器(模板单元按需启动),屏蔽发行版自带的常驻服务
systemctl disable dnsmasq.service >/dev/null 2>&1 || true
systemctl mask dnsmasq.service >/dev/null 2>&1 || true

echo "=============================================================="
echo "[7/8] 去基带 + 服务"
echo "=============================================================="
# 无基带:删掉 modem / GPS / ISDB-T / NFC 固件,基带子系统不再有可用固件
rm -rf /usr/lib/firmware/modem.* /usr/lib/firmware/mba.mbn \
       /usr/lib/firmware/modem_pr /usr/lib/firmware/isdbtmm.* \
       /usr/lib/firmware/nfc_test.bin

# 基带相关的服务全部屏蔽(不装 modemmanager/rmtfs/qrtr-tools)
for u in ModemManager.service openstick-sim-changer.service \
         openstick-startup-diagnose.service openstick-startup-diagnose.timer; do
    systemctl disable "$u" >/dev/null 2>&1 || true
    systemctl mask "$u" >/dev/null 2>&1 || true
done

# ext4 的 e2scrub 服务在 btrfs 根上没意义(e2fsprogs 默认还会 enable),一起屏蔽
for u in e2scrub_reap.service e2scrub_all.timer; do
    systemctl disable "$u" >/dev/null 2>&1 || true
    systemctl mask "$u" >/dev/null 2>&1 || true
done

# 该开的服务:ssh / NetworkManager / zram / gadget / 首次扩容
systemctl enable ssh.service NetworkManager.service zramswap.service 2>/dev/null || true
systemctl enable openstick-gc-startup.service usb-mode-apply.service openstick-button-monitor.service \
                 openstick-expanddisk-startup.service \
                 regenerate-ssh-host-keys.service 2>/dev/null || true

# systemctl enable 在 chroot 里偶尔会静默失败,这里补 symlink 兜底
ensure_enabled() {
    unit="$1"; target="$2"
    link="/etc/systemd/system/${target}.wants/${unit}"
    [ -e "/lib/systemd/system/${unit}" ] || return 0
    if [ ! -L "$link" ] && [ ! -e "$link" ]; then
        mkdir -p "/etc/systemd/system/${target}.wants"
        ln -sf "/lib/systemd/system/${unit}" "$link"
        echo "  [ensure] 补上 ${target}.wants/${unit}"
    fi
}
ensure_enabled ssh.service multi-user.target
ensure_enabled NetworkManager.service multi-user.target
ensure_enabled zramswap.service multi-user.target
ensure_enabled regenerate-ssh-host-keys.service multi-user.target
ensure_enabled openstick-expanddisk-startup.service multi-user.target
ensure_enabled openstick-gc-startup.service default.target
ensure_enabled openstick-button-monitor.service default.target
ensure_enabled usb-mode-apply.service multi-user.target

echo "=============================================================="
echo "[8/8] 清理 + 生成校验报告"
echo "=============================================================="
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb
apt-get clean
# ---- 省空间 ----
# locale 已生成,i18n 源数据/charmaps 不再需要(约 25MB)
rm -rf /usr/share/i18n /usr/share/groff /usr/share/lintian /usr/share/bash-completion
# perl 的 Unicode 表(只有 unicore 是大头,别删整个 perl,dpkg 维护脚本要用)
rm -rf /usr/lib/aarch64-linux-gnu/perl/*/unicore 2>/dev/null || true
# python 的标准库测试套件 + 编译缓存
rm -rf /usr/lib/python3.*/test /usr/lib/python3.*/lib2to3 2>/dev/null || true
find /usr/lib/python3.* -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
# 注意:Debian 13 的 libgl1-mesa-dri 只有 libdril_dri.so 一个真文件,
# 其余 *_dri.so 全是指向它的软链 —— 千万不要按名字删,否则会把唯一的实现删掉、
# GPU 直接不可用。这个包总共才 307KB,没有裁剪价值,保持原样。

set +e
{
    echo "== Debian 版本 =="
    cat /etc/debian_version
    grep -E '^(PRETTY_NAME|VERSION_CODENAME)' /etc/os-release
    echo
    echo "== apt 源 =="
    cat /etc/apt/sources.list
    echo
    echo "== 文件系统 =="
    cat /etc/fstab
    echo
    echo "== 开机启用的 unit =="
    echo "-- multi-user.target.wants --"
    ls -1 /etc/systemd/system/multi-user.target.wants/ 2>/dev/null | sort
    echo "-- default.target.wants --"
    ls -1 /etc/systemd/system/default.target.wants/ 2>/dev/null | sort
    echo "-- 被屏蔽的 unit(mask) --"
    ls -1 /etc/systemd/system/ 2>/dev/null | grep -E '^ModemManager|^openstick-sim|^openstick-startup|^e2scrub'
    echo
    echo "== 关键包 =="
    for p in network-manager openssh-server wpasupplicant zram-tools nftables net-tools \
             dnsmasq btrfs-progs modemmanager rmtfs qrtr-tools openstick-utils openstick-firmware; do
        printf '%-22s %s\n' "$p" "$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null || echo '(未安装)')"
    done
    printf '%-22s ' linux-image
    dpkg-query -W -f='${Package} ${Version}\n' 'linux-image-*' 2>/dev/null || echo '(未安装)'
    echo
    echo "== 内核文件 =="
    ls -1 /boot 2>/dev/null
    echo
    echo "== modem 相关残留(应为空) =="
    ls -1 /usr/lib/firmware 2>/dev/null | grep -iE '^modem|^mba|isdbtmm|nfc_test' || echo "(已清空)"
    echo
    echo "== WiFi 固件(应保留) =="
    ls -1 /usr/lib/firmware 2>/dev/null | grep -iE '^wcnss' || echo "(缺失!)"
    ls -1 /usr/lib/firmware/wlan/prima/ 2>/dev/null || true
    echo
    echo "== 热点 / RNDIS 连接配置 =="
    ls -l /etc/NetworkManager/system-connections/ 2>/dev/null
    echo "-- 热点 --"
    grep -E '^(ssid|method|addresses|never-default)' /etc/NetworkManager/system-connections/ufi-hotspot.nmconnection 2>/dev/null
    echo
    echo "== GPU 用户态库 =="
    ls -l /usr/lib/aarch64-linux-gnu/libEGL.so.1 /usr/lib/aarch64-linux-gnu/libgbm.so.1 2>/dev/null || echo "(缺)"
    ls -1 /usr/lib/aarch64-linux-gnu/dri/msm_dri.so 2>/dev/null || echo "(缺 msm_dri.so)"
    cat /etc/modules-load.d/gpu.conf 2>/dev/null
    echo
    echo "== /root =="
    ls -l /root/ 2>/dev/null
    echo
    echo "== 系统占用 =="
    df -h / | tail -1
    du -sh /usr 2>/dev/null
    du -sh /var 2>/dev/null
} > /tmp/verify.txt 2>&1
set -e

cat /tmp/verify.txt

rm -f /tmp/*.deb

vmlinuz_name=$(basename /boot/vmlinuz-*)
BOARD_NAME="${BOARD:-ufi003}"
cat <<EOF > /tmp/info.md
- 板子: $BOARD_NAME
- 变体: 无基带(去 modem/GPS)
- 发行版: Debian $(cat /etc/debian_version) (trixie) arm64,已精简
- 内核版本: ${vmlinuz_name#*-}   (boot-$BOARD_NAME-oc.img = 无基带 + 1.2GHz + Adreno headless GPU)
- 默认用户名: root
- 默认密码: $PASSWORD
- RNDIS 地址: 静态 10.42.0.1/24(gadget 模式;对端设 10.42.0.2/24,不做 NAT)
- WiFi: 默认开(nmcli radio wifi off 可关)
- 热点: nmtui 里选 ufi-hotspot,或 /root/usb-mode.sh hotspot on|off
        SSID ufi / WPA2 / 10.42.0.1/24 / DHCP 10.42.0.10-100 / 不做 NAT
- USB 主从切换: /root/usb-mode.sh host | gadget | status
- GPU: /dev/dri/renderD128(Adreno 306,OpenGL ES 3.0),测试 python3 /root/gpu-test/test_adreno_3d.py
- 文件系统: btrfs + zstd 透明压缩(compress=zstd:15)
- apt 源: 仅阿里云
- /tmp 在 eMMC 上(非内存盘)
EOF

echo "==> chroot 定制完成"
