import CoreAudio
import Foundation
import Synchronization

/// Lock-free, real-time audio safe DSP state shared between the UI/controller
/// and the CoreAudio IOProc render thread.
public final class TapDSPState: @unchecked Sendable {
    private let targetGainBits: Atomic<UInt32>
    private let isMutedFlag: Atomic<Bool>
    private let meterLevelBits: Atomic<UInt32>

    // Owned exclusively by the CoreAudio real-time IOProc thread.
    private var currentGain: Float
    private var smoothedLevel: Float = 0.0
    private var rampCoeff: Float

    public init(initialLinearGain: Float = 1.0, isMuted: Bool = false, sampleRate: Double = 48_000) {
        let clampedGain = max(initialLinearGain, 0.0)
        self.targetGainBits = Atomic<UInt32>(clampedGain.bitPattern)
        self.isMutedFlag = Atomic<Bool>(isMuted)
        self.meterLevelBits = Atomic<UInt32>(Float(0).bitPattern)
        self.currentGain = isMuted ? 0.0 : clampedGain
        self.rampCoeff = Self.computeRampCoeff(sampleRate: sampleRate)
    }

    public func setTargetGain(_ linearGain: Float) {
        let safe = max(linearGain, 0.0)
        targetGainBits.store(safe.bitPattern, ordering: .relaxed)
    }

    public func setMuted(_ muted: Bool) {
        isMutedFlag.store(muted, ordering: .relaxed)
    }

    public func setSampleRate(_ sampleRate: Double) {
        rampCoeff = Self.computeRampCoeff(sampleRate: sampleRate)
    }

    /// Current post-gain audio level in `0.0...1.0` for UI VU meters.
    public var meterLevel: Float {
        Float(bitPattern: meterLevelBits.load(ordering: .relaxed))
    }

    private static func computeRampCoeff(sampleRate: Double) -> Float {
        let sr = max(sampleRate, 8_000.0)
        // ~10 ms smoothing time constant to prevent zipper noise / clicks.
        return Float(1.0 - exp(-1.0 / (0.010 * sr)))
    }

