@testable import AppCore
import Testing

/// M9: the accent's text on the Mac's buttons reads at 4.5:1 or better, for every accent, in light and dark mode.
struct AccentContrastTests {
    @Test func knownRatios() {
        #expect(abs(AccentContrast.ratio(0x000000, 0xFFFFFF) - 21) < 0.01)
        #expect(abs(AccentContrast.ratio(0xFFFFFF, 0xFFFFFF) - 1) < 0.01)
        // The bug: an accent on its own colour.
        #expect(AccentContrast.ratio(0x8B5CF6, 0x8B5CF6) < 1.01)
    }

    @Test(arguments: AppearanceModel.Accent.allCases)
    func labelOnNeutralGlassReads(_ accent: AppearanceModel.Accent) {
        // The worst backdrop of each mode, and the page colours either side of it.
        for backdrop: UInt32 in [AccentContrast.lightBackdrop, 0xF2F2F7, 0xFFFFFF] {
            #expect(AccentContrast.ratio(accent.labelHex(dark: false), backdrop) >= 4.5)
        }
        for backdrop: UInt32 in [AccentContrast.darkBackdrop, 0x181818, 0x000000] {
            #expect(AccentContrast.ratio(accent.labelHex(dark: true), backdrop) >= 4.5)
        }
    }

    @Test(arguments: AppearanceModel.Accent.allCases)
    func whiteOnSolidFillReads(_ accent: AppearanceModel.Accent) {
        #expect(AccentContrast.ratio(0xFFFFFF, accent.fillHexUnderWhite) >= 4.5)
    }

    @Test func aReadableAccentIsLeftAlone() {
        // Yellow on a dark backdrop already reads; it isn't shaded.
        #expect(AppearanceModel.Accent.yellow.labelHex(dark: true) == 0xFFCC00)
    }
}
