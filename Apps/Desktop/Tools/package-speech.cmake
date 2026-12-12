cmake_minimum_required(VERSION 3.22)
if(NOT STAGE)
  message(FATAL_ERROR "Pass -DSTAGE=path to the desktop package")
endif()
get_filename_component(STAGE "${STAGE}" ABSOLUTE)
set(work "${CMAKE_CURRENT_LIST_DIR}/../.build/speech")
set(version 1.9.6)
set(archive "${work}/whisper-${version}.tar.gz")
set(source "${work}/whisper.cpp-${version}")
set(build "${work}/compiled-${version}")
set(model "${work}/ggml-base.bin")
file(MAKE_DIRECTORY "${work}" "${STAGE}/whisper" "${STAGE}/models")
file(DOWNLOAD
  "https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v${version}.tar.gz" "${archive}"
  EXPECTED_HASH SHA256=7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445
  TLS_VERIFY ON TIMEOUT 180)
file(DOWNLOAD
  "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin" "${model}"
  EXPECTED_HASH SHA256=60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe
  TLS_VERIFY ON TIMEOUT 600)
if(NOT EXISTS "${source}/CMakeLists.txt")
  file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
endif()
set(generator "")
set(program whisper-cli)
if(CMAKE_HOST_WIN32)
  set(program whisper-cli.exe)
  find_program(ninja ninja)
  find_program(msvc cl)
  if(ninja AND msvc)
    set(generator -G Ninja)
  endif()
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}" ${generator}
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF
  -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF
  -DGGML_AVX2=OFF -DGGML_FMA=OFF -DGGML_F16C=OFF -DGGML_BMI2=OFF
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_BUILD_EXAMPLES=ON
  -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_POLICY_DEFAULT_CMP0091=NEW
  COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --config Release
    --target whisper-cli --parallel 3 COMMAND_ERROR_IS_FATAL ANY)
find_program(cli NAMES "${program}" PATHS "${build}/bin/Release" "${build}/bin" NO_DEFAULT_PATH REQUIRED)
file(COPY "${cli}" DESTINATION "${STAGE}/whisper" USE_SOURCE_PERMISSIONS)
file(COPY "${model}" DESTINATION "${STAGE}/models")
file(COPY "${source}/LICENSE" DESTINATION "${STAGE}/whisper")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/OpenAI-Whisper-LICENSE.txt" DESTINATION "${STAGE}/models")
if(DEFINED ENV{GITHUB_ACTIONS} OR TEST_SPEECH)
  file(COPY "${source}/samples/jfk.wav" DESTINATION "${work}")
  file(REMOVE "${work}/sample.json")
  execute_process(COMMAND "${STAGE}/whisper/${program}" -m "${STAGE}/models/ggml-base.bin"
    -f "${source}/samples/jfk.wav" -l en -t 2 -ojf -of "${work}/sample" -np
    TIMEOUT 120 COMMAND_ERROR_IS_FATAL ANY)
  file(READ "${work}/sample.json" transcript)
  string(TOLOWER "${transcript}" transcript)
  if(NOT transcript MATCHES "country" OR NOT transcript MATCHES "offsets")
    message(FATAL_ERROR "Local transcription did not produce the expected timed speech")
  endif()
  message(STATUS "Verified offline speech and word timestamps in the packaged runtime")
endif()