    /// Real-time safe AudioBufferList processor.
    /// Allocates zero heap memory, acquires zero locks, and handles interleaved,
    /// non-interleaved, and multi-channel hardware output layouts cleanly.
    public func process(
        inputBufferList: UnsafePointer<AudioBufferList>?,
        outputBufferList: UnsafeMutablePointer<AudioBufferList>?
    ) {
        guard let outputBufferList else { return }
        let outBuffers = UnsafeMutableAudioBufferListPointer(outputBufferList)
        guard !outBuffers.isEmpty else { return }

        let muted = isMutedFlag.load(ordering: .relaxed)
        let targetGain: Float = muted ? 0.0 : Float(bitPattern: targetGainBits.load(ordering: .relaxed))

        guard let inputBufferList else {
            zeroOutput(outBuffers)
            updateMeter(peakSquareSum: 0, sampleCount: 1)
            return
        }

        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputBufferList))
        guard !inBuffers.isEmpty else {
            zeroOutput(outBuffers)
            updateMeter(peakSquareSum: 0, sampleCount: 1)
            return
        }

        // Fast silence path when already ramped all the way to 0.
        if targetGain == 0.0 && currentGain < 0.0001 {
            currentGain = 0.0
            zeroOutput(outBuffers)
            updateMeter(peakSquareSum: 0, sampleCount: 1)
            return
        }

        let inIsInterleaved = inBuffers.count == 1 && inBuffers[0].mNumberChannels > 1
        let outIsInterleaved = outBuffers.count == 1 && outBuffers[0].mNumberChannels > 1

        let inChannels: Int = inIsInterleaved ? Int(inBuffers[0].mNumberChannels) : inBuffers.count
        let outChannels: Int = outIsInterleaved ? Int(outBuffers[0].mNumberChannels) : outBuffers.count
        guard inChannels > 0, outChannels > 0 else {
            zeroOutput(outBuffers)
            return
        }

        let inFrameCount: Int
        if inIsInterleaved {
            inFrameCount = Int(inBuffers[0].mDataByteSize) / (MemoryLayout<Float>.size * inChannels)
        } else {
            inFrameCount = Int(inBuffers[0].mDataByteSize) / MemoryLayout<Float>.size
        }

        let outFrameCount: Int
        if outIsInterleaved {
            outFrameCount = Int(outBuffers[0].mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
        } else {
            outFrameCount = Int(outBuffers[0].mDataByteSize) / MemoryLayout<Float>.size
        }

        let frameCount = min(inFrameCount, outFrameCount)
        guard frameCount > 0 else {
            zeroOutput(outBuffers)
            return
        }

        var gain = currentGain
        let coeff = rampCoeff
        var squareSum: Float = 0.0
        var measuredSamples = 0

        if inIsInterleaved && outIsInterleaved {
            guard let inData = inBuffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let outData = outBuffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                zeroOutput(outBuffers)
                return
            }

            let copyChannels = min(inChannels, outChannels)
            for frame in 0..<frameCount {
                gain += (targetGain - gain) * coeff
                let shouldClip = gain > 1.001
                let inOffset = frame * inChannels
                let outOffset = frame * outChannels

                for ch in 0..<copyChannels {
                    var sample = inData[inOffset + ch] * gain
                    if shouldClip {
                        sample = GainCurve.softClip(sample)
                    }
                    outData[outOffset + ch] = sample
                    squareSum += sample * sample
                    measuredSamples += 1
                }
                // Duplicate mono input into stereo right channel when needed
                if inChannels == 1 && outChannels >= 2 {
                    let monoSample = outData[outOffset]
                    outData[outOffset + 1] = monoSample
                }
                if outChannels > copyChannels {
                    let startZero = (inChannels == 1 && outChannels >= 2) ? 2 : copyChannels
                    if startZero < outChannels {
                        for ch in startZero..<outChannels {
                            outData[outOffset + ch] = 0.0
                        }
                    }
                }
            }
        } else if !inIsInterleaved && !outIsInterleaved {
            let copyChannels = min(inBuffers.count, outBuffers.count)
            for frame in 0..<frameCount {
                gain += (targetGain - gain) * coeff
                let shouldClip = gain > 1.001

                for ch in 0..<copyChannels {
                    guard let inPtr = inBuffers[ch].mData?.assumingMemoryBound(to: Float.self),
                          let outPtr = outBuffers[ch].mData?.assumingMemoryBound(to: Float.self) else {
                        continue
                    }
                    var sample = inPtr[frame] * gain
                    if shouldClip {
                        sample = GainCurve.softClip(sample)
                    }
                    outPtr[frame] = sample
                    squareSum += sample * sample
                    measuredSamples += 1
                }
            }
            if inBuffers.count == 1 && outBuffers.count >= 2,
               let src = outBuffers[0].mData,
               let dst = outBuffers[1].mData {
                memcpy(dst, src, frameCount * MemoryLayout<Float>.size)
            }
            let zeroStart = (inBuffers.count == 1 && outBuffers.count >= 2) ? 2 : copyChannels
            if zeroStart < outBuffers.count {
                for ch in zeroStart..<outBuffers.count {
                    if let outPtr = outBuffers[ch].mData {
                        memset(outPtr, 0, Int(outBuffers[ch].mDataByteSize))
                    }
                }
            }
        } else if inIsInterleaved && !outIsInterleaved {
            guard let inData = inBuffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                zeroOutput(outBuffers)
                return
            }
            let copyChannels = min(inChannels, outBuffers.count)
            for frame in 0..<frameCount {
                gain += (targetGain - gain) * coeff
                let shouldClip = gain > 1.001
                let inOffset = frame * inChannels

                for ch in 0..<copyChannels {
                    guard let outPtr = outBuffers[ch].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    var sample = inData[inOffset + ch] * gain
                    if shouldClip {
                        sample = GainCurve.softClip(sample)
                    }
                    outPtr[frame] = sample
                    squareSum += sample * sample
                    measuredSamples += 1
                }
            }
            if inChannels == 1 && outBuffers.count >= 2,
               let src = outBuffers[0].mData,
               let dst = outBuffers[1].mData {
                memcpy(dst, src, frameCount * MemoryLayout<Float>.size)
            }
            let zeroStart = (inChannels == 1 && outBuffers.count >= 2) ? 2 : copyChannels
            if zeroStart < outBuffers.count {
                for ch in zeroStart..<outBuffers.count {
                    if let outPtr = outBuffers[ch].mData {
                        memset(outPtr, 0, Int(outBuffers[ch].mDataByteSize))
                    }
                }
            }
        } else {
            // Non-interleaved input -> interleaved output
            guard let outData = outBuffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                zeroOutput(outBuffers)
                return
            }
            let copyChannels = min(inBuffers.count, outChannels)
            for frame in 0..<frameCount {
                gain += (targetGain - gain) * coeff
                let shouldClip = gain > 1.001
                let outOffset = frame * outChannels

                for ch in 0..<copyChannels {
                    guard let inPtr = inBuffers[ch].mData?.assumingMemoryBound(to: Float.self) else {
                        outData[outOffset + ch] = 0.0
                        continue
                    }
                    var sample = inPtr[frame] * gain
                    if shouldClip {
                        sample = GainCurve.softClip(sample)
                    }
                    outData[outOffset + ch] = sample
                    squareSum += sample * sample
                    measuredSamples += 1
                }
                if inBuffers.count == 1 && outChannels >= 2 {
                    outData[outOffset + 1] = outData[outOffset]
                }
                let zeroStart = (inBuffers.count == 1 && outChannels >= 2) ? 2 : copyChannels
                if zeroStart < outChannels {
                    for ch in zeroStart..<outChannels {
                        outData[outOffset + ch] = 0.0
                    }
                }
            }
        }

        if abs(targetGain - gain) < 0.00005 {
            gain = targetGain
        }
        currentGain = gain
        updateMeter(peakSquareSum: squareSum, sampleCount: max(measuredSamples, 1))
    }

    @inline(__always)
    private func zeroOutput(_ outBuffers: UnsafeMutableAudioBufferListPointer) {
        for buffer in outBuffers {
            if let data = buffer.mData, buffer.mDataByteSize > 0 {
                memset(data, 0, Int(buffer.mDataByteSize))
            }
        }
    }

    @inline(__always)
    private func updateMeter(peakSquareSum: Float, sampleCount: Int) {
        let rms = sqrtf(peakSquareSum / Float(sampleCount))
        // Perceptual boost for meter visibility (clamp 0...1)
        let scaled = min(powf(rms * 2.2, 0.7), 1.0)
        // Fast attack, smooth release
        let alpha: Float = scaled > smoothedLevel ? 0.5 : 0.15
        smoothedLevel += (scaled - smoothedLevel) * alpha
        if smoothedLevel < 0.002 {
            smoothedLevel = 0.0
        }
        meterLevelBits.store(smoothedLevel.bitPattern, ordering: .relaxed)
    }
}
