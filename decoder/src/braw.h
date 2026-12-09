// Blackmagic RAW SDK
#ifndef BRAW_H
#define BRAW_H

#include "BlackmagicRawAPI.h"

#include "argparse.h"

#include <stdio.h>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>

struct BrawInfo
{
	unsigned int width = 0;
	unsigned int height = 0;
	unsigned int scale = 1;
	std::uint64_t frameCount = 0;
	std::uint64_t frameIndex = 0;
	std::uint32_t audioChannels = 0;
	float framerate = 0;
	std::string filename;

	BlackmagicRawResourceFormat resourceFormat = blackmagicRawResourceFormatRGBAU8;
	BlackmagicRawResolutionScale resolutionScale = blackmagicRawResolutionScaleFull;

	bool verbose = false;
	bool infoPass = true;
	std::atomic<int> threads = {0};
	std::atomic<std::uint64_t> framesWritten = {0};
	std::mutex writeMutex;
	std::string statusFile;

	void setError(const std::string& message)
	{
		failed.store(true);
		std::lock_guard<std::mutex> lock(errorMutex);
		if (error.empty())
			error = message;
	}

	void setFallbackError() noexcept
	{
		failed.store(true);
	}

	bool hasError()
	{
		if (failed.load())
			return true;
		std::lock_guard<std::mutex> lock(errorMutex);
		return !error.empty();
	}

	std::string errorMessage()
	{
		std::lock_guard<std::mutex> lock(errorMutex);
		if (!error.empty())
			return error;
		if (failed.load())
			return "Unexpected exception in BRAW callback";
		return "";
	}

private:
	std::atomic<bool> failed = {false};
	std::mutex errorMutex;
	std::string error;
};

class FrameProcessor : public IBlackmagicRawCallback
{
	public:
		explicit FrameProcessor() = default;
		virtual ~FrameProcessor() = default;

		virtual void ReadComplete(IBlackmagicRawJob* readJob, HRESULT result, IBlackmagicRawFrame* frame);
		virtual void ProcessComplete(IBlackmagicRawJob* job, HRESULT result, IBlackmagicRawProcessedImage* processedImage);

		virtual void ReadAudioComplete(IBlackmagicRawJob*, HRESULT, IBlackmagicRawAudioBuffer*) {}
		virtual void DecodeComplete(IBlackmagicRawJob*, HRESULT) {}
		virtual void TrimProgress(IBlackmagicRawJob*, float) {}
		virtual void TrimComplete(IBlackmagicRawJob*, HRESULT) {}
#ifdef __APPLE__
		virtual void SidecarMetadataParseWarning(IBlackmagicRawClip*, CFStringRef, uint32_t, CFStringRef) {}
		virtual void SidecarMetadataParseError(IBlackmagicRawClip*, CFStringRef, uint32_t, CFStringRef) {}
#else
		virtual void SidecarMetadataParseWarning(IBlackmagicRawClip*, const char*, uint32_t, const char*) {}
		virtual void SidecarMetadataParseError(IBlackmagicRawClip*, const char*, uint32_t, const char*) {}
#endif
		virtual void PreparePipelineComplete(void*, HRESULT) {}

		virtual HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, LPVOID*)
		{
			return E_NOTIMPL;
		}

		virtual ULONG STDMETHODCALLTYPE AddRef(void)
		{
			return 0;
		}

		virtual ULONG STDMETHODCALLTYPE Release(void)
		{
			return 0;
		}
};

class Braw
{
	private:
		ARG argColorFormat = {'c',"color-format","Bit depth and order of color information to be output:"};
		std::vector<std::string> argColorFormatOptions = {"rgba","bgra","16il","16pl","f32s","f32p","f32a"};
		std::vector<std::string> argColorFormatDescriptions = {
			"Unsigned 8bit interleaved RGBA (FFmpeg format: rgba)",
			"Unsigned 8bit interleaved BGRA (FFmpeg format: bgra)",
			"Unsigned 16bit interleaved RGB (FFmpeg format: rgb48le)",
			"Unsigned 16bit planar RGB      (FFmpeg format: gbrp16le)",
			"Floating point interleaved RGB",
			"Floating point planar RGB",
			"Floating point interleaved BGRA"
		};
		std::string rawColorFormat = "rgba";

		ARG argMaxThreads = {'t',"threads","Number of decode jobs in flight"};
		std::string rawMaxThreads = "4";
		ARG argFrameIn = {'i',"in","Start frame index for decoding"};
		std::string rawFrameIn = "0";
		ARG argFrameOut = {'o',"out","End frame index for decoding"};
		std::string rawFrameOut = "0";
		ARG argScale = {'s',"scale", "Scale input video down by this factor."};
		std::vector<std::string> argScaleOptions = {"1","2","4","8"};
		std::string rawScale = "1";
		ARG argClipInfo = {'n',"info", "Print clip details as JSON"};
		bool clipInfo = false;
		ARG argVerbose = {'v',"verbose", "Print more information to CERR while processing"};
		bool verbose = false;
		ARG argFFFormat = {'f',"ff-format","Print FFmpeg arguments for processing decoded video"};
		bool ffPrint = false;
#ifdef __APPLE__
		ARG argApiDir = {'a',"api-dir","Directory containing BlackmagicRawAPI.framework (auto-detected if omitted)"};
		std::string rawApiDir = "";
#else
		ARG argApiDir = {'a',"api-dir","Directory containing libBlackmagicRawAPI.so"};
		std::string rawApiDir = "Libraries/";
#endif
		ARG argStatusFile = {'w',"status-file","Write a completion JSON marker to this path"};
		std::string rawStatusFile;

		BrawInfo *info;
		std::uint64_t frameIn = 0;
		std::uint64_t frameOut = 0;

#ifdef __APPLE__
		std::string lib = "";
#else
		std::string lib = "Libraries/";
#endif
		int maxThreads = 4;
		IBlackmagicRawFactory* factory = nullptr;
		IBlackmagicRaw* codec = nullptr;
		IBlackmagicRawClip* clip = nullptr;

		FrameProcessor frameProcessor;

		void decode();

	public:
		Braw();
		~Braw();
		void addArgs(ArgParse *parser);
		void validateArgs();
		void printInfo();

		void openFile(std::string filepath);
		void printFFFormat();
};

#endif
