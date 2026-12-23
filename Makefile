TARGET := iphone:clang:latest:11.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LoudMic
LoudMic_FILES = Tweak.x
LoudMic_CFLAGS = -fobjc-arc
LoudMic_FRAMEWORKS = AVFoundation AudioToolbox

include $(THEOS_MAKE_PATH)/tweak.mk
