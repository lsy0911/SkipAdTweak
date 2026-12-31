TARGET := iphone:clang:latest:14.0
INSTALL_TARGET_PROCESSES = SpringBoard
ARCHS = arm64 arm64e

# 如使用 rootless 越狱（如 Dopamine / palera1n），编译时加 THEOS_PACKAGE_SCHEME=rootless
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SkipAdTweak

SkipAdTweak_FILES = Tweak.x
SkipAdTweak_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter
SkipAdTweak_FRAMEWORKS = UIKit Foundation CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
