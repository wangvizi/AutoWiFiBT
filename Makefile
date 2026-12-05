# ============================================================
#  AutoWiFiBT - iOS 15/16 rootless 越狱插件
#  rootless 依赖所有文件安装在 /var/jb 下，Theos 会自动处理路径
# ============================================================

export THEOS_PACKAGE_SCHEME = rootless

# 使用 clang + 最新 SDK，最低支持 iOS 15.0
TARGET = iphone:clang:latest:15.0
# 只编译 arm64：arm64e slice 在部分 rootless 环境(如 Dopamine)因 PAC 签名
# 不匹配会导致 SpringBoard 加载 dylib 时直接崩溃(安全模式)。arm64e 设备
# 完全兼容 arm64 slice，去掉 arm64e 可彻底规避此类崩溃。
ARCHS = arm64

# 安装后自动重启 SpringBoard 使插件生效
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AutoWiFiBT
AutoWiFiBT_FILES = Tweak.xm
AutoWiFiBT_CFLAGS = -fobjc-arc
AutoWiFiBT_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

# 编译设置面板子项目
SUBPROJECTS += AutoWiFiBTPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk
