# WebRTC APM 的 C facade 与数字回环测试。
#
#   cmake -S apps/spb_desktop/native/aec_facade -B build/aec \
#         -DSPB_APM_ROOT=/path/to/unpacked/webrtc-audio-processing \
#         -DSPB_APM_VERSION=159000
#   cmake --build build/aec && ctest --test-dir build/aec --output-on-failure
#
# SPB_APM_ROOT 指向预编译包解压目录（含 include/ 与 lib/）。Windows 由
# apps/spb_desktop/windows/CMakeLists.txt 挂入；本文件也可独立构建供 CI/Linux
# 跑数字回环测试。见 docs/design-decisions/desktop-aec.md §6.127。
cmake_minimum_required(VERSION 3.16)
project(spb_aec_facade CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT SPB_APM_ROOT)
  message(FATAL_ERROR "SPB_APM_ROOT 未设置：需要 webrtc-audio-processing 预编译包目录")
endif()
if(NOT EXISTS "${SPB_APM_ROOT}/include/webrtc-audio-processing-3")
  message(FATAL_ERROR "SPB_APM_ROOT 下缺少 include/webrtc-audio-processing-3")
endif()

# 默认即固定版本（APM m159.8154.1.0）。升级预编译包时与 CI 里的版本号、
# sha256 一起改（三处同改）；0 会让 `spb_apm_version()` 失去诊断意义。
set(SPB_APM_VERSION_DEFAULT 159000)
if(NOT DEFINED SPB_APM_VERSION)
  set(SPB_APM_VERSION ${SPB_APM_VERSION_DEFAULT})
endif()

find_library(SPB_APM_LIBRARY NAMES webrtc-audio-processing-3
             PATHS "${SPB_APM_ROOT}/lib" NO_DEFAULT_PATH)
if(NOT SPB_APM_LIBRARY)
  message(FATAL_ERROR "在 ${SPB_APM_ROOT}/lib 找不到 webrtc-audio-processing-3")
endif()

# Windows 包的运行库在 bin/（如 webrtc-audio-processing-3-2.dll）；Linux 在 lib/。
# 暴露给上层（apps/spb_desktop/windows/CMakeLists.txt 要把它装进 Release/）：
# 必须写进 CACHE，否则 add_subdirectory 的子目录作用域里设的变量父目录看不到，
# install(FILES ...) 会拿到空列表——产物里缺 DLL 而构建与测试全绿。
file(GLOB SPB_APM_RUNTIME_LIBS
     "${SPB_APM_ROOT}/bin/*.dll" "${SPB_APM_ROOT}/lib/*.so*")
set(SPB_APM_RUNTIME_LIBS "${SPB_APM_RUNTIME_LIBS}" CACHE INTERNAL
    "WebRTC APM 运行库（供上层 install 进产物）")
if(NOT SPB_APM_RUNTIME_LIBS)
  message(FATAL_ERROR "在 ${SPB_APM_ROOT}/{bin,lib} 找不到 APM 运行库")
endif()

add_library(spb_aec_facade SHARED aec_facade.cpp)
target_include_directories(spb_aec_facade
  PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}"
  PRIVATE "${SPB_APM_ROOT}/include" "${SPB_APM_ROOT}/include/webrtc-audio-processing-3")
target_compile_definitions(spb_aec_facade PRIVATE
  SPB_AEC_FACADE_BUILD SPB_APM_VERSION=${SPB_APM_VERSION} WEBRTC_LIBRARY_IMPL)
if(WIN32)
  target_compile_definitions(spb_aec_facade PRIVATE WEBRTC_WIN)
  # 预编译包只有 Release 构建（_ITERATOR_DEBUG_LEVEL=0、/MD）。Debug/Profile
  # 配置下也必须与它一致，否则跨边界传 C++ 对象会崩；本 DLL 内部自己 new/delete
  # 成对，不会把堆内存交给 runner。
  set_target_properties(spb_aec_facade PROPERTIES
    MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
  target_compile_definitions(spb_aec_facade PRIVATE _ITERATOR_DEBUG_LEVEL=0)
  target_compile_options(spb_aec_facade PRIVATE /EHsc /W3)
else()
  target_compile_definitions(spb_aec_facade PRIVATE WEBRTC_POSIX)
endif()
target_link_libraries(spb_aec_facade PRIVATE "${SPB_APM_LIBRARY}")
if(WIN32)
  # WASAPI loopback（参考信号自抓）：COM + 音频会话接口。
  target_link_libraries(spb_aec_facade PRIVATE ole32)
endif()

include(CTest)
if(BUILD_TESTING)
  add_executable(spb_aec_digital_test tests/digital_test.cpp)
  target_include_directories(spb_aec_digital_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
  target_link_libraries(spb_aec_digital_test PRIVATE spb_aec_facade)
  add_test(NAME spb_aec_digital_test COMMAND spb_aec_digital_test)
  # 让 ctest 不必手工设 LD_LIBRARY_PATH / PATH：把运行库目录写进测试环境。
  if(WIN32)
    set_tests_properties(spb_aec_digital_test PROPERTIES
      ENVIRONMENT "PATH=${SPB_APM_ROOT}/bin;$ENV{PATH}")
  else()
    set_tests_properties(spb_aec_digital_test PROPERTIES
      ENVIRONMENT "LD_LIBRARY_PATH=${SPB_APM_ROOT}/lib")
  endif()
endif()
