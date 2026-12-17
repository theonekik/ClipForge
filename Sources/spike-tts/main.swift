// Spike 5: narration from a Fish Audio voice (e.g. kik_voice), then the same
// on-device word timing as spike 3.
//
// Needs FISH_API_KEY in the environment. Optional: FISH_VOICE (title, default
// kik_voice) or FISH_VOICE_ID, FISH_MODEL (default s3-pro; s3-pro-free costs $0).
//
// usage: spike-tts ["text to speak"]
import ClipForgeCore
import Foundation

let env = ProcessInfo.processInfo.environment
let script = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] :
    "Most explainer videos look like slides. ClipForge renders every scene as a film. You write one idea, and the engine draws each frame the same way every time, right here on your Mac."

Spike.run {
    guard let key = env["FISH_API_KEY"], !key.isEmpty else {
        Spike.log("Set FISH_API_KEY in your environment first."); return
    }
    let fish = FishAudioTTS(apiKey: key, model: env["FISH_MODEL"] ?? "s3-pro")
    let voiceID: String
    if let id = env["FISH_VOICE_ID"] { voiceID = id }
    else {
        let voice = try await fish.voice(titled: env["FISH_VOICE"] ?? "kik_voice")
        Spike.log("voice: \(voice.title) · id \(voice.id) · \(voice.state)")
        voiceID = voice.id
    }
    let t0 = Date()
    let wav = try await fish.speech(script, voiceID: voiceID)
    let url = Spike.out.appendingPathComponent("narration-fish.wav")
    try wav.write(to: url)
    Spike.log(String(format: "synthesised %d UTF-8 bytes with model %@ in %.1f s → %@ (%d KB)",
                     script.utf8.count, fish.model, Date().timeIntervalSince(t0), url.path, wav.count / 1024))
    Spike.log("next: .build/debug/spike-speech \(url.path) \"<script>\"")
}
