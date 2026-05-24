# AegisLock - Credential Provider
# Build MSVC 64 bits.
#
# Usage :
#   cmake -S . -B build -A x64
#   cmake --build build --config Release
#
# Sortie : build\Release\AegisLockCredProv.dll
# Voir README.md pour l'enregistrement et le test bout-a-bout.

cmake_minimum_required(VERSION 3.20)
project(AegisLockCredProv LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(NOT WIN32)
    message(FATAL_ERROR
        "AegisLockCredProv ne se compile que sous Windows (MSVC).")
endif()

if(NOT MSVC)
    message(WARNING
        "Compilation testee uniquement avec MSVC. Les autres toolchains "
        "(MinGW, Clang-cl) ne sont pas supportees.")
endif()

set(SOURCES
    src/dllmain.cpp
    src/AegisLockClassFactory.cpp
    src/AegisLockProvider.cpp
    src/AegisLockCredential.cpp
)

set(HEADERS
    include/guids.h
    include/AegisLockClassFactory.h
    include/AegisLockProvider.h
    include/AegisLockCredential.h
    res/resource.h
)

add_library(AegisLockCredProv SHARED
    ${SOURCES}
    ${HEADERS}
    res/AegisLockCredProv.rc
    AegisLockCredProv.def
)

target_include_directories(AegisLockCredProv PRIVATE
    include
    res
)

# Definitions standards pour COM + Unicode partout.
target_compile_definitions(AegisLockCredProv PRIVATE
    _UNICODE
    UNICODE
    WIN32_LEAN_AND_MEAN
)

target_compile_options(AegisLockCredProv PRIVATE
    /W4
    /permissive-
    /Zc:wchar_t
)

# Bibliotheques Windows requises :
# - credui     : credentialprovider.h
# - secur32    : LsaLookupAuthenticationPackage, KIUL types
# - wtsapi32   : WTSQuerySessionInformation
# - shlwapi    : SHStrDupW
# - advapi32   : RegCreateKeyExW / RegGetValueW
target_link_libraries(AegisLockCredProv PRIVATE
    credui
    secur32
    wtsapi32
    shlwapi
    advapi32
)

set_target_properties(AegisLockCredProv PROPERTIES
    OUTPUT_NAME "AegisLockCredProv"
    PREFIX ""    # pas de prefixe "lib" sous MSVC
)
