#!/bin/bash
# ==============================================================================
#  按板子生成 boot 镜像(无基带 / 已带 headless GPU 内核)
#    - Image.gz + ramdisk + cmdline:从内核 release 的 boot.img 里取
#    - DTB:从内核 deb 里按板子取,删掉 mpss 保留内存区(不再加载基带),
#           再另生成一份加 3 档 1.2GHz OPP 的
#    - 纯 Python 重打包(不依赖 mkbootimg;id 字段按上游算法)
#  用法:
#    BOARD=ufi003 DTB_NAME=msm8916-thwc-ufi003  bash .github/build-boot.sh
#    BOARD=jz02   DTB_NAME=msm8916-thwc-jz02v10 bash .github/build-boot.sh
#  产物: kernel/boot-<board>.img(原频)+ kernel/boot-<board>-oc.img(1.2GHz)
#  两个都是无基带版本。
# ==============================================================================
set -e
set -o pipefail

KERNEL_TAG="${KERNEL_TAG:-kernel-ch343-1}"
BASE="${KERNEL_BASE:-https://github.com/PCAM00/ufi003-kernel/releases/download/${KERNEL_TAG}}"
BOARD="${BOARD:-ufi003}"
DTB_NAME="${DTB_NAME:-msm8916-thwc-ufi003}"
DL="${DL_PREFIX:-}"

cd "$(dirname "$0")/.."
OUT="$(pwd)/kernel"
mkdir -p "$OUT"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

echo "==> [1/4] 下载 boot.img 与内核 deb(BOARD=$BOARD,DTB=$DTB_NAME)"
# 不用 api.github.com 查资产名:CI runner 的出口 IP 常被未鉴权限流返回 403。
# release 页面的 expanded_assets 是公开 HTML,不鉴权、不限流,稳定得多。
if [ -z "${DEB_NAME:-}" ]; then
    DEB_NAME=$(curl -fsSL --retry 3 --retry-all-errors \
        "https://github.com/PCAM00/ufi003-kernel/releases/expanded_assets/${KERNEL_TAG}" \
        | grep -oE 'linux-image-[^"<>/]+_arm64\.deb' | sed -n '1p')
    [ -n "$DEB_NAME" ] || { echo "!! 取不到内核 deb 名(release ${KERNEL_TAG} 页面异常)" >&2; exit 1; }
    echo "    deb = $DEB_NAME"
fi
wget -q -O boot.img "${DL}${BASE}/boot.img"
wget -q -O k.deb   "${DL}${BASE}/${DEB_NAME}"
ls -l boot.img k.deb

echo "==> [2/4] 从 deb 提取 $DTB_NAME.dtb"
python3 - "$DTB_NAME" <<'PY'
import lzma, tarfile, io, sys
dtb = sys.argv[1]
d = open('k.deb', 'rb').read()
i = d.index(b'data.tar'); sz = int(d[i+48:i+58].strip())
with lzma.open(io.BytesIO(d[i+60:i+60+sz])) as x:
    with tarfile.open(fileobj=x, mode='r:') as t:
        for m in t.getmembers():
            if m.name.endswith('/qcom/' + dtb + '.dtb'):
                open('board.dtb', 'wb').write(t.extractfile(m).read())
                print('取到', m.name, m.size, '字节')
                break
        else:
            raise SystemExit('deb 里没找到 ' + dtb + '.dtb')
PY

echo "==> [3/4] 去基带 + 生成 1.2GHz DTB,重打包两个 boot"
dtc -I dtb -O dts board.dtb -o board.dts
python3 - <<'PY'
import re
src = open('board.dts', encoding='utf-8').read()

def drop_node(text, name):
    """删除 name { ... } 整个块(按花括号配对)"""
    m = re.search(r'\n(\s*)' + re.escape(name) + r' \{', text)
    if not m:
        return text, False
    i = text.index('{', m.start())
    depth = 0
    for j in range(i, len(text)):
        if text[j] == '{': depth += 1
        elif text[j] == '}':
            depth -= 1
            if depth == 0:
                end = j + 1
                if end < len(text) and text[end] == ';': end += 1
                while end < len(text) and text[end] == '\n': end += 1
                return text[:m.start()] + '\n' + text[end:], True
    return text, False

# 去基带的关键:删掉 mpss 保留内存区(modem remoteproc 会 probe 失败)
for node in ('mpss@86800000', 'mpss@0'):
    src, ok = drop_node(src, node)
    print(f'  去基带: {"已删除 " + node if ok else node + " 不存在"}')
assert 'mpss@86800000' not in src and '\tmpss@0 {' not in src, 'mpss 没删干净'

# 光删保留内存还不够:remoteproc@4080000 (qcom,msm8916-mss-pil) 仍是 status=okay,
# 会去 probe 已删掉的 modem 固件 → 直接把它 status 改成 disabled。
m = re.search(r'remoteproc@4080000 \{.*?status = "okay";', src, re.S)
if m:
    block = m.group(0).replace('status = "okay";', 'status = "disabled";', 1)
    src = src[:m.start()] + block + src[m.end():]
    print('  去基带: remoteproc@4080000 status -> disabled')
