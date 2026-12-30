# hdtex: makes the upscaled texture pack (README.md, "Upscaled textures").
# A project of its own: it needs neither the lifter nor the game.
cmake_minimum_required(VERSION 3.25)
project(hdtex LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

include(FetchContent)
set(ASTCENC_CLI OFF CACHE BOOL "" FORCE)
set(ASTCENC_UNITTEST OFF CACHE BOOL "" FORCE)
set(ASTCENC_UNIVERSAL_BUILD OFF CACHE BOOL "" FORCE)
set(ASTCENC_ISA_NEON ON CACHE BOOL "" FORCE)
FetchContent_Declare(astcenc
  URL https://github.com/ARM-software/astc-encoder/archive/0affb51aaf0e0de3a8b038fa32487d59754a1eed.tar.gz)  # 5.7.1
FetchContent_MakeAvailable(astcenc)
find_package(ZLIB REQUIRED)

add_executable(hdtex main.cpp st.cpp png.cpp)
target_include_directories(hdtex PRIVATE "${astcenc_SOURCE_DIR}/Source")
target_compile_options(hdtex PRIVATE -Wall -Wextra)
target_link_libraries(hdtex PRIVATE astcenc-neon-static ZLIB::ZLIB)
