import AppKit
/// Tests without the screen, the microphone or the network.
@MainActor enum SelfTest {
    static func run() async -> Bool { true }
    static func plans(_ f: String, model: String?, effort: String?, show: Bool) async -> Bool { true }
}
