import Foundation

/// Turns raw PCM blocks into a smoothed 0...1 level for the recording indicator's voice-reactive
/// ring. Pure and unit-tested; the recorder feeds it the same buffers it already produces. dB
/// mapping so quiet speech still moves the meter; attack/decay so the ring pulses instead of
/// flickering.
public struct AudioLevelMeter {
    private var level: Float = 0
    private let floorDb: Float
    private let attack: Float
    private let decay: Float

    public init(floorDb: Float = -50, attack: Float = 0.5, decay: Float = 0.15) {
        self.floorDb = floorDb
        self.attack = attack
        self.decay = decay
    }

    /// Feed one block of samples, get the current smoothed level back. An empty block keeps the
    /// last level (no data, no change).
    public mutating func push(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return level }
        var sum: Float = 0
        for s in samples {
            let c = min(max(s, -1), 1)   // clamp out-of-range input before squaring
            sum += c * c
        }
        let rms = (sum / Float(samples.count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        let target = max(0, min(1, (db - floorDb) / -floorDb))
        let k = target > level ? attack : decay
        level += (target - level) * k
        return max(0, min(1, level))
    }
}
