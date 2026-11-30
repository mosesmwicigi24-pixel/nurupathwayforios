// Brian everywhere (owner, 2026-11-30): the lesson, today's devotional, a
// Sunday Letter and today's own liturgy are read by the server's narration
// through the plans' player and fallback (ReaderNarration.swift). Pinned
// against the contract while the server is not deployed: the verbatim
// manifest, the path each reader asks for, the device voice on every error
// code, and the liturgy's order — the pastor's recording, then Brian, then
// the device voice. Android's twin: nuru-android, branch feat/brian-everywhere.
import XCTest
import UIKit
@testable import NuruMember

final class BrianEverywhereTests: XCTestCase {
    private let moduleId = "4c5fbfa1-d7e7-4d8f-8a89-a2970a95c904"
    private let letterId = "9b2d6c1e-3f4a-4e5b-8c7d-0a1b2c3d4e5f"
    private let version = String(repeating: "ab", count: 32)
    private let codes: [(Int, String)] = [(409, "GATE_LOCKED"), (404, "NOT_FOUND"), (409, "VERSION_STALE"),
                                          (429, "RATE_LIMITED"), (503, "UPSTREAM_UNAVAILABLE")]

    private var readers: [ReaderNarration.Reader] {
        [.lesson(moduleId: moduleId), .devotional, .letter(letterId: letterId), .liturgy]
    }

    // MARK: The manifest, verbatim

    func testDecodesTheVerbatimManifest() throws {
        let json = #"{ "words": ["Grace and peace to you.", "Philippians 1, verse 6.", "With grace, Pastor Moses"], "version": "\#(version)" }"#
        // As the API client decodes it (snake_case keys converted) and plainly.
        let snake = JSONDecoder()
        snake.keyDecodingStrategy = .convertFromSnakeCase
        for decoder in [snake, JSONDecoder()] {
            let manifest = try decoder.decode(ReaderNarration.Manifest.self, from: Data(json.utf8))
            XCTAssertEqual(manifest.words, ["Grace and peace to you.", "Philippians 1, verse 6.", "With grace, Pastor Moses"])
            XCTAssertEqual(manifest.version, version)
            for reader in readers {
                let reading = try XCTUnwrap(ReaderNarration.reading(manifest, for: reader))
                XCTAssertEqual(reading.words, manifest.words)
                XCTAssertEqual(reading.narration?.version, version)
                XCTAssertTrue(reading.isPlan, "Brian's readings are labelled on fallback, as a plan's")
            }
        }
    }

    func testAManifestFailingThePlanChecksKeepsTheDeviceVoice() {
        let bad: [ReaderNarration.Manifest] = [
            .init(words: [], version: version),
            .init(words: Array(repeating: "Word.", count: 101), version: version),
            .init(words: ["One.", ""], version: version),
            .init(words: [String(repeating: "a", count: 1201)], version: version),
            .init(words: ["One."], version: "../../other"),
            .init(words: ["One."], version: "v1"),
        ]
        for manifest in bad {
            for reader in readers { XCTAssertNil(ReaderNarration.reading(manifest, for: reader)) }
        }
        XCTAssertNotNil(ReaderNarration.reading(.init(words: Array(repeating: "Word.", count: 100), version: version),
                                                for: .devotional))
    }

    // MARK: The path each reader asks for

    func testEachReaderRequestsItsOwnPath() async throws {
        let expected: [(ReaderNarration.Reader, String)] = [
            (.lesson(moduleId: moduleId), "modules/\(moduleId)/narration"),
            (.devotional, "growth/devotional/narration"),
            (.letter(letterId: letterId), "me/letters/\(letterId)/narration"),
            (.liturgy, "home/liturgy/narration"),
        ]
        for (reader, path) in expected {
            var asked: [String] = []
            let reading = await ReaderNarration.load(reader) { route in
                asked.append(route)
                return .init(words: ["One.", "Two."], version: self.version)
            }
            XCTAssertEqual(asked, [path])
            let source = try XCTUnwrap(reading?.narration)
            XCTAssertEqual(source.path, path)
            XCTAssertEqual(source.audioPath(index: 1), "\(path)/\(version)/1/audio")
            XCTAssertNil(source.audioPath(index: 100))
            XCTAssertTrue(reading?.key.hasSuffix(":\(path):\(version)") == true)
        }
    }

    func testANonServerIdIsNeverPutInAPath() async {
        for reader in [ReaderNarration.Reader.lesson(moduleId: "../admin"), .letter(letterId: "L-4"),
                       .letter(letterId: ""), .lesson(moduleId: "m1")] {
            XCTAssertNil(reader.route)
            XCTAssertNil(ReaderNarration.source(reader))
            var asked = false
            let reading = await ReaderNarration.load(reader) { _ in asked = true; return .init(words: ["x"], version: self.version) }
            XCTAssertNil(reading)
            XCTAssertFalse(asked)
        }
    }

