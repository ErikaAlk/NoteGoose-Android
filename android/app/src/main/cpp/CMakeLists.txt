cmake_minimum_required(VERSION 3.31)
project(NoteGoose LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(ABSL_PROPAGATE_CXX_STD ON)
set(ABSL_ENABLE_INSTALL OFF)
include(FetchContent)

# 与 Tools/GoogleInkWindow/build.sh 共用同一版本的源码与散列。
function(source_archive name project revision hash output)
    set(url "https://codeload.github.com/${project}/tar.gz/${revision}")
    if(INK_ARCHIVES)
        set(url "${INK_ARCHIVES}/${name}.tgz")
    endif()
    FetchContent_Declare(${name} URL "${url}" URL_HASH SHA256=${hash}
        SOURCE_SUBDIR no_cmake DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
    FetchContent_MakeAvailable(${name})
    set(${output} "${${name}_SOURCE_DIR}" PARENT_SCOPE)
endfunction()

source_archive(ink google/ink 1b7a473979750049b85f69c85650e01c1e600aee
    151dc2760ba0182bb27d59df6789f9173bc5700a0eba1f025b26cce414e4b2ee INK_SOURCE)
source_archive(absl abseil/abseil-cpp 20260526.0
    6e1aee535473414164bf83e4ebc40240dec71a4701f8a642d906e95bea1aea0c ABSL_SOURCE)
get_filename_component(repo "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
add_subdirectory("${repo}/Tools/GoogleInkWindow" window EXCLUDE_FROM_ALL)
add_library(notegoose SHARED Pen.cpp "${repo}/Packages/InkModel/InkModel.cpp")
target_include_directories(notegoose PRIVATE "${repo}/Tools/GoogleInkWindow/include" "${repo}/Packages/InkModel/include")
target_compile_options(notegoose PRIVATE -Wall -Wextra -Werror)
target_link_libraries(notegoose PRIVATE ink-window)
