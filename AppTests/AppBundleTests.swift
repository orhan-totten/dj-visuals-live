import Foundation
import XCTest

final class AppBundleTests: XCTestCase {
    func testAppBundleDeclaresCaptureUses() throws {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let appURL = products.appendingPathComponent("OnOneVisuals.app")
        let bundle = try XCTUnwrap(Bundle(url: appURL))
        XCTAssertEqual(bundle.bundleIdentifier, "com.onone.visuals")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String, "14.2")
        for key in ["NSAudioCaptureUsageDescription", "NSMicrophoneUsageDescription", "NSCameraUsageDescription"] {
            let description = bundle.object(forInfoDictionaryKey: key) as? String
            XCTAssertEqual(description?.isEmpty, false, "Missing \(key)")
        }
    }
}
