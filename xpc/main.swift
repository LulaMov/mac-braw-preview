import AVFoundation
import Foundation
import os
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

private let logger = Logger(subsystem: BRAWDConstants.xpcServiceName, category: "lifecycle")

private final class ReplyBox<V>: @unchecked Sendable {
    var value: (V?, NSError?) = (nil, nil)
}

private func runSelfBenchmark(clipPath: String, maxWidth: Int, includeAudio: Bool) -> Int32 {
    let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
    let limitBytes = CacheSettings.loadLimitBytes(from: defaults)
    let cacheStore = CacheStore(maxBytes: limitBytes)
    // Disable thumbnail-triggered prewarm during benchmark so cold-start timing is measured cleanly.
    let core = BRAWDServiceCore(
        decoderBridge: DecoderBridge(realBackend: RealBRAWDecoder()),
        cacheStore: cacheStore,
        prewarmEnabledProvider: { false },
        proxyMaxWidthProvider: { maxWidth },
        includeAudioProvider: { includeAudio }
    )

    func awaitResult<T: Sendable>(_ start: (@escaping @Sendable (T?, NSError?) -> Void) -> Void) -> (T?, NSError?) {
        let sem = DispatchSemaphore(value: 0)
        let box = ReplyBox<T>()
        start { val, err in
            box.value = (val, err)
            sem.signal()
        }
        sem.wait()
        return box.value
    }

    let tProbe0 = CFAbsoluteTimeGetCurrent()
    let (probeData, probeErr) = awaitResult { core.probe(path: clipPath, reply: $0) }
    let probeMs = (CFAbsoluteTimeGetCurrent() - tProbe0) * 1000.0
    guard probeErr == nil, let probeData else {
        fputs("ERROR probe: \(probeErr?.localizedDescription ?? "nil")\n", stderr)
        return 1
    }

    let tThumb0 = CFAbsoluteTimeGetCurrent()
    let (thumbData, thumbErr) = awaitResult { core.thumbnail(path: clipPath, maxPixelSize: 512, reply: $0) }
    let thumbMs = (CFAbsoluteTimeGetCurrent() - tThumb0) * 1000.0
    guard thumbErr == nil, let thumbData else {
        fputs("ERROR thumbnail: \(thumbErr?.localizedDescription ?? "nil")\n", stderr)
        return 1
    }

    // Cold two-stage proxy timing: measure time-to-first-play (Stage 1 quickReady or fullReady) AND total time.
    let tColdStart = CFAbsoluteTimeGetCurrent()
    let (startData, startErr) = awaitResult { core.startProxy(path: clipPath, maxWidth: maxWidth, reply: $0) }
    guard startErr == nil, let startData else {
        fputs("ERROR startProxy: \(startErr?.localizedDescription ?? "nil")\n", stderr)
        return 1
    }

    var firstPlayMs: Double?
    var stage1Used = false
    var quickProxyPath: String?
    var fullProxyPath: String?

    var latestStatus = try? JSONDecoder().decode(ProxyStatus.self, from: startData)
    let deadline = CFAbsoluteTimeGetCurrent() + 180.0
    while CFAbsoluteTimeGetCurrent() < deadline {
        if let s = latestStatus {
            if firstPlayMs == nil, s.state == .quickReady, let qp = s.quickProxyPath {
                firstPlayMs = (CFAbsoluteTimeGetCurrent() - tColdStart) * 1000.0
                stage1Used = true
                quickProxyPath = qp
            }
            if s.state == .fullReady, let fp = s.fullProxyPath {
                if firstPlayMs == nil {
                    firstPlayMs = (CFAbsoluteTimeGetCurrent() - tColdStart) * 1000.0
                }
                fullProxyPath = fp
                break
            }
            if s.state == .failed || s.state == .cancelled {
                fputs("ERROR proxy failed/cancelled: \(s.errorMessage ?? s.state.rawValue)\n", stderr)
                return 1
            }
        }
        Thread.sleep(forTimeInterval: 0.02)
        let (stData, stErr) = awaitResult { core.proxyStatus(path: clipPath, maxWidth: maxWidth, reply: $0) }
        guard stErr == nil, let stData else {
            fputs("ERROR proxyStatus: \(stErr?.localizedDescription ?? "nil")\n", stderr)
            return 1
        }
        latestStatus = try? JSONDecoder().decode(ProxyStatus.self, from: stData)
    }

    let totalProxyMs = (CFAbsoluteTimeGetCurrent() - tColdStart) * 1000.0
    guard let fullProxyPath else {
        fputs("ERROR timed out waiting for full proxy\n", stderr)
        return 1
    }

    // 2nd open (cache hit) via startProxy
    let tHit0 = CFAbsoluteTimeGetCurrent()
    let (hitData, hitErr) = awaitResult { core.startProxy(path: clipPath, maxWidth: maxWidth, reply: $0) }
    let cachedReopenMs = (CFAbsoluteTimeGetCurrent() - tHit0) * 1000.0
    guard hitErr == nil, let hitData,
          let hitStatus = try? JSONDecoder().decode(ProxyStatus.self, from: hitData),
          hitStatus.state == .fullReady else {
        fputs("ERROR cache hit check failed\n", stderr)
        return 1
    }

    let quickBytes = quickProxyPath.flatMap {
        (try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber)?.int64Value
    } ?? 0
    let fullBytes = (try? FileManager.default.attributesOfItem(atPath: fullProxyPath)[.size] as? NSNumber)?.int64Value ?? 0
    let metaStr = String(decoding: probeData, as: UTF8.self)
    let cacheReused = (hitStatus.fullProxyPath == fullProxyPath)

    print(String(
        format: "{\"clip\":\"%@\",\"probe_ms\":%.2f,\"thumbnail_ms\":%.2f,\"thumbnail_bytes\":%d,\"first_play_ms\":%.2f,\"total_proxy_ms\":%.2f,\"cached_reopen_ms\":%.2f,\"stage1_used\":%@,\"quick_bytes\":%lld,\"full_bytes\":%lld,\"cache_reused\":%@,\"quick_path\":\"%@\",\"full_path\":\"%@\",\"metadata\":%@}",
        clipPath,
        probeMs,
        thumbMs,
        thumbData.count,
        firstPlayMs ?? totalProxyMs,
        totalProxyMs,
        cachedReopenMs,
        stage1Used ? "true" : "false",
        quickBytes,
        fullBytes,
        cacheReused ? "true" : "false",
        quickProxyPath ?? "",
        fullProxyPath,
        metaStr
    ))
    return 0
}

let args = CommandLine.arguments
if args.contains("--benchmark"), let idx = args.firstIndex(of: "--benchmark"), idx + 1 < args.count {
    let clip = args[idx + 1]
    var maxWidth = BRAWDConstants.defaultProxyMaxWidth
    if let wIdx = args.firstIndex(of: "--max-width"), wIdx + 1 < args.count, let w = Int(args[wIdx + 1]) {
        maxWidth = w
    }
    let includeAudio = args.contains("--audio")
    exit(runSelfBenchmark(clipPath: clip, maxWidth: maxWidth, includeAudio: includeAudio))
} else if args.contains("--mach-service") {
    logger.info("Starting BRAWD in user LaunchAgent Mach service mode: \(BRAWDConstants.xpcServiceName, privacy: .public)")
    let delegate = BRAWDServiceDelegate()
    let listener = NSXPCListener(machServiceName: BRAWDConstants.xpcServiceName)
    listener.delegate = delegate
    listener.resume()
    RunLoop.current.run()
} else {
    logger.info("Starting BRAWD in XPC service mode")
    let delegate = BRAWDServiceDelegate()
    let listener = NSXPCListener.service()
    listener.delegate = delegate
    listener.resume()
}
