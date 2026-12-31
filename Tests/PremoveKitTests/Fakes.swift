import Foundation
@testable import PremoveKit

final class FakeWindowSource: WindowSource, @unchecked Sendable {
    var windows: [LiveWindow]
    init(_ windows: [LiveWindow]) { self.windows = windows }
    func liveWindows() throws -> [LiveWindow] { windows }
}

struct FakeTopology: DisplayTopologyProvider {
    var fingerprint: DisplayFingerprint
    func currentFingerprint() throws -> DisplayFingerprint { fingerprint }
}

final class FakeLauncher: AppLauncher, @unchecked Sendable {
    var running: Set<String>
    private(set) var launched: [String] = []
    private(set) var hidden: [String] = []
    init(running: Set<String>) { self.running = running }
    func runningBundleIDs() -> Set<String> { running }
    func launch(bundleID: String) throws { launched.append(bundleID); running.insert(bundleID) }
    func hide(bundleID: String) throws { hidden.append(bundleID) }
    func unhide(bundleID: String) throws { unhidden.append(bundleID) }
    private(set) var unhidden: [String] = []
}
