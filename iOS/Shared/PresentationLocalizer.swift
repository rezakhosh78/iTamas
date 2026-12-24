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
                let hasLatinOrDigit = value.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.alphanumerics.contains($0) })
                let hasPersian = value.unicodeScalars.contains(where: { $0.value >= 0x0600 && $0.value <= 0x06FF })
                let isolated = (hasLatinOrDigit && !hasPersian)
                    ? "\u{2066}" + value + "\u{2069}" : value
                result += isolated + parts[index]
            }
            return formatPersianBiDi(result)
        }
        return formatPersianBiDi(text)
    }

    private static let persianCharRegex = try? NSRegularExpression(pattern: #"[\u0600-\u06FF]"#, options: [])
    // Match contiguous multi-word Latin/numeric phrases (e.g. "Apple Shortcuts", "4G / LTE", "SIM 1", "iOS Default", "10%")
    // as ONE single LTR isolate so multi-word English phrases never reverse inside Persian RTL text.
    private static let ltrPhraseRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9][A-Za-z0-9_./:+%&-]*([ \t]+(?:[/&-][ \t]+)?[A-Za-z0-9][A-Za-z0-9_./:+%&-]*)*"#,
        options: []
    )

    /// Anchors Persian paragraphs to RTL base direction (\u{200F}) and isolates
    /// contiguous English/numeric phrases with LRI...PDI (\u{2066}...\u{2069}).
    static func formatPersianBiDi(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let full = NSRange(location: 0, length: (text as NSString).length)
        guard persianCharRegex?.firstMatch(in: text, options: [], range: full) != nil else { return text }
        if text.contains("\u{2066}") || text.contains("\u{2068}") {
            return text.hasPrefix("\u{200F}") ? text : ("\u{200F}" + text)
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let formatted = lines.map { sub -> String in
            let line = String(sub)
            let lineNS = line as NSString
            let lineRange = NSRange(location: 0, length: lineNS.length)
            guard persianCharRegex?.firstMatch(in: line, options: [], range: lineRange) != nil else {
                return line
            }
            let isolated: String
            if let ltrPhraseRegex {
                isolated = ltrPhraseRegex.stringByReplacingMatches(
                    in: line,
                    options: [],
                    range: lineRange,
                    withTemplate: "\u{2066}$0\u{2069}"
                )
            } else {
                isolated = line
            }
            return isolated.hasPrefix("\u{200F}") ? isolated : ("\u{200F}" + isolated)
        }
        return formatted.joined(separator: "\n")
    }

    private static func presentationDirection(_ text: String) -> String {
        formatPersianBiDi(text)
    }
}
