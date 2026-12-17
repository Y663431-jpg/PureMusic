import XCTest
import AVFoundation
import UIKit
@testable import PureMusic

final class LyricTests: XCTestCase {
    func testEarlyScrollWithoutEarlyHighlight() {
        let times = [0.0, 1.0, 1.18, 1.18, 3.0, 121.0]
        let lines = times.map { LyricLine(time: $0, text: "测试") }
        for i in 0...12200 {
            let t = Double(i) / 100
            let f = LyricFrame.read(lines, at: t, playing: true)
            XCTAssertEqual(f.active, times.lastIndex(where: { $0 <= t })!)
            XCTAssertTrue((f.active...min(lines.count-1, f.active+1)).contains(f.target))
        }
        XCTAssertEqual(LyricFrame.read(lines, at: 0.78, playing: true), LyricFrame(active: 0, target: 1))
        XCTAssertEqual(LyricFrame.read(lines, at: 0.78, playing: false).target, 0)
        XCTAssertLessThan(LyricFrame.duration(lines, 2), 0.10)
        XCTAssertEqual(LyricFrame.read([], at: 1, playing: true).active, 0)
    }

    @MainActor func testRenderedWordsAndPlainLine() throws {
        let result = try XCTUnwrap(VocalParser.parse("[1000,1000](1000,500,0)你(1500,500,0)好", relative: false))
        let line = try XCTUnwrap(result.syncedLines.first)
        let cues = try XCTUnwrap(result.timings[line.id])
        XCTAssertEqual(cues.count, 2)
        func brightness(_ time: Double, _ words: [VocalCue]) -> Int {
            let canvas = VocalCanvas()
            canvas.frame = CGRect(x: 0, y: 0, width: 160, height: 72)
            canvas.configure(VocalText(line: line, size: 28, cues: words, end: 2, position: time, stepped: false))
            let image = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in
                canvas.draw(canvas.bounds)
            }
            let bytes = image.cgImage!.dataProvider!.data! as Data
            return bytes.reduce(0) { $0 + Int($1) }
        }
        let first = brightness(1, cues), middle = brightness(1.5, cues), last = brightness(2, cues)
        XCTAssertGreaterThan(first, 0)
        XCTAssertLessThan(first, middle)
        XCTAssertLessThan(middle, last)
        XCTAssertEqual(brightness(1, []), brightness(1.9, []))
    }

    @MainActor func testPlayerClockPauseResumeAndSeek() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 132300)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][i] = i % 22050 < 440 ? Float(sin(Double(i) * 0.1) * 0.08) : 0
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let player = AVPlayer(url: url)
        defer { player.pause() }
        let lines = (0...5).map { LyricLine(time: Double($0) / 2, text: "节拍") }
        player.play()
        var seen = Set<Int>()
        var worst = 0.0
        var early = false
        for _ in 0..<400 {
            try await Task.sleep(for: .milliseconds(16))
            let t = player.currentTime().seconds
            guard t.isFinite else { continue }
            let f = LyricFrame.read(lines, at: t, playing: true)
            if f.active == 0 && f.target == 1 { early = true }
            if seen.insert(f.active).inserted { worst = max(worst, t - lines[f.active].time) }
            if t >= 1.1 { break }
        }
        print("LYRIC_CLOCK max sample delay ms", worst * 1000)
        XCTAssertTrue(early)
        XCTAssertTrue(seen.isSuperset(of: [0,1,2]))
        XCTAssertLessThan(worst, 0.10)
        player.pause()
        let paused = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(player.currentTime().seconds, paused, accuracy: 0.04)
        for t in [2.1, 0.3] {
            let ok = await player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            XCTAssertTrue(ok)
            XCTAssertEqual(LyricFrame.read(lines, at: player.currentTime().seconds, playing: false).active, Int(t * 2))
        }
        player.play()
        for _ in 0..<100 {
            if player.currentTime().seconds >= 0.55 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.5)
    }
}
