#include "braw_decode.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#endif

namespace {

void printUsage(const char* argv0)
{
    std::cerr
        << "Usage:\n"
        << "  " << argv0 << " info <clip.braw> [--scale 1|2|4|8] [--api-dir DIR]\n"
        << "  " << argv0 << " frame <clip.braw> --at <N> --out <file.png|file.ppm|file.rgba> [--scale 1|2|4|8] [--api-dir DIR]\n"
        << "  " << argv0 << " bench <clip.braw> [--frames N] [--scale 1|2|4|8] [--api-dir DIR]\n";
}

bool parseIntStrict(const char* s, int64_t* out)
{
    if (s == nullptr || s[0] == '\0')
        return false;
    char* end = nullptr;
    long long v = std::strtoll(s, &end, 10);
    if (end == s || *end != '\0')
        return false;
    *out = static_cast<int64_t>(v);
    return true;
}

bool endsWith(const std::string& str, const std::string& suffix)
{
    return str.size() >= suffix.size() &&
           str.compare(str.size() - suffix.size(), suffix.size(), suffix) == 0;
}

std::string jsonEscape(const std::string& input)
{
    std::string out;
    out.reserve(input.size() + 8);
    for (unsigned char c : input) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default: out.push_back(static_cast<char>(c)); break;
        }
    }
    return out;
}

#ifdef __APPLE__
std::string sha256Hex(const uint8_t* data, size_t length)
{
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    const size_t chunk = 1U << 20;
    size_t offset = 0;
    while (offset < length) {
        size_t n = std::min(chunk, length - offset);
        CC_SHA256_Update(&ctx, data + offset, static_cast<CC_LONG>(n));
        offset += n;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);

    std::ostringstream oss;
    oss << std::hex << std::setfill('0');
    for (unsigned char b : digest)
        oss << std::setw(2) << static_cast<unsigned int>(b);
    return oss.str();
}

bool writePNG(const std::string& outPath, const uint8_t* rgba, int64_t width, int64_t height)
{
    const size_t byteCount = static_cast<size_t>(width) * static_cast<size_t>(height) * 4u;
    CFDataRef cfData = CFDataCreate(kCFAllocatorDefault, rgba, static_cast<CFIndex>(byteCount));
    if (cfData == nullptr)
        return false;

    CGDataProviderRef provider = CGDataProviderCreateWithCFData(cfData);
    CFRelease(cfData);
    if (provider == nullptr)
        return false;

    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo bitmapInfo = static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast);
    CGImageRef image = CGImageCreate(
        static_cast<size_t>(width),
        static_cast<size_t>(height),
        8,
        32,
        static_cast<size_t>(width) * 4u,
        colorSpace,
        bitmapInfo,
        provider,
        nullptr,
        true,
        kCGRenderingIntentDefault
    );
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    if (image == nullptr)
        return false;

    CFStringRef cfPath = CFStringCreateWithCString(kCFAllocatorDefault, outPath.c_str(), kCFStringEncodingUTF8);
    if (cfPath == nullptr) {
        CGImageRelease(image);
        return false;
    }
    CFURLRef cfURL = CFURLCreateWithFileSystemPath(kCFAllocatorDefault, cfPath, kCFURLPOSIXPathStyle, false);
    CFRelease(cfPath);
    if (cfURL == nullptr) {
        CGImageRelease(image);
        return false;
    }

    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(cfURL, CFSTR("public.png"), 1, nullptr);
    CFRelease(cfURL);
    if (dest == nullptr) {
        CGImageRelease(image);
        return false;
    }

    CGImageDestinationAddImage(dest, image, nullptr);
    bool ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    return ok;
}
#endif

bool writePPM(const std::string& outPath, const uint8_t* rgba, int64_t width, int64_t height)
{
    std::ofstream out(outPath, std::ios::binary | std::ios::trunc);
    if (!out.is_open())
        return false;

    out << "P6\n" << width << " " << height << "\n255\n";
    const size_t pixelCount = static_cast<size_t>(width) * static_cast<size_t>(height);
    std::vector<uint8_t> rgb(pixelCount * 3u);
    for (size_t i = 0; i < pixelCount; ++i) {
        rgb[i * 3 + 0] = rgba[i * 4 + 0];
        rgb[i * 3 + 1] = rgba[i * 4 + 1];
        rgb[i * 3 + 2] = rgba[i * 4 + 2];
    }
    out.write(reinterpret_cast<const char*>(rgb.data()), static_cast<std::streamsize>(rgb.size()));
    out.flush();
    return static_cast<bool>(out);
}

