import Foundation

struct LyricFrame: Equatable {
    let active: Int
    let target: Int

    static func duration(_ lines: [LyricLine], _ i: Int) -> Double {
        guard i > 0, lines.indices.contains(i) else { return 0 }
        return min(0.20, max(0, (lines[i].time - lines[i - 1].time) * 0.45))
    }

    static func read(_ lines: [LyricLine], at time: Double, playing: Bool) -> Self {
        guard !lines.isEmpty, time.isFinite else { return Self(active: 0, target: 0) }
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        let current = max(0, low - 1)
        guard playing, low > 0, low < lines.count else {
            return Self(active: current, target: current)
        }
        // Allow one display interval and scheduling slack, capped for rapid phrases.
        let gap = lines[low].time - lines[current].time
        let lead = min(gap * 0.75, duration(lines, low) + 0.055)
        return Self(active: current, target: time >= lines[low].time - lead ? low : current)
    }
}
