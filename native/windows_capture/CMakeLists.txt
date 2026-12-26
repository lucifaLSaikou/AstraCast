cmake_minimum_required(VERSION 3.22)
project(astracast_capture LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(MSVC)
    add_compile_options(/W4 /O2 /EHsc /utf-8 /DUNICODE /D_UNICODE /DNOMINMAX /DWIN32_LEAN_AND_MEAN /D_CRT_SECURE_NO_WARNINGS)
endif()

set(CAPTURE_SOURCES
    src/window_enumerator.cpp
    src/dxgi_capturer.cpp
    src/hw_encoder_mft.cpp
    src/tcp_sender.cpp
    src/wasapi_loopback.cpp
    src/astracast_api.cpp
)

set(WIN_LIBS
    d3d11
    dxgi
    mf
    mfplat
    mfuuid
    mfreadwrite
    evr
    ws2_32
    dwmapi
    gdi32
    user32
    ole32
    shcore
    avrt
)

add_library(astracast_capture SHARED ${CAPTURE_SOURCES})
target_include_directories(astracast_capture PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_definitions(astracast_capture PRIVATE ASTRACAST_CAPTURE_EXPORTS)
target_link_libraries(astracast_capture PRIVATE ${WIN_LIBS})

add_executable(astracast_capture_bench src/bench_main.cpp)
target_include_directories(astracast_capture_bench PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(astracast_capture_bench PRIVATE astracast_capture ${WIN_LIBS})
