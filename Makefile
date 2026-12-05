# ============================================================
#  AutoWiFiBT - iOS 15/16 rootless 越狱插件
#  rootless 依赖所有文件安装在 /var/jb 下，Theos 会自动处理路径
# ============================================================

export THEOS_PACKAGE_SCHEME = rootless

# 使用 clang + 最新 SDK，最低支持 iOS 15.0
TARGET = iphone:clang:latest:15.0
# 主 tweak dylib 只编译 arm64：arm64e slice 注入 SpringBoard 时因 PAC 签名
# 问题会触发安全模式（已实测）。arm64 dylib 由 ElleKit 注入 arm64e 的
# SpringBoard 稳定可用。
# 注意：设置面板 bundle 独立编译为 arm64e（见 AutoWiFiBTPrefs/Makefile），
# 因为 settings 进程以 arm64e 运行，dlopen 纯 arm64 bundle 会失败。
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
