#include "braw.h"

#include <cstdlib>
#include <sstream>
#include <vector>

unsigned int getPixelSizeInBytes(BlackmagicRawResourceFormat resourceFormat)
{
	switch (resourceFormat) {
	case blackmagicRawResourceFormatRGBAU8:
	case blackmagicRawResourceFormatBGRAU8:
		return 4;
	case blackmagicRawResourceFormatRGBU16:
	case blackmagicRawResourceFormatRGBU16Planar:
		return 6;
	case blackmagicRawResourceFormatRGBAU16:
	case blackmagicRawResourceFormatBGRAU16:
		return 8;
	case blackmagicRawResourceFormatRGBF32:
	case blackmagicRawResourceFormatRGBF32Planar:
		return 12;
	case blackmagicRawResourceFormatBGRAF32:
		return 16;
	default:
		return 0;
	}
}

namespace {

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

IBlackmagicRawFactory* createMacFactory(const std::string& explicitApiDir)
{
	if (!explicitApiDir.empty()) {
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
#endif

struct CallbackJobGuard
{
	IBlackmagicRawJob* job;
	BrawInfo* info;
	bool decrementThreads;

	~CallbackJobGuard() noexcept
	{
		if (job != nullptr)
			job->Release();
		if (decrementThreads && info != nullptr && !info->infoPass)
			info->threads--;
	}
};

} // namespace

void FrameProcessor::ReadComplete(IBlackmagicRawJob* readJob, HRESULT result,
IBlackmagicRawFrame* frame)
{
	BrawInfo* info = nullptr;
	CallbackJobGuard readGuard{readJob, nullptr, false};
	try {
		if (readJob == nullptr)
			return;
		readJob->GetUserData((void**)&info);
		if (info == nullptr)
			return;
		readGuard.info = info;
		readGuard.decrementThreads = true;

		if (result != S_OK || frame == nullptr) {
			info->setError("Failed to read a BRAW frame");
			return;
		}

		result = frame->SetResourceFormat(info->resourceFormat);
		if (result == S_OK)
			result = frame->SetResolutionScale(info->resolutionScale);

		IBlackmagicRawJob* decodeAndProcessJob = nullptr;
		if (result == S_OK) {
			result = frame->CreateJobDecodeAndProcessFrame(
				nullptr, nullptr, &decodeAndProcessJob);
		}
		if (result == S_OK && decodeAndProcessJob != nullptr) {
			result = decodeAndProcessJob->SetUserData(info);
		} else if (result == S_OK) {
			result = E_FAIL;
		}
		if (result == S_OK) {
			readGuard.decrementThreads = false;
			result = decodeAndProcessJob->Submit();
			if (result != S_OK)
				readGuard.decrementThreads = true;
		}

		if (result != S_OK) {
			info->setError("Failed to create or submit a frame processing job");
			if (decodeAndProcessJob != nullptr)
				decodeAndProcessJob->Release();
		}
	} catch (...) {
		if (info != nullptr)
			info->setFallbackError();
	}
}

void FrameProcessor::ProcessComplete(IBlackmagicRawJob* job, HRESULT result,
IBlackmagicRawProcessedImage* processedImage)
{
	BrawInfo* info = nullptr;
	CallbackJobGuard jobGuard{job, nullptr, false};
	try {
		if (job == nullptr)
			return;
		job->GetUserData((void**)&info);
		if (info == nullptr)
			return;
		jobGuard.info = info;
		jobGuard.decrementThreads = true;

		if (result != S_OK || processedImage == nullptr) {
			info->setError("Failed to process a BRAW frame");
			return;
		}

		unsigned int width = 0;
		unsigned int height = 0;
		result = processedImage->GetWidth(&width);
		if (result == S_OK)
			result = processedImage->GetHeight(&height);

		if (result != S_OK) {
			info->setError("Failed to read processed image dimensions");
		} else if (info->infoPass) {
			info->width = width;
			info->height = height;
		} else if (!info->hasError()) {
			void* imageData = nullptr;
			BlackmagicRawResourceFormat format = 0;
			std::uint32_t resourceSize = 0;

			result = processedImage->GetResource(&imageData);
			if (result == S_OK)
				result = processedImage->GetResourceFormat(&format);
			if (result == S_OK)
				result = processedImage->GetResourceSizeBytes(&resourceSize);

			const unsigned int pixelSize = getPixelSizeInBytes(format);
			const std::uint64_t size = static_cast<std::uint64_t>(width) * height * pixelSize;
			if (
				result != S_OK
				|| imageData == nullptr
				|| format != info->resourceFormat
				|| width != info->width
				|| height != info->height
				|| pixelSize == 0
				|| size == 0
				|| resourceSize < size
			) {
				info->setError("Processed image buffer is invalid");
			} else {
				std::lock_guard<std::mutex> writeLock(info->writeMutex);
				if (!info->hasError()) {
					std::cout.write(reinterpret_cast<char*>(imageData),
						static_cast<std::streamsize>(size));
					if (!std::cout) {
						info->setError("Failed to write decoded frame data");
					} else {
						info->framesWritten++;
					}
				}
			}
		}
	} catch (...) {
		if (info != nullptr)
			info->setFallbackError();
	}
}

Braw::Braw()
{
	info = new BrawInfo();
}

Braw::~Braw()
{
	if (codec != nullptr)
		codec->FlushJobs();
	if (clip != nullptr)
		clip->Release();
	if (codec != nullptr)
		codec->Release();
	if (factory != nullptr)
		factory->Release();
	delete info;
}

void Braw::openFile(std::string filepath)
{
	info->filename = filepath;
#ifdef __APPLE__
	factory = createMacFactory(lib);
#else
	factory = CreateBlackmagicRawFactoryInstanceFromPath(lib.c_str());
#endif
	if (factory == nullptr)
		throw std::runtime_error("Failed to initialize BRAW SDK");

	HRESULT hr = factory->CreateCodec(&codec);
	if (hr != S_OK || codec == nullptr)
		throw std::runtime_error("Failed to create BRAW decoder");

#ifdef __APPLE__
	{
		CFStringGuard pathStr(info->filename);
		if (pathStr.ref == nullptr)
			throw std::runtime_error("Invalid filename encoding: " + filepath);
		hr = codec->OpenClip(pathStr.ref, &clip);
	}
#else
	hr = codec->OpenClip(info->filename.c_str(), &clip);
#endif
	if (hr == E_INVALIDARG)
		throw std::runtime_error("Invalid filename: " + filepath);
	if (hr == E_FAIL)
		throw std::runtime_error("Failed to open clip. File might be corrupt");
	if (hr != S_OK || clip == nullptr) {
		std::stringstream ss;
		ss << "Internal Braw error. HRESULT=" << hr;
		throw std::runtime_error(ss.str());
	}

	hr = codec->SetCallback(&frameProcessor);
	if (hr != S_OK)
		throw std::runtime_error("Failed to set BRAW callback");
	hr = clip->GetFrameCount(&(info->frameCount));
	if (hr != S_OK)
		throw std::runtime_error("Failed to read frame count");
	hr = clip->GetFrameRate(&info->framerate);
	if (hr != S_OK)
		throw std::runtime_error("Failed to read frame rate");

	IBlackmagicRawClipAudio* audio = nullptr;
	if (clip->QueryInterface(IID_IBlackmagicRawClipAudio, reinterpret_cast<void**>(&audio)) == S_OK && audio != nullptr) {
		std::uint32_t channels = 0;
		if (audio->GetAudioChannelCount(&channels) == S_OK)
			info->audioChannels = channels;
		audio->Release();
	}

	if (frameOut == 0)
		frameOut = info->frameCount;
	if (frameIn >= frameOut || frameOut > info->frameCount)
		throw std::runtime_error("Invalid frame range");

	IBlackmagicRawJob* jobRead = nullptr;
	hr = clip->CreateJobReadFrame(info->frameIndex, &jobRead);
	if (hr == S_OK && jobRead != nullptr)
		hr = jobRead->SetUserData(info);
	else if (hr == S_OK)
		hr = E_FAIL;
	if (hr == S_OK)
		hr = jobRead->Submit();
	if (hr != S_OK) {
		if (jobRead != nullptr)
			jobRead->Release();
		throw std::runtime_error("Failed to read the first BRAW frame");
	}

	codec->FlushJobs();
	if (info->hasError())
		throw std::runtime_error(info->errorMessage());
	if (info->width == 0 || info->height == 0)
		throw std::runtime_error("The first BRAW frame has invalid dimensions");

	info->infoPass = false;
	if (clipInfo) {
		printInfo();
		return;
	}
	if (ffPrint) {
		printFFFormat();
		return;
	}

	decode();
}

void Braw::decode()
{
	info->frameIndex = frameIn;
	info->statusFile = rawStatusFile;
	if (!info->statusFile.empty() && std::remove(info->statusFile.c_str()) != 0 && errno != ENOENT)
		throw std::runtime_error("Failed to remove the previous status file");

	if (info->verbose)
		std::cerr << "Beginning decode of " << frameIn << "-" << frameOut << std::endl;

	while (info->frameIndex < frameOut && !info->hasError()) {
		if (info->threads >= maxThreads) {
			std::this_thread::sleep_for(std::chrono::microseconds(50));
			continue;
		}

		IBlackmagicRawJob* jobRead = nullptr;
		HRESULT result = clip->CreateJobReadFrame(info->frameIndex, &jobRead);
		if (result == S_OK && jobRead != nullptr)
			result = jobRead->SetUserData(info);
		else if (result == S_OK)
			result = E_FAIL;
		if (result == S_OK) {
			info->threads++;
			result = jobRead->Submit();
			if (result != S_OK)
				info->threads--;
		}

		if (result != S_OK) {
			if (jobRead != nullptr)
				jobRead->Release();
			info->setError("Failed to create or submit a frame read job");
			break;
		}

		info->frameIndex++;
	}

	codec->FlushJobs();
	if (info->hasError())
		throw std::runtime_error(info->errorMessage());

	const std::uint64_t expectedFrames = frameOut - frameIn;
	if (info->framesWritten != expectedFrames)
		throw std::runtime_error("Decoded frame count is incomplete");

	std::cout.flush();
	if (!std::cout)
		throw std::runtime_error("Failed to flush decoded video output");

	if (!info->statusFile.empty()) {
		std::ofstream status(info->statusFile, std::ios::binary | std::ios::trunc);
		if (!status.is_open())
			throw std::runtime_error("Failed to create status file");
		status << "{\"frames_written\":" << info->framesWritten << "}\n";
		status.flush();
		if (!status)
			throw std::runtime_error("Failed to write status file");
		status.close();
		if (!status)
			throw std::runtime_error("Failed to close status file");
	}
}

void Braw::addArgs(ArgParse *parser)
{
	parser->addArg(argColorFormat,&rawColorFormat,argColorFormatOptions,argColorFormatDescriptions);
	parser->addArg(argMaxThreads,&rawMaxThreads);
	parser->addArg(argFrameIn,&rawFrameIn);
	parser->addArg(argFrameOut,&rawFrameOut);
	parser->addArg(argScale,&rawScale,argScaleOptions);
	parser->addArg(argClipInfo,&clipInfo);
	parser->addArg(argVerbose,&info->verbose);
	parser->addArg(argFFFormat,&ffPrint);
	parser->addArg(argApiDir,&rawApiDir);
	parser->addArg(argStatusFile,&rawStatusFile);
}

void Braw::validateArgs()
{
	try {
		if (rawFrameIn.empty() || rawFrameIn.find_first_not_of("0123456789") != std::string::npos ||
			rawFrameOut.empty() || rawFrameOut.find_first_not_of("0123456789") != std::string::npos)
			throw std::invalid_argument("Frame indexes must be unsigned integers");

		if (rawMaxThreads.empty() || rawMaxThreads.find_first_not_of("0123456789") != std::string::npos)
			throw std::invalid_argument("Decode jobs must be a positive integer");

		maxThreads = std::stoi(rawMaxThreads);
		if (maxThreads <= 0)
			throw std::invalid_argument("Decode jobs must be positive");
		frameIn = std::stoull(rawFrameIn);
		frameOut = std::stoull(rawFrameOut);
		info->scale = std::stoi(rawScale);
#ifndef __APPLE__
		if (rawApiDir.empty())
			throw std::invalid_argument("API directory cannot be empty");
#endif
		lib = rawApiDir;

		info->resourceFormat = rawColorFormat == "rgba" ? blackmagicRawResourceFormatRGBAU8 : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "bgra" ? blackmagicRawResourceFormatBGRAU8 : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "16il" ? blackmagicRawResourceFormatRGBU16 : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "16pl" ? blackmagicRawResourceFormatRGBU16Planar : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "f32s" ? blackmagicRawResourceFormatRGBF32 : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "f32p" ? blackmagicRawResourceFormatRGBF32Planar : info->resourceFormat;
		info->resourceFormat = rawColorFormat == "f32a" ? blackmagicRawResourceFormatBGRAF32 : info->resourceFormat;
		info->resolutionScale = rawScale == "1" ? blackmagicRawResolutionScaleFull : info->resolutionScale;
		info->resolutionScale = rawScale == "2" ? blackmagicRawResolutionScaleHalf : info->resolutionScale;
		info->resolutionScale = rawScale == "4" ? blackmagicRawResolutionScaleQuarter : info->resolutionScale;
		info->resolutionScale = rawScale == "8" ? blackmagicRawResolutionScaleEighth : info->resolutionScale;
	} catch (const std::exception&) {
		std::cerr << "Invalid BRAW parameters" << std::endl;
		std::exit(1);
	}
}

void Braw::printInfo()
{
	if (!std::isfinite(info->framerate) || info->framerate <= 0.0f)
		throw std::runtime_error("Invalid clip frame rate");
	std::cout << std::setprecision(9)
		<< "{\"width\":" << info->width
		<< ",\"height\":" << info->height
		<< ",\"frame_rate\":" << info->framerate
		<< ",\"frame_count\":" << info->frameCount
		<< ",\"scale_divisor\":" << info->scale
		<< ",\"audio_channels\":" << info->audioChannels
		<< "}\n";
}

void Braw::printFFFormat()
{
	std::string ffmpegInputFormat = "-f rawvideo -pixel_format ";
	ffmpegInputFormat += info->resourceFormat == blackmagicRawResourceFormatRGBAU8 ? "rgba" : "";
	ffmpegInputFormat += info->resourceFormat == blackmagicRawResourceFormatBGRAU8 ? "bgra" : "";
	ffmpegInputFormat += info->resourceFormat == blackmagicRawResourceFormatRGBU16 ? "rgb48le" : "";
	ffmpegInputFormat += info->resourceFormat == blackmagicRawResourceFormatRGBU16Planar ? "gbrp16le" : "";
	if (info->resourceFormat == blackmagicRawResourceFormatRGBF32 ||
		info->resourceFormat == blackmagicRawResourceFormatRGBF32Planar ||
		info->resourceFormat == blackmagicRawResourceFormatBGRAF32) {
		std::cerr << "FFmpeg format unknown for: " << rawColorFormat << std::endl;
		std::exit(1);
	}

	ffmpegInputFormat += " -s ";
	ffmpegInputFormat += std::to_string(info->width);
	ffmpegInputFormat += "x";
	ffmpegInputFormat += std::to_string(info->height);
	ffmpegInputFormat += " -r ";
	ffmpegInputFormat += std::to_string(info->framerate);
	ffmpegInputFormat += " -i pipe:0 ";

	if (info->resourceFormat == blackmagicRawResourceFormatRGBU16Planar)
		ffmpegInputFormat += "-filter:v colorchannelmixer=0:1:0:0:0:0:1:0:1:0:0:0 ";

	std::cout << ffmpegInputFormat;
}
