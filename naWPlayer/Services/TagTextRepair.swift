import Foundation

/// Repairs tag text that was decoded with the wrong encoding. Two cases:
///
/// 1. UTF-8 decoded as Latin-1 or Windows-1252, in any language: "Ã©" for "é",
///    "Ð¯" for "Я", "æ\u{9D}±äº¬" for "東京". Fixed per field: valid multi-byte UTF-8
///    practically never appears by chance in real Latin-1 text, so this is reliable.
/// 2. Windows-1251 (Cyrillic) decoded as Latin-1, which turns "Мумий Тролль" into
///    "Ìóìèé Òðîëëü". Decided per track, see below.
///
/// Other legacy encodings (Windows-1250, Shift-JIS, GBK…) are not handled yet.
///
/// Old ID3 tags have no reliable way to name their encoding: many Russian-language
/// MP3s store Windows-1251 bytes in frames marked as Latin-1, and AVFoundation then
/// decodes them as Latin-1. The bytes are intact, so re-reading them as Windows-1251
/// restores the text exactly.
///
/// Only text that clearly looks like such mojibake is changed. Real Western names
/// with a few accents ("Mötley Crüe", "Beyoncé", "Sigur Rós") are left alone: they
/// have few accented letters among many plain ones, while mojibake is mostly accented
/// letters.
enum TagTextRepair {
    /// Fewest accented letters a string needs before it can count as mojibake. Very
    /// short strings ("Été") are ambiguous, so they are never changed.
    static let minimumAccentedLetters = 3
    /// Share of letters that must be Latin-1 accented letters (À…ÿ).
    static let minimumAccentedShare = 0.5

    private static let windows1251 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue))
    )

    /// Repairs a track's tags together. Tags of one file were written by one program in
    /// one encoding, so when any field is clearly mojibake, short fields of the same
    /// track are repaired too — "7Á" alone is ambiguous, next to "ß ëþáîâü" it isn't.
    /// Also tidies whitespace (see `tidyWhitespace`), so " Infinity" doesn't sort first.
    static func repair(title: String, artist: String, album: String) -> (title: String, artist: String, album: String) {
        var fields = [title, artist, album].map(repairUTF8Mojibake)
        if fields.contains(where: looksLikeMojibake) {
            fields = fields.map { repairAssumingWindows1251($0) }
        }
        fields = fields.map(tidyWhitespace)
        return (fields[0], fields[1], fields[2])
    }

    /// Trims leading/trailing whitespace, control characters (ID3 tags often end in NUL)
    /// and invisible marks (BOM, zero-width spaces), and collapses inner runs of
    /// whitespace to one space: "  Depeche   Mode\u{0} " → "Depeche Mode".
    static func tidyWhitespace(_ text: String) -> String {
        let invisible: Set<Unicode.Scalar> = ["\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}"]
        var result = ""
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if invisible.contains(scalar) { continue }
            if scalar.properties.isWhitespace || CharacterSet.controlCharacters.contains(scalar) {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.unicodeScalars.append(" ")
                pendingSpace = false
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// The repaired text, or the original if it doesn't look like Windows-1251 mojibake.
    static func repair(_ text: String) -> String {
        let text = repairUTF8Mojibake(text)
        return looksLikeMojibake(text) ? repairAssumingWindows1251(text) : text
    }

    /// UTF-8 bytes that were decoded as Latin-1 or Windows-1252. The original bytes are
    /// recovered and decoded as UTF-8; if they aren't valid UTF-8 (which real Latin-1
    /// text like "Beyoncé" or "Mötley Crüe" never is), the text is left alone.
    static func repairUTF8Mojibake(_ text: String) -> String {
        guard
            text.unicodeScalars.contains(where: { $0.value >= 0x80 }),
            let bytes = latinBytes(of: text),
            let decoded = String(data: bytes, encoding: .utf8),
            decoded != text
        else {
            return text
        }
        return decoded
    }

    /// Re-reads Latin-1 text as Windows-1251 if it has any accented letters and the
    /// result is mostly Cyrillic; otherwise returns the text unchanged.
    private static func repairAssumingWindows1251(_ text: String) -> String {
        guard
            text.unicodeScalars.allSatisfy({ $0.value <= 0xFF }),
            text.unicodeScalars.contains(where: { (0xC0...0xFF).contains($0.value) || $0.value == 0xA8 || $0.value == 0xB8 }),
            let bytes = latinBytes(of: text),
            let decoded = String(data: bytes, encoding: windows1251)
        else {
            return text
        }
        return cyrillicShare(of: decoded) >= minimumAccentedShare ? decoded : text
    }

    static func looksLikeMojibake(_ text: String) -> Bool {
        var letters = 0
        var accented = 0
        for scalar in text.unicodeScalars {
            // Anything beyond Latin-1 means the text was decoded some other way.
            guard scalar.value <= 0xFF else { return false }
            guard CharacterSet.letters.contains(scalar) else { continue }
            letters += 1
            // À…ÿ without × and ÷, plus ¨ and ¸ (Windows-1251 Ё and ё decoded as Latin-1).
            if (0xC0...0xFF).contains(scalar.value) || scalar.value == 0xA8 || scalar.value == 0xB8 {
                accented += 1
            }
        }
        guard accented >= minimumAccentedLetters, letters > 0 else { return false }
        return Double(accented) / Double(letters) >= minimumAccentedShare
    }

    /// The original bytes, assuming the text was decoded as Latin-1 (or Windows-1252,
    /// which differs only in 0x80–0x9F).
    private static func latinBytes(of text: String) -> Data? {
        text.data(using: .isoLatin1) ?? text.data(using: .windowsCP1252)
    }

    private static func cyrillicShare(of text: String) -> Double {
        var letters = 0
        var cyrillic = 0
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            letters += 1
            if (0x0400...0x04FF).contains(scalar.value) {
                cyrillic += 1
            }
        }
        return letters == 0 ? 0 : Double(cyrillic) / Double(letters)
    }
}
