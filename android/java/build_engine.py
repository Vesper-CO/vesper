"""Stages the real Java Edition engine for Vesper for Android (Linux, macOS or Windows):

    python3 build_engine.py AMETHYST_SRC NSBYPASS_SRC OUT_DIR [ABI ...]

AMETHYST_SRC is Amethyst-Android (LGPL-3.0) at the commit the Android workflow pins, NSBYPASS_SRC androidnsbypass (MIT) at
the commit Amethyst pins as a submodule. Into OUT_DIR (android/build/java-engine) go:
   jni/              Amethyst's launch core (the JVM launcher, the EGL/OSMesa context bridges, the GLFW input
                     bridge, its hooks) and androidnsbypass, with Vesper's Android.mk: app/build.gradle builds
                     libpojavexec, libexithook, libandroidnsbypass from it with ndk-build
   assets/java/      what the game's JVM loads, unpacked by the app on first use (JavaEngine.java):
     <ABI>/          native libraries: Amethyst's builds of LWJGL 3.3.3 and 3.4.1 for Android, OpenAL Soft,
                     MobileGlues (OpenGL on OpenGL ES), SDL3
     lwjgl3/<V>/     LWJGL's jars (PojavLauncherTeam's fork) and Amethyst's GLFW for Android, put on the game's
                     classpath in place of Mojang's LWJGL
Nothing of Minecraft is in it: the phone downloads the game from Mojang.
"""
import os
import shutil
import subprocess
import sys
import hashlib
import io
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))

# Amethyst's launch core (app_pojavlauncher/src/main/jni), without its AWT and Caciocavallo parts.
JNI = [
    'bigcoreaffinity.c', 'egl_bridge.c', 'input_bridge_v3.c', 'jre_launcher.c', 'utils.c', 'utils.h',
    'stdio_is.c', 'stdio_is.h', 'log.h', 'global_state.h',
    'ctxbridges', 'environ', 'jvm_hooks', 'native_hooks', 'driver_helper', 'include', 'GL',
]

# Prebuilt libraries in Amethyst's app_pojavlauncher/libs: (AAR, the .so files to take).
AARS = [
    ('openal-soft-release.aar', ['libopenal.so']),
    ('MobileGlues-release.aar', ['libmobileglues.so']),
    ('SDL-release.aar', ['libSDL3.so']),
    # SPIRV-Cross, which LWJGL's spvc binds: newer versions (26.2 on) load it at start.
    ('spirv-cross-natives.aar', ['libspirv-cross-c-shared.so']),
]
LWJGL = ['3.3.3', '3.4.1']

# JNA's native half (libjnidispatch.so), built for Android by JNA itself (its dist/android-*.jar). Minecraft
# 26.4 and later load JNA at start (NativeLibrariesBootstrap.loadJNA); the copy in Minecraft's JNA jar is for
# desktop Linux (glibc) and can't load on Android, so the game crashed before its window. The launcher points
# jna.boot.library.path at the folder these go in. 5.18.1 to 5.19.1 ship the same file (native API 7.0, which
# Minecraft's 5.17 and 5.19.1-mojang both accept). Pinned by hash.
JNA_TAG = '5.19.1'
JNA = {
    'arm64-v8a': ('android-aarch64.jar', 'be093cb7796df563235ac17d77e6dd4e6d24b5e17b614be3675780a11d6aa8a1'),
    'x86_64': ('android-x86-64.jar', 'ea2a8ec1cad60d12d7be6983711c7357421caeced4b44bd066bb6a1cfe42d69a'),
}


def jna_dispatch(abi):
    """libjnidispatch.so for this ABI, from JNA's own Android build (checked against its hash)."""
    jar, sha = JNA[abi]
    url = f'https://raw.githubusercontent.com/java-native-access/jna/{JNA_TAG}/dist/{jar}'
    with urllib.request.urlopen(url, timeout=60) as r:
        data = r.read()
    got = hashlib.sha256(data).hexdigest()
    if got != sha:
        sys.exit(f'{jar}: sha256 {got}, expected {sha}')
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        return z.read('libjnidispatch.so')


def llvm_strip():
    """The NDK's llvm-strip, or None."""
    roots = [os.environ.get(k) for k in ('ANDROID_NDK_HOME', 'ANDROID_NDK_LATEST_HOME', 'ANDROID_NDK_ROOT')]
    for sdk in (os.environ.get('ANDROID_HOME'), os.environ.get('ANDROID_SDK_ROOT')):
        if sdk and os.path.isdir(os.path.join(sdk, 'ndk')):
            roots += [os.path.join(sdk, 'ndk', v) for v in sorted(os.listdir(os.path.join(sdk, 'ndk')), reverse=True)]
    for root in filter(None, roots):
        prebuilt = os.path.join(root, 'toolchains', 'llvm', 'prebuilt')
        if not os.path.isdir(prebuilt):
            continue
        for host in os.listdir(prebuilt):
            for exe in ('llvm-strip', 'llvm-strip.exe'):
                tool = os.path.join(prebuilt, host, 'bin', exe)
                if os.path.isfile(tool):
                    return tool
    return None


def copy(src, dest):
    if os.path.isdir(src):
        shutil.copytree(src, dest)
    else:
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(src, dest)


def edit(path, old, new):
    with open(path, encoding='utf-8') as f:
        text = f.read()
    if old not in text:
        sys.exit(f'{path}: no "{old[:60]}"')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text.replace(old, new, 1))


