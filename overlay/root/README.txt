================================================================================
 UFI003 (MSM8916 / 骁龙410) Debian 使用说明
================================================================================

硬件        UFI003_MB_V02 / 512MB RAM / 4GB eMMC
系统        Debian 13 (trixie) arm64,已精简
内核        6.12.94-msm8916  boot-<board>-oc.img  ← 超频至 1.2GHz + Adreno 306 headless
apt 源      仅阿里云 (mirrors.aliyun.com)

--------------------------------------------------------------------------------
1. 登录
--------------------------------------------------------------------------------
  用户 root    密码 1234
  开机 SSH 就是开的(22 端口),请尽快改密码: passwd

  登录后会打印当前 USB 角色和 IP(挂在 /etc/profile.d/00-usb-ip.sh)。

  串口调试: 接 U 口旁的串口(ttyMSM0, 115200)可看到内核与 systemd 输出。

--------------------------------------------------------------------------------
2. USB 主 / 从模式切换
--------------------------------------------------------------------------------
  /root/usb-mode.sh host       U 口当【主机】
                               插 RTL8153 网口转 USB,本机即可通过它上网
                               (NetworkManager 自动 DHCP,插上就能用)

  /root/usb-mode.sh gadget     U 口当【设备】(开机默认)
                               对电脑提供 RNDIS 网卡 + adb
                               本机 = 10.42.0.1/24;对端电脑请设 10.42.0.2/24
                               (静态地址,不做 NAT)

  /root/usb-mode.sh status     看当前模式、网卡、地址

  开机默认 = gadget 模式,由 openstick-gc-startup.service 负责建立。

--------------------------------------------------------------------------------
3. 网络 / WiFi
--------------------------------------------------------------------------------
  WiFi 默认是【开】的(驱动/固件全保留),网络全交给 NetworkManager:
      nmtui                                    # 文本界面:连 WiFi / 看设备
      nmcli radio wifi off                     # 不想用就把射频关掉(状态会保存)
      nmcli radio wifi on                      # 再打开
      nmcli device wifi connect <SSID> password <密码>
  
热点(调试用,已预置好):
    nmtui                                  # Activate a connection -> ufi-hotspot
    /root/usb-mode.sh hotspot on           # 等价的一条命令
    /root/usb-mode.sh hotspot off          # 关掉

    SSID ufi / 密码 12345678 / 本机 10.42.0.1/24
    客户端由 dnsmasq 发 10.42.0.10-100 的地址,不发默认网关 —— 也就是不做 NAT,
    只能用来访问这台机器本身(调试/传文件),不能拿它当上网出口。
    同一颗射频不能既是 STA 又是 AP:开热点会自动断开当前的 WiFi 客户端连接;
    热点与 RNDIS 同网段(10.42.0.1/24),所以开热点期间 RNDIS 会临时让位,关了自动恢复。

  RNDIS 配置在 /etc/NetworkManager/system-connections/rndis-usb0.nmconnection
  (文件权限必须是 600,否则 NetworkManager 会忽略它)

--------------------------------------------------------------------------------
4. 已去掉的东西(无基带固件,modem / GPS 全砍了)
--------------------------------------------------------------------------------
  - boot 的 DTB 里删掉了 mpss 保留内存区:modem 子系统(GPS 也在 modem 里)不加载
  - rootfs 里删掉了 modem.* / mba.mbn / modem_pr / isdbtmm / nfc_test 等固件
  - 没装 modemmanager / rmtfs / qrtr-tools
  - 屏蔽了 openstick-sim-changer.service(换 SIM 用)和
    openstick-startup-diagnose.timer(它会在离线时自动拉起 WiFi 热点,这个不要了)
  - 没有 IMEI / DIAG 工具链(无基带用不上)

  无线(wcnss + wlan/prima)固件保留,所以 WiFi 随时能用。

--------------------------------------------------------------------------------
5. 精简相关
--------------------------------------------------------------------------------
  - 全局不装推荐包(/etc/apt/apt.conf.d/01norecommends)
  - 不落 doc/man/info/locale(/etc/dpkg/dpkg.cfg.d/01-nodoc)
  - /tmp 在 eMMC 上(不做内存盘,免得小内存机器把 /tmp 写爆)
  - 常用工具:net-tools(ifconfig)/ curl / nano / less / usbutils / rsync
  - rootfs 是 btrfs + zstd 透明压缩(compress=zstd:15),设备内占用约 296MB(ext4 约 594MB)
    但 rootfs.img.xz 比 ext4 版大(177M vs 122M),下载体积没省
  - 首启自动扩容用的是 btrfs filesystem resize max /
  - zram 交换 = 内存的 300%,lzo-rle(小内存机器很有用)
  - systemd journal 上限 32M,不会无限写 eMMC
    (/etc/systemd/journald.conf.d/10-size.conf)

--------------------------------------------------------------------------------
6. 常用检查
--------------------------------------------------------------------------------
  ip -br addr / ifconfig            # 网卡与地址
  nmcli device status               # NetworkManager 视角
  systemctl status openstick-gc-startup.service
  dmesg | grep -iE 'ci_hdrc|udc|r8152|wcnss'
  journalctl -b | tail -50

--------------------------------------------------------------------------------
7. 刷机(简要)
--------------------------------------------------------------------------------
  boot.img     → 写 boot 分区:  dd if=boot.img of=/dev/disk/by-partlabel/boot bs=1M
  rootfs.img   → 写 rootfs 分区(用 EDL / QFIL / 已有系统里 dd 到对应分区)
  内核 deb     → 想手动换内核时: apt purge linux-image* && apt install ./linux-image*.deb

  ★ rootfs 第一次启动会自动 resize 到整块 eMMC(openstick-expanddisk-startup.service)
================================================================================
