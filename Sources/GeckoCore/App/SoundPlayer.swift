import AppKit
import Foundation

public enum SoundPlayer {
    /// Ensures a pleasant crisp shutter WAV exists at `~/.gecko/sound/snip.wav` for default playback.
    public static var defaultSoundPath: String {
        let dir = GeckoLogger.shared.baseDirectoryURL.appendingPathComponent("sound", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wavURL = dir.appendingPathComponent("snip.wav")
        if !FileManager.default.fileExists(atPath: wavURL.path) {
            writeSynthesizedShutterWAV(to: wavURL)
        }
        return (wavURL.path as NSString).abbreviatingWithTildeInPath
    }

    @MainActor
    public static func play(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: expanded),
           let sound = NSSound(contentsOfFile: expanded, byReference: true) {
            sound.play()
        } else if let fallback = NSSound(named: NSSound.Name("Tink")) {
            fallback.play()
        }
    }

    /// Generates a tiny 60ms crisp camera click WAV file (16-bit PCM 44.1kHz mono).
    private static func writeSynthesizedShutterWAV(to url: URL) {
        let sampleRate: Int = 44100
        let durationSeconds: Double = 0.055
        let numSamples = Int(Double(sampleRate) * durationSeconds)
        var pcm = [Int16](repeating: 0, count: numSamples)

        for i in 0..<numSamples {
            let t = Double(i) / Double(sampleRate)
            let env = exp(-t * 85.0)
            let click1 = sin(2.0 * .pi * 1650.0 * t) * 0.65
            let click2 = sin(2.0 * .pi * 3100.0 * t) * 0.35
            let sample = max(-1.0, min(1.0, (click1 + click2) * env * 0.45))
            pcm[i] = Int16(sample * Double(Int16.max))
        }

        let dataSize = UInt32(numSamples * 2)
        let chunkSize = 36 + dataSize
        var wav = Data()
        wav.append(contentsOf: "RIFF".utf8)
        wav.append(littleEndianBytes(chunkSize))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(littleEndianBytes(UInt32(16)))     // Subchunk1Size
        wav.append(littleEndianBytes(UInt16(1)))      // AudioFormat PCM
        wav.append(littleEndianBytes(UInt16(1)))      // NumChannels = 1
        wav.append(littleEndianBytes(UInt32(sampleRate)))
        wav.append(littleEndianBytes(UInt32(sampleRate * 2))) // ByteRate
        wav.append(littleEndianBytes(UInt16(2)))      // BlockAlign
        wav.append(littleEndianBytes(UInt16(16)))     // BitsPerSample
        wav.append(contentsOf: "data".utf8)
        wav.append(littleEndianBytes(dataSize))
        for s in pcm {
            wav.append(littleEndianBytes(UInt16(bitPattern: s)))
        }
        try? wav.write(to: url, options: .atomic)
    }

    private static func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }
}
