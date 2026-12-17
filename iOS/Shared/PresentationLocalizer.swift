import Foundation

/// Presentation-only translations. Keep user content and protocol values out of this API.
enum PresentationLocalizer {
    static var selectedLanguage: String {
        let suite = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String
        let shared = suite.flatMap { UserDefaults(suiteName: $0) }
        return (shared?.string(forKey: "airsim.language") ?? UserDefaults.standard.string(forKey: "airsim.language")) == "fa" ? "fa" : "en"
    }
    static func t(_ text: String) -> String { translate(text, language: selectedLanguage) }

    private static let catalog: [String: String] = {
        guard let url = Bundle.main.url(forResource: "localization-fa", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return values
    }()
    private static let templates: [(NSRegularExpression, [String])] = catalog.sorted { left, right in
        let a = left.key.replacingOccurrences(of: "{ARG}", with: "").count
        let b = right.key.replacingOccurrences(of: "{ARG}", with: "").count
        return a == b ? left.key < right.key : a > b
    }.compactMap { key, value in
        guard key.contains("{ARG}") else { return nil }
        let source = key.components(separatedBy: "{ARG}")
        let target = value.components(separatedBy: "{ARG}")
        guard source.count == target.count else { return nil }
        let pattern = "^" + source.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.*?)") + "$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        return (regex, target)
    }
    static func translate(_ text: String, language: String) -> String {
        guard language == "fa" else { return text }
        if let exact = catalog[text] { return presentationDirection(exact) }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for (regex, parts) in templates {
            guard let match = regex.firstMatch(in: text, range: range) else { continue }
            var result = parts[0]
            for index in 1..<parts.count {
                guard let captured = Range(match.range(at: index), in: text) else { continue }
                let value = String(text[captured])
                let isolated = value.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.alphanumerics.contains($0) })
                    ? "\u{2068}" + value + "\u{2069}" : value
                result += isolated + parts[index]
            }
            return presentationDirection(result)
        }
        return presentationDirection(text)
    }

    // Isolate Latin technical terms and numbers inside Persian labels. This is
    // display-only; telephone numbers, SMS contents and protocol bytes are unchanged.
    private static func presentationDirection(_ text: String) -> String {
        guard text.range(of: "[\\x{0600}-\\x{06FF}]", options: .regularExpression) != nil,
              !text.contains("\u{2068}") else { return text }
        return text.replacingOccurrences(of: "[A-Za-z0-9][A-Za-z0-9_./:+%-]*",
            with: "\u{2068}$0\u{2069}", options: .regularExpression)
    }
}
