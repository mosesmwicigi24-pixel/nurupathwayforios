// Brian everywhere (owner, 2026-11-30: "search everywhere there is text to
// speech… make it Brian's voice"). The lesson, today's devotional, a Sunday
// Letter and today's own liturgy are read by the server's narration — the
// SAME contract, player and fallback Codex built for plan parts
// (PlanSegmentView.fetchNarration, ReadAloud, PlanNarration):
//
//   GET  <reader>/narration                         → { words: [String], version }
//   POST <reader>/narration/<version>/<index>/audio → audio/mpeg
//
// where <reader> is modules/<id>, growth/devotional, me/letters/<id> or
// home/liturgy. The server builds every script from the member's own
// authorized read (the lesson's gate, their own letter, their own liturgy);
// the app only names WHICH reader — never sends words.
//
// Any refusal (GATE_LOCKED, NOT_FOUND, VERSION_STALE, RATE_LIMITED,
// UPSTREAM_UNAVAILABLE), no network or a manifest that fails the checks
// below leaves the reader on its device-voice reading, which the player
// names ("Device voice") exactly as it does for a plan. An audio failure
// mid-reading falls back inside ReadAloud, as for a plan.
//
// Nothing here changes Codex's plan narration: a reader's route rides on
// PlanNarration's `route` (nil for every plan part), so the plan path,
// its audio path, its key and its checks are the ones already shipped.
// Android's twin: nuru-android, branch feat/brian-everywhere.
import Foundation

enum ReaderNarration {
    /// The readers that have a server narration, besides plan parts.
    enum Reader: Equatable {
        case lesson(moduleId: String)
        case devotional
        case letter(letterId: String)
        case liturgy

        /// The script's route under the API base, or nil when the id is not a
        /// server id (a UUID) — a path is never built from anything else.
        var route: String? {
            switch self {
            case .lesson(let id):
                guard UUID(uuidString: id) != nil else { return nil }
                return "modules/\(id)/narration"
            case .devotional:
                return "growth/devotional/narration"
            case .letter(let id):
                guard UUID(uuidString: id) != nil else { return nil }
                return "me/letters/\(id)/narration"
            case .liturgy:
                return "home/liturgy/narration"
            }
        }
    }

    /// The server's manifest, verbatim: `{ "words": [...], "version": "…" }`.
    struct Manifest: Decodable, Equatable {
        let words: [String]
        let version: String
    }

    /// The narration source for `reader` before its manifest is known.
    static func source(_ reader: Reader) -> PlanNarration? {
        guard let route = reader.route else { return nil }
        return PlanNarration(planId: "", day: 0, part: "", route: route)
    }

    /// The reading a manifest gives — the same checks PlanSegmentView makes on
    /// a plan's (1–100 paragraphs, none empty or over 1,200 UTF-16 units, a
    /// version the audio path accepts). Nil: keep the device-voice reading.
    static func reading(_ manifest: Manifest, for reader: Reader) -> ListenReading? {
        guard var source = source(reader) else { return nil }
        guard !manifest.words.isEmpty, manifest.words.count <= 100,
              manifest.words.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 1200 }) else { return nil }
        source.version = manifest.version
        guard source.audioPath(index: 0) != nil else { return nil }
        return ListenReading(words: manifest.words, narration: source, isPlan: true)
    }

    /// The device-voice reading a server-narrated reader starts on (and keeps
    /// when Brian is unavailable): its own words, marked so the player labels
    /// the voice — PlanSegmentView's `isPlan: true`.
    static func deviceReading(_ pieces: [ListenPiece]) -> ListenReading {
        ListenReading(words: ListenScript.paragraphs(pieces), isPlan: true)
    }

    typealias Fetch = (String) async throws -> Manifest

    /// GET the manifest for `reader`: Brian's reading, or nil on ANY failure
    /// (every error code, offline, a bad manifest) so the caller keeps the
    /// device voice. `fetch` is the API client in the app; tests pass theirs.
    static func load(_ reader: Reader, fetch: Fetch? = nil) async -> ListenReading? {
        guard let route = reader.route else { return nil }
        do {
            let manifest: Manifest
            if let fetch { manifest = try await fetch(route) }
            else { manifest = try await APIClient.shared.get(route, as: Manifest.self) }
            guard !Task.isCancelled else { return nil }
            return reading(manifest, for: reader)
        } catch {
            // Device voice: offline, narration switched off, a budget spent,
            // the gate shut. No member-entered text is ever sent.
            return nil
        }
    }

    /// Brian's reading may replace the reader's device reading now: it has
    /// landed for the words still on screen, and the device voice is not
    /// already reading them (PlanSegmentView's own guard — a reading in
    /// progress is never swapped under the listener).
    @MainActor
    static func mayReplace(_ current: ListenReading, with brian: ListenReading?) -> Bool {
        guard let brian, brian != current, current.narration == nil, !current.words.isEmpty else { return false }
        return ReadAloud.shared.key != current.key
    }
}