bool writeRGBA(const std::string& outPath, const uint8_t* rgba, int64_t width, int64_t height)
{
    std::ofstream out(outPath, std::ios::binary | std::ios::trunc);
    if (!out.is_open())
        return false;
    const size_t bytes = static_cast<size_t>(width) * static_cast<size_t>(height) * 4u;
    out.write(reinterpret_cast<const char*>(rgba), static_cast<std::streamsize>(bytes));
    out.flush();
    return static_cast<bool>(out);
}

} // namespace

int main(int argc, char* argv[])
{
    if (argc < 2) {
        printUsage(argc > 0 ? argv[0] : "brawprobe");
        return 2;
    }

    const std::string cmd = argv[1];
    if (cmd == "-h" || cmd == "--help") {
        printUsage(argv[0]);
        return 0;
    }

    if (cmd != "info" && cmd != "frame" && cmd != "bench") {
        std::cerr << "ERROR: Unknown subcommand: " << cmd << "\n";
        printUsage(argv[0]);
        return 2;
    }

    std::string clipPath;
    std::string apiDir;
    std::string outPath;
    int scale = 1;
    int64_t frameAt = 0;
    bool hasAt = false;
    int64_t benchFrames = 0;

    for (int i = 2; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--scale" && i + 1 < argc) {
            int64_t v = 0;
            if (!parseIntStrict(argv[++i], &v)) {
                std::cerr << "ERROR: Invalid --scale value\n";
                return 2;
            }
            scale = static_cast<int>(v);
        } else if (arg == "--api-dir" && i + 1 < argc) {
            apiDir = argv[++i];
        } else if (arg == "--at" && i + 1 < argc) {
            if (!parseIntStrict(argv[++i], &frameAt) || frameAt < 0) {
                std::cerr << "ERROR: Invalid --at frame index\n";
                return 2;
            }
            hasAt = true;
        } else if (arg == "--out" && i + 1 < argc) {
            outPath = argv[++i];
        } else if (arg == "--frames" && i + 1 < argc) {
            if (!parseIntStrict(argv[++i], &benchFrames) || benchFrames <= 0) {
                std::cerr << "ERROR: Invalid --frames count\n";
                return 2;
            }
        } else if (!arg.empty() && arg[0] == '-') {
            std::cerr << "ERROR: Unknown or incomplete option: " << arg << "\n";
            return 2;
        } else if (clipPath.empty()) {
            clipPath = arg;
        } else {
            std::cerr << "ERROR: Unexpected positional argument: " << arg << "\n";
            return 2;
        }
    }

    if (clipPath.empty()) {
        std::cerr << "ERROR: Missing BRAW clip path\n";
        return 2;
    }

    const auto openStart = std::chrono::steady_clock::now();
    braw_clip* clip = nullptr;
    const char* apiPtr = apiDir.empty() ? nullptr : apiDir.c_str();
    if (braw_open_ex(clipPath.c_str(), apiPtr, scale, &clip) != 0) {
        std::cerr << "ERROR: " << braw_last_error() << "\n";
        return 1;
    }
    const auto openEnd = std::chrono::steady_clock::now();
    const double openMs = std::chrono::duration<double, std::milli>(openEnd - openStart).count();

    braw_info info{};
    if (braw_get_info(clip, &info) != 0) {
        std::cerr << "ERROR: " << braw_last_error() << "\n";
        braw_close(clip);
        return 1;
    }

    if (cmd == "info") {
        std::cout << std::setprecision(9)
                  << "{\"width\":" << info.width
                  << ",\"height\":" << info.height
                  << ",\"frame_rate\":" << info.fps
                  << ",\"frame_count\":" << info.frame_count
                  << ",\"scale_divisor\":" << scale
                  << ",\"audio_channels\":" << info.audio_channels
                  << "}\n";
        braw_close(clip);
        return 0;
    }

    const size_t frameBytes = static_cast<size_t>(info.width) * static_cast<size_t>(info.height) * 4u;
    std::vector<uint8_t> rgba(frameBytes);

    if (cmd == "frame") {
        if (!hasAt || outPath.empty()) {
            std::cerr << "ERROR: 'frame' requires --at <N> and --out <path>\n";
            braw_close(clip);
            return 2;
        }
        const auto decStart = std::chrono::steady_clock::now();
        if (braw_read_frame(clip, frameAt, rgba.data(), rgba.size()) != 0) {
            std::cerr << "ERROR: " << braw_last_error() << "\n";
            braw_close(clip);
            return 1;
        }
        const auto decEnd = std::chrono::steady_clock::now();
        const double decMs = std::chrono::duration<double, std::milli>(decEnd - decStart).count();

        bool wrote = false;
        if (endsWith(outPath, ".ppm")) {
            wrote = writePPM(outPath, rgba.data(), info.width, info.height);
        } else if (endsWith(outPath, ".rgba")) {
            wrote = writeRGBA(outPath, rgba.data(), info.width, info.height);
#ifdef __APPLE__
        } else if (endsWith(outPath, ".png")) {
            wrote = writePNG(outPath, rgba.data(), info.width, info.height);
#endif
        } else {
            std::cerr << "ERROR: Unsupported output extension (use .png, .ppm, or .rgba): " << outPath << "\n";
            braw_close(clip);
            return 2;
        }

        if (!wrote) {
            std::cerr << "ERROR: Failed to write output image: " << outPath << "\n";
            braw_close(clip);
            return 1;
        }

#ifdef __APPLE__
        const std::string digest = sha256Hex(rgba.data(), rgba.size());
#else
        const std::string digest = "";
#endif
        std::cout << std::fixed << std::setprecision(2)
                  << "{\"frame\":" << frameAt
                  << ",\"width\":" << info.width
                  << ",\"height\":" << info.height
                  << ",\"scale_divisor\":" << scale
                  << ",\"open_ms\":" << openMs
                  << ",\"decode_ms\":" << decMs
                  << ",\"rgba_bytes\":" << rgba.size()
                  << ",\"sha256\":\"" << digest << "\""
                  << ",\"out\":\"" << jsonEscape(outPath) << "\"}\n";
        braw_close(clip);
        return 0;
    }

    // cmd == "bench"
    const int64_t count = (benchFrames > 0 && benchFrames < info.frame_count) ? benchFrames : info.frame_count;
