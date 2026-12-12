import Foundation

/// A color as sRGB components in 0...1, plus the helpers a chart needs to place text on it.
public struct FolderSwatch: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// The same color in linear light, for Metal targets that expect it.
    public var linear: (red: Double, green: Double, blue: Double) {
        (Self.decode(red), Self.decode(green), Self.decode(blue))
    }

    /// WCAG relative luminance, 0 (black) ... 1 (white).
    public var relativeLuminance: Double {
        let c = linear
        return 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
    }

    /// Black text has more contrast than white once the fill is lighter than this crossover (about 0.179).
    public var prefersDarkText: Bool { relativeLuminance > 0.179 }

    static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
}

/// The one set of "By Folder" colors every chart and list uses: bright, saturated "neon" colors that pop on
/// the dark sky, evenly weighted so no hue outshines the others, and kept clear of the hues the rest of the
/// app reserves (orange and red for growth and attention, teal for shrink).
///
/// Colors are described in OKLCH (lightness, chroma, hue), so two hues at the same lightness look equally
/// bright. Only seven hues are used: past that, people can't tell colors apart anyway, so smaller top-level
/// folders share a quieter blue-grey.
public enum FolderPalette {
    /// Hue angles in degrees, in the order top-level folders (biggest first) receive them. None falls in the
    /// red-to-orange range (about 15...90) or the teal range (about 170...210).
    public static let hues: [Double] = [255, 150, 305, 350, 105, 225, 280]

    /// Lightness and chroma by how deep an item sits below its top-level folder (0, 1, 2 and deeper).
    // Five tones, so every ring of the sunburst (and level of the treemap) reads as its own step: bright neon at
    // the top, then clearly deeper, still saturated, and a small hue shift per level to keep it lively.
    static let lightness: [Double] = [0.80, 0.71, 0.62, 0.53, 0.45]
    static let chroma: [Double] = [0.20, 0.215, 0.205, 0.185, 0.16]
    static let hueStepPerDepth = 8.0

    static let neutralHue = 250.0
    static let neutralChroma = 0.05

    /// - Parameters:
    ///   - topRank: position of the top-level folder among its siblings, biggest first.
    ///   - depth: levels below that folder (0 for the folder itself); capped at 4.
    ///   - hueNudge: degrees added to the hue, so siblings inside one folder differ a little.
    ///   - lightnessNudge: added to the lightness for the same reason (small, roughly ±0.03).
    public static func swatch(topRank: Int, depth: Int, hueNudge: Double = 0, lightnessNudge: Double = 0) -> FolderSwatch {
        let d = min(max(depth, 0), lightness.count - 1)
        if topRank < hues.count {
            return oklch(l: lightness[d] + lightnessNudge, c: chroma[d], hue: hues[topRank] + hueNudge + hueStepPerDepth * Double(d))
        }
        // Everything past the seventh folder: quiet, with a little lightness variation so neighbours separate.
        let wobble = [0.0, -0.05, 0.05][topRank % 3]
        return oklch(l: lightness[d] - 0.06 + wobble + lightnessNudge, c: neutralChroma, hue: neutralHue)
    }

    /// OKLCH to sRGB. Out-of-gamut values are clipped per channel; at neon chroma that nudges a few hues
    /// (yellow, green) a little, which is fine for a palette defined by how it looks.
    static func oklch(l: Double, c: Double, hue: Double) -> FolderSwatch {
        let h = hue * .pi / 180
        let a = c * cos(h), b = c * sin(h)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let lc = l_ * l_ * l_, mc = m_ * m_ * m_, sc = s_ * s_ * s_
        let r = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
        let g = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
        let bl = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
        func clip(_ v: Double) -> Double { FolderSwatch.encode(min(1, max(0, v))) }
        return FolderSwatch(red: clip(r), green: clip(g), blue: clip(bl))
    }
}
