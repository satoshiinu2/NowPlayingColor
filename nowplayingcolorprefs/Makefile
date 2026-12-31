TARGET := iphone:clang:16.5:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = NowPlayingColorPrefs
NowPlayingColorPrefs_FILES = NPCPrefsRootListController.m NPCColorCell.m NPCSliderCell.m
NowPlayingColorPrefs_CFLAGS = -fobjc-arc
NowPlayingColorPrefs_FRAMEWORKS = UIKit CoreGraphics
NowPlayingColorPrefs_PRIVATE_FRAMEWORKS = Preferences
NowPlayingColorPrefs_INSTALL_PATH = /Library/PreferenceBundles
NowPlayingColorPrefs_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/bundle.mk
