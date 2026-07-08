// Uses Swift Testing (import Testing), which ships with the Swift toolchain and works under
// `swift test` on the Command Line Tools. XCTest is not available without full Xcode.
import Testing
@testable import DictationCore

@Test func audioContractIsSixteenKMono() {
    #expect(AudioContract.sampleRate == 16_000)
    #expect(AudioContract.channelCount == 1)
}

@Test func transcriptEquatable() {
    let a = Transcript(text: "hallo welt", language: "de")
    let b = Transcript(text: "hallo welt", language: "de")
    let c = Transcript(text: "hallo welt", language: nil)
    #expect(a == b)
    #expect(a != c)
}

@Test func coreVersionPresent() {
    #expect(!DictationCore.version.isEmpty)
}
