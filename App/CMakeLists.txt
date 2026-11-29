cmake_minimum_required(VERSION 3.21)
project(Flare LANGUAGES C CXX OBJCXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_OBJCXX_STANDARD 20)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
if(NOT APPLE OR NOT CEF_ROOT)
  message(FATAL_ERROR "macOS and -DCEF_ROOT=<CEF binary distribution> are required")
endif()
set(CMAKE_MODULE_PATH ${CEF_ROOT}/cmake)
set(USE_SANDBOX ON CACHE BOOL "Sandbox is required" FORCE)
find_package(CEF REQUIRED)
# Debug info for the release dSYMs (Tools/build-app.sh strips it from the shipped binaries). Source paths are recorded
# relative to the CEF distribution and this repository, so no build machine's paths end up in the app.
add_compile_options(-g "-ffile-prefix-map=${CEF_ROOT}=cef" "-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}/..=flare")
add_subdirectory(${CEF_LIBCEF_DLL_WRAPPER_PATH} libcef_dll_wrapper)
SET_CEF_TARGET_OUT_DIR()
set(CEF_TARGET Flare)
set(CEF_APP "${CEF_TARGET_OUT_DIR}/Flare.app")
set(EXECUTABLE_NAME Flare)
set(BUNDLE_SUFFIX "")
set(PLIST_UI_ELEMENT "")
# Only the main app shows the Flare icon; helpers are background agents.
set(PLIST_ICON "  <key>CFBundleIconFile</key><string>Flare</string>\n")
set(FLARE_APP_ICON "${CMAKE_CURRENT_SOURCE_DIR}/../Resources/Flare.icns")
configure_file(mac/app.plist.in app.plist @ONLY)
find_program(FLARE_SWIFTC swiftc REQUIRED)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/layout-sources.json" FLARE_LAYOUT_MANIFEST)
string(JSON FLARE_LAYOUT_SOURCE_COUNT LENGTH "${FLARE_LAYOUT_MANIFEST}" sources)
math(EXPR FLARE_LAYOUT_SOURCE_LAST "${FLARE_LAYOUT_SOURCE_COUNT} - 1")
set(FLARE_LAYOUT_SOURCES "")
foreach(index RANGE ${FLARE_LAYOUT_SOURCE_LAST})
  string(JSON source GET "${FLARE_LAYOUT_MANIFEST}" sources ${index})
  list(APPEND FLARE_LAYOUT_SOURCES "${CMAKE_CURRENT_SOURCE_DIR}/../${source}")
endforeach()
set(FLARE_LAYOUT_LIBRARY "${CMAKE_CURRENT_BINARY_DIR}/libFlareLayout.dylib")
add_custom_command(OUTPUT "${FLARE_LAYOUT_LIBRARY}"
  COMMAND "${FLARE_SWIFTC}" -O -g -debug-prefix-map "${CMAKE_CURRENT_SOURCE_DIR}/..=flare" -module-name FlareLayout -emit-library
    -target "${PROJECT_ARCH}-apple-macosx${CEF_TARGET_SDK}"
    ${FLARE_LAYOUT_SOURCES} -Xlinker -install_name -Xlinker "@rpath/libFlareLayout.dylib"
    -o "${FLARE_LAYOUT_LIBRARY}"
  DEPENDS ${FLARE_LAYOUT_SOURCES} "${CMAKE_CURRENT_SOURCE_DIR}/layout-sources.json"
  VERBATIM)
