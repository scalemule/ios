#if canImport(UIKit)
import AVFoundation
import Combine
import ScaleMuleCapture
import XCTest

@MainActor
final class CaptureClipDurationTests: XCTestCase {
    func testFinalizedMovieSurvivesWhenTheOutputTimerHasReset() async throws {
        guard #available(iOS 17, *) else { throw XCTSkip("CaptureController requires iOS 17") }
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "portrait-1", withExtension: "mov", subdirectory: "Fixtures"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        try FileManager.default.copyItem(at: fixture, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await AVURLAsset(url: url).load(.duration)
        let controller = CaptureController()
        let retained = expectation(description: "Finished clip is available in the editor")
        let observation = controller.$clips.dropFirst().sink { clips in
            if clips.first?.url == url { retained.fulfill() }
        }
        let stoppedOutput = AVCaptureMovieFileOutput()
        controller.fileOutput(stoppedOutput, didFinishRecordingTo: url, from: [], error: nil)
        await fulfillment(of: [retained], timeout: 4)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(try XCTUnwrap(controller.clips.first).duration, expected.seconds, accuracy: 0.01)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
#endif
