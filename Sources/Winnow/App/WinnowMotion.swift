import AppKit
import SwiftUI

/// Centralized motion tokens, surface geometry, and micro-interaction primitives.
///
/// Speed tiers follow Fluid Functionalism (`fast` / `moderate` / `slow`) with
/// faster exit tweens so dismissals read crisp and never replay entrances in reverse.
/// Easing matches transitions.dev's restrained ease-out curve `(0.22, 1, 0.36, 1)`.
enum WinnowMotion {
  enum Tier {
    case fast
    case moderate
    case slow
  }

  // MARK: - AppKit durations

  static let appKitFast: TimeInterval = 0.11
  static let appKitFastExit: TimeInterval = 0.06
  static let appKitModerate: TimeInterval = 0.16
  static let appKitModerateExit: TimeInterval = 0.10
  static let appKitPanelEnter: TimeInterval = 0.08
  static let appKitPanelExit: TimeInterval = 0.05
  static let appKitToastEnter: TimeInterval = 0.22
  static let appKitToastExit: TimeInterval = 0.14

  // MARK: - Concentric corner radii (outer = inner + padding)

  static let launcherCornerRadius: CGFloat = 16
  static let launcherRowCornerRadius: CGFloat = 8
  static let modeSwitcherCornerRadius: CGFloat = 8
  static let modeSwitcherPadding: CGFloat = 2
  static let pillCornerRadius: CGFloat = 6
  static let cardCornerRadius: CGFloat = 12

  // MARK: - Curves & system accessibility

  static let easeOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

  @MainActor
  static var reduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  // MARK: - SwiftUI animations

  static func swiftUI(_ tier: Tier, reduceMotion: Bool = false) -> Animation? {
    if reduceMotion { return nil }
    switch tier {
    case .fast:
      return .spring(duration: 0.12, bounce: 0)
    case .moderate:
      return .spring(duration: 0.18, bounce: 0)
    case .slow:
      return .spring(duration: 0.24, bounce: 0.06)
    }
  }

  static func swiftUIExit(_ tier: Tier, reduceMotion: Bool = false) -> Animation? {
    if reduceMotion { return nil }
    switch tier {
    case .fast:
      return .easeOut(duration: 0.06)
    case .moderate:
      return .easeOut(duration: 0.10)
    case .slow:
      return .easeOut(duration: 0.14)
    }
  }
}

/// Monochrome dotted 3D tilted-orbit indicator adapted from `thinking-orbs` (`orbits`).
///
/// Renders pure 2D circles with zero blur/filter overhead. Freezes on a balanced
/// static representative frame when paused or when Reduce Motion is enabled.
struct AgentThinkingOrbView: View {
  var size: CGFloat = 14
  var tint: Color = .primary
  var paused: Bool = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let staticFrameTime: TimeInterval = 0.9
  private static let orbitConfigs: [OrbitConfig] = (0..<5).map { OrbitConfig(index: $0) }

