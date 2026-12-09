import Darwin
import Foundation

public enum BRAWDServiceManagerError: Error, Equatable, Sendable, LocalizedError {
    case invalidIdentifier
    case invalidExecutablePath
    case executableNotFound(String)
    case unsafePlistDestination
    case launchctlFailed(Int32, String)

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            return "Invalid BRAWD service identifier."
        case .invalidExecutablePath:
            return "Invalid path for the BRAWD executable."
        case .executableNotFound(let path):
            return "BRAWD executable not found at: \(path)"
        case .unsafePlistDestination:
            return "Refused LaunchAgent plist path outside ~/Library/LaunchAgents."
        case .launchctlFailed(let code, let detail):
            return "launchctl failed (exit \(code)): \(detail)"
        }
    }
}

public enum BRAWDServiceState: Equatable, Sendable {
    case loaded(pid: Int?)
    case outdatedBinary(currentPath: String, expectedPath: String)
    case notLoaded
    case binaryMissing(expectedPath: String)

    public var isHealthy: Bool {
        if case .loaded = self { return true }
        return false
    }

    public var displayLabel: String {
        switch self {
        case .loaded(let pid):
            if let pid {
                return "Running (PID \(pid))"
            }
            return "Installed (On Demand)"
        case .outdatedBinary:
            return "Outdated Binary Path"
        case .notLoaded:
            return "Not Installed"
        case .binaryMissing:
            return "Binary Missing"
        }
    }
}

public struct BRAWDServiceStatus: Equatable, Sendable {
    public let label: String
    public let state: BRAWDServiceState
    public let configuredProgramPath: String?
    public let plistPath: String

    public init(label: String, state: BRAWDServiceState, configuredProgramPath: String?, plistPath: String) {
        self.label = label
        self.state = state
        self.configuredProgramPath = configuredProgramPath
        self.plistPath = plistPath
    }
}

public enum BRAWDServiceManager {
    private static let launchctlExecutableURL = URL(fileURLWithPath: "/bin/launchctl")

    public static func expectedBinaryURL(forAppBundle appBundleURL: URL) -> URL {
        appBundleURL
            .appendingPathComponent("Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD", isDirectory: false)
            .standardizedFileURL
    }

