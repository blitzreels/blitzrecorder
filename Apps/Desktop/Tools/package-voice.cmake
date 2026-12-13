cmake_minimum_required(VERSION 3.22)
if(NOT STAGE)
  message(FATAL_ERROR "Pass -DSTAGE=path to the desktop package")
endif()
get_filename_component(STAGE "${STAGE}" ABSOLUTE)
set(source "${CMAKE_CURRENT_LIST_DIR}/../Native/Voice")
set(build "${CMAKE_CURRENT_LIST_DIR}/../.build/isolation")
set(generator "")
if(CMAKE_HOST_WIN32)
  find_program(ninja ninja)
  find_program(msvc cl)
  if(ninja AND msvc)
    set(generator -G Ninja)
  endif()
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}" ${generator}
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded
  COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --config Release --parallel 3
  COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --install "${build}" --config Release --prefix "${STAGE}/VoiceModels"
  COMMAND_ERROR_IS_FATAL ANY)
