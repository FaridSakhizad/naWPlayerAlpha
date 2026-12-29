import AVFoundation
import Foundation

struct PlayableAudioFile {
    let file: AVAudioFile
    let format: AVAudioFormat

    var frameLength: AVAudioFramePosition {
        file.length
    }
}

protocol AudioCodec {
    var id: String { get }
    var supportedFormats: Set<AudioFileFormat> { get }

    func canHandle(format: AudioFileFormat) -> Bool
    func openPlayableFile(at url: URL) throws -> PlayableAudioFile
    func validateFile(at url: URL) throws
}

extension AudioCodec {
    func canHandle(format: AudioFileFormat) -> Bool {
        supportedFormats.contains(format)
    }

    func validateFile(at url: URL) throws {
        let playable = try openPlayableFile(at: url)
        guard playable.frameLength > 0 else {
            throw AudioCodecError.emptyFile
        }
    }
}

enum AudioCodecError: LocalizedError {
    case unsupportedExtension(String)
    case noCodec(AudioFileFormat)
    case emptyFile
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            "No audio format is registered for .\(ext)."
        case .noCodec(let format):
            "No codec is registered for .\(format.fileExtension)."
        case .emptyFile:
            "The audio file has no playable samples."
        case .invalidFormat:
            "The audio file format is invalid or unsupported."
        }
    }
}

struct NativeAVAudioCodec: AudioCodec {
    let id = "native-avfoundation"
    let supportedFormats: Set<AudioFileFormat> = [
        .mp3,
        .m4a,
        .aac,
        .wav,
        .aiff,
        .aif,
        .caf,
        .au,
        .flac
    ]

    func openPlayableFile(at url: URL) throws -> PlayableAudioFile {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            // Tell "we may not read this file" apart from "this isn't valid audio".
            if Self.isPermissionError(error) {
                throw PlaybackError.accessDenied
            }
            throw error
        }
        let format = file.processingFormat
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioCodecError.invalidFormat
        }
        return PlayableAudioFile(file: file, format: format)
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            return error.code == NSFileReadNoPermissionError
        case NSPOSIXErrorDomain:
            return error.code == Int(EPERM) || error.code == Int(EACCES)
        case NSOSStatusErrorDomain:
            return error.code == Int(kAudioFilePermissionsError)
        default:
            return false
        }
    }
}

struct AudioCodecRegistry {
    static let shared = AudioCodecRegistry(codecs: [
        NativeAVAudioCodec()
    ])

    let codecs: [AudioCodec]

    var supportedFormats: [AudioFileFormat] {
        let formats = Set(codecs.flatMap(\.supportedFormats))
        return AudioFileFormat.allCases.filter { formats.contains($0) }
    }

    func codec(for url: URL) throws -> AudioCodec {
        let ext = url.pathExtension.lowercased()
        guard let format = AudioFileFormat(rawValue: ext) else {
            throw AudioCodecError.unsupportedExtension(ext.isEmpty ? "unknown" : ext)
        }
        guard let codec = codecs.first(where: { $0.canHandle(format: format) }) else {
            throw AudioCodecError.noCodec(format)
        }
        return codec
    }

    func openPlayableFile(at url: URL) throws -> PlayableAudioFile {
        try codec(for: url).openPlayableFile(at: url)
    }

    func validateFile(at url: URL) throws {
        try codec(for: url).validateFile(at: url)
    }
}

/// What Winamp showed next to the title: codec, sample rate, bit depth, channels and
/// bitrate. Read once per track from the file being played (no extra decoding).
struct AudioFormatInfo: Equatable, Sendable {
    let codec: String
    let sampleRate: Double
    let channels: Int
    /// Source bit depth; known for PCM and lossless formats only.
    let bitDepth: Int?
    /// Average bitrate (file size over duration): what Winamp showed for VBR files.
    let bitrateKbps: Int?

    /// e.g. "FLAC · 44.1 kHz · 16-bit · stereo · 912 kbps".
    var summary: String {
        var parts = [codec, Self.formatSampleRate(sampleRate)]
        if let bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        parts.append(channelDescription)
        if let bitrateKbps {
            parts.append("\(bitrateKbps) kbps")
        }
        return parts.joined(separator: " · ")
    }

    var channelDescription: String {
        switch channels {
        case 1: "mono"
        case 2: "stereo"
        default: "\(channels) ch"
        }
    }

    /// 44100 → "44.1 kHz", 48000 → "48 kHz".
    static func formatSampleRate(_ sampleRate: Double) -> String {
        let kilohertz = sampleRate / 1000
        if kilohertz.rounded() == kilohertz {
            return "\(Int(kilohertz)) kHz"
        }
        return String(format: "%.1f kHz", kilohertz)
    }

    /// Reads the format of an open file. `url` is used for the file size and, for
    /// plain PCM, the container name (WAV, AIFF…).
    static func read(file: AVAudioFile, url: URL) -> AudioFormatInfo {
        let description = file.fileFormat.streamDescription.pointee
        let sampleRate = file.fileFormat.sampleRate
        let channels = Int(file.fileFormat.channelCount)

        let codec: String
        var bitDepth: Int?
        switch description.mFormatID {
        case kAudioFormatMPEGLayer3:
            codec = "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            codec = "AAC"
        case kAudioFormatAppleLossless:
            codec = "ALAC"
            bitDepth = losslessBitDepth(flags: description.mFormatFlags)
        case kAudioFormatFLAC:
            codec = "FLAC"
            bitDepth = losslessBitDepth(flags: description.mFormatFlags)
        case kAudioFormatOpus:
            codec = "Opus"
        case kAudioFormatLinearPCM:
            codec = url.pathExtension.isEmpty ? "PCM" : url.pathExtension.uppercased()
            bitDepth = description.mBitsPerChannel > 0 ? Int(description.mBitsPerChannel) : nil
        default:
            codec = url.pathExtension.isEmpty ? "Audio" : url.pathExtension.uppercased()
        }

        var bitrateKbps: Int?
        let duration = sampleRate > 0 ? Double(file.length) / file.processingFormat.sampleRate : 0
        if
            duration > 0,
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
            size > 0
        {
            bitrateKbps = Int((Double(size) * 8 / duration / 1000).rounded())
        }

        return AudioFormatInfo(
            codec: codec,
            sampleRate: sampleRate,
            channels: channels,
            bitDepth: bitDepth,
            bitrateKbps: bitrateKbps
        )
    }

    /// ALAC and FLAC store the source bit depth in the format flags.
    private static func losslessBitDepth(flags: AudioFormatFlags) -> Int? {
        switch flags {
        case kAppleLosslessFormatFlag_16BitSourceData: 16
        case kAppleLosslessFormatFlag_20BitSourceData: 20
        case kAppleLosslessFormatFlag_24BitSourceData: 24
        case kAppleLosslessFormatFlag_32BitSourceData: 32
        default: nil
        }
    }
}
