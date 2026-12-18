@testable import TamioTerminal
import Foundation

/// A language's strings for the configuration tests.
///
/// Xcode's build compiles `Localizable.xcstrings` into `<language>.lproj`
/// folders; SwiftPM's own build (`swift test`) copies the catalog verbatim, so
/// `Bundle.module` has no folder to point at there. When the compiled folder
/// is missing, write a temporary `.strings` table from the catalog so the same
/// assertions run under both runners.
enum LocalizationFixture {
    static func bundle(for language: String) -> Bundle? {
        if let path = Bundle.module.path(forResource: language, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url),
              let catalog = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let strings = catalog["strings"] as? [String: Any]
        else { return nil }

        var table = ""
        for key in strings.keys.sorted() {
            guard let entry = strings[key] as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any],
                  let localization = localizations[language] as? [String: Any],
                  let unit = localization["stringUnit"] as? [String: Any],
                  let value = unit["value"] as? String
            else { continue }
            table += "\"\(escape(key))\" = \"\(escape(value))\";\n"
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TamioTerminalTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("\(language).lproj", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try table.write(to: folder.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        return Bundle(path: folder.path)
    }

    /// `.strings` is a quoted string table: backslashes, quotes and newlines
    /// have to be escaped, everything else can stand as it is.
    private static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
