import XCTest
@testable import naWPlayer

final class AudioFormatInfoTests: XCTestCase {
    func testLosslessSummaryShowsBitDepthAndBitrate() {
        let info = AudioFormatInfo(codec: "FLAC", sampleRate: 44_100, channels: 2, bitDepth: 16, bitrateKbps: 912)
        XCTAssertEqual(info.summary, "FLAC · 44.1 kHz · 16-bit · stereo · 912 kbps")
    }

    func testLossySummaryHasNoBitDepth() {
        let info = AudioFormatInfo(codec: "MP3", sampleRate: 48_000, channels: 1, bitDepth: nil, bitrateKbps: 128)
        XCTAssertEqual(info.summary, "MP3 · 48 kHz · mono · 128 kbps")
    }

    func testUnknownBitrateIsLeftOut() {
        let info = AudioFormatInfo(codec: "WAV", sampleRate: 96_000, channels: 6, bitDepth: 24, bitrateKbps: nil)
        XCTAssertEqual(info.summary, "WAV · 96 kHz · 24-bit · 6 ch")
    }

    func testSampleRateFormatting() {
        XCTAssertEqual(AudioFormatInfo.formatSampleRate(44_100), "44.1 kHz")
        XCTAssertEqual(AudioFormatInfo.formatSampleRate(88_200), "88.2 kHz")
        XCTAssertEqual(AudioFormatInfo.formatSampleRate(48_000), "48 kHz")
        XCTAssertEqual(AudioFormatInfo.formatSampleRate(192_000), "192 kHz")
    }
}
