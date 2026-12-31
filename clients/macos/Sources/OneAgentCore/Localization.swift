import Foundation

/// Resolves localized strings for native macOS UI, menus, tray items, notifications,
/// and structured Go daemon `error_code` messages from `en.lproj` and `zh-Hans.lproj`.
public enum OneAgentL10n {
    public static func resolvedLocaleIdentifier(override: String? = nil) -> String {
        if let override, !override.isEmpty, override != "system" {
            return override.lowercased().hasPrefix("zh") ? "zh-Hans" : "en"
        }
        let preferred = Locale.preferredLanguages.first ?? "en"
        return preferred.lowercased().hasPrefix("zh") ? "zh-Hans" : "en"
    }

    public static func string(_ key: String, localeIdentifier: String? = nil) -> String {
        let normalized = resolvedLocaleIdentifier(override: localeIdentifier)
        if let hit = lookup(key: key, lproj: normalized, in: Bundle.main) {
            return hit
        }
        if let mod = moduleBundleIfPresent(), let hit = lookup(key: key, lproj: normalized, in: mod) {
            return hit
        }
        let mainFallback = Bundle.main.localizedString(forKey: key, value: "__MISSING__", table: nil)
        if mainFallback != "__MISSING__" {
            return mainFallback
        }
        if let mod = moduleBundleIfPresent() {
            let modFallback = mod.localizedString(forKey: key, value: "__MISSING__", table: nil)
            if modFallback != "__MISSING__" {
                return modFallback
            }
        }
        return key
    }

    private static func lookup(key: String, lproj: String, in bundle: Bundle) -> String? {
        guard let lprojPath = bundle.path(forResource: lproj, ofType: "lproj"),
              let lprojBundle = Bundle(path: lprojPath)
        else {
            return nil
        }
        let val = lprojBundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
        return val == "__MISSING__" ? nil : val
    }

    public static func format(_ key: String, localeIdentifier: String? = nil, _ args: CVarArg...) -> String {
        let template = string(key, localeIdentifier: localeIdentifier)
        return String(format: template, arguments: args)
    }

    public static func formatDaemonError(
        errorCode: String?,
        fallbackMessage: String,
        localeIdentifier: String? = nil
    ) -> String {
        if let errorCode, !errorCode.isEmpty {
            let key = "error.\(errorCode)"
            let localized = string(key, localeIdentifier: localeIdentifier)
            if localized != key {
                return localized
            }
        }
        return format("error.unknown", localeIdentifier: localeIdentifier, fallbackMessage)
    }

    public static func trayTemplateImageURL() -> URL? {
        for bundle in [Bundle.main, moduleBundleIfPresent()].compactMap({ $0 }) {
            if let url = bundle.url(forResource: "tray-template-32", withExtension: "png") {
                return url
            }
            if let url = bundle.url(forResource: "tray-template-16", withExtension: "png") {
                return url
            }
        }
        return nil
    }

    private static func moduleBundleIfPresent() -> Bundle? {
        let bundleName = "OneAgent_OneAgentCore"
        let candidates: [URL?] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle(for: BundleFinder.self).resourceURL,
            Bundle(for: BundleFinder.self).bundleURL,
        ]
        for base in candidates.compactMap({ $0 }) {
            let path = base.appendingPathComponent("\(bundleName).bundle")
            if let b = Bundle(url: path) {
                return b
            }
        }
        return nil
    }
}

private final class BundleFinder {}
