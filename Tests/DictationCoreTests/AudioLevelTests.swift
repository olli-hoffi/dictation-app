// AudioLevelMeter (v2): raw PCM blocks -> smoothed 0...1 level for the recording indicator's
// voice-reactive ring. Pure and unit-tested; the recorder feeds it its existing buffers.
import Testing
@testable import DictationCore

@Test func silenceIsNearZero() {
    var m = AudioLevelMeter()
    let level = m.push([Float](repeating: 0, count: 1600))
    #expect(level < 0.05)
}

@Test func fullScaleToneIsNearOne() {
    var m = AudioLevelMeter()
    var level: Float = 0
    // Feed several loud blocks so the attack smoothing can rise.
    for _ in 0..<10 { level = m.push([Float](repeating: 0.9, count: 1600)) }
    #expect(level > 0.8)
}

@Test func levelIsClampedToUnitRange() {
    var m = AudioLevelMeter()
    let level = m.push([Float](repeating: 4.0, count: 1600)) // out-of-range input
    #expect(level >= 0 && level <= 1)
}

@Test func emptyBlockKeepsLastLevel() {
    var m = AudioLevelMeter()
    for _ in 0..<10 { _ = m.push([Float](repeating: 0.9, count: 1600)) }
    let before = m.push([Float](repeating: 0.9, count: 1600))
    let after = m.push([])
    #expect(after == before)
}
