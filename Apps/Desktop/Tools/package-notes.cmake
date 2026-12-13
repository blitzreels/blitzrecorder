cmake_minimum_required(VERSION 3.22)
if(NOT STAGE)
  message(FATAL_ERROR "Pass -DSTAGE=path to the desktop package")
endif()
get_filename_component(STAGE "${STAGE}" ABSOLUTE)
set(work "${CMAKE_CURRENT_LIST_DIR}/../.build/notes")
set(version b6000)
set(archive "${work}/llama-${version}.tar.gz")
set(source "${work}/llama.cpp-${version}")
file(MAKE_DIRECTORY "${work}" "${STAGE}/Notes")
file(DOWNLOAD
  "https://github.com/ggml-org/llama.cpp/archive/refs/tags/${version}.tar.gz" "${archive}"
  EXPECTED_HASH SHA256=9be103102d597a9820a525158f91d349ba84e19e12a9177bd591b67c82d2fc0f
  TLS_VERIFY ON TIMEOUT 180)
if(NOT EXISTS "${source}/CMakeLists.txt")
  file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
endif()
set(generator "")
if(CMAKE_HOST_WIN32)
  find_program(ninja ninja)
  find_program(msvc cl)
  if(ninja AND msvc)
    set(generator -G Ninja)
  endif()
endif()
set(build "${work}/compiled-${version}")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${CMAKE_CURRENT_LIST_DIR}/../Native/Notes" -B "${build}" ${generator}
  "-DSOURCE_DIR=${source}" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_POLICY_DEFAULT_CMP0091=NEW
  COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --config Release
  --target blitznotes --parallel 4 COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --install "${build}" --config Release
  --prefix "${STAGE}" COMMAND_ERROR_IS_FATAL ANY)