  var body: some View {
    let isPaused = paused || reduceMotion
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { context in
      let time =
        isPaused ? Self.staticFrameTime : context.date.timeIntervalSinceReferenceDate * 1.65
      Canvas(rendersAsynchronously: true) { graphicsContext, canvasSize in
        drawOrbits(in: &graphicsContext, size: canvasSize, time: time)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }

  private func drawOrbits(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
    let dim = min(size.width, size.height)
    let cx = size.width / 2
    let cy = size.height / 2
    let maxRadius = (dim / 2) * 0.84
    let isTiny = dim <= 12
    let ghostSamples = isTiny ? 10 : 14
    let particleCount = isTiny ? 1 : 2

    let yaw = time * 0.12
    let pitch = 0.30
    let cosY = cos(yaw)
    let sinY = sin(yaw)
    let cosX = cos(pitch)
    let sinX = sin(pitch)

    func project(_ x: Double, _ y: Double, _ z: Double) -> (x: Double, y: Double, z: Double) {
      let x1 = x * cosY + z * sinY
      let z1 = -x * sinY + z * cosY
      let y2 = y * cosX - z1 * sinX
      let z2 = y * sinX + z1 * cosX
      return (cx + x1, cy + y2, z2)
    }

    let baseDotR = max(0.45, dim * 0.042)
    let partBaseR = max(0.85, dim * 0.088)
    let partDepthR = max(0.45, dim * 0.052)

    // Ghost paths first (subtle structural depth)
    for orbit in Self.orbitConfigs {
      let r = Double(maxRadius) * orbit.radiusScale
      for sample in 0..<ghostSamples {
        let angle = (Double(sample) / Double(ghostSamples)) * 2 * .pi
        let c = cos(angle)
        let s = sin(angle)
        let p = project(
          (orbit.ux * c + orbit.vx * s) * r,
          (orbit.uy * c + orbit.vy * s) * r,
          (orbit.uz * c + orbit.vz * s) * r
        )
        let depth = (p.z / max(r, 0.001) + 1) * 0.5
        let alpha = 0.14 + 0.18 * depth
        let dotRect = CGRect(
          x: p.x - Double(baseDotR),
          y: p.y - Double(baseDotR),
          width: Double(baseDotR * 2),
          height: Double(baseDotR * 2)
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(tint.opacity(alpha)))
      }
    }

    // Active particles on top
    for orbit in Self.orbitConfigs {
      let r = Double(maxRadius) * orbit.radiusScale
      for m in 0..<particleCount {
        let angle = time * orbit.speed + (Double(m) / Double(particleCount)) * 2 * .pi + orbit.phase
        let c = cos(angle)
        let s = sin(angle)
        let p = project(
          (orbit.ux * c + orbit.vx * s) * r,
          (orbit.uy * c + orbit.vy * s) * r,
          (orbit.uz * c + orbit.vz * s) * r
        )
        let depth = (p.z / max(r, 0.001) + 1) * 0.5
        let radius = Double(partBaseR + partDepthR) * (0.65 + 0.35 * depth)
        let alpha = 0.42 + 0.58 * depth
        let dotRect = CGRect(
          x: p.x - radius,
          y: p.y - radius,
          width: radius * 2,
          height: radius * 2
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(tint.opacity(alpha)))
      }
    }
  }

  private struct OrbitConfig {
    let radiusScale: Double
    let ux: Double
    let uy: Double
    let uz: Double
    let vx: Double
    let vy: Double
    let vz: Double
    let speed: Double
    let phase: Double

    init(index: Int) {
      let h1 = Self.hash(index, 1.7)
      let h2 = Self.hash(index, 5.2)
      let h3 = Self.hash(index, 8.9)
      radiusScale = 0.52 + 0.46 * h1
      let theta = h1 * 2 * .pi
      let phi = acos(2 * h2 - 1)
      let nx = sin(phi) * cos(theta)
      let ny = cos(phi)
      let nz = sin(phi) * sin(theta)
      var tx = -ny
      var ty = nx
      let tz = 0.0
      let len = max(1e-6, sqrt(tx * tx + ty * ty))
      tx /= len
      ty /= len
      ux = tx
      uy = ty
      uz = tz
      vx = ny * tz - nz * ty
      vy = nz * tx - nx * tz
      vz = nx * ty - ny * tx
      speed = (0.55 + 0.90 * h3) * (h3 > 0.5 ? 1 : -1)
      phase = h2 * 6.0
    }

    private static func hash(_ i: Int, _ seed: Double) -> Double {
      let v = sin(Double(i) * 127.1 + seed * 311.7) * 43758.5453123
      return v - floor(v)
    }
  }
}

/// Subtle tactile press scale (`0.97`) without shifting neighboring controls.
struct TactilePressButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var pressedScale: CGFloat = 0.97

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
      .animation(
        WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion), value: configuration.isPressed)
  }
}

/// Shadow-as-border card surface matching light & dark appearances cleanly.
private struct ElevatedCardModifier: ViewModifier {
  let accent: Color?
  let cornerRadius: CGFloat

  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let fill: Color = {
      if let accent {
        return accent.opacity(colorScheme == .dark ? 0.11 : 0.06)
      }
      return Color(nsColor: .controlBackgroundColor)
    }()
    let stroke: Color = {
      if let accent {
        return accent.opacity(colorScheme == .dark ? 0.34 : 0.24)
      }
      return colorScheme == .dark ? .white.opacity(0.11) : .black.opacity(0.09)
    }()
    let strokeWidth: CGFloat = accent != nil ? 0.75 : 0.5
    content
      .background(fill, in: shape)
      .overlay(shape.strokeBorder(stroke, lineWidth: strokeWidth))
      .shadow(
        color: colorScheme == .dark || accent != nil ? .clear : .black.opacity(0.045),
        radius: 3,
        x: 0,
        y: 1
      )
  }
}

extension View {
  func winnowCard(accent: Color? = nil, cornerRadius: CGFloat = WinnowMotion.cardCornerRadius)
    -> some View
  {
    modifier(ElevatedCardModifier(accent: accent, cornerRadius: cornerRadius))
  }
}

/// Copy trigger that smoothly swaps its glyph to a green checkmark for 1.6s.
struct CopyFeedbackButton: View {
  let title: String?
  let helpText: String
  let action: () -> Void

  @State private var copied = false
  @State private var resetTask: Task<Void, Never>?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(title: String? = nil, help: String = "复制", action: @escaping () -> Void) {
    self.title = title
    self.helpText = help
    self.action = action
  }

  var body: some View {
    Group {
      if let title {
        Button(action: triggerCopy) {
          Label {
            Text(copied ? "已复制" : title)
              .contentTransition(.opacity)
          } icon: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
              .foregroundStyle(copied ? Color.green : Color.primary)
              .contentTransition(.symbolEffect(.replace))
          }
          .frame(minWidth: max(0, CGFloat(title.count) * 14 + 24))
        }
        .buttonStyle(.bordered)
      } else {
        Button(action: triggerCopy) {
          Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .font(.caption)
            .foregroundStyle(copied ? Color.green : Color.secondary)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 16, height: 16)
        }
        .buttonStyle(.borderless)
      }
    }
    .help(copied ? "已复制" : helpText)
    .accessibilityLabel(copied ? "已复制" : helpText)
    .onDisappear {
      resetTask?.cancel()
    }
  }

  private func triggerCopy() {
    action()
    resetTask?.cancel()
    withAnimation(WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion)) {
      copied = true
    }
    resetTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1600))
      guard !Task.isCancelled else { return }
      withAnimation(WinnowMotion.swiftUI(.fast, reduceMotion: reduceMotion)) {
        copied = false
      }
    }
  }
}
