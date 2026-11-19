import CryptoKit
import Foundation
import Testing
@testable import ScreenGuard

struct HelperIntegrityTests {
    @Test func signedSealedHelperAcceptedAndReplacedMissingOrLinkedHelperRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sg-helper-\(UUID())")
        let app = dir.appendingPathComponent("Fixture.app")
        let helper = app.appendingPathComponent("Contents/Helpers/ScreenGuardDingTalk")
        for folder in ["MacOS", "Helpers", "Resources"] {
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/\(folder)"), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let main = app.appendingPathComponent("Contents/MacOS/Fixture")
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: main.path)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: helper.path)
        let plist: [String: Any] = ["CFBundleIdentifier": "local.skyoo.ScreenGuard.fixture", "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try sign(helper)
        let digest = SHA256.hash(data: try Data(contentsOf: helper)).map { String(format: "%02x", $0) }.joined()
        try PropertyListSerialization.data(fromPropertyList: ["sha256": digest], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Resources/HelperIntegrity.plist"))
        try sign(app)
        let bundle = try #require(Bundle(url: app))
        #expect(DingTalkExecutable.validatedURL(in: bundle)?.path == helper.path)
        let original = try Data(contentsOf: helper)
        try Data("untrusted replacement".utf8).write(to: helper)
        #expect(DingTalkExecutable.validatedURL(in: bundle) == nil)
        try FileManager.default.removeItem(at: helper)
        #expect(DingTalkExecutable.validatedURL(in: bundle) == nil)
        let elsewhere = dir.appendingPathComponent("elsewhere")
        try original.write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: elsewhere)
        #expect(DingTalkExecutable.validatedURL(in: bundle) == nil)
    }

    private func sign(_ url: URL) throws {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-", url.path]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
