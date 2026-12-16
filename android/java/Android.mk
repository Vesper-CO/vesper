# The real Java Edition engine's native side: Amethyst-Android's launch core (amethyst/, LGPL-3.0) and
# androidnsbypass (MIT), staged here by build_engine.py. Built by app/build.gradle with ndk-build.
HERE := $(call my-dir)

$(call import-module,prefab/bytehook)

LOCAL_PATH := $(HERE)/androidnsbypass
include $(CLEAR_VARS)
LOCAL_MODULE := androidnsbypass
LOCAL_SRC_FILES := jni.c elf_soname_patcher.c nsbypass.c nsbypass_dlfcn.c utils.c android_linker_ns.cpp
LOCAL_C_INCLUDES := $(LOCAL_PATH)/include
LOCAL_EXPORT_C_INCLUDES := $(LOCAL_PATH)/include
LOCAL_CPPFLAGS := -std=c++17
LOCAL_LDLIBS := -llog
include $(BUILD_SHARED_LIBRARY)

LOCAL_PATH := $(HERE)/amethyst
include $(CLEAR_VARS)
LOCAL_MODULE := pojavexec
LOCAL_LDLIBS := -ldl -llog -landroid
LOCAL_C_INCLUDES := $(LOCAL_PATH)/include
LOCAL_SHARED_LIBRARIES := androidnsbypass
LOCAL_SRC_FILES := \
    bigcoreaffinity.c \
    egl_bridge.c \
    ctxbridges/loader_dlopen.c \
    ctxbridges/gl_bridge.c \
    ctxbridges/osm_bridge.c \
    ctxbridges/egl_loader.c \
    ctxbridges/osmesa_loader.c \
    ctxbridges/swap_interval_no_egl.c \
    environ/environ.c \
    jvm_hooks/emui_iterator_fix_hook.c \
    jvm_hooks/java_exec_hooks.c \
    jvm_hooks/lwjgl_dlopen_hook.c \
    input_bridge_v3.c \
    jre_launcher.c \
    utils.c \
    stdio_is.c
ifeq ($(TARGET_ARCH_ABI),arm64-v8a)
LOCAL_CFLAGS += -DADRENO_POSSIBLE
endif
include $(BUILD_SHARED_LIBRARY)

include $(CLEAR_VARS)
LOCAL_MODULE := exithook
LOCAL_LDLIBS := -ldl -llog
LOCAL_SHARED_LIBRARIES := bytehook pojavexec
LOCAL_C_INCLUDES := $(LOCAL_PATH)/include
LOCAL_SRC_FILES := \
    native_hooks/exit_hook.c \
    native_hooks/chmod_hook.c \
    native_hooks/sdl_hook.c \
    native_hooks/dlopen_hook.c \
    vesper_sdl.c
include $(BUILD_SHARED_LIBRARY)

# Vesper's stand-in for libvulkan.so (vesper_vulkan.c): Mojang's Vulkan backend upright in landscape.
LOCAL_PATH := $(HERE)
include $(CLEAR_VARS)
LOCAL_MODULE := vesper_vulkan
LOCAL_SRC_FILES := vesper_vulkan.c
LOCAL_LDLIBS := -ldl -llog
include $(BUILD_SHARED_LIBRARY)
