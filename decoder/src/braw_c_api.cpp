#include "braw_decode.h"
#include "BlackmagicRawAPI.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

thread_local std::string g_last_error;

void setLastError(const std::string& msg) noexcept
{
    try {
        g_last_error = msg;
    } catch (...) {
        // Never allow error recording to throw across C boundary.
    }
}

void clearLastError() noexcept
{
    g_last_error.clear();
}

#ifdef __APPLE__
struct CFStringGuard
{
    CFStringRef ref = nullptr;

    explicit CFStringGuard(const std::string& str)
        : ref(CFStringCreateWithCString(kCFAllocatorDefault, str.c_str(), kCFStringEncodingUTF8))
    {
    }

    ~CFStringGuard() noexcept
    {
        if (ref != nullptr)
            CFRelease(ref);
    }

    CFStringGuard(const CFStringGuard&) = delete;
    CFStringGuard& operator=(const CFStringGuard&) = delete;
};

IBlackmagicRawFactory* createFactory(const char* explicitApiDir)
{
    if (explicitApiDir != nullptr && explicitApiDir[0] != '\0') {
        CFStringGuard dir(explicitApiDir);
        if (dir.ref == nullptr)
            return nullptr;
        return CreateBlackmagicRawFactoryInstanceFromPath(dir.ref);
    }

    std::vector<std::string> candidates;
    if (const char* envApi = std::getenv("BRAW_API_DIR"); envApi != nullptr && envApi[0] != '\0')
        candidates.emplace_back(envApi);
    if (const char* envSdk = std::getenv("BRAW_SDK_DIR"); envSdk != nullptr && envSdk[0] != '\0')
        candidates.emplace_back(std::string(envSdk) + "/Mac/Libraries");

    candidates.emplace_back("/Applications/Blackmagic RAW/Blackmagic RAW SDK/Mac/Libraries");
    candidates.emplace_back("/Library/Application Support/Blackmagic Design/Blackmagic RAW/Blackmagic RAW SDK/Mac/Libraries");
    candidates.emplace_back("/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Frameworks");
    candidates.emplace_back("/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Frameworks");

    for (const auto& candidate : candidates) {
        CFStringGuard dir(candidate);
        if (dir.ref == nullptr)
            continue;
        if (IBlackmagicRawFactory* factory = CreateBlackmagicRawFactoryInstanceFromPath(dir.ref))
            return factory;
    }

    return CreateBlackmagicRawFactoryInstance();
}
#else
IBlackmagicRawFactory* createFactory(const char* explicitApiDir)
{
    const char* dir = (explicitApiDir != nullptr && explicitApiDir[0] != '\0') ? explicitApiDir : "Libraries/";
    return CreateBlackmagicRawFactoryInstanceFromPath(dir);
}
#endif

bool scaleToEnum(int scale, BlackmagicRawResolutionScale* out) noexcept
{
    switch (scale) {
    case 1:
        *out = blackmagicRawResolutionScaleFull;
        return true;
    case 2:
        *out = blackmagicRawResolutionScaleHalf;
        return true;
    case 4:
        *out = blackmagicRawResolutionScaleQuarter;
        return true;
    case 8:
        *out = blackmagicRawResolutionScaleEighth;
        return true;
    default:
        return false;
    }
}

struct DecodeRequest
{
    bool infoOnly = false;
    BlackmagicRawResolutionScale resolutionScale = blackmagicRawResolutionScaleFull;
    void* dstBuffer = nullptr;
    size_t dstCapacity = 0;
    int64_t expectedWidth = 0;
    int64_t expectedHeight = 0;
    int64_t outWidth = 0;
    int64_t outHeight = 0;
    bool completed = false;
    bool failed = false;
    std::string error;

    void fail(const std::string& message) noexcept
    {
        failed = true;
        try {
            if (error.empty())
                error = message;
        } catch (...) {
        }
    }
};

