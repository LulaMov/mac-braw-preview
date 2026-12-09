import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("BRAWDServiceManager")
struct BRAWDServiceManagerTests {
    @Test("Parses loaded, running PID, outdated binary path, notLoaded, and binaryMissing states from launchctl output")
    func parsesLaunchctlStates() {
        let plist = "/Users/test/Library/LaunchAgents/com.lulamov.BRAWPreview.BRAWD.plist"
        let expected = "/Applications/MacBRAWPreview.app/Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD"

        let runningSample = """
        gui/501/com.lulamov.BRAWPreview.BRAWD = {
            active count = 1
            path = \(plist)
            type = LaunchAgent
            state = running
            program = \(expected)
            arguments = {
                \(expected)
                --mach-service
            }
            pid = 41230
        }
        """
        let loaded = BRAWDServiceManager.parseLaunchctlPrint(
            runningSample,
            exitCode: 0,
            expectedBinaryPath: expected,
            expectedBinaryExists: true,
            plistPath: plist
        )
        #expect(loaded.state == .loaded(pid: 41230))
        #expect(loaded.state.isHealthy == true)
        #expect(loaded.configuredProgramPath == expected)

        let waitingSample = """
        gui/501/com.lulamov.BRAWPreview.BRAWD = {
            state = waiting
            program = /OldBuild/Debug/MacBRAWPreview.app/Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD
        }
        """
        let outdated = BRAWDServiceManager.parseLaunchctlPrint(
            waitingSample,
            exitCode: 0,
            expectedBinaryPath: expected,
            expectedBinaryExists: true,
            plistPath: plist
        )
        #expect(
            outdated.state == .outdatedBinary(
                currentPath: "/OldBuild/Debug/MacBRAWPreview.app/Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD",
                expectedPath: expected
            )
        )
        #expect(outdated.state.isHealthy == false)

        let unloaded = BRAWDServiceManager.parseLaunchctlPrint(
            "Could not find service",
            exitCode: 113,
            expectedBinaryPath: expected,
            expectedBinaryExists: true,
            plistPath: plist
        )
        #expect(unloaded.state == .notLoaded)

        let missingBin = BRAWDServiceManager.parseLaunchctlPrint(
            "Could not find service",
            exitCode: 113,
            expectedBinaryPath: expected,
            expectedBinaryExists: false,
            plistPath: plist
        )
        #expect(missingBin.state == .binaryMissing(expectedPath: expected))

        #expect(loaded.state.displayLabel == "Running (PID 41230)")
        #expect(BRAWDServiceState.loaded(pid: nil).displayLabel == "Installed (On Demand)")
        #expect(outdated.state.displayLabel == "Outdated Binary Path")
        #expect(unloaded.state.displayLabel == "Not Installed")
        #expect(missingBin.state.displayLabel == "Binary Missing")
    }

    @Test("Generates XML LaunchAgent plist safely escaping special path characters and rejects invalid inputs")
    func generatesSafeLaunchAgentPlist() throws {
        let trickyPath = "/Users/test/My Apps & Tools/MacBRAWPreview.app/Contents/XPCServices/BRAWD.xpc/Contents/MacOS/BRAWD"
        let xmlData = try BRAWDServiceManager.generateLaunchAgentPlistData(
            label: BRAWDConstants.xpcServiceName,
            executablePath: trickyPath
        )

        let parsed = try #require(
            try PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any]
        )
        #expect(parsed["Label"] as? String == BRAWDConstants.xpcServiceName)
        #expect(parsed["ProgramArguments"] as? [String] == [trickyPath, "--mach-service"])
        #expect(parsed["RunAtLoad"] as? Bool == false)
        let machServices = try #require(parsed["MachServices"] as? [String: Bool])
        #expect(machServices[BRAWDConstants.xpcServiceName] == true)

        #expect(throws: BRAWDServiceManagerError.invalidIdentifier) {
            _ = try BRAWDServiceManager.generateLaunchAgentPlistData(
                label: "../bad/label",
                executablePath: trickyPath
            )
        }
        #expect(throws: BRAWDServiceManagerError.invalidExecutablePath) {
            _ = try BRAWDServiceManager.generateLaunchAgentPlistData(
                label: BRAWDConstants.xpcServiceName,
                executablePath: "relative/path/BRAWD"
            )
        }
    }
}
