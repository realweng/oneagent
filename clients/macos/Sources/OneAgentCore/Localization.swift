import Foundation

/// Resolves localized strings for native macOS menus, tray items, and system notifications
/// from `en.lproj` and `zh-Hans.lproj` bundles.
public enum OneAgentL10n {
    public static func string(_ key: String, localeIdentifier: String? = nil) -> String {
        if let localeIdentifier {
            let normalized = localeIdentifier.lowercased().hasPrefix("zh") ? "zh-Hans" : "en"
            for bundle in candidateBundles() {
                if let lprojPath = bundle.path(forResource: normalized, ofType: "lproj"),
                   let lprojBundle = Bundle(path: lprojPath)
                {
                    let val = lprojBundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
                    if val != "__MISSING__" {
                        return val
                    }
                }
            }
        }

        for bundle in candidateBundles() {
            let val = bundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
            if val != "__MISSING__" {
                return val
            }
        }
        return key
    }

    private static func candidateBundles() -> [Bundle] {
        var list: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        list.append(Bundle.module)
        #endif
        return list
    }
}
