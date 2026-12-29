# ufi003-debian(定制版)

适用于 MSM8916 / 骁龙410 的 4G 上网棒,目前**只编两块板子**:

| 板子 | 型号 | compatible |
| --- | --- | --- |
| **ufi003** | UFI003 4G Modem Stick | `thwc,ufi003` |
| **jz02** | jz02-v10 4G Modem Stick | `thwc,jz02v10` |

上游:[KyonLi/ufi003-debian](https://github.com/KyonLi/ufi003-debian);
内核用本仓库配套的 fork **[PCAM00/ufi003-kernel](https://github.com/PCAM00/ufi003-kernel)**
(release `kernel-ch343-1`,含 CH343 USB 串口驱动,见下方)。

改过的部分见 `overlay/`(配置与脚本)、`rootfs/chroot.sh`(装包与定制)、
`deb-pkgs/repack.sh`(精简官方 deb)。

## 本分支的定制内容

| 项目 | 做法 |
| --- | --- |
| 发行版 | Debian **13 (trixie)** arm64 |
| 超频 | 每块板子单独出 boot:`boot-<board>-oc.img` 把 DTB 加上 3 档 OPP(1094.4/1152/1209.6MHz)→ **1.2GHz** |
| **GPU** | 内核开 `CONFIG_DRM_MSM=m` + headless 补丁,DTB 里 `&gpu` 开启 → `/dev/dri/renderD128`(Adreno 306,OpenGL ES 3.0) |
| modem / GPS | **全部去掉**(无基带):boot 的 DTB 删掉 `mpss` 保留内存区,rootfs 删掉 modem/GPS/ISDB-T/NFC 固件,不装 modemmanager/rmtfs/qrtr-tools,屏蔽 ModemManager / sim-changer / startup-diagnose |
| apt 源 | **仅阿里云**(`mirrors.aliyun.com`) |
| USB Gadget | `rndis` + `ffs(adb)`;RNDIS = 静态 **10.42.0.1/24**(对端设 10.42.0.2/24,不做 NAT) |
| 网络管理 | **NetworkManager**(配 nmtui);host 模式插 RTL8153 自动 DHCP 上网 |
| SSH | `openssh-server`,开机即开,`PermitRootLogin yes`,首次启动重新生成 host key |
| WiFi | **默认开着**(射频不关);要关用 `nmcli radio wifi off`(状态会保存),驱动/固件全保留 |
| **热点** | 预置 `ufi-hotspot` 连接:**SSID `ufi`** / WPA2 `12345678` / **10.42.0.1/24** / DHCP 10.42.0.10-100 / **不做 NAT**。<br>开:`nmtui` → Activate a connection → `ufi-hotspot`,或 `usb-mode.sh hotspot on` |
| 登录提示 | `/etc/motd` 只留一行系统名;USB 角色 + IP 由 `/etc/profile.d/00-usb-ip.sh` 动态打印 |
| /tmp | **在 eMMC 上**(不做 tmpfs 内存盘,避免 464MB 机器把 /tmp 写爆) |
| 精简 | 不装推荐包、不落 doc/man/info/locale;装 `net-tools`(ifconfig)、curl、nano、less、usbutils、rsync;zram 300%;journal 上限 32M |
| 文件系统 | **btrfs + zstd 透明压缩**(`compress=zstd:15`,整个 rootfs 自动压)—— 设备内实际占用 594→296MB(约一半);但 `rootfs.img.xz` 由 ext4 的 122M 涨到 177M(下载体积更大) |
| 省空间 | 删 `/usr/share/i18n`、perl unicore、python test/`__pycache__`;btrfs 压缩 |
| 主从切换 | `/root/usb-mode.sh host\|gadget\|status` |

## 两块板子(每次构建出两个 release)

| release | boot 镜像 | rootfs | 说明 |
| --- | --- | --- | --- |
| `…-ufi003` | `boot-ufi003-oc.img`(1.2GHz)/ `boot-ufi003.img`(原频兜底) | `rootfs.img.xz` | UFI003,无基带 |
| `…-jz02` | `boot-jz02-oc.img`(1.2GHz)/ `boot-jz02.img`(原频兜底) | 同上(通用) | jz02-v10,无基带 |

两块都只有 **无基带** 一种形态:rootfs 完全一致,boot 只是 DTB 不同。

boot 镜像由 `.github/build-boot.sh` 按板子生成:DTB 从内核 deb 里取,先删掉 `mpss`
保留内存区(不加载基带),再加 3 档 OPP,最后与内核 release 的 Image.gz/ramdisk
重新拼装(纯 Python 打包,带 SHA1 id)。

每个 release 附件:`verify.txt`、`info.md`,以及 lk2nd 引导器(best-effort):`…-ufi003` 是
`emmc_appsboot-test-signed.mbn`,`…-jz02` 是 `emmc_appsboot-jz02-test-signed.mbn`。
引导器必须按板子对应:`lk1st` 的 `LK2ND_COMPATIBLE` 是**编译期写死**的,两块板各编一份
(`aboot/build.sh` 里 `build_board` 调用两次),不能混刷。

## Adreno 306 headless GPU

无屏板子的 MDSS 是 disabled,MSM DRM 的 Adreno 就一直等不到 master。本固件在内核里解决:

1. `ufi003_defconfig` 开 `CONFIG_DRM_MSM=m`(它 select `DRM_SCHED`)
2. `adreno_device.c` 打 [headless 补丁](https://github.com/nerv-notebook/msm8916-headless-gpu):
   mdss 缺失/disabled 时自主注册 dummy msm master
3. DTB 里 `&gpu { status = "okay" }`
4. rootfs 装 Mesa freedreno 用户态 —— 必须**四个包齐全**,少一个就跑不起来:
   `libegl1`(GLVND loader,提供 `libEGL.so.1`)、`libgl1-mesa-dri`(freedreno 驱动本体)、
   `libgbm1`、`libgles2`、`libegl-mesa0`;外加 `/etc/modules-load.d/gpu.conf` 自动加载 `msm`

验证:

```sh
ls /dev/dri/                       # 期望 card1 + renderD128
dmesg | grep -iE 'adreno|msm .*gpu'
python3 /root/gpu-test/test_adreno_3d.py
python3 /root/gpu-test/benchmark_gpu.py
```

## 默认账号与地址

- root / `1234`(请 `passwd` 改掉)
- gadget 模式:RNDIS `usb*` = 静态 **10.42.0.1/24**,对端电脑设 **10.42.0.2/24**
- WiFi:默认开着。连网:`nmtui`,或 `nmcli device wifi connect <SSID> password <密码>`
- 热点(调试用):SSID **ufi** / 密码 `12345678` / 本机 **10.42.0.1/24**,
  客户端由 dnsmasq 发 10.42.0.10-100 的地址,**不发默认网关(无 NAT)**。
  开:`nmtui` 里选 `ufi-hotspot`,或 `/root/usb-mode.sh hotspot on`;关:`hotspot off`。
  开热点时会自动断开 WiFi 客户端连接(同一颗射频不能既是 STA 又是 AP),
  并临时让 RNDIS 让位(两者都是 10.42.0.1/24)。

## USB 主 / 从模式切换

机器上直接跑(详见 `/root/README.txt`):

```sh
/root/usb-mode.sh host      # U 口当主机:插 RTL8153 网口转 USB,本机借此上网
/root/usb-mode.sh gadget    # U 口当设备:RNDIS 10.42.0.1/24 + adb(开机默认)
/root/usb-mode.sh status    # 看当前状态
```

原理是切 msm8916 的 USB 角色:`/sys/class/udc/ci_hdrc.0/device/role`。

## 构建

推送到 `master` 即触发 GitHub Actions(`.github/workflows/build.yml`),构建完自动建 tag + release。
也可以在 Actions 页面手动 `workflow_dispatch`。

本地构建(需要 root):`rootfs/build.sh`,依赖
`debootstrap debian-archive-keyring rsync qemu-user-static binfmt-support android-sdk-libsparse-utils`。

构建期三点说明:

- **耗时几乎全在 qemu 模拟 arm64 上**。runner 是 x86_64，`debootstrap --second-stage`
  要模拟 arm64 去 `dpkg --configure` 整个基础系统——实测**这一阶段就占 51 分钟**
  （而下载 147 个基础包只要 ~5 分钟）。整轮构建约 **70 分钟**，和上游一致，属正常。
- **debootstrap 走 `deb.debian.org`** 而不是阿里云：runner 在海外，直连官方源更稳。
  成品系统里的 apt 源**仍然只有阿里云**，由 `overlay/etc/apt/sources.list` 决定，
  与构建期用哪个源无关。
- **必须装 `debian-archive-keyring`**。缺了它 debootstrap 会打印
  `Cannot check Release signature` 并**跳过校验**，等于基础系统是未经验证下载的；
  `build.sh` 现在会前置检查并直接拒绝构建。

## 注意

- rootfs 的 `/etc/fstab` 用 `PARTUUID=a7ab80e8-e9d1-e8cd-f157-93f69b1d141e`
  (与上游一致)。若你的设备分区 PARTUUID 不同,需要改这一行,否则起不来。
- 固件是**无基带**版本:4G 上网、短信、GPS 全部不可用(设计如此),只用 USB/有线/WiFi。
- `openstick-expanddisk-startup.service` 会在首次启动时把 rootfs 扩到整块 eMMC。
- 引导器生态要统一:UFI003 用 `thwc,ufi003` 一套,jz02 用 `thwc,jz02v10` 一套
  (各自的 lk2nd + 各自 release 里的 boot.img)。不要和 `handsome,openstick`
  那套(旧 OpenStick 引导器/DTB)混用,否则会起不来。
- **首启靠 lk2nd 补内存**:两块板的 DTB 里 `memory@80000000` 的 `reg` 长度是 `0`,
  由 lk2nd 启动时按 SMEM 填入真实大小,并补上 `/lk2nd`、`/lk2nd-hw` 节点。
  所以若没刷对应板的 lk1st、而是让原厂 aboot 直接引导 `boot.img`,
  内核会拿到 0 字节内存——**表现就是只亮红灯、串口完全没有输出**,
  并不是 DTB 或内核编译坏了。
- 出现“红灯 + 无日志”时的排查顺序:
  1. `lsusb` / `fastboot devices`:能认到 lk2nd 说明引导器在跑,问题在内核/串口;
     完全没设备,说明 lk1st 没运行(刷错板、刷错分区或签名被拒)。
  2. 确认刷的是本板对应的 `emmc_appsboot-*-test-signed.mbn`(UFI003 不带 `-jz02`)。
  3. `boot.img` 用 `fastboot flash boot` 刷(lk2nd 会自动落到 boot 分区 +512KiB 偏移),
     用 EDL `w boot` 写错偏移同样会无任何输出。
