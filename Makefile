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
ARCHS = arm64

# 安装后自动重启 SpringBoard 使插件生效
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AutoWiFiBT
AutoWiFiBT_FILES = Tweak.xm
AutoWiFiBT_CFLAGS = -fobjc-arc
AutoWiFiBT_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

# ============================================================
#  设置面板：纯 plist 方案（不再编译 PreferenceBundle 二进制）
#  arm64e 设备上加载自定义 PreferenceBundle 的 arm64e slice 会因 PAC
#  指针认证问题在进入面板时崩溃。改用 PreferenceLoader 的 Simple
#  Approach：entry + items 全部写在一个 plist 里，由系统自带的
#  PSListController 渲染，不执行任何自定义代码，彻底规避闪退。
#  开关的 PostNotification 同样由系统发送，与 tweak 侧 Darwin 通知对接。
# ============================================================
internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs.plist$(ECHO_END)
	$(ECHO_NOTHING)cp AutoWiFiBTPrefs/Resources/icon.png $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs/icon.png$(ECHO_END)
