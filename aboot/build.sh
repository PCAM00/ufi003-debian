#!/bin/bash
# ==============================================================================
#  为两块板各生成一份 lk1st 引导器(lk2nd 21.0)
#    ufi003 -> emmc_appsboot-test-signed.mbn
#    jz02   -> emmc_appsboot-jz02-test-signed.mbn
#  两块板的 lk2nd 设备节点由 ufi003.patch 写进 msm8916-512mb-mtp.dts。
#  注意:兼容值 (compatible) 是编译期固定的,所以必须一板一文件,
#        以前两份 release 发同一个文件,jz02 实际拿到的是 ufi003 的引导器。
# ==============================================================================
set -e
set -o pipefail

BRANCH=21.0
BUNDLE_DTB="msm8916-512mb-mtp.dtb"
TOOLCHAIN="arm-none-eabi-"
NPROC="$(nproc --all 2>/dev/null || echo 4)"

git clone -q -b "$BRANCH" https://github.com/msm8916-mainline/lk2nd.git --depth=1
git clone -q https://github.com/msm8916-mainline/qtestsign.git --depth=1
patch -p1 -d lk2nd < ufi003.patch

# $1 = compatible  $2 = 输出名前缀(不带 -test-signed.mbn)
build_board() {
    local compat="$1" pfx="$2"
    rm -rf "lk2nd/build-lk1st-msm8916"
    make -C lk2nd TOOLCHAIN_PREFIX="$TOOLCHAIN" \
        LK2ND_BUNDLE_DTB="$BUNDLE_DTB" LK2ND_COMPATIBLE="$compat" \
        lk1st-msm8916 -j"$NPROC"
    cp "lk2nd/build-lk1st-msm8916/emmc_appsboot.mbn" "$pfx.mbn"
    qtestsign/qtestsign.py aboot "$pfx.mbn"
    rm -f "$pfx.mbn"
    ls -l "${pfx}-test-signed.mbn"
}

build_board "thwc,ufi003"  "emmc_appsboot"
build_board "thwc,jz02v10" "emmc_appsboot-jz02"

echo "lk1st-msm8916-$(lk2nd/scripts/describe-version.sh)" > ver.txt
rm -rf lk2nd qtestsign