    func testPlanNarrationIsUnchangedByTheReaderRoute() {
        let id = "4c5fbfa1-d7e7-4d8f-8a89-a2970a95c904"
        let plan = PlanNarration(planId: id, day: 3, part: "respond", version: version)
        XCTAssertNil(plan.route)
        XCTAssertEqual(plan.path, "growth/plans/\(id)/days/3/narration/respond")
        XCTAssertEqual(plan.audioPath(index: 0), "growth/plans/\(id)/days/3/narration/respond/\(version)/0/audio")
    }

    // MARK: Every error code → the device voice

    func testEveryManifestErrorCodeKeepsTheDeviceVoice() async {
        for reader in readers {
            for (status, code) in codes {
                let reading = await ReaderNarration.load(reader) { _ in
                    throw APIError.http(status: status, code: code, message: "refused")
                }
                XCTAssertNil(reading, "\(code) must leave \(reader) on the device voice")
            }
            let offline = await ReaderNarration.load(reader) { _ in throw APIError.offline }
            XCTAssertNil(offline)
        }
    }

    @MainActor
    func testTheDeviceReadingIsLabelledAsTheDeviceVoice() async throws {
        let player = ReadAloud.shared
        guard player.offered else { throw XCTSkip("Spoken feedback or live audio is active") }
        defer { player.stop() }
        let reading = ReaderNarration.deviceReading([.heading("Today"), .prose("A short reading.")])
        XCTAssertNil(reading.narration)
        player.play(reading)
        XCTAssertTrue(player.deviceFallback)
        XCTAssertEqual(player.controls(for: reading).stateLine, "Device voice")
    }

