cmake_minimum_required(VERSION 3.6)
project(Vesper)

# Vesper for iOS: a native shell (UIKit + WKWebView) around the Vesper UI in resources/vesper-ui.
# Horizon (Minecraft: Java Edition rewritten in Rust) will be linked in here as a static library.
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
)

target_link_libraries(Vesper
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework CoreGraphics"
  "-framework Foundation"
  "-framework UIKit"
  "-framework UniformTypeIdentifiers"
  "-framework UnzipKit"
  "-framework WebKit"
)
set_target_properties(Vesper PROPERTIES
  OUTPUT_NAME Vesper
  MACOSX_BUNDLE TRUE
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_LIST_DIR}/Info.plist")
