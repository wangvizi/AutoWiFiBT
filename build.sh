#!/usr/bin/env bash
# ============================================================
#  AutoWiFiBT 一键打包脚本
#  在没有网络限制的 Mac / Linux 主机上运行，自动编译并生成 .deb
#  前置条件：安装 Theos + iOS 16 SDK（见脚本内说明）
# ============================================================
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log()  { echo -e "${GREEN}[AutoWiFiBT]${NC} $1"; }
warn() { echo -e "${YELLOW}[警告]${NC} $1"; }
err()  { echo -e "${RED}[错误]${NC} $1"; }

cd "$(dirname "$0")"

# ---------- 1. 检查 Theos ----------
if [ -z "$THEOS" ]; then
    # 常见安装路径
    for p in "$HOME/theos" "/opt/theos" "/usr/local/theos"; do
        if [ -f "$p/bin/nic.pl" ]; then export THEOS="$p"; break; fi
    done
fi
if [ -z "$THEOS" ] || [ ! -f "$THEOS/bin/nic.pl" ]; then
    err "未找到 Theos。请先安装："
    echo "    bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/theos/theos/master/bin/install-theos)\""
    echo "  然后安装 iOS SDK： \$THEOS/bin/install-sdk 16.5"
    exit 1
fi
log "Theos: $THEOS"

# ---------- 2. 检查 iOS SDK ----------
sdk_count=$(find "$THEOS/sdks" -maxdepth 1 -type d -name 'iPhoneOS*.sdk' 2>/dev/null | wc -l | tr -d ' ')
if [ "$sdk_count" -eq 0 ]; then
    err "未找到 iOS SDK。请执行： $THEOS/bin/install-sdk 16.5"
    exit 1
fi
log "找到 $sdk_count 个 iOS SDK"

# ---------- 3. 检查 Cephei 头文件 ----------
if [ ! -f "$THEOS/include/HBPreferences.h" ] && \
   [ ! -d "$THEOS/include/Cephei" ]; then
    warn "缺少 Cephei 头文件（HBPreferences.h）。"
    warn "请从 https://github.com/hbang/Cephei 下载并将 include/ 内容放入 $THEOS/include/"
    warn "否则编译会失败。"
fi

# ---------- 4. 清理旧产物 ----------
log "清理旧的编译产物..."
make clean >/dev/null 2>&1 || true

# ---------- 5. 编译打包 ----------
log "开始编译并打包 deb（rootless / iphoneos-arm64）..."
if make package; then
    deb=$(find packages -name '*.deb' -type f 2>/dev/null | head -1)
    if [ -n "$deb" ]; then
        log "✅ 打包完成： $deb"
        echo ""
        echo "安装到设备（任选其一）："
        echo "  1) scp '$deb' root@设备IP:/var/tmp/ && ssh root@设备IP 'dpkg -i /var/tmp/$(basename "$deb")'"
        echo "  2) 设置 THEOS_DEVICE_IP 后执行： make install"
        echo "  3) 用 Sileo/Zebra 安装该 deb"
    else
        err "编译看似成功，但没找到 .deb 文件，请检查 packages/ 目录。"
        exit 1
    fi
else
    err "编译失败。请检查上面的错误日志。"
    exit 1
fi
