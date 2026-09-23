#include <algorithm>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>

#ifndef MY_SECRET_KEY
#define MY_SECRET_KEY "c91d58581f2e65410bdf13adea111892"
#endif

__attribute__((noinline)) std::string function_A(const std::string& key) {
    std::string output;
    for (size_t i = 0; i < key.length(); i += 2) {
        const std::string byte_str = key.substr(i, 2);
        const char byte = static_cast<char>(std::stoi(byte_str, nullptr, 16));
        output.push_back(byte);
    }
    return output;
}

__attribute__((noinline)) std::string function_B(
    const std::string& flag,
    const std::string& processed_key
) {
    std::string output;
    for (size_t i = 0; i < flag.size(); ++i) {
        output.push_back(flag[i] ^ processed_key[i % processed_key.size()]);
    }
    return output;
}

int main(int argc, char* argv[]) {
    const char* flag_env = std::getenv("AINIGMA_FLAG");
    const std::string flag = flag_env != nullptr ? flag_env : (argc == 2 ? argv[1] : "");
    if (flag.empty()) {
        std::cerr << "flag input is missing" << std::endl;
        return 1;
    }

    std::string encryption_key = MY_SECRET_KEY;
    std::reverse(encryption_key.begin(), encryption_key.end());
    const std::string processed_key = function_A(encryption_key);

    const char* output_dir = std::getenv("OUTPUT_DIR");
    const std::string output_path = std::string(output_dir == nullptr ? "." : output_dir)
        + "/encrypted_output.txt";
    std::ofstream output_file(output_path, std::ios::binary);
    if (!output_file) {
        std::cerr << "could not open encrypted output" << std::endl;
        return 1;
    }
    output_file << function_B(flag, processed_key);
    return output_file ? 0 : 1;
}
