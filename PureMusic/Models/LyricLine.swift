import Foundation

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: TimeInterval
    let text: String
}

enum LRCParser {
    static func advance(in text: String) -> TimeInterval {
        let pattern = #"(?i)\[offset:\s*([+-]?\d+)\s*\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let ms = Double(text[range]), ms.isFinite else { return 0 }
        return ms / 1000
    }

    static func parse(_ rawLRC: String) -> [LyricLine] {
        let advance = advance(in: rawLRC)
        var result: [LyricLine] = []
        let lines = rawLRC.components(separatedBy: .newlines)

        // 支持 [mm:ss.xx] / [mm:ss.xxx] / [mm:ss] 及单行多个时间标签
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let nsLine = trimmed as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: trimmed, range: fullRange)
            guard !matches.isEmpty else { continue }

            let lyricText = regex
                .stringByReplacingMatches(in: trimmed, range: fullRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for match in matches {
                guard match.numberOfRanges >= 3,
                      let minRange = Range(match.range(at: 1), in: trimmed),
                      let secRange = Range(match.range(at: 2), in: trimmed),
                      let minutes = Double(trimmed[minRange]),
                      let seconds = Double(trimmed[secRange])
                else {
                    continue
                }

                var fraction: Double = 0
                if match.numberOfRanges >= 4,
                   match.range(at: 3).location != NSNotFound,
                   let fracRange = Range(match.range(at: 3), in: trimmed) {
                    let fracStr = String(trimmed[fracRange])
                    if let rawFrac = Double(fracStr) {
                        switch fracStr.count {
                        case 1: fraction = rawFrac / 10.0
                        case 2: fraction = rawFrac / 100.0
                        default: fraction = rawFrac / 1000.0
                        }
                    }
                }

                let timestamp = minutes * 60.0 + seconds + fraction - advance
                result.append(LyricLine(time: timestamp, text: lyricText))
            }
        }

        return result.sorted { $0.time < $1.time }
    }
}
