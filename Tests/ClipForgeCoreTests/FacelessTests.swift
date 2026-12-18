import Foundation
import Testing
@testable import ClipForgeCore

/// A voice track with evenly spoken words: 0.3 s a word, 0.05 s between
/// words, 0.5 s after each sentence and 1 s between paragraphs.
func fakeTrack(_ paragraphs: [String]) -> VoiceTrack {
    var words: [VoiceTrack.Word] = [], t = 0.0, starts: [Double] = []
    for (p, text) in paragraphs.enumerated() {
        starts.append(t)
        for w in text.split(separator: " ").map(String.init) {
            words.append(.init(text: w, start: t, end: t + 0.3, paragraph: p, heard: true))
            t += w.last.map { ".?!".contains($0) } == true ? 0.8 : 0.35
        }
        t += 1
    }
    return VoiceTrack(file: "t.m4a", duration: t, script: paragraphs.joined(separator: "\n\n"),
                      voice: VoiceChoice(engine: "edge"), words: words, paragraphStarts: starts, fallbacks: [])
}

let sample = [
    "In nineteen sixty seven, a psychologist mailed a letter to a stranger in Nebraska. The rule was simple: you could only pass it to someone you knew by first name.",
    "Most people expected it to take hundreds of steps. It took about six.",
]

@Test func chaptersSplitOnHeadings() {
    let c = FacelessPlan.chapters(from: "## One\nFirst para.\n\nSecond.\n## Two\nThird.")
    #expect(c.map(\.title) == ["One", "Two"])
    #expect(c[0].text == "First para.\n\nSecond.")
    #expect(FacelessPlan.chapters(from: "Just text.").map(\.title) == ["Main"])
}

