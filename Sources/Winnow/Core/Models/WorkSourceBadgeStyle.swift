import AppKit
import SwiftUI

enum WorkSourceBadgePalette {
  static func defaultHex(for source: WorkSource) -> String {
    switch source {
    case .codex: "#10A37F"
    case .openCode: "#0891B2"
    case .antigravity: "#7C3AED"
    case .claudeCode: "#D97757"
    case .geminiCLI: "#3B82F6"
    case .bosun: "#64748B"
    }
  }

  static func normalizedHex(_ raw: String?) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
      return nil
    }
    if text.hasPrefix("#") {
      text.removeFirst()
    }
    guard text.count == 6,
      text.utf8.allSatisfy({ byte in
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
      })
    else { return nil }
    return "#" + text.uppercased()
  }

  static func rgb(fromHex hex: String) -> (r: Double, g: Double, b: Double)? {
    guard let normalized = normalizedHex(hex) else { return nil }
    let digits = String(normalized.dropFirst())
    guard let value = UInt32(digits, radix: 16) else { return nil }
    let r = Double((value >> 16) & 0xFF) / 255.0
    let g = Double((value >> 8) & 0xFF) / 255.0
    let b = Double(value & 0xFF) / 255.0
    return (r, g, b)
  }

  static func hex(r: Double, g: Double, b: Double) -> String {
    let ri = Int((min(max(r, 0), 1) * 255.0).rounded())
    let gi = Int((min(max(g, 0), 1) * 255.0).rounded())
    let bi = Int((min(max(b, 0), 1) * 255.0).rounded())
    return String(format: "#%02X%02X%02X", ri, gi, bi)
  }

  static func nsBaseColor(hex: String) -> NSColor {
    let rgbValue = rgb(fromHex: hex) ?? (0.39, 0.45, 0.55)
    return NSColor(srgbRed: rgbValue.r, green: rgbValue.g, blue: rgbValue.b, alpha: 1.0)
  }

  private struct CachedColors {
    let fill: NSColor
    let border: NSColor
    let text: NSColor
  }

  private final class ColorCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: CachedColors] = [:]

    func colors(for key: String, build: () -> CachedColors) -> CachedColors {
      lock.lock()
      if let existing = entries[key] {
        lock.unlock()
        return existing
      }
      lock.unlock()

      let built = build()
      lock.lock()
      if let existing = entries[key] {
        lock.unlock()
        return existing
      }
      entries[key] = built
      lock.unlock()
      return built
    }
  }

  private static let colorCache = ColorCache()

  private static func cachedColors(forHex hex: String) -> CachedColors {
    let key = normalizedHex(hex) ?? ""
    return colorCache.colors(for: key) {
      let base = nsBaseColor(hex: key)
      let fill = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return base.withAlphaComponent(isDark ? 0.22 : 0.13)
      }
      let border = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return base.withAlphaComponent(isDark ? 0.34 : 0.26)
      }
      let text = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let srgb = base.usingColorSpace(.sRGB) else { return base }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        srgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if isDark {
          let adjustedBrightness = max(b, 0.80)
          let adjustedSaturation = s > 0.1 ? min(s, 0.72) : s
          return NSColor(
            hue: h, saturation: adjustedSaturation, brightness: adjustedBrightness, alpha: 1.0)
        } else {
          let adjustedBrightness = min(b, 0.62)
          return NSColor(hue: h, saturation: s, brightness: adjustedBrightness, alpha: 1.0)
        }
      }
      return CachedColors(fill: fill, border: border, text: text)
    }
  }

  static func nsFillColor(hex: String) -> NSColor {
    cachedColors(forHex: hex).fill
  }

  static func nsBorderColor(hex: String) -> NSColor {
    cachedColors(forHex: hex).border
  }

  static func nsTextColor(hex: String) -> NSColor {
    cachedColors(forHex: hex).text
  }

  static func swiftUIColor(hex: String) -> Color {
    Color(nsColor: nsBaseColor(hex: hex))
  }

  static func hex(from color: Color) -> String? {
    let nsColor = NSColor(color)
    guard let srgb = nsColor.usingColorSpace(.sRGB) else { return nil }
    return hex(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent))
  }
}

struct WorkSourceBadge: View, Equatable {
  let source: WorkSource
  let hex: String

  var body: some View {
    Text(source.rawValue)
      .font(.caption2.weight(.semibold))
      .lineLimit(1)
      .padding(.horizontal, 6)
      .padding(.vertical, 1.5)
      .foregroundStyle(Color(nsColor: WorkSourceBadgePalette.nsTextColor(hex: hex)))
      .background(
        Color(nsColor: WorkSourceBadgePalette.nsFillColor(hex: hex)),
        in: RoundedRectangle(cornerRadius: 4))
      .overlay(
        RoundedRectangle(cornerRadius: 4)
          .strokeBorder(Color(nsColor: WorkSourceBadgePalette.nsBorderColor(hex: hex)), lineWidth: 0.5))
  }
}
