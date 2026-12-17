import Foundation

/// Turns Do Not Disturb on and off through two Shortcuts ("LightPod Focus On" and "LightPod Focus Off", each a single
/// "Set Focus" action). macOS has no public API that sets a Focus, and Shortcuts is the supported route. LightPod ships
/// both as signed .shortcut files the user adds with one click (Shortcuts asks first). A failed Focus never blocks
/// a recording.
public enum Focus {
    public static let onShortcut = "LightPod Focus On"
    public static let offShortcut = "LightPod Focus Off"

    /// Returns false when the shortcut is missing or fails.
    @discardableResult
    public static func run(_ shortcut: String) async -> Bool {
        await shortcuts(["run", shortcut]) != nil
    }

    /// The names of every shortcut on this Mac, or nil when Shortcuts could not be asked.
    public static func installedShortcuts() async -> [String]? {
        await shortcuts(["list"]).map { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    private static func shortcuts(_ arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                process.arguments = arguments
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return continuation.resume(returning: nil) }
                // A Shortcuts that hangs (a permission prompt, a stuck helper) must not hold LightPod.
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
                // Read before waiting, so a long list cannot fill the pipe and stall the process.
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}

/// What the status line says about Do Not Disturb, in plain words.
public enum FocusStatus: Equatable, Sendable {
    case checking
    case notSetUp
    case setUp
    case on
    /// Set up, but the shortcut failed this time; recording went ahead anyway.
    case off

    public static func from(installed names: [String]?) -> FocusStatus {
        guard let names else { return .notSetUp }
        return Set(names).isSuperset(of: [Focus.onShortcut, Focus.offShortcut]) ? .setUp : .notSetUp
    }

    public func afterTurningOn(succeeded: Bool) -> FocusStatus {
        succeeded ? .on : self == .notSetUp ? .notSetUp : .off
    }

    public var label: String {
        switch self {
        case .checking: "Do Not Disturb: checking"
        case .notSetUp: "Do Not Disturb: not set up"
        case .setUp: "Do Not Disturb: set up"
        case .on: "Do Not Disturb: on"
        case .off: "Do Not Disturb: off"
        }
    }

    public var isHealthy: Bool { self == .setUp || self == .on }
}
