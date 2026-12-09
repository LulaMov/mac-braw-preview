import CoreGraphics
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("PreviewLayout")
struct PreviewLayoutTests {
    private let standardScreen = CGSize(width: 1440, height: 900)

    @Test("16:9 clip (profile.braw 4608x2592) resolves to exact 960x540")
    func standard16x9() {
        let size = PreviewLayout.preferredContentSize(
            videoWidth: 4608,
            videoHeight: 2592,
            screenSize: standardScreen
        )
        #expect(size == CGSize(width: 960, height: 540))
    }

    @Test("4K DCI clip (3018_06011845_C005.braw 4096x2160) resolves to 960x506 matching 1.896:1")
    func dci4K() {
        let size = PreviewLayout.preferredContentSize(
            videoWidth: 4096,
            videoHeight: 2160,
            screenSize: standardScreen
        )
        #expect(size == CGSize(width: 960, height: 506))
        let aspectError = abs((size.width / size.height) - (4096.0 / 2160.0))
        #expect(aspectError < 0.01)
    }

    @Test("Portrait 9:16 clip clamps to ~75% screen height while preserving exact 9:16 aspect ratio")
    func portrait9x16() {
        let size = PreviewLayout.preferredContentSize(
            videoWidth: 1080,
            videoHeight: 1920,
            screenSize: standardScreen
        )
        // 75% of 900 = 675 height; width = 675 * (9/16) = 379.6875 -> 380
        #expect(size.height <= standardScreen.height * 0.75 + 0.5)
        #expect(size == CGSize(width: 380, height: 675))
        let aspectError = abs((size.width / size.height) - (1080.0 / 1920.0))
        #expect(aspectError < 0.01)
    }

    @Test("Clamps height proportionally on smaller screens and respects 640px min width when height fits")
    func screenClampAndMinWidth() {
        // 4:3 clip on 1280x720 screen (maxHeight = 540): 960 / (4/3) = 720 > 540 -> clamped to 720x540
        let clamped4x3 = PreviewLayout.preferredContentSize(
            videoWidth: 1440,
            videoHeight: 1080,
            screenSize: CGSize(width: 1280, height: 720)
        )
        #expect(clamped4x3 == CGSize(width: 720, height: 540))

        // Requested targetWidth below minWidth (500 < 640) is raised to minWidth=640 for 16:9
        let minFloored = PreviewLayout.preferredContentSize(
            videoWidth: 1920,
            videoHeight: 1080,
            screenSize: standardScreen,
            targetWidth: 500,
            minWidth: 640
        )
        #expect(minFloored == CGSize(width: 640, height: 360))
    }

    @Test("Anamorphic pixel aspect ratio (2x) widens display aspect proportionally")
    func anamorphic2x() {
        // 2048x1716 sensor with 2.0x anamorphic desqueeze -> effective 4096x1716 (~2.387:1)
        let size = PreviewLayout.preferredContentSize(
            videoWidth: 2048,
            videoHeight: 1716,
            pixelAspectRatio: 2.0,
            screenSize: standardScreen
        )
        #expect(size == CGSize(width: 960, height: 402))
    }

    @Test("Invalid, zero, negative, or non-finite dimensions fall back cleanly to 16:9")
    func invalidAspectFallback() {
        let zero = PreviewLayout.preferredContentSize(videoWidth: 0, videoHeight: 0, screenSize: standardScreen)
        let neg = PreviewLayout.preferredContentSize(videoWidth: -1920, videoHeight: 1080, screenSize: standardScreen)
        let nan = PreviewLayout.preferredContentSize(videoWidth: .nan, videoHeight: 1080, screenSize: standardScreen)
        let badPAR = PreviewLayout.preferredContentSize(videoWidth: 1920, videoHeight: 1080, pixelAspectRatio: 0, screenSize: standardScreen)

        #expect(zero == CGSize(width: 960, height: 540))
        #expect(neg == CGSize(width: 960, height: 540))
        #expect(nan == CGSize(width: 960, height: 540))
        #expect(badPAR == CGSize(width: 960, height: 540))
    }

    @Test("effectiveTrackSize handles identity and 90-degree rotated video tracks")
    func rotatedTrackNaturalSize() {
        let normal = PreviewLayout.effectiveTrackSize(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: .identity
        )
        #expect(normal == CGSize(width: 1920, height: 1080))

        let rotated90 = PreviewLayout.effectiveTrackSize(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        #expect(abs(rotated90.width - 1080) < 0.5)
        #expect(abs(rotated90.height - 1920) < 0.5)
    }
}
