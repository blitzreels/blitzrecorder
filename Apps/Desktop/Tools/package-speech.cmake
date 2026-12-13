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
set(speech_detector "${work}/ggml-silero-v6.2.0.bin")
file(MAKE_DIRECTORY "${work}" "${STAGE}/whisper" "${STAGE}/models")
file(DOWNLOAD
  "https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v${version}.tar.gz" "${archive}"
  EXPECTED_HASH SHA256=7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445
  TLS_VERIFY ON TIMEOUT 180)
file(DOWNLOAD
  "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin" "${model}"
  EXPECTED_HASH SHA256=60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe
  TLS_VERIFY ON TIMEOUT 600)
file(DOWNLOAD
  "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin" "${speech_detector}"
  EXPECTED_HASH SHA256=2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987
  TLS_VERIFY ON TIMEOUT 120)
if(NOT EXISTS "${source}/CMakeLists.txt")
  file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
endif()
set(cli_source "${source}/examples/cli/cli.cpp")
file(READ "${cli_source}" cli_code)
if(NOT cli_code MATCHES "tok.t0 = whisper_full_get_token_t0")
  string(REPLACE
    "merged_token m{ whisper_token_to_str(ctx, tok.id), tok, tok.t1 };"
    "if (tok.t0 >= 0) tok.t0 = whisper_full_get_token_t0(ctx, i, j);
                            if (tok.t1 >= 0) tok.t1 = whisper_full_get_token_t1(ctx, i, j);
                            merged_token m{ whisper_token_to_str(ctx, tok.id), tok, tok.t1 };"
    cli_code "${cli_code}")
  string(REPLACE "m.t1 = tok_next.t1;" "m.t1 = whisper_full_get_token_t1(ctx, i, j);" cli_code "${cli_code}")
  if(NOT cli_code MATCHES "tok.t0 = whisper_full_get_token_t0" OR NOT cli_code MATCHES "m.t1 = whisper_full_get_token_t1")
    message(FATAL_ERROR "The speech CLI cannot map word timestamps to the original audio.")
  endif()
  file(WRITE "${cli_source}" "${cli_code}")
endif()
if(NOT cli_code MATCHES "blitz_activity")
  set(js_call [=[output_func(output_json, ".json", params.output_jsn, pcmf32s);]=])
  set(js_activity [=[output_func(output_json, ".json", params.output_jsn, pcmf32s);
            if (params.output_jsn_full && params.vad && !fout_factory.is_stdout) {
                std::ofstream blitz_activity(fout_factory.fname_out + ".vad");
                for (int i = 0; i < whisper_full_n_vad_segments(ctx); ++i) {
                    blitz_activity << whisper_full_get_vad_segment_t0(ctx, i) << ' '
                                   << whisper_full_get_vad_segment_t1(ctx, i) << '\n';
                }
            }]=])
  string(REPLACE "${js_call}" "${js_activity}" cli_code "${cli_code}")
  if(NOT cli_code MATCHES "blitz_activity")
    message(FATAL_ERROR "The speech CLI cannot export speaker activity.")
  endif()
  file(WRITE "${cli_source}" "${cli_code}")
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
function(build_speech fast)
  if(fast)
    set(build "${build}-avx2")
    set(destination "${STAGE}/whisper/avx2")
  else()
    set(destination "${STAGE}/whisper")
  endif()
  execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}" ${generator}
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF
    -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF
    -DGGML_SSE42=${fast} -DGGML_AVX=${fast} -DGGML_AVX2=${fast}
    -DGGML_FMA=${fast} -DGGML_F16C=${fast} -DGGML_BMI2=OFF
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_BUILD_EXAMPLES=ON
    -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_POLICY_DEFAULT_CMP0091=NEW
    COMMAND_ERROR_IS_FATAL ANY)
  execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --config Release
      --target whisper-cli --parallel 3 COMMAND_ERROR_IS_FATAL ANY)
  find_program(cli NAMES "${program}" PATHS "${build}/bin/Release" "${build}/bin" NO_DEFAULT_PATH NO_CACHE REQUIRED)
  file(COPY "${cli}" DESTINATION "${destination}" USE_SOURCE_PERMISSIONS)
endfunction()
build_speech(OFF)
cmake_host_system_information(RESULT platform QUERY OS_PLATFORM)
if(NOT SPEECH_PORTABLE_ONLY AND (CMAKE_HOST_WIN32 OR platform MATCHES "^(x86_64|AMD64|amd64)$"))
  build_speech(ON)
endif()
file(COPY "${model}" "${speech_detector}" "${CMAKE_CURRENT_LIST_DIR}/Silero-VAD-LICENSE.txt" DESTINATION "${STAGE}/models")
file(COPY "${source}/LICENSE" DESTINATION "${STAGE}/whisper")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/OpenAI-Whisper-LICENSE.txt" DESTINATION "${STAGE}/models")
if(DEFINED ENV{GITHUB_ACTIONS} OR TEST_SPEECH)
  file(COPY "${source}/samples/jfk.wav" DESTINATION "${work}")
  file(REMOVE "${work}/sample.json")
  execute_process(COMMAND "${STAGE}/whisper/${program}" -m "${STAGE}/models/ggml-base.bin"
    -f "${source}/samples/jfk.wav" -l en -t 2 --vad -vm "${speech_detector}" -ojf -of "${work}/sample" -np
    TIMEOUT 120 COMMAND_ERROR_IS_FATAL ANY)
  file(READ "${work}/sample.json" transcript)
  string(TOLOWER "${transcript}" transcript)
  if(NOT transcript MATCHES "country" OR NOT transcript MATCHES "offsets")
    message(FATAL_ERROR "Local transcription did not produce the expected timed speech")
  endif()
  message(STATUS "Verified offline speech and word timestamps in the packaged runtime")
endif()
