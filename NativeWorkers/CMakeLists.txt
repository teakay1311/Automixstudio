cmake_minimum_required(VERSION 3.22)
set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "macOS deployment target")
project(AutoMixNativeWorkers VERSION 6.1.0 LANGUAGES C CXX OBJC OBJCXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Use local JUCE-master
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../JUCE-master" juce_build EXCLUDE_FROM_ALL)

# Build pluginval optionally (requires CPM fetch for magic_enum/CLI11/nlohmann_json/xxHash)
option(BUILD_PLUGINVAL "Build pluginval from pluginval-develop" OFF)
set(PLUGINVAL_ENABLE_RTCHECK OFF CACHE BOOL "Disable rtcheck for clean local build" FORCE)
if (BUILD_PLUGINVAL AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../pluginval-develop/CMakeLists.txt")
    add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../pluginval-develop" pluginval_build EXCLUDE_FROM_ALL)
endif()

juce_add_console_app(PluginWorker
    PRODUCT_NAME "PluginWorker"
    COMPANY_NAME "AutoMixStudio"
)

target_sources(PluginWorker PRIVATE
    PluginWorker/src/main.cpp
)

target_compile_definitions(PluginWorker PRIVATE
    JUCE_PLUGINHOST_VST3=1
    JUCE_PLUGINHOST_AU=1
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_DISPLAY_SPLASH_SCREEN=0
)

target_link_libraries(PluginWorker PRIVATE
    juce::juce_audio_processors
    juce::juce_gui_basics
    juce::juce_audio_formats
    juce::juce_core
    "-framework CoreAudioKit"
    juce::juce_recommended_config_flags
    juce::juce_recommended_lto_flags
)

option(AUTOMIX_BUILD_QA_PLUGIN "Build the isolated headless VST3 regression fixture" OFF)
if (AUTOMIX_BUILD_QA_PLUGIN)
    juce_add_plugin(AutoMixQAPlugin
        COMPANY_NAME "AutoMixStudio QA"
        PLUGIN_MANUFACTURER_CODE AmQa
        PLUGIN_CODE Aq12
        FORMATS VST3
        PRODUCT_NAME "AutoMix QA"
        COPY_PLUGIN_AFTER_BUILD FALSE)
    target_sources(AutoMixQAPlugin PRIVATE tests/QAPlugin.cpp)
    target_compile_definitions(AutoMixQAPlugin PRIVATE JUCE_WEB_BROWSER=0 JUCE_USE_CURL=0 JUCE_VST3_CAN_REPLACE_VST2=0)
    target_link_libraries(AutoMixQAPlugin PRIVATE juce::juce_audio_processors juce::juce_audio_plugin_client juce::juce_recommended_config_flags)
endif()
