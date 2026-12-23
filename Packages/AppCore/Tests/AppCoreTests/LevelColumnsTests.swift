@testable import AppCore
import Testing

/// M12 (D345): the level bars' columns from the song's three bands, and their ease.
struct LevelColumnsTests {
    @Test func theBandsSpreadOverTheColumns() {
        let bands = SIMD3<Float>(0.9, 0.5, 0.2)
        // Three columns are the three bands; five put an eased step between each pair.
        #expect(LevelColumns.level(bands, column: 0, of: 3) == 0.9)
        #expect(LevelColumns.level(bands, column: 1, of: 3) == 0.5)
        #expect(LevelColumns.level(bands, column: 2, of: 3) == 0.2)
        let five = (0..<5).map { LevelColumns.level(bands, column: $0, of: 5) }
        #expect(five[0] == 0.9 && five[2] == 0.5 && five[4] == 0.2)
        #expect(abs(five[1] - 0.7) < 0.001 && abs(five[3] - 0.35) < 0.001)
        #expect(LevelColumns.level(bands, column: 0, of: 1) == 0.9)
    }

    @Test func aColumnEasesWithoutOvershoot() {
        // Rising is quicker than falling, and neither passes its target.
        let up = LevelColumns.eased(from: 0.2, toward: 0.8, after: 1.0 / 30)
        let down = LevelColumns.eased(from: 0.8, toward: 0.2, after: 1.0 / 30)
        #expect(up > 0.2 && up < 0.8)
        #expect(down < 0.8 && down > 0.2)
        #expect(up - 0.2 > 0.8 - down)
        #expect(LevelColumns.eased(from: 0.2, toward: 0.8, after: 0) == 0.2)
        #expect(abs(LevelColumns.eased(from: 0.2, toward: 0.8, after: 5) - 0.8) < 0.0001)
    }
}