struct JobReleaseGuard
{
    IBlackmagicRawJob* job = nullptr;
    ~JobReleaseGuard() noexcept
    {
        if (job != nullptr)
            job->Release();
    }
};

class CApiCallback final : public IBlackmagicRawCallback
{
public:
    void ReadComplete(IBlackmagicRawJob* readJob, HRESULT result, IBlackmagicRawFrame* frame) override
    {
        JobReleaseGuard guard{readJob};
        DecodeRequest* req = nullptr;
        try {
            if (readJob == nullptr)
                return;
            readJob->GetUserData(reinterpret_cast<void**>(&req));
            if (req == nullptr)
                return;

            if (result != S_OK || frame == nullptr) {
                req->fail("Failed to read BRAW frame");
                return;
            }

            result = frame->SetResourceFormat(blackmagicRawResourceFormatRGBAU8);
            if (result == S_OK)
                result = frame->SetResolutionScale(req->resolutionScale);

            IBlackmagicRawJob* processJob = nullptr;
            if (result == S_OK)
                result = frame->CreateJobDecodeAndProcessFrame(nullptr, nullptr, &processJob);
            if (result == S_OK && processJob != nullptr)
                result = processJob->SetUserData(req);
            else if (result == S_OK)
                result = E_FAIL;
            if (result == S_OK)
                result = processJob->Submit();

            if (result != S_OK) {
                if (processJob != nullptr)
                    processJob->Release();
                req->fail("Failed to submit BRAW frame processing job");
            }
        } catch (...) {
            if (req != nullptr)
                req->fail("Unexpected exception in ReadComplete");
        }
    }

    void ProcessComplete(IBlackmagicRawJob* job, HRESULT result, IBlackmagicRawProcessedImage* processedImage) override
    {
        JobReleaseGuard guard{job};
        DecodeRequest* req = nullptr;
        try {
            if (job == nullptr)
                return;
            job->GetUserData(reinterpret_cast<void**>(&req));
            if (req == nullptr)
                return;

            if (result != S_OK || processedImage == nullptr) {
                req->fail("Failed to process BRAW frame");
                return;
            }

            uint32_t width = 0;
            uint32_t height = 0;
            result = processedImage->GetWidth(&width);
            if (result == S_OK)
                result = processedImage->GetHeight(&height);

            if (result != S_OK || width == 0 || height == 0) {
                req->fail("Processed BRAW frame has invalid dimensions");
                return;
            }

            req->outWidth = static_cast<int64_t>(width);
            req->outHeight = static_cast<int64_t>(height);

            if (req->infoOnly) {
                req->completed = true;
                return;
            }

            void* imageData = nullptr;
            BlackmagicRawResourceFormat format = 0;
            uint32_t resourceSize = 0;
            result = processedImage->GetResource(&imageData);
            if (result == S_OK)
                result = processedImage->GetResourceFormat(&format);
            if (result == S_OK)
                result = processedImage->GetResourceSizeBytes(&resourceSize);

            if (result != S_OK || imageData == nullptr || format != blackmagicRawResourceFormatRGBAU8) {
                req->fail("Unexpected processed image resource format");
                return;
            }
            if (req->outWidth != req->expectedWidth || req->outHeight != req->expectedHeight) {
                req->fail("Processed image dimensions changed unexpectedly");
                return;
            }

            const uint64_t requiredBytes = static_cast<uint64_t>(width) * static_cast<uint64_t>(height) * 4ULL;
            if (requiredBytes == 0 || resourceSize < requiredBytes || req->dstBuffer == nullptr || req->dstCapacity < requiredBytes) {
                req->fail("Destination buffer capacity is insufficient for RGBA frame");
                return;
            }

            std::memcpy(req->dstBuffer, imageData, static_cast<size_t>(requiredBytes));
            req->completed = true;
        } catch (...) {
            if (req != nullptr)
                req->fail("Unexpected exception in ProcessComplete");
        }
    }

