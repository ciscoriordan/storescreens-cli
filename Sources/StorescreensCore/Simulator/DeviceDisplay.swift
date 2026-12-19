import Foundation

/// Which built-in display of a device with two of them (the iPhone Duo) a
/// capture uses, set per device with `display:` in the config.
///
/// The iPhone Duo folds like a book. Closed, the app runs on the outer
/// display (1398x2034); open, it runs on the inner display (2007x2853, or
/// 2853x2007 when the app is wider than tall). The simulator always boots
/// closed. A UI test opens or closes it with `XCUIDevice.hinge`, which Xcode
/// 27.3 added and which only an iOS 27.3 or later simulator runtime carries
/// out; earlier runtimes ignore it.
package enum DeviceDisplay: String, Codable, Sendable, CaseIterable {
    /// The display the device boots on: screenID 1 in its capabilities.
    case outer
    /// The other built-in display, used while the device is open.
    case inner

    /// The hinge angle, in radians, that puts the app on this display:
    /// closed for the outer display, flat open for the inner one.
    package var hingeAngle: Double {
        switch self {
        case .outer: return 0
        case .inner: return Double.pi
        }
    }

    /// The display among `displays`, the device's built-in displays in
    /// capabilities order with the boot display first.
    package func builtInDisplay(in displays: [BuiltInDisplay]) -> BuiltInDisplay? {
        guard displays.count > 1 else { return nil }
        switch self {
        case .outer: return displays.first
        case .inner: return displays.dropFirst().first
        }
    }

    /// Reads `outer` or `inner`, and names both when the config has
    /// anything else.
    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let display = DeviceDisplay(rawValue: value.lowercased()) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "display must be outer or inner, not '\(value)'"
            )
        }
        self = display
    }

    /// The first simulator runtime whose test daemon carries out
    /// `XCUIDevice.hinge`. The iOS 27.1 and 27.2 runtimes accept the call
    /// and do nothing.
    package static let minimumHingeRuntime = (major: 27, minor: 3)
}

/// One of a device's built-in displays, from the `capabilities.displays`
/// entries of its CoreSimulator device type whose `displayType` is
/// `integrated`. External displays (TV out, CarPlay, the resizable scene) are
/// not built in.
package struct BuiltInDisplay: Codable, Hashable, Sendable {
    /// The `screenID` that `simctl io --display=` accepts.
    package let screenID: Int
    package let width: Int
    package let height: Int

    package init(screenID: Int, width: Int, height: Int) {
        self.screenID = screenID
        self.width = width
        self.height = height
    }

    /// True when an image of `pixelWidth` x `pixelHeight` shows this whole
    /// display, in either orientation.
    package func matches(pixelWidth: Int, pixelHeight: Int) -> Bool {
        (pixelWidth == width && pixelHeight == height) || (pixelWidth == height && pixelHeight == width)
    }
}
