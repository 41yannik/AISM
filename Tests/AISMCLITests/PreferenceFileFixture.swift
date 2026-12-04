import Foundation

/// The CLI tests isolate preferences with `--preferences-file` in their temp
/// directory. A named CFPreferences suite would not be isolated: cfprefsd
/// ignores `HOME`, so every suite becomes a file in `~/Library/Preferences`
/// that `removePersistentDomain` empties but never removes.
enum PreferenceFileFixture {
    /// The file's dictionary, or empty when it does not exist yet.
    static func values(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        else { return [:] }
        return plist
    }

    static func bool(_ key: String, at url: URL) -> Bool {
        (values(at: url)[key] as? NSNumber)?.boolValue ?? false
    }

    static func write(_ values: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: values, format: .binary, options: 0)
        try data.write(to: url)
    }
}
