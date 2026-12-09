import Foundation

public enum ExtensionRegistrationState: String, Equatable, Sendable {
    case enabled
    case disabled
    case registered
    case superseded
    case notRegistered

    public var displayLabel: String {
        switch self {
        case .enabled:
            return "Enabled"
        case .registered:
            return "Registered"
        case .disabled:
            return "Disabled"
        case .superseded:
            return "Superseded"
        case .notRegistered:
            return "Not Registered"
        }
    }

    public var isUsable: Bool {
        self == .enabled || self == .registered
    }
}

public struct ExtensionStatus: Equatable, Sendable {
    public let bundleIdentifier: String
    public let state: ExtensionRegistrationState
    public let version: String?
    public let path: String?

    public init(
        bundleIdentifier: String,
        state: ExtensionRegistrationState,
        version: String? = nil,
        path: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.state = state
        self.version = version
        self.path = path
    }
}

public enum ExtensionDiscovery {
    private static let pluginkitExecutableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")

    public static func isValidBundleIdentifier(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, !identifier.hasPrefix("-") else { return false }
        return identifier.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) // 0-9
                || (v >= 65 && v <= 90) // A-Z
                || (v >= 97 && v <= 122) // a-z
                || v == 46 // .
                || v == 45 // -
        }
    }

    public static func parsePluginKitOutput(
        _ output: String,
        bundleIdentifier: String
    ) -> ExtensionStatus {
        let lines = output.split(whereSeparator: \.isNewline)
        for rawLine in lines {
            let line = String(rawLine)
            guard line.contains(bundleIdentifier) else { continue }

            let state: ExtensionRegistrationState
            if let first = line.first {
                switch first {
                case "+":
                    state = .enabled
                case "-":
                    state = .disabled
                case "!":
                    state = .superseded
                default:
                    state = .registered
                }
            } else {
                state = .registered
            }

            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let version = extractVersion(from: columns.first ?? line, bundleIdentifier: bundleIdentifier)
            let path = columns.count >= 4
                ? columns[3].trimmingCharacters(in: .whitespacesAndNewlines)
                : nil

            return ExtensionStatus(
                bundleIdentifier: bundleIdentifier,
                state: state,
                version: version,
                path: path?.isEmpty == false ? path : nil
            )
        }
        return ExtensionStatus(bundleIdentifier: bundleIdentifier, state: .notRegistered)
    }

    public static func queryStatus(bundleIdentifier: String) -> ExtensionStatus {
        guard isValidBundleIdentifier(bundleIdentifier) else {
            return ExtensionStatus(bundleIdentifier: bundleIdentifier, state: .notRegistered)
        }
        guard FileManager.default.isExecutableFile(atPath: pluginkitExecutableURL.path) else {
            return ExtensionStatus(bundleIdentifier: bundleIdentifier, state: .notRegistered)
        }

        let process = Process()
        process.executableURL = pluginkitExecutableURL
        process.arguments = ["-m", "-v", "-i", bundleIdentifier]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return ExtensionStatus(bundleIdentifier: bundleIdentifier, state: .notRegistered)
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
        return parsePluginKitOutput(output, bundleIdentifier: bundleIdentifier)
    }

    private static func extractVersion(from column: String, bundleIdentifier: String) -> String? {
        guard let range = column.range(of: "\(bundleIdentifier)(") else {
            return nil
        }
        let remainder = column[range.upperBound...]
        guard let closing = remainder.firstIndex(of: ")") else {
            return nil
        }
        let version = String(remainder[..<closing]).trimmingCharacters(in: .whitespaces)
        return version.isEmpty ? nil : version
    }
}