add_custom_target(FlareLayout DEPENDS "${FLARE_LAYOUT_LIBRARY}")
set(FLARE_APP_ICONS "${FLARE_APP_ICON}" "${CMAKE_CURRENT_SOURCE_DIR}/../Resources/FlareOcean.icns" "${CMAKE_CURRENT_SOURCE_DIR}/../Resources/FlareMonochrome.icns")
set_source_files_properties(${FLARE_APP_ICONS} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
add_executable(Flare MACOSX_BUNDLE ${FLARE_APP_ICONS} Host/Main.mm Host/NativeShell.mm Host/NativeSplitBridge.mm Host/NestedSplitBridge.mm Host/WebStoreBridge.mm Host/BeforeUnload.mm Host/Peek.mm Host/QuickWindow.mm Host/ViewsHost.mm Host/PageDevTools.mm Host/PanelFind.mm Host/EngineExports.mm)
# Host sources include their own headers and the bridge headers by bare name.
target_include_directories(Flare PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/Host" "${CMAKE_CURRENT_SOURCE_DIR}/Bridge")
add_dependencies(Flare FlareLayout)
option(FLARE_TABBED_VIEWS_DEFAULT "Open Flare's own single window by default (needs Flare's patched CEF)" OFF)
if(FLARE_TABBED_VIEWS_DEFAULT)
  target_compile_definitions(Flare PRIVATE FLARE_TABBED_VIEWS_DEFAULT=1)
endif()
# Prefix of the patched engine's exported symbols and switches (App/Host/EngineABI.h); match the CEF you build against.
set(FLARE_ENGINE_PREFIX "flare" CACHE STRING "Patched CEF export and switch prefix")
target_compile_definitions(Flare PRIVATE FLARE_ENGINE_PREFIX="${FLARE_ENGINE_PREFIX}")
SET_EXECUTABLE_TARGET_PROPERTIES(Flare)
target_compile_options(Flare PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_link_libraries(Flare libcef_dll_wrapper ${CEF_STANDARD_LIBS} "${FLARE_LAYOUT_LIBRARY}")
target_link_options(Flare PRIVATE "-Wl,-rpath,@executable_path/../Frameworks")
# CAMediaTimingFunction for the Peek and Quick Window fades.
target_link_options(Flare PRIVATE "-framework" "QuartzCore")
add_custom_command(TARGET Flare POST_BUILD COMMAND ${CMAKE_COMMAND} -E copy_if_different
  "${FLARE_LAYOUT_LIBRARY}" "${CEF_APP}/Contents/Frameworks/libFlareLayout.dylib" VERBATIM)
set_target_properties(Flare PROPERTIES MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/app.plist")
COPY_MAC_FRAMEWORK(Flare "${CEF_BINARY_DIR}" "${CEF_APP}")
foreach(suffix ${CEF_HELPER_APP_SUFFIXES})
  string(REPLACE ":" ";" parts ${suffix})
  list(GET parts 0 name_suffix)
  list(GET parts 1 target_suffix)
  list(GET parts 2 plist_suffix)
  set(helper_target "Flare_Helper${target_suffix}")
  set(EXECUTABLE_NAME "Flare Helper${name_suffix}")
  set(BUNDLE_SUFFIX ".helper${plist_suffix}")
  # Helpers are background agents: without LSUIElement a utility process that runs an AppKit loop (the camera service) gets its own Dock tile.
  set(PLIST_ICON "")
  set(PLIST_UI_ELEMENT "  <key>LSUIElement</key><true/>\n")
  configure_file(mac/app.plist.in "helper${target_suffix}.plist" @ONLY)
  add_executable(${helper_target} MACOSX_BUNDLE Host/Helper.cc)
  SET_EXECUTABLE_TARGET_PROPERTIES(${helper_target})
  target_link_libraries(${helper_target} libcef_dll_wrapper ${CEF_STANDARD_LIBS})
  set_target_properties(${helper_target} PROPERTIES
    OUTPUT_NAME "${EXECUTABLE_NAME}"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/helper${target_suffix}.plist")
  add_dependencies(Flare ${helper_target})
  add_custom_command(TARGET Flare POST_BUILD COMMAND ${CMAKE_COMMAND} -E copy_directory
    "${CEF_TARGET_OUT_DIR}/${EXECUTABLE_NAME}.app"
    "${CEF_APP}/Contents/Frameworks/${EXECUTABLE_NAME}.app" VERBATIM)
endforeach()
