import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("ExtensionDiscovery")
struct ExtensionDiscoveryTests {
    @Test("Parses enabled, disabled, registered, superseded, and missing pluginkit output")
    func parsesPluginKitStates() {
        let id = "com.lulamov.BRAWPreview.PreviewExtension"

        let enabledOutput = """
        +    com.lulamov.BRAWPreview.PreviewExtension(1.0)\t11111111-2222-3333-4444-555555555555\t2026-12-06 13:00:00 +0000\t/Users/dev/MacBRAWPreview.app/Contents/PlugIns/BRAWPreviewExtension.appex
        """
        let enabled = ExtensionDiscovery.parsePluginKitOutput(enabledOutput, bundleIdentifier: id)
        #expect(enabled.state == .enabled)
        #expect(enabled.version == "1.0")
        #expect(enabled.path == "/Users/dev/MacBRAWPreview.app/Contents/PlugIns/BRAWPreviewExtension.appex")

        let disabledOutput = """
        -    com.lulamov.BRAWPreview.PreviewExtension(1.0)\t11111111-2222-3333-4444-555555555555\t2026-12-06 13:00:00 +0000\t/tmp/BRAWPreviewExtension.appex
        """
        #expect(ExtensionDiscovery.parsePluginKitOutput(disabledOutput, bundleIdentifier: id).state == .disabled)

        let registeredOutput = """
             com.lulamov.BRAWPreview.PreviewExtension(1.2)\t11111111-2222-3333-4444-555555555555\t2026-12-06 13:00:00 +0000\t/tmp/BRAWPreviewExtension.appex
        """
        let registered = ExtensionDiscovery.parsePluginKitOutput(registeredOutput, bundleIdentifier: id)
        #expect(registered.state == .registered)
        #expect(registered.version == "1.2")

        let missingOutput = "  (no matches)\n"
        #expect(ExtensionDiscovery.parsePluginKitOutput(missingOutput, bundleIdentifier: id).state == .notRegistered)

        #expect(ExtensionRegistrationState.enabled.displayLabel == "Enabled")
        #expect(ExtensionRegistrationState.registered.displayLabel == "Registered")
        #expect(ExtensionRegistrationState.disabled.displayLabel == "Disabled")
        #expect(ExtensionRegistrationState.superseded.displayLabel == "Superseded")
        #expect(ExtensionRegistrationState.notRegistered.displayLabel == "Not Registered")
    }

    @Test("Validates bundle identifiers strictly before passing to pluginkit")
    func validatesBundleIdentifiers() {
        #expect(ExtensionDiscovery.isValidBundleIdentifier("com.lulamov.BRAWPreview.PreviewExtension"))
        #expect(!ExtensionDiscovery.isValidBundleIdentifier(""))
        #expect(!ExtensionDiscovery.isValidBundleIdentifier("com.bad;rm -rf /"))
        #expect(!ExtensionDiscovery.isValidBundleIdentifier("-flag"))
    }
}