    public static func userLaunchAgentsDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .standardizedFileURL
    }

    public static func userPlistURL(
        label: String = BRAWDConstants.xpcServiceName,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard ExtensionDiscovery.isValidBundleIdentifier(label) else {
            throw BRAWDServiceManagerError.invalidIdentifier
        }
        let dir = userLaunchAgentsDirectory(fileManager: fileManager)
        let candidate = dir.appendingPathComponent("\(label).plist", isDirectory: false).standardizedFileURL
        let rootPrefix = dir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let resolvedParent = candidate.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedFull = resolvedParent + "/" + candidate.lastPathComponent
        guard resolvedFull.hasPrefix(rootPrefix) else {
            throw BRAWDServiceManagerError.unsafePlistDestination
        }
        return candidate
    }

    public static func parseLaunchctlPrint(
        _ output: String,
        exitCode: Int32,
        expectedBinaryPath: String?,
        expectedBinaryExists: Bool = true,
        plistPath: String,
        label: String = BRAWDConstants.xpcServiceName
    ) -> BRAWDServiceStatus {
        guard exitCode == 0 else {
            if let expectedBinaryPath, !expectedBinaryExists {
                return BRAWDServiceStatus(
                    label: label,
                    state: .binaryMissing(expectedPath: expectedBinaryPath),
                    configuredProgramPath: nil,
                    plistPath: plistPath
                )
            }
            return BRAWDServiceStatus(
                label: label,
                state: .notLoaded,
                configuredProgramPath: nil,
                plistPath: plistPath
            )
        }

        var parsedProgram: String?
        var parsedPID: Int?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if parsedProgram == nil, trimmed.hasPrefix("program = ") {
                let val = String(trimmed.dropFirst("program = ".count)).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty {
                    parsedProgram = val
                }
            } else if parsedPID == nil, trimmed.hasPrefix("pid = ") {
                let val = String(trimmed.dropFirst("pid = ".count)).trimmingCharacters(in: .whitespaces)
                parsedPID = Int(val)
            }
        }

        if let expectedBinaryPath, let parsedProgram, parsedProgram != expectedBinaryPath {
            return BRAWDServiceStatus(
                label: label,
                state: .outdatedBinary(currentPath: parsedProgram, expectedPath: expectedBinaryPath),
                configuredProgramPath: parsedProgram,
                plistPath: plistPath
            )
        }

        return BRAWDServiceStatus(
            label: label,
            state: .loaded(pid: parsedPID),
            configuredProgramPath: parsedProgram,
            plistPath: plistPath
        )
    }

    public static func generateLaunchAgentPlistData(
        label: String = BRAWDConstants.xpcServiceName,
        executablePath: String
    ) throws -> Data {
        guard ExtensionDiscovery.isValidBundleIdentifier(label) else {
            throw BRAWDServiceManagerError.invalidIdentifier
        }
        guard executablePath.hasPrefix("/"),
              !executablePath.utf8.contains(0),
              !executablePath.contains("\n"),
              !executablePath.contains("\r") else {
            throw BRAWDServiceManagerError.invalidExecutablePath
        }

        let plistDict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath, "--mach-service"],
            "MachServices": [label: true],
            "ProcessType": "Interactive",
            "RunAtLoad": false,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
    }

    public static func queryStatus(
        forAppBundle appBundleURL: URL = Bundle.main.bundleURL,
        label: String = BRAWDConstants.xpcServiceName
    ) -> BRAWDServiceStatus {
        let expectedURL = expectedBinaryURL(forAppBundle: appBundleURL)
        let expectedPath = expectedURL.path
        let binaryExists = FileManager.default.isExecutableFile(atPath: expectedPath)
        let plistPath = (try? userPlistURL(label: label).path) ?? "~/Library/LaunchAgents/\(label).plist"
        guard ExtensionDiscovery.isValidBundleIdentifier(label) else {
            return BRAWDServiceStatus(label: label, state: .notLoaded, configuredProgramPath: nil, plistPath: plistPath)
        }

        let domainTarget = "gui/\(Darwin.getuid())/\(label)"
        let (code, stdout, _) = runLaunchctl(arguments: ["print", domainTarget])
        return parseLaunchctlPrint(
            stdout,
            exitCode: code,
            expectedBinaryPath: binaryExists ? expectedPath : expectedPath,
            expectedBinaryExists: binaryExists,
            plistPath: plistPath,
            label: label
        )
    }

    public static func installOrRepairUserAgent(
        forAppBundle appBundleURL: URL = Bundle.main.bundleURL,
        label: String = BRAWDConstants.xpcServiceName
    ) throws -> BRAWDServiceStatus {
        let binaryPath = expectedBinaryURL(forAppBundle: appBundleURL).path
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw BRAWDServiceManagerError.executableNotFound(binaryPath)
        }

        let plistURL = try userPlistURL(label: label)
        let plistData = try generateLaunchAgentPlistData(label: label, executablePath: binaryPath)
        let agentsDir = plistURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: agentsDir.path) {
            try FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        }
        try plistData.write(to: plistURL, options: .atomic)

        let domain = "gui/\(Darwin.getuid())"
        let serviceTarget = "\(domain)/\(label)"
        let (checkCode, _, _) = runLaunchctl(arguments: ["print", serviceTarget])
        if checkCode == 0 {
            _ = runLaunchctl(arguments: ["bootout", serviceTarget])
            for _ in 0..<10 {
                let (stillLoaded, _, _) = runLaunchctl(arguments: ["print", serviceTarget])
                if stillLoaded != 0 { break }
                Thread.sleep(forTimeInterval: 0.15)
            }
        }

        let (bootCode, _, bootErr) = runLaunchctl(arguments: ["bootstrap", domain, plistURL.path])
        guard bootCode == 0 else {
            throw BRAWDServiceManagerError.launchctlFailed(bootCode, bootErr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return queryStatus(forAppBundle: appBundleURL, label: label)
    }

    public static func uninstallUserAgent(
        forAppBundle appBundleURL: URL = Bundle.main.bundleURL,
        label: String = BRAWDConstants.xpcServiceName
    ) throws -> BRAWDServiceStatus {
        let plistURL = try userPlistURL(label: label)
        let serviceTarget = "gui/\(Darwin.getuid())/\(label)"
        _ = runLaunchctl(arguments: ["bootout", serviceTarget])
        if let values = try? plistURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
           values.isRegularFile == true,
           values.isSymbolicLink != true {
            try? FileManager.default.removeItem(at: plistURL)
        }
        return queryStatus(forAppBundle: appBundleURL, label: label)
    }

    private static func runLaunchctl(arguments: [String]) -> (Int32, String, String) {
        guard FileManager.default.isExecutableFile(atPath: launchctlExecutableURL.path) else {
            return (127, "", "launchctl not found")
        }
        let process = Process()
        process.executableURL = launchctlExecutableURL
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (126, "", error.localizedDescription)
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }
}
