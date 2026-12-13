cmake_minimum_required(VERSION 3.22)
if(NOT STAGE)
  message(FATAL_ERROR "Pass -DSTAGE=path to the desktop package")
endif()
get_filename_component(STAGE "${STAGE}" ABSOLUTE)
set(work "${CMAKE_CURRENT_LIST_DIR}/../.build/color")
set(version e634ca58b4821d9f3d560cdc6df5dec02ffc93fd)
set(archive "${work}/lzfse-${version}.tar.gz")
set(source "${work}/lzfse-${version}")
set(build "${work}/compiled-${version}")
set(target "${STAGE}/ColorLooks")
file(MAKE_DIRECTORY "${work}" "${target}")
file(DOWNLOAD
  "https://github.com/lzfse/lzfse/archive/${version}.tar.gz" "${archive}"
  EXPECTED_HASH SHA256=ca98aa6644d44500e3315858daa747ce15bd06d49e3edb12a5458e5525e8ebdb
  TLS_VERIFY ON TIMEOUT 120)
if(NOT EXISTS "${source}/CMakeLists.txt")
  file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
endif()
set(generator "")
set(library "liblzfse.so")
if(CMAKE_HOST_WIN32)
  set(library "lzfse.dll")
  find_program(ninja ninja)
  find_program(msvc cl)
  if(ninja AND msvc)
    set(generator -G Ninja)
  endif()
elseif(CMAKE_HOST_APPLE)
  set(library "liblzfse.dylib")
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}" ${generator}
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DCMAKE_POLICY_VERSION_MINIMUM=3.5
  -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_POLICY_DEFAULT_CMP0091=NEW
  COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --config Release --target lzfse --parallel 3
  COMMAND_ERROR_IS_FATAL ANY)
find_file(codec NAMES "${library}" PATHS "${build}" "${build}/Release" NO_DEFAULT_PATH REQUIRED)
file(COPY_FILE "${codec}" "${target}/${library}")
file(COPY_FILE "${source}/LICENSE" "${target}/LZFSE-LICENSE.txt")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../../../Resources/ColorLooks/" DESTINATION "${target}"
  FILES_MATCHING PATTERN "*.cube" PATTERN "LICENSE.txt")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../Color/" DESTINATION "${target}" FILES_MATCHING PATTERN "*.bin")
