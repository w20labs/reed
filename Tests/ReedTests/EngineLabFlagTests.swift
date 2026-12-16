import XCTest
@testable import Reed

/// Pins the engine contract. Since 2026-12-14 a build cut from main
/// recognizes with Parakeet Ultra by default (v3 from 2026-08-29), with v3
/// serving an install that has it until Ultra is proven; another variant
/// name pins it. There is no other engine: the `off` pin that once meant
/// WhisperKit is an unknown value now (2026-09-06), and an unknown value
/// pins nothing. The
/// capture lab (UsageLog + engine switcher UI) was removed for release
/// (2026-08-24).
final class EngineLabFlagTests: XCTestCase {
    private var savedParakeet: Any?

    override func setUp() {
        super.setUp()
        savedParakeet = UserDefaults.standard.object(forKey: ParakeetFlag.key)
        UserDefaults.standard.removeObject(forKey: ParakeetFlag.key)
    }

    override func tearDown() {
        if let savedParakeet {
            UserDefaults.standard.set(savedParakeet, forKey: ParakeetFlag.key)
        }
        super.tearDown()
    }

    func testParakeetUltraIsTheDefaultAndV3TheLegacy() {
        XCTAssertEqual(ParakeetFlag.defaultVariant, "ultra")
        XCTAssertEqual(ParakeetFlag.legacyVariant, "v3")
        XCTAssertNil(ParakeetFlag.pinned)
        let unpinned = ParakeetFlag.variant
        XCTAssertTrue([ParakeetFlag.defaultVariant, ParakeetFlag.legacyVariant].contains(unpinned),
                      "unpinned, only the default or the legacy model it replaces can run")
    }

    /// The upgrade's resolver: the default once proven, the legacy model
    /// while it is on disk and the default is not, the default otherwise.
    func testResolverKeepsTheLegacyModelUntilTheDefaultIsProven() {
        XCTAssertEqual(ParakeetFlag.resolve(defaultReady: false, legacyInstalled: false), "ultra", "fresh install")
        XCTAssertEqual(ParakeetFlag.resolve(defaultReady: false, legacyInstalled: true), "v3", "upgrading: v3 serves")
        XCTAssertEqual(ParakeetFlag.resolve(defaultReady: true, legacyInstalled: true), "ultra", "swapped in")
        XCTAssertEqual(ParakeetFlag.resolve(defaultReady: true, legacyInstalled: false), "ultra", "upgraded")
    }

    func testAnotherVariantSelectsItAndTheRetiredOffPinIsJustUnknown() {
        UserDefaults.standard.set("ctc110m", forKey: ParakeetFlag.key)
        XCTAssertEqual(ParakeetFlag.variant, "ctc110m")
        UserDefaults.standard.set("off", forKey: ParakeetFlag.key)
        XCTAssertNil(ParakeetFlag.pinned, "no engine is behind `off` any more: Parakeet runs")
        UserDefaults.standard.set("", forKey: ParakeetFlag.key)
        XCTAssertNil(ParakeetFlag.pinned, "an empty value pins nothing")
    }

    /// Review 2026-09-01: an unknown name used to load v3 while every log and
    /// bench reported the made-up label. The label must be the model that runs.
    func testUnknownVariantPinsNothingAndRunsUnderTheRealName() {
        for typo in ["v33", "V3", "Ultra", "parakeet", "ctc"] {
            UserDefaults.standard.set(typo, forKey: ParakeetFlag.key)
            XCTAssertNil(ParakeetFlag.pinned, typo)
            XCTAssertNotEqual(ParakeetFlag.variant, typo)
        }
        for variant in ParakeetFlag.supportedVariants {
            UserDefaults.standard.set(variant, forKey: ParakeetFlag.key)
            XCTAssertEqual(ParakeetFlag.variant, variant)
        }
        XCTAssertTrue(ParakeetFlag.supportedVariants.contains(ParakeetFlag.defaultVariant))
    }
}