    void ReadAudioComplete(IBlackmagicRawJob*, HRESULT, IBlackmagicRawAudioBuffer*) override {}
    void DecodeComplete(IBlackmagicRawJob*, HRESULT) override {}
    void TrimProgress(IBlackmagicRawJob*, float) override {}
    void TrimComplete(IBlackmagicRawJob*, HRESULT) override {}
#ifdef __APPLE__
    void SidecarMetadataParseWarning(IBlackmagicRawClip*, CFStringRef, uint32_t, CFStringRef) override {}
    void SidecarMetadataParseError(IBlackmagicRawClip*, CFStringRef, uint32_t, CFStringRef) override {}
#else
    void SidecarMetadataParseWarning(IBlackmagicRawClip*, const char*, uint32_t, const char*) override {}
    void SidecarMetadataParseError(IBlackmagicRawClip*, const char*, uint32_t, const char*) override {}
#endif
    void PreparePipelineComplete(void*, HRESULT) override {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, LPVOID*) override { return E_NOTIMPL; }
    ULONG STDMETHODCALLTYPE AddRef(void) override { return 0; }
    ULONG STDMETHODCALLTYPE Release(void) override { return 0; }
};

#ifdef __APPLE__
using BRAWString = CFStringRef;
constexpr REFIID kIID_IUnknown = {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46};
#else
using BRAWString = const char*;
const REFIID& kIID_IUnknown = IID_IUnknown;
#endif

bool iidEquals(const REFIID& lhs, const REFIID& rhs) noexcept
{
    return std::memcmp(&lhs, &rhs, sizeof(REFIID)) == 0;
}

class NoCompanionFilesystem final : public IBlackmagicRawFilesystem
{
public:
    NoCompanionFilesystem() = default;

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, LPVOID* ppvOut) override
    {
        if (ppvOut == nullptr)
            return E_POINTER;
        if (iidEquals(iid, kIID_IUnknown)) {
            *ppvOut = static_cast<IUnknown*>(static_cast<IBlackmagicRawFilesystem*>(this));
            AddRef();
            return S_OK;
        }
        if (iidEquals(iid, IID_IBlackmagicRawFilesystem)) {
            *ppvOut = static_cast<IBlackmagicRawFilesystem*>(this);
            AddRef();
            return S_OK;
        }
        *ppvOut = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef(void) override
    {
        return ++m_refCount;
    }

    ULONG STDMETHODCALLTYPE Release(void) override
    {
        const ULONG next = --m_refCount;
        if (next == 0)
            delete this;
        return next;
    }

    HRESULT STDMETHODCALLTYPE OpenCompanionFile(IBlackmagicRawFile*, BRAWString, IBlackmagicRawFile** fileOut) override
    {
        if (fileOut != nullptr)
            *fileOut = nullptr;
        return E_FAIL;
    }

    HRESULT STDMETHODCALLTYPE CreateCompanionFile(IBlackmagicRawFile*, BRAWString, bool, IBlackmagicRawFile** fileOut) override
    {
        if (fileOut != nullptr)
            *fileOut = nullptr;
        return E_NOTIMPL;
    }

private:
    ~NoCompanionFilesystem() override = default;
    std::atomic<ULONG> m_refCount{1};
};

