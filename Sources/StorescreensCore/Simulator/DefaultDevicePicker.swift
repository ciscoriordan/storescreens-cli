import Foundation

/// Chooses the simulator `storescreens init` writes into a new config.
package enum DefaultDevicePicker {

    /// App Store Connect's display type for the 6.9" iPhone class (iPhone
    /// 16/17/18 Pro Max and the other sizes App Store Connect groups with
    /// them). An iPhone app needs screenshots in this class or, when there
    /// are none, in the 6.5" class (`APP_IPHONE_65`), and App Store Connect
    /// scales the larger set down for the smaller classes. The 6.9" class is
    /// preferred; the 6.5" class is the accepted alternative.
    private static let largestIPhoneDisplayType = "APP_IPHONE_67"

    /// App Store Connect's display type for both iPhone Duo displays. It is
    /// a class of its own that nothing is scaled into, so it never stands in
    /// for the 6.9" or 6.5" set every iPhone app needs.
    package static let duoDisplayType = "APP_IPHONE_DUO"

    /// The one iPhone a new config captures on.
    ///
    /// Only sizes App Store Connect takes screenshots for are considered
    /// (`ScreenshotDisplayType` resolves them), preferring the 6.9" class,
    /// and never the iPhone Duo: its class does not replace the required
    /// iPhone set, and its 1398 px wide outer display would otherwise beat
    /// the 6.5" and 6.3" classes below. `duo(from:sizes:)` picks it as an
    /// extra device. Among the rest, the widest screen wins,
    /// so a machine without a 6.9" iPhone gets a 6.5" class device when it
    /// has one; among simulators with the same screen, the newest model ("iPhone 18
    /// Pro Max" over "iPhone 17 Pro Max"), since the older model may not
    /// exist on the next Xcode's runtimes. When no iPhone size resolves (a
    /// machine with only sizes storescreens does not know yet), falls back to
    /// the widest iPhone other than the Duo, and to the Duo only when it is
    /// the sole iPhone. Pure, so the choice is testable without a simulator.
    ///
    /// - Parameter sizes: App Store size of each device, keyed by UDID.
    package static func iPhone(
        from devices: [SimulatorDevice],
        sizes: [String: AppStoreScreenSize]
    ) -> SimulatorDevice? {
        let iPhones: [(device: SimulatorDevice, size: AppStoreScreenSize)] = devices.compactMap { device in
            guard let size = sizes[device.udid], size.isIPhone else { return nil }
            return (device, size)
        }
        let listed = iPhones.filter {
            $0.size.screenshotDisplayType != nil && $0.size.screenshotDisplayType != duoDisplayType
        }
        let largestClass = listed.filter { $0.size.screenshotDisplayType == largestIPhoneDisplayType }
        let notDuo = iPhones.filter { $0.size.screenshotDisplayType != duoDisplayType }
        let pool = !largestClass.isEmpty ? largestClass : (!listed.isEmpty ? listed : (!notDuo.isEmpty ? notDuo : iPhones))

        return pool.sorted { a, b in
            let aWidth = min(a.size.width, a.size.height), bWidth = min(b.size.width, b.size.height)
            if aWidth != bWidth { return aWidth > bWidth }
            let aHeight = max(a.size.width, a.size.height), bHeight = max(b.size.width, b.size.height)
            if aHeight != bHeight { return aHeight > bHeight }
            let aGeneration = modelGeneration(a.device.name) ?? -1
            let bGeneration = modelGeneration(b.device.name) ?? -1
            if aGeneration != bGeneration { return aGeneration > bGeneration }
            return a.device.name < b.device.name
        }.first?.device
    }

    /// The iPhone Duo simulator a new config adds next to `iPhone(from:sizes:)`,
    /// or nil when none is installed. App Store Connect requires iPhone Duo
    /// screenshots from April 2027 for apps built with the iOS 27.1 SDK or
    /// later. When several match (one per runtime has the same name, but a
    /// user may also have created more), the one on the newest runtime wins,
    /// since only iOS 27.3 and later runtimes can open it for its inner
    /// display; then the name decides, so the choice is stable.
    package static func duo(
        from devices: [SimulatorDevice],
        sizes: [String: AppStoreScreenSize]
    ) -> SimulatorDevice? {
        devices
            .filter { sizes[$0.udid].map { $0.isIPhone && $0.screenshotDisplayType == duoDisplayType } ?? false }
            .sorted { a, b in
                let aVersion = a.runtimeVersion ?? (0, 0), bVersion = b.runtimeVersion ?? (0, 0)
                if aVersion != bVersion { return aVersion > bVersion }
                if (a.name == "iPhone Duo") != (b.name == "iPhone Duo") { return a.name == "iPhone Duo" }
                return a.name < b.name
            }
            .first
    }

    /// True when `device`'s runtime can open an iPhone Duo for its inner
    /// display from a UI test (iOS 27.3 or later). False when the runtime is
    /// older or unknown.
    package static func canOpenForInnerDisplay(_ device: SimulatorDevice) -> Bool {
        guard let version = device.runtimeVersion else { return false }
        let minimum = DeviceDisplay.minimumHingeRuntime
        return (version.major, version.minor) >= (minimum.major, minimum.minor)
    }

    /// The model number in an iPhone simulator's name: 18 for "iPhone 18 Pro
    /// Max", 16 for "iPhone 16e". Nil for names without one ("iPhone Air",
    /// "iPhone SE (3rd generation)").
    package static func modelGeneration(_ name: String) -> Int? {
        guard name.hasPrefix("iPhone ") else { return nil }
        let digits = name.dropFirst("iPhone ".count).prefix { $0.isASCII && $0.isNumber }
        return Int(digits)
    }
}
