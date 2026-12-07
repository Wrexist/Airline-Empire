import XCTest
import SwiftUI
import UIKit
@testable import AirlineEmpire

/// Pins the design tokens' contrast (audit DS-08). Nothing did, and three
/// findings in one audit (DS-02, DS-04, DS-05) were tokens that had drifted
/// under WCAG AA without anyone seeing it.
///
/// Each token is resolved the way UIKit draws it, through its dynamic
/// provider for a light and a dark trait collection, and the ratio is the
/// WCAG 2.1 formula. Text needs 4.5:1 (1.4.3); a meaningful icon, such as
/// the sunrise that advances the day, needs 3:1 (1.4.11).
final class ThemeContrastTests: XCTestCase {
    private typealias RGB = (r: Double, g: Double, b: Double)

    private func rgb(_ color: Color, _ style: UIUserInterfaceStyle,
                     file: StaticString = #filePath, line: UInt = #line) -> RGB {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a),
                      "The token did not resolve to RGB", file: file, line: line)
        return (Double(r), Double(g), Double(b))
    }

    private func luminance(_ c: RGB) -> Double {
        func channel(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private func ratio(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `fg` at `opacity` laid over `bg`, as a translucent fill draws.
    private func blend(_ fg: RGB, over bg: RGB, opacity: Double) -> RGB {
        (fg.r * opacity + bg.r * (1 - opacity),
         fg.g * opacity + bg.g * (1 - opacity),
         fg.b * opacity + bg.b * (1 - opacity))
    }

    private let styles: [(UIUserInterfaceStyle, String)] = [(.light, "light"), (.dark, "dark")]

    private var textTokens: [(Color, String)] {
        [(AETheme.accent, "accent"), (AETheme.positive, "positive"),
         (AETheme.negative, "negative"), (AETheme.caution, "caution"),
         (AETheme.mutedText, "mutedText")]
    }

    /// Where text sits: cards, the canvas, white highlights, and the sky at
    /// the top of `AEGameBackdrop`.
    private var surfaces: [(Color, String)] {
        [(AETheme.cardBackground, "card"), (AETheme.canvas, "canvas"),
         (AETheme.surfaceHighlight, "surfaceHighlight"), (AETheme.sky, "sky")]
    }

    /// If `UIColor(Color)` ever dropped the dynamic provider, every token
    /// would resolve to one appearance and the light checks below would be
    /// silently measuring something else. Fail loudly instead.
    func testTokensResolvePerAppearance() {
        let light = rgb(AETheme.canvas, .light)
        let dark = rgb(AETheme.canvas, .dark)
        XCTAssertGreaterThan(luminance(light) - luminance(dark), 0.5,
                             "AETheme.canvas must resolve light and dark differently")
    }

    func testSemanticTextMeetsAAOnEverySurface() {
        for (style, styleName) in styles {
            for (token, tokenName) in textTokens {
                for (surface, surfaceName) in surfaces {
                    let value = ratio(rgb(token, style), rgb(surface, style))
                    XCTAssertGreaterThanOrEqual(value, 4.5, """
                        \(tokenName) on \(surfaceName) (\(styleName)) is \
                        \(String(format: "%.2f", value)):1; text needs 4.5:1.
                        """)
                }
            }
        }
    }

    /// DS-04: the destructive button's label is `negative` on its own wash.
    func testDestructiveButtonLabelMeetsAA() {
        for (style, styleName) in styles {
            for (surface, surfaceName) in surfaces {
                let ink = rgb(AETheme.negative, style)
                let fill = blend(ink, over: rgb(surface, style), opacity: AEActionSurface.destructiveWash)
                let value = ratio(ink, fill)
                XCTAssertGreaterThanOrEqual(value, 4.5, """
                    Destructive label on its wash over \(surfaceName) (\(styleName)) \
                    is \(String(format: "%.2f", value)):1; text needs 4.5:1.
                    """)
            }
        }
    }

    /// DS-02: the sunrise and seven-mornings glyphs are drawn in `emberInk`
    /// (the darker light-mode ember made for them), and they are the only
    /// control that advances the day.
    func testSunriseIconMeetsNonTextContrast() {
        for (style, styleName) in styles {
            for (surface, surfaceName) in surfaces where surfaceName != "sky" {
                let value = ratio(rgb(AETheme.emberInk, style), rgb(surface, style))
                XCTAssertGreaterThanOrEqual(value, 3, """
                    emberInk on \(surfaceName) (\(styleName)) is \
                    \(String(format: "%.2f", value)):1; a meaningful icon needs 3:1.
                    """)
            }
        }
    }

    /// White labels sit on `actionBlue` in both appearances.
    func testPrimaryButtonLabelMeetsAA() {
        for (style, _) in styles {
            XCTAssertGreaterThanOrEqual(ratio((1, 1, 1), rgb(AETheme.actionBlue, style)), 4.5)
        }
    }
}
