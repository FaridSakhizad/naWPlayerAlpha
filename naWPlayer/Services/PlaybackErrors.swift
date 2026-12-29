import Foundation

enum PlaybackState: Equatable {
    case idle
    case loading
    case playing
    case paused
    case stopped
    case failed
}

enum PlaybackFailureReason: Equatable {
    case audioSessionUnavailable
    case missingStore
    case missingFile
    case emptyFile
    case unsupportedOrDamagedFile
    case cloudDownloadFailed
    case audioOutputUnavailable
    case accessDenied
    case linkedFileMissing

    var message: String {
        switch self {
        case .audioSessionUnavailable:
            "Audio playback is temporarily unavailable."
        case .missingStore:
            "Playback is not ready yet. Please try again."
        case .missingFile:
            "The audio file is missing from the app."
        case .linkedFileMissing:
            "The audio file was deleted or moved."
        case .accessDenied:
            "No permission to read this file. Select it again with Select Tracks or Select Folder With Tracks."
        case .audioOutputUnavailable:
            "Couldn't start audio. Another app may be using it. Please try again."
        case .emptyFile:
            "The audio file has no playable samples."
        case .unsupportedOrDamagedFile:
            "Could not play this track. The file may be unsupported, damaged, or unavailable."
        case .cloudDownloadFailed:
            "Couldn't download this track from iCloud. Check your connection and try again."
        }
    }
}

enum PlaybackError: LocalizedError {
    case missingFile
    case linkedFileUnavailable
    /// The file exists, but the system doesn't let us read it (lost access rights).
    case accessDenied
    /// The linked file is in iCloud but not on the device (iOS may evict it to free space).
    case needsDownload
    case emptyFile
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .missingFile:
            "The audio file is missing from the app sandbox."
        case .linkedFileUnavailable:
            "The linked audio file is unavailable."
        case .accessDenied:
            "No permission to read the audio file."
        case .needsDownload:
            "The track is in iCloud and needs to be downloaded."
        case .emptyFile:
            "The audio file has no playable samples."
        case .unsupportedFormat:
            "The audio file format is unsupported."
        }
    }
}

struct PlaybackFailureMapper {
    static func reason(for error: Error) -> PlaybackFailureReason {
        if let playbackError = error as? PlaybackError {
            switch playbackError {
            case .missingFile:
                return .missingFile
            case .linkedFileUnavailable:
                return .linkedFileMissing
            case .accessDenied:
                return .accessDenied
            case .needsDownload:
                return .cloudDownloadFailed
            case .emptyFile:
                return .emptyFile
            case .unsupportedFormat:
                return .unsupportedOrDamagedFile
            }
        }
        if let codecError = error as? AudioCodecError {
            switch codecError {
            case .emptyFile:
                return .emptyFile
            case .unsupportedExtension, .noCodec, .invalidFormat:
                return .unsupportedOrDamagedFile
            }
        }
        if let engineError = error as? AudioEngineServiceError {
            switch engineError {
            case .emptyFile:
                return .emptyFile
            case .engineStartFailed:
                return .audioOutputUnavailable
            }
        }
        return .unsupportedOrDamagedFile
    }

    static func shouldSilentlySkip(_ error: Error) -> Bool {
        guard let playbackError = error as? PlaybackError else {
            return false
        }
        switch playbackError {
        case .missingFile, .linkedFileUnavailable:
            return true
        case .needsDownload, .accessDenied, .emptyFile, .unsupportedFormat:
            return false
        }
    }
}
