@testable import AppCore
import Testing

/// M12 (D343, D344): the Mac's one cover background keeps the window's light texts readable over any cover, and
/// leaves a picture that reads anyway as the full player showed it.
struct WindowWashShadeTests {
    /// The worst covers: white, black, saturated primaries and their mixes, greys, a pale yellow.
    nonisolated static let covers: [UInt32] = [
        0xFFFFFF, 0x000000, 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0x00FFFF, 0xFF00FF, 0x808080, 0xC0C0C0, 0xFFF4B0, 0x7FB2FF,
    ]
    /// The scrim follows the cover's brightness (`CoverLuminance`): from a dark cover's to a white one's.
    nonisolated static let brightnesses: [Double] = [0, 0.2, 0.5, 0.8, 1]

    @Test(arguments: covers, brightnesses)
    func theTextsReadOverAnyCover(_ cover: UInt32, _ brightness: Double) {
        let stops = WindowWashShade.stops(brightness: brightness)
        let held = WindowWashShade.limited(cover, scrim: WindowWashShade.weakest(brightness: brightness))
        for scrim in [stops.top, stops.middle, stops.bottom] {
            let seen = WindowWashShade.shaded(held, scrim: scrim)
            for ink in WindowWashShade.inks {
                #expect(WindowWashShade.ratio(ink, over: seen) >= ink.minimum)
            }
        }
    }

    @Test func aPictureThatReadsIsLeftAsItWas() {
        // Dark and middling parts of a cover: exactly the full player's picture.
        for pixel: UInt32 in [0x000000, 0x302018, 0x1A2A50, 0x401808, 0x303030] {
            #expect(WindowWashShade.limited(pixel, scrim: 0.3) == pixel)
        }
        // A bright part is held down, never raised.
        let white = WindowWashShade.limited(0xFFFFFF, scrim: 0.3)
        #expect(AccentContrast.luminance(white) < AccentContrast.luminance(0xFFFFFF))
    }

    @Test func brighterStaysBrighter() {
        // The limit bends softly: a brighter grey never comes out darker than a dimmer one.
        var last = -1.0
        for grey in stride(from: UInt32(0), through: 255, by: 5) {
            let held = AccentContrast.luminance(WindowWashShade.limited(grey << 16 | grey << 8 | grey, scrim: 0.25))
            #expect(held >= last)
            last = held
        }
    }

    @Test func theHueIsKept() {
        // A bright yellow stays yellow: red and green together, no blue.
        let held = WindowWashShade.limited(0xFFE000, scrim: 0.3)
        let (red, green, blue) = (Int(held >> 16 & 0xFF), Int(held >> 8 & 0xFF), Int(held & 0xFF))
        #expect(blue == 0)
        #expect(red > green && green > red / 2)
    }

    @Test func theRatiosAreThePagesOwn() {
        // The primary label at 7:1, the secondary texts at 4.5:1, wherever they are.
        #expect(WindowWashShade.inks.map(\.minimum) == [7, 4.5, 4.5])
        // Where what is seen is no brighter than a 23 % grey, all of them read.
        for ink in WindowWashShade.inks {
            #expect(WindowWashShade.ratio(ink, over: 0x3A3A3A) >= ink.minimum)
        }
    }

    @Test func reduceTransparencysColourReads() {
        for cover in Self.covers {
            for brightness in Self.brightnesses {
                let flat = WindowWashShade.flat(average: cover, brightness: brightness)
                for ink in WindowWashShade.inks {
                    #expect(WindowWashShade.ratio(ink, over: flat) >= ink.minimum)
                }
            }
        }
    }
}
