#include <llama.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <vector>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#endif

namespace {
constexpr int contextSize = 6144;
constexpr int maxTokens = 850;

std::string noteSchema(bool recap) {
    std::string start = R"gbnf(root ::= "{\"summary\":" string ",\"decisions\":" list ",\"actionItems\":" list ",\"openQuestions\":" list)gbnf";
    if (recap) start += R"gbnf( ",\"followUpEmail\":" string)gbnf";
    return start + R"gbnf( "}"
list ::= "[" (number ("," number)*)? "]"
number ::= [1-9] [0-9]? [0-9]?
string ::= "\"" ([^"\\\x7f\x00-\x1f] | "\\" ["\\/nrt])* "\""
)gbnf";
}

int generate(const std::string& modelPath) {
    std::string request;
    char buffer[4096];
    while (const size_t length = std::fread(buffer, 1, sizeof(buffer), stdin)) {
        if (request.size() + length > 50000) return 2;
        request.append(buffer, length);
    }
    const auto separator = request.find('\n');
    if (separator == std::string::npos) return 2;
    const auto mode = request.substr(0, separator);
    if (mode != "answer" && mode != "notes" && mode != "recap") return 2;
    auto modelOptions = llama_model_default_params();
    modelOptions.n_gpu_layers = 0;
    std::unique_ptr<llama_model, decltype(&llama_model_free)> model(
        llama_model_load_from_file(modelPath.c_str(), modelOptions), llama_model_free);
    if (!model) return 3;
    auto options = llama_context_default_params();
    options.n_ctx = contextSize;
    options.n_batch = 512;
    const unsigned cores = std::thread::hardware_concurrency();
    options.n_threads = options.n_threads_batch = static_cast<int>(std::min(4u, std::max(1u, cores / 2)));
    std::unique_ptr<llama_context, decltype(&llama_free)> context(
        llama_init_from_model(model.get(), options), llama_free);
    if (!context) return 4;
    const auto* vocab = llama_model_get_vocab(model.get());
    const auto prompt = request.substr(separator + 1);
    std::vector<llama_token> ids(contextSize - maxTokens);
    const int count = llama_tokenize(vocab, prompt.c_str(), static_cast<int>(prompt.size()),
                                    ids.data(), static_cast<int>(ids.size()), true, true);
    if (count < 1) return 5;
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_chain_init(llama_sampler_chain_default_params()), llama_sampler_free);
    if (!sampler) return 6;
    if (mode != "answer") {
        const auto grammar = noteSchema(mode == "recap");
        auto* rule = llama_sampler_init_grammar(vocab, grammar.c_str(), "root");
        if (!rule) return 6;
        llama_sampler_chain_add(sampler.get(), rule);
    }
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());
    for (int i = 0; i < count; i += 512) {
        auto batch = llama_batch_get_one(ids.data() + i, std::min(count - i, 512));
        if (llama_decode(context.get(), batch)) return 7;
    }
    for (int i = 0; i < maxTokens; ++i) {
        llama_token token = llama_sampler_sample(sampler.get(), context.get(), -1);
        if (llama_vocab_is_eog(vocab, token)) return 0;
        const int length = llama_token_to_piece(vocab, token, buffer, sizeof(buffer), 0, false);
        if (length < 0 || std::fwrite(buffer, 1, length, stdout) != static_cast<size_t>(length)) return 8;
        std::fflush(stdout);
        if (llama_decode(context.get(), llama_batch_get_one(&token, 1))) return 7;
    }
    return mode == "answer" ? 0 : 9;
}

int run(const std::string& file) {
    llama_log_set([](ggml_log_level, const char*, void*) {}, nullptr);
    llama_backend_init();
    const int status = generate(file);
    llama_backend_free();
    return status;
}
}

#if defined(_WIN32)
int wmain(int argc, wchar_t** argv) {
    if (argc != 2) return 1;
    SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
    const int length = WideCharToMultiByte(CP_UTF8, 0, argv[1], -1, nullptr, 0, nullptr, nullptr);
    if (!length) return 1;
    std::vector<char> path(length);
    if (!WideCharToMultiByte(CP_UTF8, 0, argv[1], -1, path.data(), length, nullptr, nullptr)) return 1;
    return run(path.data());
}
#else
#include <unistd.h>
int main(int argc, char** argv) {
    if (argc != 2) return 1;
    nice(8);
    return run(argv[1]);
}
#endif
