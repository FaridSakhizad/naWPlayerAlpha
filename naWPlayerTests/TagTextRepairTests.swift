import XCTest
@testable import naWPlayer

final class TagTextRepairTests: XCTestCase {
    private let windows1251 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue))
    )

    /// What a Windows-1251 tag looks like after being decoded as Latin-1.
    private func mojibake(_ text: String) -> String {
        String(data: text.data(using: windows1251)!, encoding: .isoLatin1)!
    }

    func testRepairsCyrillicMojibake() {
        for original in ["Мумий Тролль", "Я любовь", "Кино — Группа крови", "Ёлка", "Земфира", "ДДТ"] {
            XCTAssertEqual(TagTextRepair.repair(mojibake(original)), original, original)
        }
    }

    func testLeavesWesternNamesAlone() {
        for name in ["Mötley Crüe", "Beyoncé", "Sigur Rós", "Été", "Björk", "Ólafur Arnalds",
                     "Café del Mar", "Señor Coconut", "Måneskin", "Chloé et Zoé à Paris", "Žižek"] {
            XCTAssertEqual(TagTextRepair.repair(name), name, name)
        }
    }

    func testLeavesCorrectCyrillicAndPlainTextAlone() {
        for text in ["Я любовь", "Radio Protector", "65daysofstatic", "Unknown Album", ""] {
            XCTAssertEqual(TagTextRepair.repair(text), text, text)
        }
    }

    func testShortFieldIsRepairedWhenAnotherFieldOfTheTrackIsMojibake() {
        let repaired = TagTextRepair.repair(title: mojibake("Я любовь"), artist: mojibake("7Б"), album: "Unknown Album")
        XCTAssertEqual(repaired.title, "Я любовь")
        XCTAssertEqual(repaired.artist, "7Б")
        XCTAssertEqual(repaired.album, "Unknown Album")
    }

    func testShortFieldAloneIsNotGuessed() {
        // "7Á" on its own could be real Latin text; without context we keep it.
        let repaired = TagTextRepair.repair(title: "Song", artist: mojibake("7Б"), album: "Album")
        XCTAssertEqual(repaired.artist, mojibake("7Б"))
    }

    @MainActor
    func testExistingLibraryIsRepairedOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TagTextRepairTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = LibraryStore(directory: directory)
        store.addTracks([AudioTrack(
            title: mojibake("Я любовь"),
            artist: mojibake("7Б"),
            storageLocation: .sandbox(fileName: "a.mp3")
        )])

        let reloaded = LibraryStore(directory: directory)
        XCTAssertEqual(reloaded.tracks.first?.title, "Я любовь")
        XCTAssertEqual(reloaded.tracks.first?.artist, "7Б")
    }
}

final class TagTextUTF8RepairTests: XCTestCase {
    /// What a UTF-8 tag looks like after being decoded as Latin-1 / Windows-1252.
    private func latin1Mojibake(_ text: String) -> String {
        String(data: text.data(using: .utf8)!, encoding: .isoLatin1)!
    }

    private func cp1252Mojibake(_ text: String) -> String {
        String(data: text.data(using: .utf8)!, encoding: .windowsCP1252)!
    }

    func testRepairsUTF8ReadAsLatin1InAnyLanguage() {
        for original in ["Beyoncé", "Mötley Crüe", "Я любовь", "東京事変", "Sigur Rós", "Ελληνικά"] {
            XCTAssertEqual(TagTextRepair.repair(latin1Mojibake(original)), original, original)
        }
    }

    func testRepairsUTF8ReadAsWindows1252() {
        // "Я любовь" in UTF-8 has bytes 0x8C and 0x8E, which Windows-1252 shows as Œ and Ž.
        let original = "Я любовь"
        XCTAssertEqual(TagTextRepair.repair(cp1252Mojibake(original)), original)
    }

    func testLeavesCorrectTextAlone() {
        for text in ["Beyoncé", "Mötley Crüe", "Björk", "Я любовь", "東京事変", "Radio Protector"] {
            XCTAssertEqual(TagTextRepair.repairUTF8Mojibake(text), text, text)
        }
    }

    func testTrackRepairFixesEachFieldOnItsOwn() {
        let repaired = TagTextRepair.repair(
            title: latin1Mojibake("Café"),
            artist: "Plain Artist",
            album: latin1Mojibake("東京")
        )
        XCTAssertEqual(repaired.title, "Café")
        XCTAssertEqual(repaired.artist, "Plain Artist")
        XCTAssertEqual(repaired.album, "東京")
    }
}

final class TagWhitespaceTests: XCTestCase {
    func testTrimsAndCollapsesWhitespace() {
        XCTAssertEqual(TagTextRepair.tidyWhitespace(" Infinity"), "Infinity")
        XCTAssertEqual(TagTextRepair.tidyWhitespace("  Depeche   Mode \t"), "Depeche Mode")
        XCTAssertEqual(TagTextRepair.tidyWhitespace("Kino\u{0}\u{0}"), "Kino")
        XCTAssertEqual(TagTextRepair.tidyWhitespace("\u{FEFF}Zемфира\u{200B}"), "Zемфира")
        XCTAssertEqual(TagTextRepair.tidyWhitespace("   "), "")
    }

    func testTrackRepairTidiesAllFields() {
        let repaired = TagTextRepair.repair(title: " Song ", artist: " Depeche Mode ", album: "Album\u{0}")
        XCTAssertEqual(repaired.title, "Song")
        XCTAssertEqual(repaired.artist, "Depeche Mode")
        XCTAssertEqual(repaired.album, "Album")
    }
}
