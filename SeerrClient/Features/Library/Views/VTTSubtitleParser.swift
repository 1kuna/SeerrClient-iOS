import Foundation

struct VTTCue: Sendable {
    let start: Double
    let end: Double
    let text: String

    static func parse(_ raw: String) -> [VTTCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [VTTCue] = []
        cues.reserveCapacity(blocks.count)
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timing = lines[arrowIdx].components(separatedBy: "-->")
            guard timing.count >= 2,
                  let start = parseTimestamp(timing[0]),
                  let end = parseTimestamp(timing[1].split(separator: " ").first.map(String.init) ?? timing[1]) else {
                continue
            }
            let bodyLines = lines[(arrowIdx + 1)...].map { stripTags($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !bodyLines.isEmpty else { continue }
            cues.append(VTTCue(start: start, end: end, text: bodyLines.joined(separator: "\n")))
        }
        return cues
    }

    static func activeText(in sorted: [VTTCue], at time: Double) -> String {
        guard !sorted.isEmpty else { return "" }
        // Binary search for the first cue whose start > time, then scan backward over overlapping cues
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        var lines: [String] = []
        var idx = lo - 1
        while idx >= 0 && (time - sorted[idx].start) < 20 {
            if time <= sorted[idx].end {
                lines.append(sorted[idx].text)
            }
            idx -= 1
        }
        return lines.reversed().joined(separator: "\n")
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").map(String.init)
        if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
            return h * 3600 + m * 60 + s
        }
        if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
            return m * 60 + s
        }
        return nil
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
