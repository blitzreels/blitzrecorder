cmake_minimum_required(VERSION 3.22)
if(NOT STAGE)
  message(FATAL_ERROR "Pass -DSTAGE=path to the desktop package")
endif()
get_filename_component(STAGE "${STAGE}" ABSOLUTE)
set(work "${CMAKE_CURRENT_LIST_DIR}/../.build/phone")
set(target "${STAGE}/Pairing")
file(MAKE_DIRECTORY "${work}" "${target}")
file(DOWNLOAD
  "https://download.libsodium.org/libsodium/releases/libsodium-1.0.22-msvc.zip"
  "${work}/libsodium.zip" EXPECTED_HASH SHA256=3e03a726fac4bc09cb61d8f29d658ef7a5eca0811de59082130414f7ca2e4279
  TLS_VERIFY ON TIMEOUT 180)
file(DOWNLOAD
  "https://raw.githubusercontent.com/jedisct1/libsodium/1.0.22-RELEASE/LICENSE"
  "${target}/libsodium-LICENSE.txt" EXPECTED_HASH SHA256=508a76d186356c0dd807a670ef510964f8724557024796a2c426c6c0e19ab683
  TLS_VERIFY ON TIMEOUT 60)
set(arch x64)
if("$ENV{PROCESSOR_ARCHITECTURE}" STREQUAL "ARM64")
  set(arch ARM64)
endif()
set(item "libsodium/${arch}/Release/v143/dynamic/libsodium.dll")
file(ARCHIVE_EXTRACT INPUT "${work}/libsodium.zip" DESTINATION "${work}" PATTERNS "${item}")
file(COPY_FILE "${work}/${item}" "${target}/libsodium.dll")