#ifdef __APPLE__
    CC_SHA256_CTX shaCtx;
    CC_SHA256_Init(&shaCtx);
#endif
    double firstFrameMs = 0.0;
    const auto benchStart = std::chrono::steady_clock::now();
    for (int64_t idx = 0; idx < count; ++idx) {
        const auto fStart = std::chrono::steady_clock::now();
        if (braw_read_frame(clip, idx, rgba.data(), rgba.size()) != 0) {
            std::cerr << "ERROR at frame " << idx << ": " << braw_last_error() << "\n";
            braw_close(clip);
            return 1;
        }
        const auto fEnd = std::chrono::steady_clock::now();
        if (idx == 0)
            firstFrameMs = std::chrono::duration<double, std::milli>(fEnd - fStart).count();

#ifdef __APPLE__
        const size_t chunk = 1U << 20;
        size_t offset = 0;
        while (offset < rgba.size()) {
            size_t n = std::min(chunk, rgba.size() - offset);
            CC_SHA256_Update(&shaCtx, rgba.data() + offset, static_cast<CC_LONG>(n));
            offset += n;
        }
#endif
    }
    const auto benchEnd = std::chrono::steady_clock::now();
    const double totalMs = std::chrono::duration<double, std::milli>(benchEnd - benchStart).count();

    std::string digest;
#ifdef __APPLE__
    unsigned char rawDigest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(rawDigest, &shaCtx);
    std::ostringstream oss;
    oss << std::hex << std::setfill('0');
    for (unsigned char b : rawDigest)
        oss << std::setw(2) << static_cast<unsigned int>(b);
    digest = oss.str();
#endif

    std::cout << std::fixed << std::setprecision(2)
              << "{\"frames_decoded\":" << count
              << ",\"frame_count\":" << info.frame_count
              << ",\"width\":" << info.width
              << ",\"height\":" << info.height
              << ",\"scale_divisor\":" << scale
              << ",\"open_ms\":" << openMs
              << ",\"first_frame_ms\":" << firstFrameMs
              << ",\"total_decode_ms\":" << totalMs
              << ",\"ms_per_frame\":" << (count > 0 ? totalMs / static_cast<double>(count) : 0.0)
              << ",\"sha256\":\"" << digest << "\"}\n";
    braw_close(clip);
    return 0;
}
