import XCTest
import AVFoundation
import UIKit
import SwiftUI
@testable import PureMusic

final class LyricTests: XCTestCase {
    @MainActor func testVisibleLyricsWithAudio() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 264600)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][i] = i % 22050 < 440 ? Float(sin(Double(i) * 0.1) * 0.08) : 0
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

        let raw = (0..<12).map { i in
            let ms = i * 500
            return "[\(ms),500](\(ms),250,0)节(\(ms+250),250,0)拍"
        }.joined(separator: "\n")
        let result = try XCTUnwrap(VocalParser.parse(raw, relative: false))
        // An upgrade from build 10 must not inherit its manual shift.
        let legacyKey = "lyrics.advanceTenths"
        let previous = UserDefaults.standard.object(forKey: legacyKey)
        UserDefaults.standard.set(7, forKey: legacyKey)
        defer { UserDefaults.standard.set(previous, forKey: legacyKey) }
        let manager = AudioPlayerManager(testItem: AVPlayerItem(url: url), lyrics: result)
        let host = UIHostingController(rootView: SyncedLyrics().environmentObject(manager))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { manager.runFixture(false); window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        func active(_ view: UIView) -> VocalCanvas? {
            if let canvas = view as? VocalCanvas, canvas.position != nil { return canvas }
            for child in view.subviews {
                if let found = active(child) { return found }
            }
            return nil
        }
        try await Task.sleep(for: .milliseconds(250))
        manager.runFixture(true)
        var seen = Set<Int>()
        var worst = 0.0
        var highlightError = 0.0
        var samples = 0
        for _ in 0..<650 {
            try await Task.sleep(for: .milliseconds(16))
            let now = manager.lyricClock
            if now >= 4.9 { break }
            guard now > 0.1, let row = active(host.view),
                  let position = row.position,
                  let i = result.syncedLines.firstIndex(where: { $0.id == row.identity }) else { continue }
            let center = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: host.view)
            guard host.view.bounds.contains(center) else { continue }
            if seen.insert(i).inserted && i > 0 {
                worst = max(worst, now - result.syncedLines[i].time)
            }
            highlightError = max(highlightError, abs(position - now))
            samples += 1
        }
        print("VISIBLE_LYRICS", seen.sorted(), "delay", worst, "clockError", highlightError, "samples", samples)
        XCTAssertEqual(seen, Set(0...9))
        XCTAssertLessThan(worst, 0.15)
        XCTAssertLessThan(highlightError, 0.15)
        XCTAssertGreaterThan(samples, 50)
        manager.runFixture(false)
        try await Task.sleep(for: .milliseconds(220))
        let row = try XCTUnwrap(active(host.view))
        let expected = manager.lyricClock
        XCTAssertEqual(try XCTUnwrap(row.position), expected, accuracy: 0.06)
        XCTAssertEqual(row.identity, result.syncedLines[min(11, Int(expected * 2))].id)
    }

    func testOffsetTags() throws {
        let early = try XCTUnwrap(LRCParser.parse("[offset:+450]\n[00:02.50]测试").first)
        let late = try XCTUnwrap(LRCParser.parse("[00:02.50]测试\n[offset:-300]").first)
        XCTAssertEqual(early.time, 2.05, accuracy: 0.001)
        XCTAssertEqual(late.time, 2.8, accuracy: 0.001)
        let result = try XCTUnwrap(VocalParser.parse("[offset:400]\n[1000,500](0,300)唱", relative: true))
        let line = try XCTUnwrap(result.syncedLines.first)
        XCTAssertEqual(line.time, 0.6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result.timings[line.id]?.first).start, 0.6, accuracy: 0.001)
    }

    func testMatchDifferentVersions() throws {
        let native = LRCParser.parse("[00:01]第一句\n[00:02]第二句\n[00:03]第三句\n[00:04]第四句")
        let raw = "[1800,500](1800,500)第一句\n[2800,500](2800,500)第二句\n[3800,500](3800,500)第三句\n[4800,500](4800,500)第四句"
        let other = try XCTUnwrap(VocalParser.parse(raw, relative: false))
        let aligned = LyricsService.align(native, with: other)
        XCTAssertEqual(aligned.timings.count, 4)
        for line in aligned.syncedLines {
            let start = try XCTUnwrap(aligned.timings[line.id]?.first).start
            XCTAssertEqual(start, line.time, accuracy: 0.001)
        }
        let unrelated = LRCParser.parse("[00:01]第一句\n[00:04]第二句\n[00:08]第三句\n[00:10]第四句")
        XCTAssertTrue(LyricsService.align(unrelated, with: other).timings.isEmpty)
    }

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
