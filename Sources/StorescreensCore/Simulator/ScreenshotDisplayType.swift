import Foundation
import CoreGraphics

/// Maps our device class + screen dimensions to App Store Connect's
/// `screenshotDisplayType` enum strings. ASC uses these to slot each
/// screenshot into the correct device bucket on the product page.
///
/// App Store Connect sorts screenshots into size classes ("6.9-inch
/// display", "6.3-inch display", ...) and keeps one screenshot set per class
/// and localization. When Apple introduced larger phones it did not add new
/// enum values; it kept the old names and re-pointed each one at the current
/// size class. The number in a value's name is therefore historical, not the
/// class it holds today:
///
///     APP_IPHONE_67  6.9"        APP_IPHONE_55  5.5"
///     APP_IPHONE_65  6.5"        APP_IPHONE_47  4.7"
///     APP_IPHONE_61  6.3"        APP_IPHONE_40  4"
///     APP_IPHONE_58  6.1"        APP_IPHONE_35  3.5"
///
///     APP_IPAD_PRO_3GEN_129  13"      APP_IPAD_105  10.5"
///     APP_IPAD_PRO_129       12.9"    APP_IPAD_97   9.7"
///     APP_IPAD_PRO_3GEN_11   11"
///
///     APP_IPHONE_DUO         both iPhone Duo displays, in one set
///
/// The values come from Apple's App Store Connect OpenAPI spec (4.6.1, the
/// same list as 4.4.1), plus APP_IPHONE_DUO; the pixel sizes accepted in each
/// class come from the screenshot specifications page. Uploading under a
/// value App Store Connect does not accept (for example a made-up
/// "APP_IPHONE_69" or "APP_IPHONE_63") fails with a 409
/// ENTITY_ERROR.ATTRIBUTE.TYPE, so every table below may only return values
/// listed in `validValues`.
///
/// References:
///   https://developer.apple.com/documentation/appstoreconnectapi/screenshotdisplaytype
///   https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
package enum ScreenshotDisplayType {

    /// Every `screenshotDisplayType` value the App Store Connect API accepts:
    /// the `ScreenshotDisplayType` schema of Apple's OpenAPI spec 4.6.1, in
    /// order, then APP_IPHONE_DUO.
    ///
    /// APP_IPHONE_DUO is in no published spec. Apple documents iPhone Duo
    /// uploads only through the App Asset Library (display class IPHONE_DUO,
    /// placement group IPHONE_DUO_PROFILE, OpenAPI 4.5.1), which deprecates
    /// screenshot sets. The screenshot-set endpoint accepts APP_IPHONE_DUO
    /// all the same (HTTP 201 in ASC CLI's tests since October 6, 2026), and
    /// it is the value ASC CLI uploads Duo screenshots under
    /// (`asc screenshots upload --device-type IPHONE_DUO`). Update the rest
    /// only from a newer copy of the spec.
    package static let validValues: [String] = [
        "APP_IPHONE_67",
        "APP_IPHONE_61",
        "APP_IPHONE_65",
        "APP_IPHONE_58",
        "APP_IPHONE_55",
        "APP_IPHONE_47",
        "APP_IPHONE_40",
        "APP_IPHONE_35",
        "APP_IPAD_PRO_3GEN_129",
        "APP_IPAD_PRO_3GEN_11",
        "APP_IPAD_PRO_129",
        "APP_IPAD_105",
        "APP_IPAD_97",
        "APP_DESKTOP",
        "APP_WATCH_ULTRA",
        "APP_WATCH_SERIES_10",
        "APP_WATCH_SERIES_7",
        "APP_WATCH_SERIES_4",
        "APP_WATCH_SERIES_3",
        "APP_APPLE_TV",
        "APP_APPLE_VISION_PRO",
        "IMESSAGE_APP_IPHONE_67",
        "IMESSAGE_APP_IPHONE_61",
        "IMESSAGE_APP_IPHONE_65",
        "IMESSAGE_APP_IPHONE_58",
        "IMESSAGE_APP_IPHONE_55",
        "IMESSAGE_APP_IPHONE_47",
        "IMESSAGE_APP_IPHONE_40",
        "IMESSAGE_APP_IPAD_PRO_3GEN_129",
        "IMESSAGE_APP_IPAD_PRO_3GEN_11",
        "IMESSAGE_APP_IPAD_PRO_129",
        "IMESSAGE_APP_IPAD_105",
        "IMESSAGE_APP_IPAD_97",
        "APP_IPHONE_DUO",
    ]

    /// Resolves a displayType for a screenshot whose native dimensions are
    /// `(width, height)` and whose product family is 1=iPhone, 2=iPad, 6=Mac.
    /// Returns nil when we don't recognize the dimensions (e.g. Apple Watch).
    package static func resolve(
        productFamily: Int,
        width: Int,
        height: Int
    ) -> String? {
        // Both orientations of a size belong to the same class, so look up
        // the portrait form.
        let key = PortraitSize(min(width, height), max(width, height))
        switch productFamily {
        case 1:   // iPhone
            return iPhoneSlots[key]
        case 2:   // iPad
            return iPadSlots[key]
        case 6:   // Mac
            return macDisplayType
        default:
            return nil
        }
    }

    /// Every value `resolve` can return, for checking the tables against
    /// `validValues`.
    package static var resolvableValues: Set<String> {
        Set([macDisplayType]).union(iPhoneSlots.values).union(iPadSlots.values)
    }

    /// Opposite direction: given a known displayType, does this screenshot's
    /// pixel dimensions match (portrait OR landscape)?
    package static func dimensionsMatch(
        displayType: String,
        pixelWidth: Int,
        pixelHeight: Int,
        productFamily: Int
    ) -> Bool {
        resolve(productFamily: productFamily, width: pixelWidth, height: pixelHeight) == displayType
    }

    // MARK: - Tables

    /// Portrait pixel size (width <= height), the key of both tables.
    private struct PortraitSize: Hashable {
        let width: Int
        let height: Int
        init(_ width: Int, _ height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// Mac screenshots take any of Apple's 16:10 sizes, all in one class.
    private static let macDisplayType = "APP_DESKTOP"

    /// iPhone rows, keyed by portrait pixel size. The comment on each row
    /// names the devices whose screenshots come out at that size.
    ///
    /// The iPhone Duo has a class of its own. Both of its displays go in it,
    /// in one set of at most 10 per localization; App Store Connect does not
    /// scale other sizes into it, it never stands in for the required
    /// iPhone set, and Apple requires it from April 2027 for apps built with
    /// the iOS 27.1 SDK or later.
    ///
    /// Not listed on purpose: 828x1792 (iPhone 11, iPhone XR). Apple lists
    /// those phones under 6.5" but accepts no screenshot at their native
    /// size, so it resolves to nil.
    private static let iPhoneSlots: [PortraitSize: String] = [
        // 6.9"
        PortraitSize(1320, 2868): "APP_IPHONE_67",   // iPhone 18 Pro Max, 17 Pro Max, 16 Pro Max
        PortraitSize(1290, 2796): "APP_IPHONE_67",   // iPhone 16 Plus, 15 Plus, 15 Pro Max, 14 Pro Max
        PortraitSize(1260, 2736): "APP_IPHONE_67",   // iPhone Air
        // 6.5"
        PortraitSize(1284, 2778): "APP_IPHONE_65",   // iPhone 14 Plus, 13 Pro Max, 12 Pro Max
        PortraitSize(1242, 2688): "APP_IPHONE_65",   // iPhone 11 Pro Max, Xs Max
        // 6.3"
        PortraitSize(1206, 2622): "APP_IPHONE_61",   // iPhone 18 Pro, 17 Pro, 17, 16 Pro
        PortraitSize(1179, 2556): "APP_IPHONE_61",   // iPhone 16, 15 Pro, 15, 14 Pro
        // 6.1"
        PortraitSize(1170, 2532): "APP_IPHONE_58",   // iPhone 17e, 16e, 14, 13 Pro, 13, 12 Pro, 12
        PortraitSize(1125, 2436): "APP_IPHONE_58",   // iPhone 11 Pro, Xs, X
        PortraitSize(1080, 2340): "APP_IPHONE_58",   // iPhone 13 mini, 12 mini
        // 5.5"
        PortraitSize(1242, 2208): "APP_IPHONE_55",   // iPhone 8 Plus, 7 Plus, 6s Plus, 6 Plus
        // 4.7"
        PortraitSize(750, 1334):  "APP_IPHONE_47",   // iPhone SE 2nd/3rd gen, 8, 7, 6s, 6
        // 4"
        PortraitSize(640, 1136):  "APP_IPHONE_40",   // iPhone SE 1st gen, 5s, 5c, 5
        PortraitSize(640, 1096):  "APP_IPHONE_40",   // same phones, status bar cropped off
        // 3.5"
        PortraitSize(640, 960):   "APP_IPHONE_35",   // iPhone 4s, 4
        PortraitSize(640, 920):   "APP_IPHONE_35",   // same phones, status bar cropped off
        // iPhone Duo (foldable)
        PortraitSize(1398, 2034): "APP_IPHONE_DUO",  // iPhone Duo outer display (closed)
        PortraitSize(2007, 2853): "APP_IPHONE_DUO",  // iPhone Duo inner display (open)
    ]

    /// iPad rows, keyed by portrait pixel size.
    ///
    /// Not listed on purpose: 1620x2160 (iPad 7th-9th gen, 10.2"). Apple
    /// lists those iPads under 10.5" but accepts no screenshot at their
    /// native size, so it resolves to nil.
    private static let iPadSlots: [PortraitSize: String] = [
        // 13"
        PortraitSize(2064, 2752): "APP_IPAD_PRO_3GEN_129",  // iPad Pro 13" (M5, M4)
        // 2048x2732 (iPad Pro 12.9" 1st-6th gen, iPad Air 13" M2-M4) is
        // accepted by both the 13" class and the separate 12.9" class,
        // whose only size it is. It stays on APP_IPAD_PRO_129 because apps
        // already have live APP_IPAD_PRO_129 sets filled from it; moving it
        // to APP_IPAD_PRO_3GEN_129 would start a second set next to those
        // and is a separate change.
        PortraitSize(2048, 2732): "APP_IPAD_PRO_129",
        // 11"
        PortraitSize(1668, 2420): "APP_IPAD_PRO_3GEN_11",   // iPad Pro 11" (M5, M4)
        PortraitSize(1668, 2388): "APP_IPAD_PRO_3GEN_11",   // iPad Pro 11" 1st-4th gen
        PortraitSize(1640, 2360): "APP_IPAD_PRO_3GEN_11",   // iPad Air 11" (M4, M3, M2), iPad Air 4th/5th gen, iPad (A16), iPad 10th gen
        PortraitSize(1488, 2266): "APP_IPAD_PRO_3GEN_11",   // iPad mini (A17 Pro), iPad mini 6th gen
        // 10.5"
        PortraitSize(1668, 2224): "APP_IPAD_105",           // iPad Pro 10.5", iPad Air 3rd gen
        // 9.7"
        PortraitSize(1536, 2048): "APP_IPAD_97",            // iPad Pro 9.7", iPad Air 2, iPad Air, iPad 3rd-6th gen, iPad mini 2-5
        PortraitSize(1536, 2008): "APP_IPAD_97",            // same iPads, status bar cropped off
        PortraitSize(768, 1024):  "APP_IPAD_97",            // iPad 2, iPad mini 1st gen
        PortraitSize(768, 1004):  "APP_IPAD_97",            // same iPads, status bar cropped off
    ]
}
