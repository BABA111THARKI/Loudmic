TARGET := iphone:clang:latest:14.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LoudMic
LoudMic_FILES = Tweak.x
LoudMic_CFLAGS = -fobjc-arc
LoudMic_FRAMEWORKS = AVFoundation AudioToolbox

include $(THEOS_MAKE_PATH)/tweak.mk
