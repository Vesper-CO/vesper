cmake_minimum_required(VERSION 3.6)
project(Vesper)

# Vesper for iOS: a native shell (UIKit + WKWebView) around the Vesper UI in resources/vesper-ui.
# Horizon (Minecraft: Java Edition rewritten in Rust) is linked in as a static library when
# ../build/horizon has one (ios/horizon/build.sh, `make horizon`); without it the app builds without Java.
set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -target arm64-apple-ios14.0 -fobjc-arc -ObjC")
set(CMAKE_C_FLAGS_DEBUG "-funwind-tables -g")

include_directories(
  "."
  "external/UnzipKit"
)

set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -rpath @executable_path/Frameworks")

add_executable(Vesper
  main.m
  AppDelegate.m
  SceneDelegate.m
  vesper/VesperHomeViewController.m
  vesper/VesperPacks.m
  vesper/VesperHorizon.m
  vesper/VesperAccount.m
  vesper/VesperShare.m
  vesper/VesperHorizonMods.m
  vesper/VesperHorizonProfiles.m
  vesper/VesperControlsLayout.m
  vesper/VesperControlsEditor.m
)

target_link_libraries(Vesper
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework CoreGraphics"
  "-framework Foundation"
  "-framework SafariServices"
  "-framework Security"
  "-framework UIKit"
  "-framework UniformTypeIdentifiers"
  "-framework UnzipKit"
  "-framework WebKit"
)

set(HORIZON_DIR "${CMAKE_CURRENT_LIST_DIR}/../build/horizon")
if(EXISTS "${HORIZON_DIR}/libvesper_horizon.a")
  message(STATUS "Horizon: linking ${HORIZON_DIR}/libvesper_horizon.a")
  target_compile_definitions(Vesper PRIVATE VESPER_HORIZON=1)
  target_sources(Vesper PRIVATE vesper/VesperHorizonControls.m vesper/VesperGamepad.m vesper/VesperMouseKeys.m vesper/VesperVoice.m)
  # What rustc said the library needs (--print native-static-libs), then what its crates
  # reach at run time without saying so.
  file(READ "${HORIZON_DIR}/link-flags.txt" HORIZON_LINK_FLAGS)
  string(STRIP "${HORIZON_LINK_FLAGS}" HORIZON_LINK_FLAGS)
  # One item per flag, "-framework X" kept whole (CMake would read a lone X as -lX).
  string(REPLACE "-framework " "-framework@" HORIZON_LINK_FLAGS "${HORIZON_LINK_FLAGS}")
  separate_arguments(HORIZON_LINK_FLAGS UNIX_COMMAND "${HORIZON_LINK_FLAGS}")
  set(HORIZON_LINK_ITEMS)
  foreach(flag IN LISTS HORIZON_LINK_FLAGS)
    string(REPLACE "-framework@" "-framework " flag "${flag}")
    list(APPEND HORIZON_LINK_ITEMS "${flag}")
  endforeach()
  target_link_libraries(Vesper
    "${HORIZON_DIR}/libvesper_horizon.a"
    ${HORIZON_LINK_ITEMS}
    "-framework Metal"
    "-framework QuartzCore"
    "-framework AudioToolbox"
    "-framework CoreAudio"
    "-framework AVFoundation"
    "-framework GameController"
    "-framework CoreHaptics"
    "-framework Security"
    "-framework SystemConfiguration"
    "-lc++"
    "-lresolv"
    "-Wl,-dead_strip"
  )
else()
  message(STATUS "Horizon: no library in ${HORIZON_DIR}; building without Java Edition")
endif()

# "Build on this iPhone": OpenJDK's Zero VM as static libraries (ios/jdk/build.sh into ../build/jdk), for Horizon's
# preparer's Java steps. Its natives are found by name at run time: every library whole, and their symbols exported.
set(JDK_DIR "${CMAKE_CURRENT_LIST_DIR}/../build/jdk")
if(EXISTS "${HORIZON_DIR}/libvesper_horizon.a" AND EXISTS "${JDK_DIR}/static/libjvm.a")
  message(STATUS "Java: linking the Zero VM from ${JDK_DIR}")
  target_compile_definitions(Vesper PRIVATE VESPER_JAVA=1)
  target_include_directories(Vesper PRIVATE "${JDK_DIR}/include")
  target_sources(Vesper PRIVATE vesper/VesperJava.m vesper/VesperJavaBuild.m)
  set(JDK_LINK_ITEMS)
  foreach(lib jvm java nio net zip jimage verify extnet fallbackLinker syslookup)
    list(APPEND JDK_LINK_ITEMS "-Wl,-force_load,${JDK_DIR}/static/lib${lib}.a")
  endforeach()
  target_link_libraries(Vesper
    ${JDK_LINK_ITEMS}
    "${JDK_DIR}/static/libffi.a"
    "-Wl,-export_dynamic"
    "-lz"
    "-lc++"
    "-framework CoreFoundation"
    "-framework SystemConfiguration"
    "-weak_framework BackgroundTasks"
  )
endif()
set_target_properties(Vesper PROPERTIES
  OUTPUT_NAME Vesper
  MACOSX_BUNDLE TRUE
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_LIST_DIR}/Info.plist")
