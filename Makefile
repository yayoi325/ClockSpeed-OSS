TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e
FINALPACKAGE := 1

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME := ClockSpeed
ClockSpeed_FILES := ClockSpeed.mm
ClockSpeed_CFLAGS := -fobjc-arc -fvisibility=hidden
ClockSpeed_CCFLAGS := -fobjc-arc -fvisibility=hidden
ClockSpeed_FRAMEWORKS := UIKit Foundation CoreGraphics

include $(THEOS_MAKE_PATH)/library.mk