def main():
    amethyst, nsbypass, out = sys.argv[1:4]
    abis = sys.argv[4:] or ['arm64-v8a']
    app = os.path.join(amethyst, 'app_pojavlauncher')
    if os.path.exists(out):
        shutil.rmtree(out)

    jni = os.path.join(out, 'jni')
    for name in JNI:
        copy(os.path.join(app, 'src', 'main', 'jni', name), os.path.join(jni, 'amethyst', name))
    copy(os.path.join(nsbypass, 'src', 'main', 'cpp'), os.path.join(jni, 'androidnsbypass'))
    for name in ['Android.mk', 'Application.mk', 'vesper_vulkan.c']:
        copy(os.path.join(HERE, name), os.path.join(jni, name))
    for name in ['LICENSE']:
        copy(os.path.join(amethyst, name), os.path.join(jni, 'amethyst', name))
    copy(os.path.join(nsbypass, 'LICENSE'), os.path.join(jni, 'androidnsbypass', 'LICENSE'))
    # Amethyst's hook tells SDL3's JNI_OnLoad for Android's VM from the game's by SDL3's handle, which it finds by
    # name in the APK's own library folder; Vesper's engine libraries are in files/java/natives (POJAV_NATIVEDIR).
    hook = os.path.join(jni, 'amethyst', 'native_hooks', 'dlopen_hook.c')
    edit(hook, '__attribute__((constructor)) static void init() {',
         'static void *open_native(const char *name) {\n'
         '    const char *dir = getenv("POJAV_NATIVEDIR");\n'
         '    char path[1024];\n'
         '    if (dir != NULL && snprintf(path, sizeof(path), "%s/%s", dir, name) < (int) sizeof(path)) {\n'
         '        void *h = dlopen(path, RTLD_LOCAL | RTLD_LAZY);\n'
         '        if (h != NULL) return h;\n'
         '    }\n'
         '    return dlopen(name, RTLD_LOCAL | RTLD_LAZY);\n'
         '}\n\n'
         '__attribute__((constructor)) static void init() {')
    edit(hook, 'libRedirectInfo[0].handle = dlopen("libSDL3.so", RTLD_LOCAL | RTLD_LAZY);',
         'libRedirectInfo[0].handle = open_native("libSDL3.so");')
    edit(hook, '#include <string.h>', '#include <string.h>\n#include <stdio.h>')
    # Vesper's stand-ins for SDL3's window functions (vesper_sdl.c), handed out by the same dlsym hook.
    copy(os.path.join(HERE, 'vesper_sdl.c'), os.path.join(jni, 'amethyst', 'vesper_sdl.c'))
    edit(hook, '    LibraryRedirect *redirect = get_redirect_by_handle(handle);\n',
         '    LibraryRedirect *redirect = get_redirect_by_handle(handle);\n'
         '    if (redirect == &libRedirectInfo[0]) result = vesper_sdl_symbol(handle, symbol, result);\n')
    edit(hook, 'typedef void *(*dlopen_func_t)', 'void *vesper_sdl_symbol(void *handle, const char *symbol, void *real);\n\ntypedef void *(*dlopen_func_t)')

    # Amethyst's LWJGL takes its Vulkan from here (VK.getVulkanDriverHandle), not from org.lwjgl.vulkan.libname:
    # Vesper's stand-in (vesper_vulkan.c) first, so 26.3 and later draw upright in landscape.
    edit(os.path.join(jni, 'amethyst', 'egl_bridge.c'),
         '    void* vulkan_ptr = dlopen("libvulkan.so", RTLD_LAZY | RTLD_LOCAL);',
         '    void* vulkan_ptr = dlopen("libvesper_vulkan.so", RTLD_LAZY | RTLD_LOCAL);\n'
         '    if (vulkan_ptr == NULL) vulkan_ptr = dlopen("libvulkan.so", RTLD_LAZY | RTLD_LOCAL);')

    assets = os.path.join(out, 'assets', 'java')
    libs = os.path.join(app, 'libs')
    strip = llvm_strip()
    if not strip:
        print('No NDK llvm-strip found: the prebuilt libraries keep their debug info.', file=sys.stderr)
    for abi in abis:
        dest = os.path.join(assets, abi)
        os.makedirs(dest, exist_ok=True)
        for aar, names in AARS:
            with zipfile.ZipFile(os.path.join(libs, aar)) as z:
                for name in names:
                    target = os.path.join(dest, name)
                    with open(target, 'wb') as f:
                        f.write(z.read(f'jni/{abi}/{name}'))
                    # Some come with their debug info (SPIRV-Cross: 40 MB, 3.4 MB without).
                    if strip:
                        subprocess.run([strip, '--strip-unneeded', target], check=True)
        with open(os.path.join(dest, 'libjnidispatch.so'), 'wb') as f:
            f.write(jna_dispatch(abi))
        for version in LWJGL:
            with zipfile.ZipFile(os.path.join(libs, f'lwjgl-{version}-natives-release.aar')) as z:
                prefix = f'assets/components/lwjgl-{version}-natives/{abi}/'
                for name in z.namelist():
                    if name.startswith(prefix) and name.endswith('.so'):
                        target = os.path.join(dest, f'lwjgl-{version}', name[len(prefix):])
                        os.makedirs(os.path.dirname(target), exist_ok=True)
                        with open(target, 'wb') as f:
                            f.write(z.read(name))
    components = os.path.join(app, 'src', 'main', 'assets', 'components')
    for version in LWJGL:
        src = os.path.join(components, 'lwjgl3', version)
        for name in sorted(os.listdir(src)):
            if name.endswith('.jar'):
                copy(os.path.join(src, name), os.path.join(assets, 'lwjgl3', version, name))

    total = 0
    for dirpath, _, files in os.walk(out):
        for name in files:
            total += os.path.getsize(os.path.join(dirpath, name))
    print(f'{out}: {total / 1048576:.1f} MB')


if __name__ == '__main__':
    main()
