TARGET := iphone:clang:16.5:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = NowPlayingColor
NowPlayingColor_FILES = Sources/Tweak.xm
NowPlayingColor_CFLAGS = -fobjc-arc
NowPlayingColor_FRAMEWORKS = UIKit QuartzCore CoreGraphics CoreImage
NowPlayingColor_USE_MODULES = 0

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += nowplayingcolorprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
