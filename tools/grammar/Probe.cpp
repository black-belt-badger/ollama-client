#include "json-schema-to-grammar.h"
#include "llama-grammar.h"
#include "llama-vocab.h"

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>

// Logging shim for the standalone grammar engine.
void llama_log_internal(ggml_log_level, const char * format, ...) {
    va_list args;
    va_start(args, format);
    std::vfprintf(stderr, format, args);
    va_end(args);
}

void ggml_abort(const char * file, int line, const char * format, ...) {
    std::fprintf(stderr, "%s:%d: ", file, line);
    va_list args;
    va_start(args, format);
    std::vfprintf(stderr, format, args);
    va_end(args);
    std::exit(2);
}

// The offline recognizer has no model vocabulary. Reject tokenization requests.
int32_t llama_vocab::tokenize(const char *, int32_t, llama_token *, int32_t, bool, bool) const {
    throw std::runtime_error("Tokenization requires a model");
}

int main(int argc, char ** argv) {
    try {
        if (argc == 1) {
            const std::string source((std::istreambuf_iterator<char>(std::cin)), std::istreambuf_iterator<char>());
            std::cout << json_schema_to_grammar(common_json::parse(source));
            return 0;
        }
        if (argc != 3) {
            std::cerr << "Provide a schema on stdin, or pass a grammar file and a JSON sample\n";
            return 2;
        }
        std::ifstream input(argv[1]);
        if (!input) {
            std::cerr << "Could not read the grammar file\n";
            return 2;
        }
        std::string source((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
        std::unique_ptr<llama_grammar, decltype(&llama_grammar_free_impl)> grammar(
            llama_grammar_init_impl(nullptr, source.c_str(), "root", false, nullptr, 0, nullptr, 0),
            llama_grammar_free_impl);
        if (!grammar) {
            return 2;
        }
        auto [points, partial] = llama_grammar_decode_utf8(argv[2], {});
        if (partial.n_remain != 0) {
            return 1;
        }
        for (auto point = points.begin(); point != points.end() - 1; ++point) {
            llama_grammar_accept(grammar.get(), *point);
        }
        const bool complete = std::any_of(grammar->stacks.begin(), grammar->stacks.end(),
            [](const auto & stack) { return stack.empty(); });
        return complete ? 0 : 1;
    } catch (const std::exception & exception) {
        std::cerr << exception.what() << '\n';
        return 2;
    }
}