    @MainActor
    func testEveryAudioErrorCodeFallsBackToTheDeviceVoice() async throws {
        let player = ReadAloud.shared
        guard player.offered else { throw XCTSkip("Spoken feedback or live audio is active") }
        defer { player.stop(); player.testAudioLoader = nil }
        for reader in readers {
            for (status, code) in codes {
                player.stop()
                player.testAudioLoader = { _ in throw APIError.http(status: status, code: code, message: "refused") }
                let reading = try XCTUnwrap(ReaderNarration.reading(.init(words: [String(repeating: "A reading for the device voice. ", count: 10)],
                                                                          version: version), for: reader))
                player.play(reading)
                XCTAssertFalse(player.deviceFallback, "Brian is tried first")
                for _ in 0..<50 {
                    if player.deviceFallback { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(player.deviceFallback, "\(code) on \(reader)'s audio must fall back to the device voice")
                XCTAssertEqual(player.controls(for: reading).stateLine, "Device voice")
            }
        }
    }

    @MainActor
    func testBrianReadsEveryParagraphOfEveryReader() async throws {
        let player = ReadAloud.shared
        guard player.offered else { throw XCTSkip("Spoken feedback or live audio is active") }
        defer { player.stop(); player.testAudioLoader = nil }
        for reader in readers {
            player.stop()
            var requests: [String] = []
            player.testAudioLoader = { path in requests.append(path); return Self.silentWave() }
            let reading = try XCTUnwrap(ReaderNarration.reading(.init(words: ["One.", "Two."], version: version), for: reader))
            player.play(reading)
            for _ in 0..<100 {
                if requests.count == 2 && player.status == .idle { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let route = try XCTUnwrap(reader.route)
            XCTAssertEqual(requests, ["\(route)/\(version)/0/audio", "\(route)/\(version)/1/audio"])
            XCTAssertEqual(player.status, .idle)
        }
    }

    @MainActor
    func testBrianNeverReplacesAReadingInProgressOrHimself() throws {
        let device = ReaderNarration.deviceReading([.prose("The lesson.")])
        let brian = try XCTUnwrap(ReaderNarration.reading(.init(words: ["The lesson."], version: version),
                                                          for: .lesson(moduleId: moduleId)))
        XCTAssertFalse(ReaderNarration.mayReplace(device, with: nil))
        XCTAssertFalse(ReaderNarration.mayReplace(brian, with: brian))
        XCTAssertFalse(ReaderNarration.mayReplace(.empty, with: brian))
        let player = ReadAloud.shared
        player.stop()
        XCTAssertTrue(ReaderNarration.mayReplace(device, with: brian))
        guard player.offered else { throw XCTSkip("Spoken feedback or live audio is active") }
        defer { player.stop() }
        player.play(device)
        XCTAssertFalse(ReaderNarration.mayReplace(device, with: brian), "the device voice is reading it")
    }

    // MARK: The liturgy: the pastor's recording, then Brian, then the device

    func testLiturgyOrderIsRecordingThenBrianThenDevice() throws {
        let segments = LiturgySpeechText.segments(line: "Lord, keep us this night.", charge: nil, verseLineText: nil,
                                                  verseLineReference: nil, scriptureRef: "Psalm 4:8")
        let brian = try XCTUnwrap(ReaderNarration.reading(.init(words: ["Lord, keep us this night."], version: version),
                                                          for: .liturgy))
        let url = "https://media.nuru.app/liturgy/night.m4a"
        // 1. The pastor's own voice, whenever there is one — Brian never stands in for it.
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: url, narration: brian, segments: segments),
                       .recorded(URL(string: url)!))
        // 2. Brian, in place of the device voice.
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: nil, narration: brian, segments: segments),
                       .narrated(brian, fallback: segments))
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: "  ", narration: brian, segments: segments),
                       .narrated(brian, fallback: segments))
        // 3. The device voice when Brian is unavailable (or only a device reading exists).
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: nil, narration: nil, segments: segments),
                       .synthesized(segments))
        let deviceOnly = ReaderNarration.deviceReading([.prose("Lord, keep us this night.")])
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: nil, narration: deviceOnly, segments: segments),
                       .synthesized(segments))
        // The original two-rung ladder is untouched.
        XCTAssertEqual(LiturgyAudioSource.preferred(recordedUrlString: nil, segments: segments), .synthesized(segments))
    }

    @MainActor
    func testTheLiturgyEnginePlaysBrianThroughThePlansPlayerThenTheDeviceVoice() async throws {
        let player = ReadAloud.shared
        guard player.offered, !UIAccessibility.isVoiceOverRunning else { throw XCTSkip("Spoken feedback or live audio is active") }
        defer { player.stop(); player.testAudioLoader = nil }
        player.stop()
        let segments = LiturgySpeechText.segments(line: "Lord, keep us this night.", charge: nil, verseLineText: nil,
                                                  verseLineReference: nil, scriptureRef: nil)
        let brian = try XCTUnwrap(ReaderNarration.reading(.init(words: [String(repeating: "Lord, keep us this night. ", count: 20)],
                                                                version: version), for: .liturgy))
        var requests: [String] = []
        player.testAudioLoader = { path in
            requests.append(path)
            throw APIError.http(status: 429, code: "RATE_LIMITED", message: "budget spent")
        }
        let engine = LiturgyVoiceEngine()
        engine.toggle(.narrated(brian, fallback: segments))
        XCTAssertEqual(engine.state, .playing)
        XCTAssertEqual(player.key, brian.key, "Brian plays in the plans' player")
        for _ in 0..<50 {
            if engine.deviceVoice { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(requests, ["home/liturgy/narration/\(version)/0/audio"])
        XCTAssertTrue(player.deviceFallback)
        XCTAssertTrue(engine.deviceVoice, "the card names the device voice")
        XCTAssertEqual(engine.state, .playing)

        engine.toggle(.narrated(brian, fallback: segments))   // the member's pause
        XCTAssertEqual(player.status, .paused)
        XCTAssertEqual(engine.state, .paused)

        engine.stop()
        XCTAssertNil(player.key)
        XCTAssertEqual(player.status, .idle)
        XCTAssertEqual(engine.state, .idle)
        XCTAssertFalse(engine.deviceVoice)
    }

    @MainActor
    func testWhenThePlayerCannotStartTheLiturgyEngineSpeaksTheDeviceVoice() throws {
        guard !UIAccessibility.isVoiceOverRunning else { throw XCTSkip("Spoken feedback is active") }
        let segments = LiturgySpeechText.segments(line: "Lord, keep us this night.", charge: nil, verseLineText: nil,
                                                  verseLineReference: nil, scriptureRef: nil)
        // An empty reading cannot start in ReadAloud — the engine falls to the device's segments.
        let engine = LiturgyVoiceEngine()
        defer { engine.stop() }
        engine.toggle(.narrated(.empty, fallback: segments))
        XCTAssertEqual(engine.state, .playing)
        XCTAssertTrue(engine.deviceVoice)
        XCTAssertNil(ReadAloud.shared.key)
    }

    private static func silentWave() -> Data {
        let samples = 1600
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(UInt32(36 + samples * 2)); text("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        text("data"); u32(UInt32(samples * 2)); data.append(Data(repeating: 0, count: samples * 2))
        return data
    }
}
