ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = AutoWiFiBTPrefs

AutoWiFiBTPrefs_FILES = RootListController.m
AutoWiFiBTPrefs_INSTALL_PATH = /Library/PreferenceBundles
AutoWiFiBTPrefs_FRAMEWORKS = UIKit Foundation
AutoWiFiBTPrefs_PRIVATE_FRAMEWORKS = Preferences
AutoWiFiBTPrefs_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk

# 安装 PreferenceLoader 入口 plist
internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs.plist$(ECHO_END)
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs$(ECHO_END)
	$(ECHO_NOTHING)cp Resources/icon.png $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/AutoWiFiBTPrefs/icon.png$(ECHO_END)
