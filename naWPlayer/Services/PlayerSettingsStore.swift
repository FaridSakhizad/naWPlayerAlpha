import Foundation

struct EQSettings {
    var isEnabled: Bool
    var preset: EQPreset
    var gains: [Float]
}

/// UserDefaults keys read directly by views through `@AppStorage`.
enum TrackListSettingKey {
    /// Bool, default true: the play/pause button at the end of each track row.
    static let showsPlayButton = "trackListShowsPlayButton"
    /// Bool, default false: one tap plays a track instead of two.
    static let playsOnSingleTap = "trackListPlaysOnSingleTap"
}

struct PlayerSettingsStore {
    private enum Key {
        static let equalizerEnabled = "equalizerEnabled"
        static let eqPreset = "eqPreset"
        static let eqGains = "eqGains"
        static let playerVolume = "playerVolume"
        static let defaultImportMode = "defaultImportMode"
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func loadEQSettings() -> EQSettings {
        let isEnabled = userDefaults.object(forKey: Key.equalizerEnabled) as? Bool ?? true
        let preset = userDefaults
            .string(forKey: Key.eqPreset)
            .flatMap(EQPreset.init(rawValue:)) ?? .flat
        let savedGains = userDefaults.array(forKey: Key.eqGains) as? [Float]
        let gains: [Float]
        if let savedGains, savedGains.count == EQPreset.bandFrequencies.count {
            gains = savedGains
        } else {
            gains = preset.gains
        }
        return EQSettings(isEnabled: isEnabled, preset: preset, gains: gains)
    }

    func saveEQEnabled(_ isEnabled: Bool) {
        userDefaults.set(isEnabled, forKey: Key.equalizerEnabled)
    }

    func saveEQPreset(_ preset: EQPreset, gains: [Float]) {
        userDefaults.set(preset.rawValue, forKey: Key.eqPreset)
        userDefaults.set(gains, forKey: Key.eqGains)
    }

    /// Builds before December 2026 had an in-app volume slider and saved its level.
    func removeLegacyVolume() {
        userDefaults.removeObject(forKey: Key.playerVolume)
    }

    func loadDefaultImportMode() -> DocumentImportService.ImportMode {
        userDefaults
            .string(forKey: Key.defaultImportMode)
            .flatMap(DocumentImportService.ImportMode.init(rawValue:)) ?? .linkInPlace
    }

    func saveDefaultImportMode(_ mode: DocumentImportService.ImportMode) {
        userDefaults.set(mode.rawValue, forKey: Key.defaultImportMode)
    }
}