class PosixFdRawFile final : public IBlackmagicRawFile
{
public:
    PosixFdRawFile(int ownedDupFd, uint64_t fileLength, std::string fileName, NoCompanionFilesystem* fs)
        : m_fd(ownedDupFd)
        , m_fileLength(fileLength)
        , m_fileName(std::move(fileName))
        , m_fs(fs)
    {
        if (m_fs != nullptr)
            m_fs->AddRef();
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, LPVOID* ppvOut) override
    {
        if (ppvOut == nullptr)
            return E_POINTER;
        if (iidEquals(iid, kIID_IUnknown)) {
            *ppvOut = static_cast<IUnknown*>(static_cast<IBlackmagicRawFile*>(this));
            AddRef();
            return S_OK;
        }
        if (iidEquals(iid, IID_IBlackmagicRawFile)) {
            *ppvOut = static_cast<IBlackmagicRawFile*>(this);
            AddRef();
            return S_OK;
        }
        *ppvOut = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef(void) override
    {
        return ++m_refCount;
    }

    ULONG STDMETHODCALLTYPE Release(void) override
    {
        const ULONG next = --m_refCount;
        if (next == 0)
            delete this;
        return next;
    }

    HRESULT STDMETHODCALLTYPE GetFilesystem(IBlackmagicRawFilesystem** filesystemOut) override
    {
        if (filesystemOut == nullptr)
            return E_POINTER;
        if (m_fs == nullptr) {
            *filesystemOut = nullptr;
            return E_FAIL;
        }
        *filesystemOut = m_fs;
        m_fs->AddRef();
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetFileName(BRAWString* fileName) override
    {
        if (fileName == nullptr)
            return E_POINTER;
#ifdef __APPLE__
        CFStringRef ref = CFStringCreateWithCString(kCFAllocatorDefault, m_fileName.c_str(), kCFStringEncodingUTF8);
        if (ref == nullptr) {
            *fileName = nullptr;
            return E_OUTOFMEMORY;
        }
        *fileName = ref;
        return S_OK;
#else
        char* copy = new (std::nothrow) char[m_fileName.size() + 1];
        if (copy == nullptr) {
            *fileName = nullptr;
            return E_OUTOFMEMORY;
        }
        std::memcpy(copy, m_fileName.c_str(), m_fileName.size() + 1);
        *fileName = copy;
        return S_OK;
#endif
    }

    HRESULT STDMETHODCALLTYPE SetFileLength(uint64_t) override
    {
        return E_NOTIMPL;
    }

    HRESULT STDMETHODCALLTYPE GetFileLength(uint64_t* fileLength) override
    {
        if (fileLength == nullptr)
            return E_POINTER;
        *fileLength = m_fileLength;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE ReadV(BmdIoVec* buffers, uint32_t bufferCount, uint64_t fileOffset, uint64_t* bytesRead) override
    {
        if (bytesRead == nullptr)
            return E_POINTER;
        *bytesRead = 0;
        if (bufferCount == 0)
            return S_OK;
        if (buffers == nullptr)
            return E_POINTER;

        uint64_t totalRead = 0;
        uint64_t currentOffset = fileOffset;
        bool reachedEOF = false;

        for (uint32_t i = 0; i < bufferCount && !reachedEOF; ++i) {
            uint64_t remaining = buffers[i].iovLen;
            if (remaining == 0)
                continue;
            auto* dst = static_cast<uint8_t*>(buffers[i].iovBase);
            if (dst == nullptr)
                return E_POINTER;

            while (remaining > 0) {
                if (currentOffset > static_cast<uint64_t>(std::numeric_limits<off_t>::max())) {
                    reachedEOF = true;
                    break;
                }
                const size_t chunk = static_cast<size_t>(std::min<uint64_t>(remaining, 0x40000000ULL));
                const ssize_t n = ::pread(m_fd, dst, chunk, static_cast<off_t>(currentOffset));
                if (n < 0) {
                    if (errno == EINTR)
                        continue;
                    return E_FAIL;
                }
                if (n == 0) {
                    reachedEOF = true;
                    break;
                }
                const auto got = static_cast<uint64_t>(n);
                dst += static_cast<size_t>(n);
                currentOffset += got;
                totalRead += got;
                remaining -= got;
            }
        }

        *bytesRead = totalRead;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE WriteV(BmdIoVec*, uint32_t, uint64_t, uint64_t*) override
    {
        return E_NOTIMPL;
    }

    HRESULT STDMETHODCALLTYPE GetPreferredIoAlignment(uint32_t* alignment) override
    {
        if (alignment == nullptr)
            return E_POINTER;
        *alignment = 4096;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE FlushWrites(void) override
    {
        return E_NOTIMPL;
    }

    HRESULT STDMETHODCALLTYPE CommitFile(void) override
    {
        return E_NOTIMPL;
    }

private:
    ~PosixFdRawFile() override
    {
        if (m_fd >= 0) {
            ::close(m_fd);
            m_fd = -1;
        }
        if (m_fs != nullptr) {
            m_fs->Release();
            m_fs = nullptr;
        }
    }

    std::atomic<ULONG> m_refCount{1};
    int m_fd = -1;
    uint64_t m_fileLength = 0;
    std::string m_fileName;
    NoCompanionFilesystem* m_fs = nullptr;
};

template <typename T>
struct ComReleaseGuard
{
    T* ptr = nullptr;
    ~ComReleaseGuard() noexcept
    {
        if (ptr != nullptr)
            ptr->Release();
    }
};

std::string sanitizeDisplayFileName(const char* displayName)
{
    if (displayName == nullptr || displayName[0] == '\0')
        return "clip.braw";
    std::string s(displayName);
    const auto slash = s.find_last_of('/');
    if (slash != std::string::npos && slash + 1 < s.size())
        s = s.substr(slash + 1);
    return s.empty() ? "clip.braw" : s;
}

} // namespace

struct braw_clip
{
    std::mutex mutex;
    IBlackmagicRawFactory* factory = nullptr;
    IBlackmagicRaw* codec = nullptr;
    IBlackmagicRawClip* clip = nullptr;
    IBlackmagicRawClipAudio* audio = nullptr;
    BlackmagicRawResolutionScale resolutionScale = blackmagicRawResolutionScaleFull;
    braw_info info{};
    braw_audio_info audioInfo{};
    CApiCallback callback;

    ~braw_clip() noexcept
    {
        if (codec != nullptr)
            codec->FlushJobs();
        if (audio != nullptr)
            audio->Release();
        if (clip != nullptr)
            clip->Release();
        if (codec != nullptr)
            codec->Release();
        if (factory != nullptr)
            factory->Release();
    }
};

namespace {

int runSingleFrameJob(braw_clip* handle, int64_t frameIndex, DecodeRequest& req)
{
    IBlackmagicRawJob* readJob = nullptr;
    HRESULT hr = handle->clip->CreateJobReadFrame(static_cast<uint64_t>(frameIndex), &readJob);
    if (hr == S_OK && readJob != nullptr)
        hr = readJob->SetUserData(&req);
    else if (hr == S_OK)
        hr = E_FAIL;
    if (hr == S_OK)
        hr = readJob->Submit();
    if (hr != S_OK) {
        if (readJob != nullptr)
            readJob->Release();
        setLastError("Failed to create or submit BRAW frame read job");
        return -5;
    }

    handle->codec->FlushJobs();
    if (req.failed) {
        setLastError(req.error.empty() ? "BRAW frame decode failed" : req.error);
        return -6;
    }
    if (!req.completed) {
        setLastError("BRAW frame decode did not complete");
        return -7;
    }
    return 0;
}

int finalizeOpenedClip(
    std::unique_ptr<braw_clip>& handle,
    BlackmagicRawResolutionScale scaleEnum,
    braw_clip** out
)
{
    HRESULT hr = handle->codec->SetCallback(&handle->callback);
    if (hr != S_OK) {
        setLastError("Failed to register BRAW SDK callback");
        return -3;
    }

    uint64_t frameCount = 0;
    float frameRate = 0.0f;
    if (handle->clip->GetFrameCount(&frameCount) != S_OK || frameCount == 0 ||
        frameCount > static_cast<uint64_t>(std::numeric_limits<int64_t>::max())) {
        setLastError("Failed to read valid frame count from BRAW clip");
        return -4;
    }
    if (handle->clip->GetFrameRate(&frameRate) != S_OK || !std::isfinite(frameRate) || frameRate <= 0.0f) {
        setLastError("Failed to read valid frame rate from BRAW clip");
        return -4;
    }

    uint32_t containerWidth = 0;
    uint32_t containerHeight = 0;
    (void)handle->clip->GetWidth(&containerWidth);
    (void)handle->clip->GetHeight(&containerHeight);

    int32_t audioChannels = 0;
    IBlackmagicRawClipAudio* audio = nullptr;
    if (handle->clip->QueryInterface(IID_IBlackmagicRawClipAudio, reinterpret_cast<void**>(&audio)) == S_OK && audio != nullptr) {
        uint32_t channels = 0;
        uint32_t sampleRate = 0;
        uint32_t bitDepth = 0;
        uint64_t sampleCount = 0;
        BlackmagicRawAudioFormat format = 0;
        if (audio->GetAudioChannelCount(&channels) == S_OK &&
            channels <= static_cast<uint32_t>(std::numeric_limits<int32_t>::max())) {
            audioChannels = static_cast<int32_t>(channels);
        }
        if (audioChannels > 0 &&
            audio->GetAudioFormat(&format) == S_OK &&
            format == blackmagicRawAudioFormatPCMLittleEndian &&
            audio->GetAudioSampleRate(&sampleRate) == S_OK &&
            audio->GetAudioBitDepth(&bitDepth) == S_OK &&
            audio->GetAudioSampleCount(&sampleCount) == S_OK &&
            sampleRate > 0 &&
            (bitDepth == 16 || bitDepth == 24 || bitDepth == 32) &&
            sampleCount <= static_cast<uint64_t>(std::numeric_limits<int64_t>::max())) {
            handle->audio = audio;
            handle->audioInfo.channels = audioChannels;
            handle->audioInfo.sample_rate = static_cast<int32_t>(sampleRate);
            handle->audioInfo.bit_depth = static_cast<int32_t>(bitDepth);
            handle->audioInfo.sample_count = static_cast<int64_t>(sampleCount);
        } else {
            audio->Release();
        }
    }

    // Decode frame 0 metadata pass to capture exact active processed dimensions.
    DecodeRequest infoReq;
    infoReq.infoOnly = true;
    infoReq.resolutionScale = scaleEnum;
    int rc = runSingleFrameJob(handle.get(), 0, infoReq);
    if (rc != 0)
        return rc;

    if (containerWidth > 0 && containerHeight > 0) {
        if (infoReq.outWidth > static_cast<int64_t>(containerWidth) ||
            infoReq.outHeight > static_cast<int64_t>(containerHeight)) {
            setLastError("Decoded dimensions exceed container dimensions");
            return -6;
        }
    }

    handle->info.frame_count = static_cast<int64_t>(frameCount);
    handle->info.width = infoReq.outWidth;
    handle->info.height = infoReq.outHeight;
    handle->info.fps = static_cast<double>(frameRate);
    handle->info.audio_channels = audioChannels;

    clearLastError();
    *out = handle.release();
    return 0;
}

} // namespace

extern "C" {

int braw_open(const char* path, braw_clip** out)
{
    return braw_open_ex(path, nullptr, 1, out);
}

int braw_open_ex(const char* path, const char* api_dir, int scale, braw_clip** out)
{
    try {
        if (out == nullptr) {
            setLastError("Output clip pointer is NULL");
            return -1;
        }
        *out = nullptr;

        if (path == nullptr || path[0] == '\0') {
            setLastError("Input clip path is NULL or empty");
            return -1;
        }

        BlackmagicRawResolutionScale scaleEnum = blackmagicRawResolutionScaleFull;
        if (!scaleToEnum(scale, &scaleEnum)) {
            setLastError("Invalid resolution scale divisor (expected 1, 2, 4, or 8)");
            return -2;
        }

        auto handle = std::make_unique<braw_clip>();
        handle->resolutionScale = scaleEnum;

        handle->factory = createFactory(api_dir);
        if (handle->factory == nullptr) {
            setLastError("Failed to load BlackmagicRawAPI runtime");
            return -3;
        }

        HRESULT hr = handle->factory->CreateCodec(&handle->codec);
        if (hr != S_OK || handle->codec == nullptr) {
            setLastError("Failed to create Blackmagic RAW codec instance");
            return -3;
        }

#ifdef __APPLE__
        {
            CFStringGuard cfPath(path);
            if (cfPath.ref == nullptr) {
                setLastError("Failed to encode clip path as UTF-8 CFString");
                return -1;
            }
            hr = handle->codec->OpenClip(cfPath.ref, &handle->clip);
        }
#else
        hr = handle->codec->OpenClip(path, &handle->clip);
#endif
        if (hr == E_INVALIDARG) {
            setLastError("Invalid BRAW file path");
            return -4;
        }
        if (hr != S_OK || handle->clip == nullptr) {
            setLastError("Failed to open BRAW clip");
            return -4;
        }

        return finalizeOpenedClip(handle, scaleEnum, out);
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_open_ex");
        return -99;
    }
}

int braw_open_fd(int fd, const char* display_name, const char* api_dir, int scale, braw_clip** out)
{
    try {
        if (out == nullptr) {
            setLastError("Output clip pointer is NULL");
            return -1;
        }
        *out = nullptr;

        if (fd < 0) {
            setLastError("Invalid negative file descriptor");
            return -1;
        }

        BlackmagicRawResolutionScale scaleEnum = blackmagicRawResolutionScaleFull;
        if (!scaleToEnum(scale, &scaleEnum)) {
            setLastError("Invalid resolution scale divisor (expected 1, 2, 4, or 8)");
            return -2;
        }

        struct stat st{};
        if (::fstat(fd, &st) != 0) {
            setLastError("fstat failed on file descriptor");
            return -4;
        }
        if (!S_ISREG(st.st_mode) || st.st_size <= 0) {
            setLastError("File descriptor does not refer to a non-empty regular file");
            return -4;
        }

        const int dupFd = ::fcntl(fd, F_DUPFD_CLOEXEC, 0);
        if (dupFd < 0) {
            setLastError("Failed to duplicate file descriptor");
            return -4;
        }

        auto handle = std::make_unique<braw_clip>();
        handle->resolutionScale = scaleEnum;

        ComReleaseGuard<NoCompanionFilesystem> fsGuard{new NoCompanionFilesystem()};
        ComReleaseGuard<PosixFdRawFile> fileGuard{
            new PosixFdRawFile(dupFd, static_cast<uint64_t>(st.st_size), sanitizeDisplayFileName(display_name), fsGuard.ptr)
        };

        handle->factory = createFactory(api_dir);
        if (handle->factory == nullptr) {
            setLastError("Failed to load BlackmagicRawAPI runtime");
            return -3;
        }

        HRESULT hr = handle->factory->CreateCodec(&handle->codec);
        if (hr != S_OK || handle->codec == nullptr) {
            setLastError("Failed to create Blackmagic RAW codec instance");
            return -3;
        }

        hr = handle->codec->OpenClipFromFile(fileGuard.ptr, &handle->clip);
        if (hr != S_OK || handle->clip == nullptr) {
            setLastError("Failed to open BRAW clip from file descriptor");
            return -4;
        }

        return finalizeOpenedClip(handle, scaleEnum, out);
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_open_fd");
        return -99;
    }
}

int braw_get_info(braw_clip* clip, braw_info* out)
{
    try {
        if (clip == nullptr || out == nullptr) {
            setLastError("Invalid NULL argument to braw_get_info");
            return -1;
        }
        std::lock_guard<std::mutex> lock(clip->mutex);
        *out = clip->info;
        clearLastError();
        return 0;
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_get_info");
        return -99;
    }
}

int braw_get_audio_info(braw_clip* clip, braw_audio_info* out)
{
    try {
        if (clip == nullptr || out == nullptr) {
            setLastError("Invalid NULL argument to braw_get_audio_info");
            return -1;
        }
        std::lock_guard<std::mutex> lock(clip->mutex);
        *out = clip->audioInfo;
        clearLastError();
        return 0;
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_get_audio_info");
        return -99;
    }
}

int braw_read_audio_samples(
    braw_clip* clip,
    int64_t sample_frame_index,
    int32_t max_sample_frames,
    void* pcm_le_out,
    size_t capacity,
    int32_t* out_samples_read
)
{
    try {
        if (clip == nullptr || pcm_le_out == nullptr || out_samples_read == nullptr) {
            setLastError("Invalid NULL argument to braw_read_audio_samples");
            return -1;
        }
        *out_samples_read = 0;

        if (sample_frame_index < 0 || max_sample_frames < 0) {
            setLastError("Negative audio sample index or frame count");
            return -2;
        }

        std::lock_guard<std::mutex> lock(clip->mutex);
        if (clip->audio == nullptr || clip->audioInfo.channels <= 0 || clip->audioInfo.sample_count <= 0 ||
            max_sample_frames == 0 || sample_frame_index >= clip->audioInfo.sample_count) {
            clearLastError();
            return 0;
        }

        const size_t bytesPerFrame = static_cast<size_t>(clip->audioInfo.channels) * static_cast<size_t>(clip->audioInfo.bit_depth / 8);
        const uint64_t requiredBytes = static_cast<uint64_t>(max_sample_frames) * static_cast<uint64_t>(bytesPerFrame);
        if (bytesPerFrame == 0 || requiredBytes > capacity || requiredBytes > std::numeric_limits<uint32_t>::max()) {
            setLastError("Output audio buffer capacity is insufficient");
            return -3;
        }

        uint32_t samplesRead = 0;
        uint32_t bytesRead = 0;
        HRESULT hr = clip->audio->GetAudioSamples(
            sample_frame_index,
            pcm_le_out,
            static_cast<uint32_t>(requiredBytes),
            static_cast<uint32_t>(max_sample_frames),
            &samplesRead,
            &bytesRead
        );
        if (hr != S_OK) {
            setLastError("Failed to read BRAW audio samples");
            return -6;
        }

        *out_samples_read = static_cast<int32_t>(samplesRead);
        clearLastError();
        return 0;
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_read_audio_samples");
        return -99;
    }
}

int braw_read_frame(braw_clip* clip, int64_t index, void* rgba, size_t capacity)
{
    try {
        if (clip == nullptr || rgba == nullptr) {
            setLastError("Invalid NULL argument to braw_read_frame");
            return -1;
        }

        std::lock_guard<std::mutex> lock(clip->mutex);

        if (index < 0 || index >= clip->info.frame_count) {
            setLastError("Frame index out of range");
            return -2;
        }
        if (clip->info.width <= 0 || clip->info.height <= 0) {
            setLastError("Clip has invalid active dimensions");
            return -2;
        }

        const uint64_t pixels = static_cast<uint64_t>(clip->info.width) * static_cast<uint64_t>(clip->info.height);
        const uint64_t required = pixels * 4ULL;
        if (required == 0 || capacity < required) {
            setLastError("Output RGBA buffer capacity is smaller than width * height * 4");
            return -3;
        }

        DecodeRequest req;
        req.infoOnly = false;
        req.resolutionScale = clip->resolutionScale;
        req.dstBuffer = rgba;
        req.dstCapacity = capacity;
        req.expectedWidth = clip->info.width;
        req.expectedHeight = clip->info.height;

        int rc = runSingleFrameJob(clip, index, req);
        if (rc != 0)
            return rc;

        clearLastError();
        return 0;
    } catch (const std::exception& e) {
        setLastError(e.what());
        return -99;
    } catch (...) {
        setLastError("Unexpected C++ exception in braw_read_frame");
        return -99;
    }
}

void braw_close(braw_clip* clip)
{
    try {
        delete clip;
    } catch (...) {
        // Never allow exceptions out of C API.
    }
}

const char* braw_last_error(void)
{
    return g_last_error.c_str();
}

} // extern "C"