@Test func captionCuesStayShortAndBreakAtPunctuation() {
    let cues = FacelessCaptions.cues(fakeTrack(sample).words, maxWords: 3, maxChars: 18, uppercase: true)
    for cue in cues {
        #expect(cue.words.count <= 3)
        // A sentence end is always the last word of its cue.
        for w in cue.words.dropLast() { #expect(!(w.w.last.map { ".?!,:".contains($0) } ?? false), "\(cue.text)") }
        // Never ends on a glue word unless the cue is that one word.
        if cue.words.count > 1, let last = cue.words.last {
            #expect(!FacelessCaptions.glue.contains(VoiceTrackBuilder.normalize(last.w)), "\(cue.text)")
        }
        #expect(cue.e > cue.s)
    }
    // Cues never overlap.
    for (a, b) in zip(cues, cues.dropFirst()) { #expect(a.e <= b.s + 1e-9) }
}

@Test func shotsCoverTheTrackWithinTheLookRange() {
    let track = fakeTrack(sample)
    var plan = FacelessPlan(look: "x", chapters: FacelessPlan.chapters(from: sample.joined(separator: "\n\n")), voiceTrack: track)
    plan.shots = ShotPlanner.plan(track, minSeconds: 1.2, maxSeconds: 2.8)
    let t = plan.timings()
    #expect(t.first?.start == 0)
    #expect(abs((t.last?.end ?? 0) - plan.duration) < 1e-9)
    for (a, b) in zip(t, t.dropFirst()) { #expect(a.end == b.start) }
    for i in plan.shots.indices.dropFirst() {
        let prev = track.words[plan.shots[i].firstWord - 1].text
        #expect(!FacelessCaptions.glue.contains(VoiceTrackBuilder.normalize(prev)), "cut after \(prev)")
    }
    // Only a single long phrase may run past the maximum.
    #expect(t.filter { $0.end - $0.start > 2.8 + 1.5 }.isEmpty)
}

@Test func loudnessOfAKnownSine() {
    // A 997 Hz sine at amplitude 0.1 in both channels reads −20 LUFS.
    let n = 48_000 * 3
    let s = (0..<n).map { Float(0.1 * sin(2 * .pi * 997 * Double($0) / 48_000)) }
    let l = AudioMixer.integratedLoudness([s, s])
    #expect(abs(l - -20) < 0.3, "measured \(l)")
}

@Test func limiterHoldsTheCeiling() {
    var audio: [[Float]] = [(0..<48_000).map { Float(sin(Double($0) / 7)) * 1.8 }, [Float](repeating: 0.2, count: 48_000)]
    AudioMixer.limit(&audio, ceiling: 0.84)
    #expect(audio.flatMap { $0 }.map(abs).max()! <= 0.8401)
}

@Test func effectsAreDeterministic() {
    for name in AudioMixer.effects {
        #expect(AudioMixer.effect(name) == AudioMixer.effect(name), "\(name)")
        #expect((AudioMixer.effect(name)?.count ?? 0) > 100)
    }
}

@Test func fillerFindsNumbers() {
    #expect(ShotFiller.firstNumber(["grew", "by", "60%"])?.value == 60)
    #expect(ShotFiller.firstNumber(["$1,200", "a", "year"])?.prefix == "$")
    #expect(ShotFiller.firstNumber(["In", "1967,"]) == nil)
}

@Test func popInsArePinnedToWordsInTheirShot() {
    let overlays: JSONValue = .array([
        .object(["kind": .string("bigword"), "text": .string("Fruit fly"), "word": .string("flies")]),
        .object(["kind": .string("tag"), "text": .string("Zebrafish"), "word": .string("zebrafish")]),
        .object(["kind": .string("stamp"), "text": .string("Nope"), "word": .string("banana")]),
    ])
    guard case .array(let out) = ShotDesigner.pinWords(overlays, said: ["Zebrafish", "sleep.", "Even", "fruit", "flies."]) else {
        Issue.record("not an array"); return
    }
    func word(_ v: JSONValue) -> String? { if case .object(let d) = v { return d["word"]?.string } else { return nil } }
    #expect(word(out[0]) == "flies")
    #expect(word(out[1]) == "zebrafish")
    #expect(word(out[2]) == nil)
}

@Test func shortsReuseWholeParagraphsUnderAMinute() {
    let maker = ShortsMaker()
    #expect(maker.score("Why do we sleep?", text: "Why do we sleep?", duration: 40, chapterStart: true)
            > maker.score("And then it stopped.", text: "And then it stopped.", duration: 40, chapterStart: false))
}

@Test func studioReportsClaudeUsageLimit() {
    let log = #"{"type":"result","is_error":true,"result":"You've hit your 5-hour limit"}"#
    #expect(Studio.claudeError(log)?.contains("5-hour limit") == true)
    #expect(Studio.claudeError(#"{"type":"result","is_error":false,"result":"ok"}"#) == nil)
}

@Test func scriptWriterUnwrapsJSONReplies() {
    let r = ScriptWriter.split(#"{"title": "Your Life in 2034", "narration": "Ten years from now.\n\nIt changes."}"#, fallbackTitle: "x")
    #expect(r.title == "Your Life in 2034")
    #expect(r.script == "Ten years from now.\n\nIt changes.")
    #expect(ScriptWriter.clean("```json\n{\"narration\": \"Hi there.\"}\n```") == "Hi there.")
    #expect(ScriptWriter.split("TITLE: A\nPlain words.", fallbackTitle: "x").script == "Plain words.")
}

@Test func scriptWriterStripsBrokenJSONAndThinking() {
    #expect(ScriptWriter.clean(#"{",</think>Half of all office work."#) == "Half of all office work.")
    #expect(ScriptWriter.clean(#"{"text": "AI will detect cancer."#) == "AI will detect cancer.")
    #expect(ScriptWriter.clean(#"{", ": "Eighty-five million jobs."}"#) == "Eighty-five million jobs.")
    #expect(ScriptWriter.clean(#"{": ": "}AI can process data."#) == "AI can process data.")
    #expect(ScriptWriter.clean("Plain \"quoted\" words.") == "Plain \"quoted\" words.")
}

@Test func usageTotalsByStep() {
    let e: [UsageLog.Entry] = [
        .init(step: "Script writing", model: "m", inputTokens: 100, outputTokens: 50, seconds: 2, ok: true),
        .init(step: "Shot design", model: "m", inputTokens: 300, outputTokens: 200, seconds: 5, ok: true),
        .init(step: "Script writing", model: "m", seconds: 1, ok: false),
    ]
    let t = UsageLog.totals(e)
    #expect(t.map(\.step) == ["Script writing", "Shot design"])
    #expect(t[0].calls == 2 && t[0].failed == 1 && t[0].tokens == 150)
    #expect(UsageLog.describe(e).contains("Total: 3 calls, 650 tokens"))
}

@Test func styleSlugs() {
    #expect(StyleLibrary.slugify("Roblox Story Shorts!") == "roblox-story-shorts")
    #expect(StyleLibrary.slugify("teal_orange  grade") == "teal-orange-grade")
}

@Test func pauseCutting() {
    let words = [TimedWord(text: "Hi", start: 1, end: 1.4), TimedWord(text: "there.", start: 1.5, end: 2),
                 TimedWord(text: "So", start: 5, end: 5.3)]
    let kept = TalkingHead.keptRanges(words, duration: 6)
    #expect(kept.count == 2)
    #expect(abs(kept[0].lowerBound - 0.85) < 0.001 && abs(kept[0].upperBound - 2.15) < 0.001)
    // The second sentence moves up to right after the first stretch.
    #expect(abs(TalkingHead.remap(5, through: kept) - 1.45) < 0.001)
}

@Test func cutStyles() {
    var words: [TimedWord] = []
    var t = 0.0
    for i in 0..<40 { words.append(TimedWord(text: i % 6 == 5 ? "end." : "word", start: t, end: t + 0.3)); t += 0.4 }
    let footage = Footage(file: "f.mov", originalName: "f.mov", duration: t, width: 1920, height: 1080, words: words)
    let keep = Beat(kind: .keyword, start: 2, duration: 1, params: [:])
    #expect(TalkingHead.cuts(.still, footage: footage, keeping: [keep]) == [keep])
    let punchy = TalkingHead.cuts(.punchy, footage: footage, keeping: [keep]).filter { $0.kind == .zoom }
    #expect(!punchy.isEmpty && punchy.allSatisfy { $0.params["ease"]?.string == "cut" })
    let doc = TalkingHead.cuts(.documentary, footage: footage, keeping: [keep]).filter { $0.kind == .zoom }
    #expect(!doc.isEmpty && ZoomCurve(doc).scale(at: doc[0].start + 0.05) < ZoomCurve(doc).scale(at: doc[0].end - 0.05))
}

@Test func scriptTidy() {
    let looped = "It starts here. " + String(repeating: "You wake up lighter. ", count: 6) + "And that is the end. Half a sente"
    let t = ScriptWriter.tidy(looped, maxWords: 100)
    #expect(t == "It starts here. You wake up lighter. And that is the end.")
    let long = (1...40).map { "Sentence number \($0) is here." }.joined(separator: " ")
    let cut = ScriptWriter.tidy(long, maxWords: 50)
    #expect(ScriptWriter.wordCount(cut) <= 56)
    #expect(cut.hasPrefix("Sentence number 1 is here.") && cut.hasSuffix("Sentence number 40 is here."))
}

@Test func shootoutWeighting() {
    let balanced = ScriptShootout.Score(hook: 7, retention: 7, clarity: 7, accuracy: 7)
    let hookOnly = ScriptShootout.Score(hook: 10, retention: 4, clarity: 5, accuracy: 3)
    #expect(balanced.total == 7)
    #expect(hookOnly.total == 5.5)
    #expect(balanced.total > hookOnly.total)
}

@Test func titleLineIsNotNarrated() {
    let c = FacelessPlan.chapters(from: "# My Video\n\nFirst words.\n\n## Two\n\nMore.")
    #expect(c.map(\.text) == ["First words.", "More."])
}

@Test func markdownTitleLineIsRead() {
    #expect(ScriptWriter.split("# TITLE: Cats and Mugs\n\nWhy do cats push mugs?", fallbackTitle: "x").title == "Cats and Mugs")
    #expect(ScriptWriter.split("**Title:** Cats\n\nText.", fallbackTitle: "x").title == "Cats")
}

@Test func agentReplyAfterWarnings() {
    #expect(AgentCLI.lastJSON("warning: something\n{\"result\":\"hi\"}")?["result"] as? String == "hi")
}
