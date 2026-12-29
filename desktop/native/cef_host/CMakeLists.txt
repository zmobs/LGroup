cmake_minimum_required(VERSION 3.21)
project(lgroup_cef_host LANGUAGES CXX)

# CEF 二进制发行版（158.0.3 minimal 解包目录），可用 -DCEF_ROOT=... 或环境变量 CEF_ROOT 指定。
if(NOT DEFINED CEF_ROOT OR NOT IS_DIRECTORY "${CEF_ROOT}")
  if(DEFINED ENV{CEF_ROOT} AND IS_DIRECTORY "$ENV{CEF_ROOT}")
    set(CEF_ROOT "$ENV{CEF_ROOT}")
  else()
    message(FATAL_ERROR "CEF_ROOT must point to the extracted CEF 158.0.3 binary distribution.")
  endif()
endif()
file(TO_CMAKE_PATH "${CEF_ROOT}" CEF_ROOT)

set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} "${CEF_ROOT}/cmake")
find_package(CEF REQUIRED)
add_subdirectory(${CEF_LIBCEF_DLL_WRAPPER_PATH} libcef_dll_wrapper)

add_executable(lgroup_cef_host main.cpp)
set_target_properties(lgroup_cef_host PROPERTIES
  CXX_STANDARD 20
  CXX_STANDARD_REQUIRED ON
  CXX_EXTENSIONS OFF
)
SET_EXECUTABLE_TARGET_PROPERTIES(lgroup_cef_host)

if(MSVC)
  target_compile_options(lgroup_cef_host PRIVATE /utf-8 /W3)
  target_link_libraries(lgroup_cef_host PRIVATE
    $<IF:$<CONFIG:Debug>,${CEF_LIB_DEBUG},${CEF_LIB_RELEASE}>
    ${CEF_STANDARD_LIBS}
    libcef_dll_wrapper
  )
elseif(APPLE)
  target_link_libraries(lgroup_cef_host PRIVATE ${CEF_STANDARD_LIBS} libcef_dll_wrapper)
else()
  target_link_libraries(lgroup_cef_host PRIVATE ${CEF_LIB} ${CEF_STANDARD_LIBS} libcef_dll_wrapper)
endif()

# 产物默认落在 ${CEF_ROOT}/Release，使 libcef.dll 与宿主同目录（CEF 子进程也能按 exe 目录找到运行时）。
set_target_properties(lgroup_cef_host PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CEF_ROOT}/Release"
  RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CEF_ROOT}/Debug"
  RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${CEF_ROOT}/Release"
)
