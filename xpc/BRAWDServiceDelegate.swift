import Foundation
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

final class BRAWDServiceDelegate: NSObject, NSXPCListenerDelegate {
    let serviceCore: BRAWDServiceCore

    override init() {
        let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
        let bridge = DecoderBridge(realBackend: RealBRAWDecoder())
        self.serviceCore = BRAWDServiceCore(
            decoderBridge: bridge,
            settingsDefaults: defaults,
            postDistributedNotifications: true
        )
        super.init()
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: BRAWDProtocol.self)
        newConnection.exportedObject = serviceCore
        newConnection.resume()
        return true
    }
}
