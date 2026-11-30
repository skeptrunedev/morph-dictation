import Foundation
import Testing
@testable import DictationCore

@Test func exactChunkingAndTail() {
    var chunker = PCMChunker()
    #expect(chunker.append(Data(repeating: 1, count: 3198)).isEmpty)
    let chunks = chunker.append(Data(repeating: 2, count: 3208))
    #expect(chunks.map(\.count) == [3200, 3200])
    #expect(chunker.finish().count == 6)
    #expect(chunker.finish().isEmpty)
}
@Test func sessionJSON() throws {
    let data = try TranscriptionSettings(language: "en", keyterms: ["<Morph>", " Nick\n"]).sessionUpdate(eventID: "test")
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let session = try #require(json["session"] as? [String: Any])
    let audio = try #require(session["audio"] as? [String: Any])
    let input = try #require(audio["input"] as? [String: Any])
    let format = try #require(input["format"] as? [String: Any])
    let transcription = try #require(input["transcription"] as? [String: Any])
    #expect(json["type"] as? String == "session.update")
    #expect(session["type"] as? String == "transcription")
    #expect(input["turn_detection"] is NSNull)
    #expect(format["rate"] as? Int == 16000)
    #expect(format["type"] as? String == "audio/pcm")
    #expect(transcription["model"] as? String == "morph-transcribe")
    #expect(transcription["style"] as? String == "clean")
    #expect(transcription["language"] as? String == "en")
    #expect(transcription["keyterms"] as? [String] == ["Morph", "Nick"])
    let auto = String(data: try TranscriptionSettings().sessionUpdate(eventID: "auto"), encoding: .utf8)!
    #expect(!auto.contains("language"))
    #expect(throws: DictationError.self) { try TranscriptionSettings(keyterms: Array(repeating: "a", count: 101)).validated() }
    #expect(throws: DictationError.self) { try TranscriptionSettings(keyterms: [String(repeating: "a", count: 2000)]).validated() }
}
@Test func stateTransitions() {
    var state = DictationState.idle
    func move(_ event: DictationState.Event) -> Bool { state.transition(event) }
    #expect(!move(.completed(isOldest: true)))
    #expect(move(.begin(.hold)))
    #expect(!move(.begin(.hold)))
    #expect(move(.release(duration: 0.199, hasAudio: true))); #expect(state == .idle)
    state.transition(.begin(.hold)); state.transition(.release(duration: 0.2, hasAudio: true)); #expect(state == .transcribing)
    #expect(!move(.completed(isOldest: false)))
    state.transition(.completed(isOldest: true)); #expect(state == .inserting)
    state.transition(.inserted); #expect(state == .idle)
    state.transition(.begin(.handsFree)); state.transition(.cancel); #expect(state == .idle)
    state.transition(.begin(.handsFree)); state.transition(.stop(hasAudio: false)); #expect(state == .idle)
    state.transition(.begin(.handsFree)); state.transition(.stop(hasAudio: true)); #expect(state == .transcribing)
    state.transition(.noSpeech); #expect(state == .idle)
    for initial: DictationState in [.idle, .recording(.hold), .transcribing, .inserting, .error("old")] {
        state = initial; #expect(move(.fail("failed"))); #expect(state == .error("failed"))
        state.transition(.dismissError); #expect(state == .idle)
    }
}
@Test func commitPairingAndOrderedCompletion() {
    let first = UUID(), second = UUID()
    var ledger = CommitLedger()
    ledger.sent(first); ledger.sent(second)
    #expect(ledger.committed(itemID: "a") == first)
    #expect(ledger.committed(itemID: "b") == second)
    #expect(ledger.dictation(for: "b") == second)
    #expect(ledger.committed(itemID: "unexpected") == nil)
    var results = OrderedResults<Result<String, DictationError>>()
    results.enqueue(first); results.enqueue(second)
    results.resolve(second, with: .success("second")); #expect(results.popReady() == nil)
    results.resolve(first, with: .failure(.local("failed", code: "test")))
    #expect(results.popReady()?.0 == first)
    #expect(results.popReady()?.0 == second)
    ledger.reset(); #expect(ledger.dictation(for: "a") == nil)
}
