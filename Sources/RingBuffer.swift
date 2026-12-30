import Foundation
import os.lock

/// Thread-safe Float wrapper compatible with macOS 11.0+ (arm64 & x86_64).
final class LockedFloat: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var _value: Float

    init(_ initial: Float = 0) {
        self._value = initial
    }

    var value: Float {
        get {
            os_unfair_lock_lock(&lock)
            let v = _value
            os_unfair_lock_unlock(&lock)
            return v
        }
        set {
            os_unfair_lock_lock(&lock)
            _value = newValue
            os_unfair_lock_unlock(&lock)
        }
    }
}

/// Thread-safe Int wrapper compatible with macOS 11.0+ (arm64 & x86_64).
final class LockedInt: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var _value: Int

    init(_ initial: Int = 0) {
        self._value = initial
    }

    var value: Int {
        get {
            os_unfair_lock_lock(&lock)
            let v = _value
            os_unfair_lock_unlock(&lock)
            return v
        }
        set {
            os_unfair_lock_lock(&lock)
            _value = newValue
            os_unfair_lock_unlock(&lock)
        }
    }
}

/// Single-Producer Single-Consumer stereo Float32 ring buffer.
/// Compatible with macOS 11.0+ on both Apple Silicon (arm64) and Intel (x86_64).
final class StereoRingBuffer: @unchecked Sendable {
    private let capacityFrames: Int
    private let capacityMask: Int
    private let storage: UnsafeMutablePointer<Float>

    private var lock = os_unfair_lock()
    private var writeIndex: Int = 0
    private var readIndex: Int = 0

    // Target and max fill levels to absorb USB / Built-in / Bluetooth clock drift and bursts
    private let targetFrames: Int
    private let maxFrames: Int

    init(sampleRate: Double = 48000.0, isBluetooth: Bool = false) {
        // Power-of-two capacity (~680ms at 48kHz -> 32768 frames)
        self.capacityFrames = 32768
        self.capacityMask = 32768 - 1
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: 32768 * 2)
        self.storage.initialize(repeating: 0, count: 32768 * 2)

        // Bluetooth A2DP delivers larger bursty IO buffers, so give it extra headroom
        if isBluetooth {
            self.targetFrames = max(1024, Int(sampleRate * 0.045))
            self.maxFrames = max(4096, Int(sampleRate * 0.160))
        } else {
            self.targetFrames = max(512, Int(sampleRate * 0.022))
            self.maxFrames = max(3072, Int(sampleRate * 0.080))
        }
    }

    deinit {
        storage.deallocate()
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        readIndex = writeIndex
        os_unfair_lock_unlock(&lock)
    }

    /// Producer (called from capture IOProc): writes interleaved stereo Float32 frames.
    func writeInterleaved(_ src: UnsafePointer<Float>, frameCount: Int) {
        os_unfair_lock_lock(&lock)
        let w = writeIndex
        let r = readIndex
        let availableSpace = capacityFrames - (w - r)
        let toWrite = min(frameCount, availableSpace)
        if toWrite > 0 {
            let start = w & capacityMask
            let firstPart = min(toWrite, capacityFrames - start)
            memcpy(storage.advanced(by: start * 2), src, firstPart * 2 * MemoryLayout<Float>.size)

            let secondPart = toWrite - firstPart
            if secondPart > 0 {
                memcpy(storage, src.advanced(by: firstPart * 2), secondPart * 2 * MemoryLayout<Float>.size)
            }
            writeIndex = w + toWrite
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Producer (called from capture IOProc): writes non-interleaved stereo Float32 frames.
    func writeNonInterleaved(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        os_unfair_lock_lock(&lock)
        let w = writeIndex
        let r = readIndex
        let availableSpace = capacityFrames - (w - r)
        let toWrite = min(frameCount, availableSpace)
        if toWrite > 0 {
            for i in 0..<toWrite {
                let idx = ((w + i) & capacityMask) * 2
                storage[idx] = left[i]
                storage[idx + 1] = right[i]
            }
            writeIndex = w + toWrite
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Consumer (called from Output AUHAL render callback): reads interleaved stereo Float32 frames with gain.
    func readInterleaved(into dst: UnsafeMutablePointer<Float>, frameCount: Int, gain: Float) {
        os_unfair_lock_lock(&lock)
        var r = readIndex
        let w = writeIndex
        var available = w - r

        // If clock drift caused buffer to grow too large, trim back toward targetFrames
        if available > maxFrames {
            let excess = available - targetFrames
            r += excess
            available = targetFrames
        }

        if available < frameCount {
            let toRead = max(0, available)
            if toRead > 0 {
                copyWithGain(from: r, count: toRead, into: dst, gain: gain)
                readIndex = r + toRead
            }
            os_unfair_lock_unlock(&lock)

            let remainingSamples = (frameCount - toRead) * 2
            if remainingSamples > 0 {
                memset(dst.advanced(by: toRead * 2), 0, remainingSamples * MemoryLayout<Float>.size)
            }
            return
        }

        copyWithGain(from: r, count: frameCount, into: dst, gain: gain)
        readIndex = r + frameCount
        os_unfair_lock_unlock(&lock)
    }

    @inline(__always)
    private func copyWithGain(from startFrame: Int, count: Int, into dst: UnsafeMutablePointer<Float>, gain: Float) {
        if gain == 0 {
            memset(dst, 0, count * 2 * MemoryLayout<Float>.size)
            return
        }
        for i in 0..<count {
            let idx = ((startFrame + i) & capacityMask) * 2
            dst[i * 2] = storage[idx] * gain
            dst[i * 2 + 1] = storage[idx + 1] * gain
        }
    }
}
