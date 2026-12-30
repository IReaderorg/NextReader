cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Keep WinRT and C++20 exception handling local to the speech adapter.
add_library(omnira_speech STATIC "speech_engine.cpp" "speech_plugin.cpp" "speech_store.cpp")
target_compile_features(omnira_speech PRIVATE cxx_std_20)
target_compile_options(omnira_speech PRIVATE /W4 /WX /wd4100 /EHsc /utf-8)
target_compile_definitions(omnira_speech PRIVATE NOMINMAX "$<$<CONFIG:Debug>:_DEBUG>")
target_link_libraries(omnira_speech PRIVATE flutter flutter_wrapper_app windowsapp.lib bcrypt.lib shell32.lib ole32.lib)
target_link_libraries(${BINARY_NAME} PRIVATE omnira_speech)

# Native Windows DPAPI vault (pure Win32 crypt32.lib, zero C++ ATL dependency).
add_library(omnira_vault STATIC "vault_store.cpp" "vault_plugin.cpp")
target_compile_features(omnira_vault PRIVATE cxx_std_20)
target_compile_options(omnira_vault PRIVATE /W4 /WX /wd4100 /EHsc /utf-8)
target_compile_definitions(omnira_vault PRIVATE NOMINMAX "$<$<CONFIG:Debug>:_DEBUG>")
target_link_libraries(omnira_vault PRIVATE flutter flutter_wrapper_app crypt32.lib shell32.lib ole32.lib)
target_link_libraries(${BINARY_NAME} PRIVATE omnira_vault)

# Native Windows taskbar progress and Action Center / tray notifications.
add_library(omnira_notifications STATIC "notification_plugin.cpp")
target_compile_features(omnira_notifications PRIVATE cxx_std_20)
target_compile_options(omnira_notifications PRIVATE /W4 /WX /wd4100 /EHsc /utf-8)
target_compile_definitions(omnira_notifications PRIVATE NOMINMAX)
target_link_libraries(omnira_notifications PRIVATE flutter flutter_wrapper_app shell32.lib ole32.lib user32.lib)
target_link_libraries(${BINARY_NAME} PRIVATE omnira_notifications)

# Flutter ships the runner output directory. Keep these link-only archives
# outside it, with Visual Studio's separate output for each configuration.
set_target_properties(omnira_speech omnira_vault omnira_notifications PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/runner_archives")

# Only Flutter's generated integration-test listener gets a disposable vault.
# A normal Debug build and all installed Release builds use the real vault.
get_directory_property(flutter_env DIRECTORY "${FLUTTER_MANAGED_DIR}"
  DEFINITION FLUTTER_TOOL_ENVIRONMENT)
foreach(entry IN LISTS flutter_env)
  string(REPLACE "\\" "/" normalized "${entry}")
  if(normalized MATCHES "^FLUTTER_TARGET=.*/build/test/listener_[0-9]+[.]dart$")
    target_compile_definitions(${BINARY_NAME} PRIVATE
      "$<$<CONFIG:Debug>:OMNIRA_INTEGRATION_TEST>")
  endif()
endforeach()

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib" shell32.lib ole32.lib)
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
