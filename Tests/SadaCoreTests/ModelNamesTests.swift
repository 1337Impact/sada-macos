import XCTest

@testable import SadaCore

final class ModelNamesTests: XCTestCase {
    func testDisplayNames() {
        XCTAssertEqual(ModelNames.displayName(for: "gemini-3.5-flash-lite"), "Gemini 3.5 Flash-Lite")
        XCTAssertEqual(ModelNames.displayName(for: "gemini-transcribe-live-1"), "Gemini Transcribe Live 1")
        XCTAssertEqual(ModelNames.displayName(for: "gemini-helium"), "Gemini Helium")
        XCTAssertEqual(ModelNames.displayName(for: "gpt-4o-mini-transcribe"), "GPT-4o Mini Transcribe")
        XCTAssertEqual(ModelNames.displayName(for: "whisper-large-v3-turbo"), "Whisper Large v3 Turbo")
        XCTAssertEqual(ModelNames.displayName(for: "models/whisper-1"), "Whisper 1")
        XCTAssertEqual(ModelNames.displayName(for: ""), "")
    }
}
