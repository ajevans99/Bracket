import Foundation
import Testing

@testable import BracketCore

@Suite("Themes")
struct ThemeTests {
    private static let light = ThemeColor(0xFFFFFF)
    /// The lightest of the backgrounds text is on in dark mode.
    private static let dark = ThemeColor(0x26292C)
    /// Parts meant to recede.
    private static let quiet: Set<ColorTheme.Part> = [.punctuation, .null]

    @Test("Every color can be read on its background", arguments: ColorTheme.builtIn)
    func contrast(theme: ColorTheme) {
        for part in ColorTheme.Part.allCases {
            let minimum = Self.quiet.contains(part) ? 3 : 4.5
            #expect(theme[part].light.contrast(with: Self.light) >= minimum, "\(theme.name) \(part) light")
            #expect(theme[part].dark.contrast(with: Self.dark) >= minimum, "\(theme.name) \(part) dark")
        }
    }

    @Test("Increase Contrast strengthens a color only as far as it needs to")
    func strengthened() {
        let gray = ThemeColor(0x999999)
        #expect(abs(gray.strengthened(against: Self.light, to: 7).contrast(with: Self.light) - 7) < 0.1)
        #expect(abs(gray.strengthened(against: Self.dark, to: 7).contrast(with: Self.dark) - 7) < 0.1)
        #expect(ThemeColor(0x000000).strengthened(against: Self.light, to: 7) == ThemeColor(0x000000))
    }

    @Test("Red and orange are left for problems", arguments: [ColorTheme.bracket, .highContrast, .colorblindSafe])
    func noAlarmingColors(theme: ColorTheme) {
        for part in ColorTheme.Part.allCases {
            for color in [theme[part].light, theme[part].dark] {
                let (hue, saturation) = color.hueAndSaturation
                #expect(saturation < 0.25 || (40...330).contains(hue), "\(theme.name) \(part) \(color) has hue \(hue)")
            }
        }
    }

    /// Machado, Oliveira and Fernandes (2009), at full strength, on linear RGB.
    private static let deficiencies: [[[Double]]] = [
        [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]],
        [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]],
        [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]],
    ]

    @Test("Colorblind Safe keeps its parts apart for each kind of colorblindness")
    func colorblind() {
        let parts: [ColorTheme.Part] = [.key, .string, .number, .boolean]
        for matrix in Self.deficiencies {
            for shade in [\ColorTheme.Style.light, \.dark] {
                for (index, first) in parts.enumerated() {
                    for second in parts[(index + 1)...] {
                        let colors = [first, second].map { ColorTheme.colorblindSafe[$0][keyPath: shade].seen(through: matrix).lab }
                        let distance = zip(colors[0], colors[1]).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
                        #expect(distance > 18, "\(first) and \(second)")
                    }
                }
            }
        }
    }

    @Test("A theme survives being saved, and fits its own schema", arguments: ColorTheme.builtIn)
    func file(theme: ColorTheme) async throws {
        let json = theme.json()
        #expect(try ColorTheme(json: json) == theme)
        #expect(try await validate(json, with: ColorTheme.schemaText).isEmpty)
        #expect(ColorTheme.isTheme(try tree(json)))
    }

    @Test("The schema catches what reading a theme does")
    func mistakes() async throws {
        let missing = ##"{ "name": "Mine", "parts": { "key": { "light": "#112233" } } }"##
        #expect(try await !validate(missing, with: ColorTheme.schemaText).isEmpty)
        #expect(throws: ColorTheme.ReadError.self) { try ColorTheme(json: missing) }
        let color = ##"{ "name": "Mine", "parts": { "key": { "light": "teal", "dark": "#112233" } } }"##
        #expect(try await !validate(color, with: ColorTheme.schemaText).isEmpty)
        let error = #expect(throws: ColorTheme.ReadError.self) { try ColorTheme(json: color) }
        #expect(error?.errorDescription == "“teal” isn’t a color such as #1A7F37.")
    }

    @Test("Parts a theme leaves out look like Bracket’s")
    func partial() throws {
        let theme = try ColorTheme(json: ##"{ "name": "Mine", "parts": { "key": { "light": "#112233", "dark": "#445566" } } }"##)
        #expect(theme[.key].light == ThemeColor(0x112233))
        #expect(theme[.string] == ColorTheme.bracket[.string])
    }
}

extension ThemeColor {
    fileprivate var hueAndSaturation: (Double, Double) {
        let (high, low) = (max(red, green, blue), min(red, green, blue))
        guard high > low else { return (0, 0) }
        let delta = high - low
        let hue =
            switch high {
            case red: (green - blue) / delta
            case green: (blue - red) / delta + 2
            default: (red - green) / delta + 4
            }
        return ((hue * 60 + 360).truncatingRemainder(dividingBy: 360), delta / high)
    }

    private var linear: [Double] { [red, green, blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) } }

    fileprivate func seen(through matrix: [[Double]]) -> ThemeColor {
        let values = matrix.map { row in min(max(zip(row, linear).map(*).reduce(0, +), 0), 1) }
            .map { $0 <= 0.0031308 ? $0 * 12.92 : 1.055 * pow($0, 1 / 2.4) - 0.055 }
        return ThemeColor(red: values[0], green: values[1], blue: values[2])
    }

    fileprivate var lab: [Double] {
        let rgb = linear
        let xyz = [
            (0.4124 * rgb[0] + 0.3576 * rgb[1] + 0.1805 * rgb[2]) / 0.95047, 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2],
            (0.0193 * rgb[0] + 0.1192 * rgb[1] + 0.9505 * rgb[2]) / 1.08883,
        ].map { $0 > 0.008856 ? cbrt($0) : 7.787 * $0 + 16 / 116 }
        return [116 * xyz[1] - 16, 500 * (xyz[0] - xyz[1]), 200 * (xyz[1] - xyz[2])]
    }
}