else:
    print('  去基带: 未找到 remoteproc@4080000(跳过)')

# 原频版 DTB = 删过 mpss、不加 OPP
open('base.dts', 'w', encoding='utf-8').write(src)

# OC 版 = 再加 3 档 OPP(幂等)
oc_src = src
if 'opp-1209600000' in oc_src:
    print('DTB 里已有 1.2GHz OPP,跳过插入')
else:
    m = re.search(r'\n(\s*)opp-998400000 \{\n\s+opp-hz = <0x00 0x3b826000>;\n(\s*)\};', oc_src)
    assert m, '没找到 opp-998400000 锚点'
    ind = m.group(1)
    add = ''.join(f'\n{ind}opp-{hz} {{\n{ind}\topp-hz = <0x00 0x{hz:x}>;\n{ind}}};'
                  for hz in (1094400000, 1152000000, 1209600000))
    oc_src = oc_src[:m.end()] + add + oc_src[m.end():]
    print('已插入 3 档 OPP')
open('oc.dts', 'w', encoding='utf-8').write(oc_src)
PY
dtc -I dts -O dtb base.dts -o base.dtb
dtc -I dts -O dtb oc.dts   -o board-oc.dtb
# 注意:不能用 "xxx | grep -q"(grep -q 命中即关管道 -> 上游 SIGPIPE,pipefail 判失败)
CHECK=$(dtc -I dtb -O dts board-oc.dtb 2>/dev/null) || { echo "反编译校验失败" >&2; exit 1; }
case "$CHECK" in
    *0x48190800*) echo "校验: 1.2GHz OPP 已写入 OK" ;;
    *) echo "校验失败:新 DTB 里没有 1.2GHz OPP" >&2; exit 1 ;;
esac

python3 - <<'PY'
import os, struct, hashlib
d = open('boot.img', 'rb').read()
assert d[:8] == b'ANDROID!', '不是 Android boot 镜像'
ksize,kaddr,rsize,raddr,ssize,saddr,tags,page,hver,osver = struct.unpack_from('<10I', d, 8)
assert hver == 0, f'header_version={hver},只支持 v0'
def align(n): return (n + page - 1) // page * page
k = d[page:page+ksize]
r = d[page+align(ksize):page+align(ksize)+rsize]
i = k.rfind(b'\xd0\x0d\xfe\xed')
assert i > 0, 'kernel blob 里没找到 DTB'
image = k[:i]
cmd = d[64:576].rstrip(b'\0')

def pack(dtb_bytes, out):
    kb = image + dtb_bytes
    sha = hashlib.sha1()
    sha.update(kb); sha.update(struct.pack('<I', len(kb)))
    sha.update(r);  sha.update(struct.pack('<I', len(r)))
    sha.update(struct.pack('<I', 0))
    hdr = struct.pack('<8s10I16s512s', b'ANDROID!', len(kb), kaddr, len(r), raddr,
                      ssize, saddr, tags, page, hver, osver, b'', cmd.ljust(512, b'\0'))
    hdr += sha.digest() + b'\0' * 12          # id = SHA1(20B) + 12B 零
    hdr += b'\0' * (1632 - len(hdr))          # v0 头完整 1632
    o = hdr + b'\0' * (page - len(hdr))
    o += kb + b'\0' * (align(len(kb)) - len(kb))
    o += r  + b'\0' * (align(len(r)) - len(r))
    open(out, 'wb').write(o)
    print(out, len(o), '字节')
    return o

stock = pack(open('base.dtb', 'rb').read(),     'boot-stock.img')
oc    = pack(open('board-oc.dtb', 'rb').read(), 'boot-oc.img')
assert oc != stock, 'oc 与原频镜像内容相同,OPP 没生效'
# 按内容校验(不能按大小:去基带删节点会抵消加 OPP 带来的增长)
OPP_MARK = bytes.fromhex('48190800')      # 1209600000 的低 4 字节
MPSS = b'mpss@86800000'
assert OPP_MARK in oc,        'oc 镜像里没有 1.2GHz OPP'
assert OPP_MARK not in stock, '原频镜像里不该有 1.2GHz OPP'
assert MPSS not in oc and MPSS not in stock, '去基带失败:镜像里仍能看到 mpss 保留内存区'
print('结构校验通过(无基带 + OPP 标记均已确认)')
PY

echo "==> [4/4] 拷出"
cp boot-oc.img   "$OUT/boot-$BOARD-oc.img"
cp boot-stock.img "$OUT/boot-$BOARD.img"
ls -l "$OUT"/boot-"$BOARD"*.img
md5sum "$OUT"/boot-"$BOARD"*.img
echo "==> 完成: BOARD=$BOARD(无基带)"
