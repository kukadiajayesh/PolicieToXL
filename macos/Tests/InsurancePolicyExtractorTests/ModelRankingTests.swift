import XCTest
@testable import InsurancePolicyExtractor

final class ModelRankingTests: XCTestCase {

    func testFiltersOutNonExtractionModels() {
        let input = [
            GeminiModelInfo(name: "gemini-2.5-flash"),
            GeminiModelInfo(name: "text-embedding-004"),
            GeminiModelInfo(name: "gemma-3-27b-it"),
            GeminiModelInfo(name: "gemini-2.5-flash-preview-tts"),
            GeminiModelInfo(name: "gemini-2.0-flash-live-001"),
            GeminiModelInfo(name: "gemini-2.5-flash-image-preview")
        ]

        let ranked = GeminiModelRanker.rank(input)
        XCTAssertEqual(ranked.map(\.name), ["gemini-2.5-flash"])
        XCTAssertTrue(ranked[0].isRecommended)
    }

    func testRanksLatestVersionFirstAndMarksTopRecommended() {
        let input = [
            GeminiModelInfo(name: "gemini-1.5-flash"),
            GeminiModelInfo(name: "gemini-2.0-flash"),
            GeminiModelInfo(name: "gemini-2.5-flash-lite"),
            GeminiModelInfo(name: "gemini-2.5-pro"),
            GeminiModelInfo(name: "gemini-2.5-flash"),
            GeminiModelInfo(name: "gemini-2.5-flash-preview-05-20"),
            GeminiModelInfo(name: "gemini-3.0-flash")
        ]

        let ranked = GeminiModelRanker.rank(input)
        XCTAssertEqual(ranked.map(\.name), [
            "gemini-3.0-flash",
            "gemini-2.5-flash",
            "gemini-2.5-flash-preview-05-20",
            "gemini-2.5-pro",
            "gemini-2.5-flash-lite",
            "gemini-2.0-flash",
            "gemini-1.5-flash"
        ])
        XCTAssertTrue(ranked[0].isRecommended)
        XCTAssertFalse(ranked[1].isRecommended)
    }

    func testFallbackChainStartsWithPreferredThenNextLatest() {
        let discovered = GeminiModelRanker.rank([
            GeminiModelInfo(name: "gemini-2.0-flash"),
            GeminiModelInfo(name: "gemini-3.0-flash"),
            GeminiModelInfo(name: "gemini-2.5-flash")
        ])

        // Auto mode (nil/empty preferred) starts with latest discovered model
        let autoChain = GeminiModelRanker.buildFallbackChain(preferred: "", discovered: discovered)
        XCTAssertEqual(Array(autoChain.prefix(3)), [
            "gemini-3.0-flash",
            "gemini-2.5-flash",
            "gemini-2.0-flash"
        ])

        // Explicit preferred model comes first, then next latest without duplicates
        let customChain = GeminiModelRanker.buildFallbackChain(preferred: "gemini-2.5-flash", discovered: discovered)
        XCTAssertEqual(Array(customChain.prefix(3)), [
            "gemini-2.5-flash",
            "gemini-3.0-flash",
            "gemini-2.0-flash"
        ])
        XCTAssertEqual(Set(customChain).count, customChain.count)
    }
}
