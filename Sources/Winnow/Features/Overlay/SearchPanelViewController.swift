import AppKit
import Combine

private final class WindowSearchFieldCell: NSSearchFieldCell {
  override func searchTextRect(forBounds rect: NSRect) -> NSRect {
    let native = super.searchTextRect(forBounds: rect)
    let icon = searchButtonRect(forBounds: rect)
    guard native.intersects(icon) else { return native }
    if icon.midX < rect.midX {
      return NSRect(
        x: icon.maxX, y: native.minY, width: max(0, native.maxX - icon.maxX), height: native.height)
    }
    return NSRect(
      x: native.minX, y: native.minY, width: max(0, icon.minX - native.minX), height: native.height)
  }

  // Keep the native editing geometry while drawing the search area without a bezel.
  override func draw(withFrame frame: NSRect, in controlView: NSView) {
    drawInterior(withFrame: frame, in: controlView)
  }
}

private final class WindowSearchField: NSSearchField {
  override class var cellClass: AnyClass? {
    get { WindowSearchFieldCell.self }
    set { super.cellClass = newValue }
  }

  var onMoveSelection: ((Int) -> Void)?
  var onCycleScope: ((Int) -> Void)?
  var onNavigateHierarchy: ((Int) -> Void)?
  var onConfirmSelection: (() -> Void)?
  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  var onCancel: (() -> Void)?

  override func keyDown(with event: NSEvent) {
    if onCloseShortcut?(event) == true { return }
    if onScopeShortcut?(event) == true { return }
    switch event.keyCode {
    case 123 where event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
      onNavigateHierarchy?(-1)
    case 124 where event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
      onNavigateHierarchy?(1)
    case 125:
      onMoveSelection?(1)
    case 126:
      onMoveSelection?(-1)
    case 48 where event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
      onCycleScope?(1)
    case 36, 76:
      onConfirmSelection?()
    case 53:
      onCancel?()
    default:
      super.keyDown(with: event)
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if onCloseShortcut?(event) == true { return true }
    if onScopeShortcut?(event) == true { return true }
    guard isEnabled else { return super.performKeyEquivalent(with: event) }
    let modifiers = event.modifierFlags.intersection(
      .deviceIndependentFlagsMask
    )
    let key = event.charactersIgnoringModifiers?.lowercased()
    if modifiers == .command {
      switch key {
      case "a":
        window?.makeFirstResponder(self)
        selectText(nil)
        return true
      case "v":
        if let editor = activeEditor() {
          editor.paste(nil)
          return true
        }
        window?.makeFirstResponder(self)
        if let editor = currentEditor() as? NSTextView {
          editor.paste(nil)
          return true
        }
      case "c":
        if let editor = activeEditor() {
          editor.copy(nil)
          return true
        }
      case "x":
        if let editor = activeEditor() {
          editor.cut(nil)
          return true
        }
      case "z":
        if let editor = activeEditor(), !editor.hasMarkedText() {
          if let undoManager = editor.undoManager, undoManager.canUndo {
            undoManager.undo()
            editor.didChangeText()
          }
          return true
        }
      default:
        break
      }
    } else if modifiers == [.command, .shift], key == "z" {
      if let editor = activeEditor(), !editor.hasMarkedText() {
        if let undoManager = editor.undoManager, undoManager.canRedo {
          undoManager.redo()
          editor.didChangeText()
        }
        return true
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  private func activeEditor() -> NSTextView? {
    guard let editor = currentEditor() as? NSTextView,
      window?.firstResponder === editor || window?.firstResponder === self
    else { return nil }
    return editor
  }
}

private final class WindowResultsOutlineView: NSOutlineView {
  var acceptsKeyboardInput: (() -> Bool)?
  var onMoveSelection: ((Int) -> Void)?
  var onCycleScope: ((Int) -> Void)?
  var onNavigateHierarchy: ((Int) -> Void)?
  var onConfirmSelection: (() -> Void)?
  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  var onReturnToSearch: ((NSEvent?) -> Void)?
  var onFocusChange: ((Bool) -> Void)?
  var onHoverNode: ((WindowSearchNode) -> Void)?
  var onCancel: (() -> Void)?
  private var hoverTrackingArea: NSTrackingArea?
  private var lastPointerLocation: NSPoint?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.acceptsMouseMovedEvents = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
    )
    addTrackingArea(area)
    hoverTrackingArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
      event.windowNumber == window.windowNumber
    else { return }
    let pointerLocation = window.convertPoint(toScreen: event.locationInWindow)
    guard pointerLocation != lastPointerLocation else { return }
    lastPointerLocation = pointerLocation
    let point = convert(event.locationInWindow, from: nil)
    guard visibleRect.contains(point) else { return }
    let row = row(at: point)
    guard row >= 0, let node = item(atRow: row) as? WindowSearchNode else { return }
    onHoverNode?(node)
  }

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { onFocusChange?(true) }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder()
    if accepted { onFocusChange?(false) }
    return accepted
  }

  override func keyDown(with event: NSEvent) {
    guard acceptsKeyboardInput?() == true else { return }
    if onCloseShortcut?(event) == true { return }
    if onScopeShortcut?(event) == true { return }
    switch event.keyCode {
    case 48 where event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
      onCycleScope?(1)
    case 48:
      onReturnToSearch?(nil)
    case 123:
      onNavigateHierarchy?(-1)
    case 124:
      onNavigateHierarchy?(1)
    case 125:
      onMoveSelection?(1)
    case 126:
      onMoveSelection?(-1)
    case 36, 76:
      onConfirmSelection?()
    case 51 where event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
      onReturnToSearch?(event)
    case 53:
      onCancel?()
    default:
      if event.modifierFlags.intersection([.command, .control]).isEmpty {
        onReturnToSearch?(event)
      } else {
        super.keyDown(with: event)
      }
    }
  }
}

private final class WindowResultsScrollView: NSScrollView {
  private let bottomFadeMask = CAGradientLayer()
  private let fadeHeight: CGFloat = 24
  private weak var observedClipView: NSClipView?
  private weak var observedDocumentView: NSView?

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override func tile() {
    super.tile()
    syncDocumentWidth()
    syncFadeObservers()
    updateBottomFadeMask()
  }

  func syncDocumentWidth() {
    guard let table = documentView as? NSTableView else { return }
    let width = contentView.bounds.width
    guard width > 0 else { return }
    if let column = table.tableColumns.first, column.width != width {
      column.width = width
    }
    if table.frame.width != width {
      table.setFrameSize(NSSize(width: width, height: table.frame.height))
    }
  }

  func updateBottomFadeMask() {
    syncFadeObservers()
    contentView.wantsLayer = true
    guard let documentView, let clipLayer = contentView.layer else {
      contentView.layer?.mask = nil
      return
    }
    let visibleBounds = contentView.bounds
    let documentBounds = documentView.bounds
    let visibleHeight = visibleBounds.height
    let documentHeight = documentBounds.height
    guard visibleHeight > 0, documentHeight > visibleHeight + 0.5 else {
      clipLayer.mask = nil
      return
    }
    let remainingBottom =
      documentView.isFlipped
      ? (documentBounds.maxY - visibleBounds.maxY)
      : visibleBounds.minY
    guard remainingBottom > 1.0 else {
      clipLayer.mask = nil
      return
    }
    let effectiveFade = min(fadeHeight, visibleHeight * 0.25)
    let fadeFraction = min(1.0, remainingBottom / max(effectiveFade, 1.0))
    let startFraction = max(0.0, (visibleHeight - effectiveFade) / visibleHeight)
    let bottomAlpha = CGFloat(1.0 - fadeFraction)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bottomFadeMask.frame = clipLayer.bounds
    bottomFadeMask.colors = [
      NSColor.black.cgColor,
      NSColor.black.cgColor,
      NSColor.black.withAlphaComponent(bottomAlpha).cgColor,
    ]
    bottomFadeMask.locations = [
      0.0,
      NSNumber(value: Double(startFraction)),
      1.0,
    ]
    if contentView.isFlipped || clipLayer.isGeometryFlipped {
      bottomFadeMask.startPoint = CGPoint(x: 0.5, y: 0.0)
      bottomFadeMask.endPoint = CGPoint(x: 0.5, y: 1.0)
    } else {
      bottomFadeMask.startPoint = CGPoint(x: 0.5, y: 1.0)
      bottomFadeMask.endPoint = CGPoint(x: 0.5, y: 0.0)
    }
    if clipLayer.mask !== bottomFadeMask {
      clipLayer.mask = bottomFadeMask
    }
    CATransaction.commit()
  }

  private func syncFadeObservers() {
    if observedClipView !== contentView {
      if let observedClipView {
        NotificationCenter.default.removeObserver(
          self, name: NSView.boundsDidChangeNotification, object: observedClipView)
        NotificationCenter.default.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: observedClipView)
      }
      observedClipView = contentView
      contentView.wantsLayer = true
      contentView.postsBoundsChangedNotifications = true
      contentView.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(handleScrollOrResize),
        name: NSView.boundsDidChangeNotification, object: contentView)
      NotificationCenter.default.addObserver(
        self, selector: #selector(handleScrollOrResize),
        name: NSView.frameDidChangeNotification, object: contentView)
    }
    if observedDocumentView !== documentView {
      if let observedDocumentView {
        NotificationCenter.default.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: observedDocumentView)
      }
      observedDocumentView = documentView
      if let documentView {
        documentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
          self, selector: #selector(handleScrollOrResize),
          name: NSView.frameDidChangeNotification, object: documentView)
      }
    }
  }

  @objc
  private func handleScrollOrResize() {
    updateBottomFadeMask()
  }
}

private final class WindowResultsClipView: NSClipView {
  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    var bounds = super.constrainBoundsRect(proposedBounds)
    bounds.origin.x = 0
    return bounds
  }

  override func scroll(to newOrigin: NSPoint) {
    super.scroll(to: NSPoint(x: 0, y: newOrigin.y))
  }
}

private final class SearchSurfaceView: NSView {
  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  private let topHighlightLayer = CALayer()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.addSublayer(topHighlightLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    onCloseShortcut?(event) == true || onScopeShortcut?(event) == true
      || super.performKeyEquivalent(with: event)
  }

  override var wantsUpdateLayer: Bool { true }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    topHighlightLayer.frame = CGRect(
      x: WinnowMotion.launcherCornerRadius * 0.5,
      y: bounds.height - 1,
      width: max(0, bounds.width - WinnowMotion.launcherCornerRadius),
      height: 1)
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    layer?.backgroundColor = NSColor.clear.cgColor
    layer?.borderColor =
      (isDark
      ? NSColor.white.withAlphaComponent(0.14)
      : NSColor.black.withAlphaComponent(0.10)).cgColor
    topHighlightLayer.backgroundColor =
      (isDark
      ? NSColor.white.withAlphaComponent(0.12)
      : NSColor.white.withAlphaComponent(0.45)).cgColor
    invalidateAppearanceSublayers(in: self)
  }

  private func invalidateAppearanceSublayers(in view: NSView) {
    for subview in view.subviews {
      if subview is SlidingPillView || subview is ScopePillButton || subview is ModeSwitcherView {
        subview.needsDisplay = true
      }
      invalidateAppearanceSublayers(in: subview)
    }
  }
}

private final class SearchSectionCell: NSTableCellView {
  let titleLabel = NSTextField(labelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
    titleLabel.textColor = .secondaryLabelColor
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(titleLabel)
    textField = titleLabel
    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SearchResultRowView: NSTableRowView {
  override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

  override func drawBackground(in dirtyRect: NSRect) {
    guard !isGroupRowStyle else { return }
    super.drawBackground(in: dirtyRect)
  }

  override func drawSelection(in dirtyRect: NSRect) {
    guard selectionHighlightStyle != .none else { return }
    let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let rect = bounds.insetBy(dx: 2, dy: 1)
    let path = NSBezierPath(
      roundedRect: rect,
      xRadius: WinnowMotion.launcherRowCornerRadius,
      yRadius: WinnowMotion.launcherRowCornerRadius)
    NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.22 : 0.11).setFill()
    path.fill()
    NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.26 : 0.10).setStroke()
    path.lineWidth = 0.5
    path.stroke()
  }
}

private final class SearchResultCell: NSTableCellView {
  let icon = NSImageView()
  private let badge = NSBox()
  private let badgeLabel = NSTextField(labelWithString: "")
  private let sourceBadge = NSBox()
  private let sourceBadgeLabel = NSTextField(labelWithString: "")
  private let detailRow = NSStackView()
  let titleLabel = NSTextField(labelWithString: "")
  let detailLabel = NSTextField(labelWithString: "")
  let countLabel = NSTextField(labelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    icon.imageScaling = .scaleProportionallyDown
    badge.boxType = .custom
    badge.titlePosition = .noTitle
    badge.cornerRadius = 5
    badge.borderWidth = 0
    badge.contentViewMargins = .zero
    badge.setAccessibilityElement(false)
    badgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
    badgeLabel.alignment = .center
    badgeLabel.setAccessibilityElement(false)
    badgeLabel.translatesAutoresizingMaskIntoConstraints = false
    badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
    badge.addSubview(badgeLabel)
    sourceBadge.boxType = .custom
    sourceBadge.titlePosition = .noTitle
    sourceBadge.cornerRadius = 4
    sourceBadge.borderWidth = 0.5
    sourceBadge.contentViewMargins = .zero
    sourceBadge.isHidden = true
    sourceBadge.setAccessibilityElement(false)
    sourceBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
    sourceBadge.setContentHuggingPriority(.required, for: .horizontal)
    sourceBadgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
    sourceBadgeLabel.alignment = .center
    sourceBadgeLabel.setAccessibilityElement(false)
    sourceBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
    sourceBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    sourceBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
    sourceBadge.addSubview(sourceBadgeLabel)
    let separator = NSTextField(labelWithString: "·")
    separator.textColor = .secondaryLabelColor
    separator.setAccessibilityElement(false)
    separator.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
    titleLabel.textColor = .labelColor
    detailLabel.font = .systemFont(ofSize: 11)
    detailLabel.textColor = .secondaryLabelColor
    countLabel.font = .systemFont(ofSize: 11)
    countLabel.textColor = .secondaryLabelColor
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    countLabel.setContentHuggingPriority(.required, for: .horizontal)
    for label in [titleLabel, detailLabel] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    let heading = NSStackView(views: [badge, separator, titleLabel])
    heading.orientation = .horizontal
    heading.alignment = .centerY
    heading.spacing = 5
    detailRow.orientation = .horizontal
    detailRow.alignment = .centerY
    detailRow.spacing = 5
    detailRow.detachesHiddenViews = true
    detailRow.addArrangedSubview(sourceBadge)
    detailRow.addArrangedSubview(detailLabel)
    let text = NSStackView(views: [heading, detailRow])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    for child in [icon, text, countLabel] {
      child.translatesAutoresizingMaskIntoConstraints = false
      addSubview(child)
    }
    textField = titleLabel
    imageView = icon
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 24),
      icon.heightAnchor.constraint(equalToConstant: 24),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
      text.centerYAnchor.constraint(equalTo: centerYAnchor),
      badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 5),
      badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -5),
      badgeLabel.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      badge.heightAnchor.constraint(equalTo: badgeLabel.heightAnchor, constant: 3),
      sourceBadgeLabel.leadingAnchor.constraint(equalTo: sourceBadge.leadingAnchor, constant: 5),
      sourceBadgeLabel.trailingAnchor.constraint(equalTo: sourceBadge.trailingAnchor, constant: -5),
      sourceBadgeLabel.centerYAnchor.constraint(equalTo: sourceBadge.centerYAnchor),
      sourceBadge.heightAnchor.constraint(equalTo: sourceBadgeLabel.heightAnchor, constant: 2),
      heading.trailingAnchor.constraint(equalTo: text.trailingAnchor),
      detailRow.trailingAnchor.constraint(equalTo: text.trailingAnchor),
      text.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -12),
      countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  func setBadge(_ label: String, color: NSColor) {
    badgeLabel.stringValue = label
    badge.fillColor = color.withAlphaComponent(0.23)
    titleLabel.setAccessibilityLabel("\(label) · \(titleLabel.stringValue)")
  }

  func setSourceBadge(_ label: String?, hex: String?) {
    guard let label, let hex, !label.isEmpty else {
      sourceBadge.isHidden = true
      sourceBadgeLabel.stringValue = ""
      detailRow.isHidden = detailLabel.isHidden
      return
    }
    sourceBadgeLabel.stringValue = label
    sourceBadgeLabel.textColor = WorkSourceBadgePalette.nsTextColor(hex: hex)
    sourceBadge.fillColor = WorkSourceBadgePalette.nsFillColor(hex: hex)
    sourceBadge.borderColor = WorkSourceBadgePalette.nsBorderColor(hex: hex)
    sourceBadge.isHidden = false
    detailRow.isHidden = false
  }

  func setDetailText(_ text: String) {
    detailLabel.stringValue = text
    detailLabel.isHidden = text.isEmpty
    detailRow.isHidden = sourceBadge.isHidden && detailLabel.isHidden
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class SlidingPillView: NSView {
  enum Style {
    case modeActive
    case scopeActive
    case scopeHover
  }

  private let style: Style

  override var wantsUpdateLayer: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  init(style: Style) {
    self.style = style
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = WinnowMotion.pillCornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = false
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    switch style {
    case .modeActive:
      if isDark {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        layer?.shadowOpacity = 0
      } else {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.95).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.06).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.08
        layer?.shadowRadius = 2.5
        layer?.shadowOffset = CGSize(width: 0, height: -1)
      }
    case .scopeActive:
      layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.14 : 0.095).cgColor
      layer?.borderWidth = 0.5
      layer?.borderColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.10 : 0.06).cgColor
      layer?.shadowOpacity = 0
    case .scopeHover:
      layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.065 : 0.048).cgColor
      layer?.borderWidth = 0
      layer?.shadowOpacity = 0
    }
  }
}

private final class ScopePillButton: NSButton {
  private var isHovered = false
  private var isSelectedPill = false
  private var isDimmedEmpty = false
  var isSelectedState: Bool { isSelectedPill }
  var usesSharedPillHighlight = false
  var locksWidthToBold = false
  private var reservedTitleWidth: CGFloat = 0
  var onHoverChange: ((ScopePillButton, Bool) -> Void)?
  private var hoverTrackingArea: NSTrackingArea?

  override var wantsUpdateLayer: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    setButtonType(.momentaryChange)
    wantsLayer = true
    layer?.cornerRadius = WinnowMotion.pillCornerRadius
    layer?.cornerCurve = .continuous
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: NSSize {
    let textSize = attributedTitle.size()
    let width = locksWidthToBold ? max(textSize.width, reservedTitleWidth) : textSize.width
    return NSSize(width: ceil(width) + 18, height: 24)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
      userInfo: nil)
    addTrackingArea(area)
    hoverTrackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    onHoverChange?(self, true)
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    onHoverChange?(self, false)
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    if usesSharedPillHighlight {
      layer?.backgroundColor = NSColor.clear.cgColor
      return
    }
    if isSelectedPill {
      layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.085).cgColor
    } else if isHovered {
      layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
    } else {
      layer?.backgroundColor = NSColor.clear.cgColor
    }
  }

  func configure(
    title: String,
    count: Int?,
    trailingSymbol: String? = nil,
    shortcutHint: String? = nil,
    selected: Bool,
    dimmed: Bool,
    role: NSAccessibility.Role = .radioButton
  ) {
    isSelectedPill = selected
    isDimmedEmpty = dimmed
    let result = NSMutableAttributedString(
      string: title,
      attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .medium),
        .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
      ])
    if let shortcutHint {
      result.append(
        NSAttributedString(
          string: " \(shortcutHint)",
          attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
          ]))
    } else if let count {
      result.append(
        NSAttributedString(
          string: " \(count)",
          attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: selected ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
          ]))
    }
    if let trailingSymbol {
      result.append(
        NSAttributedString(
          string: " \(trailingSymbol)",
          attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.tertiaryLabelColor,
          ]))
    }
    attributedTitle = result
    if locksWidthToBold {
      let bold = NSMutableAttributedString(attributedString: result)
      bold.addAttribute(
        .font, value: NSFont.systemFont(ofSize: 12, weight: .semibold),
        range: NSRange(location: 0, length: title.utf16.count))
      reservedTitleWidth = bold.size().width
    } else {
      reservedTitleWidth = 0
    }
    alphaValue = (dimmed && !selected) ? (shortcutHint == nil ? 0.68 : 0.75) : 1
    setAccessibilityRole(role)
    setAccessibilityLabel(count.map { "\(title)，\($0) 项" } ?? title)
    setAccessibilityValue(role == .radioButton ? (selected ? 1 : 0) : nil)
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }
}

private final class ModeSwitcherView: NSView {
  let activePillView = SlidingPillView(style: .modeActive)
  private weak var currentTargetButton: NSButton?
  private var hasPlacedPill = false

  override var wantsUpdateLayer: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = WinnowMotion.modeSwitcherCornerRadius
    layer?.cornerCurve = .continuous
    layer?.borderWidth = 1
    activePillView.isHidden = true
    addSubview(activePillView)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel("面板模式")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layout() {
    super.layout()
    if let currentTargetButton {
      updateActivePill(targetButton: currentTargetButton, animated: false)
    }
  }

  func updateActivePill(targetButton: NSButton, animated: Bool) {
    let targetChanged = currentTargetButton !== targetButton
    currentTargetButton = targetButton
    let targetFrame = convert(targetButton.bounds, from: targetButton)
    guard targetFrame.width > 0, targetFrame.height > 0 else { return }
    let shouldAnimate = animated && hasPlacedPill && targetChanged && !WinnowMotion.reduceMotion
    activePillView.isHidden = false
    if shouldAnimate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitModerate
        context.timingFunction = WinnowMotion.easeOut
        context.allowsImplicitAnimation = true
        activePillView.animator().frame = targetFrame
      }
    } else {
      activePillView.frame = targetFrame
    }
    hasPlacedPill = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
    layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
  }
}

@MainActor
final class SearchPanelViewController: NSViewController,
  NSSearchFieldDelegate,
  NSOutlineViewDataSource,
  NSOutlineViewDelegate
{
  var onRequestPrimary: (() -> Void)?
  var onActivateWindow: ((WindowItem) -> Void)?
  var onActivateTab: ((BrowserTab) -> Void)?
  var onOpenSite: ((SiteItem) -> Void)?
  var onOpenWork: ((WorkItem) -> Void)?
  var onOpenLink: ((URL) -> Void)?
  var onSearchWeb: ((String) -> Void)?
  var onCloseSelection: ((WindowSearchNode) -> Void)?
  var onRetryDiscovery: (() -> Void)?
  var onRequestAccessibility: (() -> Void)?
  var onCancel: (() -> Void)?
  var onPreferredHeightChange: ((CGFloat) -> Void)?

  private let session: SearchSession
  private let visualEffectView = NSVisualEffectView()
  private let searchField = WindowSearchField()
  private let modeSwitcher = ModeSwitcherView()
  private var modeButtons: [LauncherMode: ScopePillButton] = [:]
  private let scopeBar = NSStackView()
  private let scopeActivePillView = SlidingPillView(style: .scopeActive)
  private let scopeHoverPillView = SlidingPillView(style: .scopeHover)
  private weak var hoveredScopeButton: ScopePillButton?
  private var lastScopeModeWasWork: Bool?
  private var hasPlacedScopePill = false
  private var topLevelScopeButtons: [SearchScope: ScopePillButton] = [:]
  private var workFilterButtons: [WorkScopeFilter: ScopePillButton] = [:]
  private var showsCommandShortcuts = false
  private let permissionButton = NSButton(title: "授予窗口权限", target: nil, action: nil)
  private let outlineView = WindowResultsOutlineView()
  private let scrollView = WindowResultsScrollView()
  private let bottomSeparator = NSBox()
  private let statusContainer = NSView()
  private let statusLabel = NSTextField(labelWithString: "")
  private let shortcutLabel = NSTextField(labelWithString: "")
  private var applicationIcons: [pid_t: NSImage] = [:]
  private var browserIcons: [String: NSImage] = [:]
  private let freshnessLabel = NSTextField(labelWithString: "")
  private let statusButton = NSButton()
  private let progressIndicator = NSProgressIndicator()
  private var cancellables = Set<AnyCancellable>()
  private var resultsBottomConstraint: NSLayoutConstraint?
  private var freshnessTrailingConstraint: NSLayoutConstraint?
  private var freshnessTrailingToPermissionConstraint: NSLayoutConstraint?
  private var renderScheduled = false
  private var renderedEntries: [WindowSearchNode] = []
  private var forceReloadOnNextRender = false
  private var isSynchronizingOutline = false
  private var preferredHeight: CGFloat?
  private var resultsHaveFocus = false
  private var hoveredSelectionID: WindowSearchNodeID?
  private var showsFirstUseHint = false
  private var revealSelectionOnNextRender = false
  private var lastSynchronizedSelectionID: WindowSearchNodeID?
  private(set) var isPrimary = false

  private let recordSearchHint: () -> Bool
  private let modeSwitchShortcut: () -> KeyShortcut?
  private let sourceBadgeHex: (WorkSource) -> String

  init(
    session: SearchSession,
    recordSearchHint: @escaping () -> Bool = {
      SettingsStore.shared.recordSearchHintPresentation()
    },
    modeSwitchShortcut: @escaping () -> KeyShortcut? = {
      SettingsStore.shared.modeSwitchShortcut
    },
    sourceBadgeHex: @escaping (WorkSource) -> String = {
      SettingsStore.shared.sourceBadgeHex(for: $0)
    }
  ) {
    self.recordSearchHint = recordSearchHint
    self.modeSwitchShortcut = modeSwitchShortcut
    self.sourceBadgeHex = sourceBadgeHex
    self.session = session
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    let rootView = SearchSurfaceView()
    rootView.onCloseShortcut = { [weak self] event in
      self?.handleCloseShortcut(event) == true
    }
    rootView.onScopeShortcut = { [weak self] event in
      self?.handleScopeShortcut(event) == true
    }
    rootView.wantsLayer = true
    rootView.layer?.cornerRadius = WinnowMotion.launcherCornerRadius
    rootView.layer?.cornerCurve = .continuous
    rootView.layer?.masksToBounds = true
    rootView.layer?.borderWidth = 1

    visualEffectView.material = .popover
    visualEffectView.blendingMode = .behindWindow
    visualEffectView.state = .active
    visualEffectView.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(visualEffectView)
    NSLayoutConstraint.activate([
      visualEffectView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
      visualEffectView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
      visualEffectView.topAnchor.constraint(equalTo: rootView.topAnchor),
      visualEffectView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
    ])

    configureSearchField()
    configureOutlineView()
    configureStatusView()

    rootView.addSubview(searchField)
    configureModeSwitcher()
    rootView.addSubview(modeSwitcher)
    configureScopeBar()
    rootView.addSubview(scopeBar)
    scopeActivePillView.isHidden = true
    scopeHoverPillView.isHidden = true
    scopeHoverPillView.alphaValue = 0
    rootView.addSubview(scopeActivePillView, positioned: .below, relativeTo: scopeBar)
    rootView.addSubview(scopeHoverPillView, positioned: .below, relativeTo: scopeActivePillView)
    permissionButton.bezelStyle = .inline
    permissionButton.font = .systemFont(ofSize: 11)
    permissionButton.target = self
    permissionButton.action = #selector(requestWindowPermission)
    permissionButton.translatesAutoresizingMaskIntoConstraints = false
    permissionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    permissionButton.setContentHuggingPriority(.required, for: .horizontal)
    rootView.addSubview(permissionButton)
    rootView.addSubview(scrollView)
    rootView.addSubview(statusContainer)
    freshnessLabel.font = .systemFont(ofSize: 11)
    freshnessLabel.textColor = .secondaryLabelColor
    freshnessLabel.lineBreakMode = .byTruncatingTail
    freshnessLabel.maximumNumberOfLines = 1
    freshnessLabel.cell?.truncatesLastVisibleLine = true
    freshnessLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    freshnessLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    freshnessLabel.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(freshnessLabel)
    shortcutLabel.font = .systemFont(ofSize: 11)
    shortcutLabel.textColor = .secondaryLabelColor
    shortcutLabel.lineBreakMode = .byTruncatingTail
    shortcutLabel.maximumNumberOfLines = 1
    shortcutLabel.cell?.truncatesLastVisibleLine = true
    shortcutLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(shortcutLabel)
    let separator = NSBox()
    separator.boxType = .separator
    separator.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(separator)
    bottomSeparator.boxType = .separator
    bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(bottomSeparator)

    let clickRecognizer = NSClickGestureRecognizer(
      target: self,
      action: #selector(requestPrimary)
    )
    clickRecognizer.delaysPrimaryMouseButtonEvents = false
    rootView.addGestureRecognizer(clickRecognizer)

    let resultsBottom = scrollView.bottomAnchor.constraint(
      equalTo: rootView.bottomAnchor, constant: -38)
    resultsBottomConstraint = resultsBottom
    let freshnessTrailing = freshnessLabel.trailingAnchor.constraint(
      equalTo: rootView.trailingAnchor, constant: -20)
    let freshnessTrailingToPermission = freshnessLabel.trailingAnchor.constraint(
      equalTo: permissionButton.leadingAnchor, constant: -8)
    freshnessTrailingConstraint = freshnessTrailing
    freshnessTrailingToPermissionConstraint = freshnessTrailingToPermission
    NSLayoutConstraint.activate([
      modeSwitcher.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      modeSwitcher.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
      modeSwitcher.heightAnchor.constraint(equalToConstant: 28),
      searchField.leadingAnchor.constraint(equalTo: modeSwitcher.trailingAnchor, constant: 10),
      searchField.trailingAnchor.constraint(
        equalTo: rootView.trailingAnchor,
        constant: -20
      ),
      searchField.topAnchor.constraint(
        equalTo: rootView.topAnchor,
        constant: 20
      ),
      searchField.heightAnchor.constraint(equalToConstant: 36),

      scopeBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      scopeBar.trailingAnchor.constraint(lessThanOrEqualTo: rootView.trailingAnchor, constant: -20),
      scopeBar.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
      scopeBar.heightAnchor.constraint(equalToConstant: 26),

      scrollView.leadingAnchor.constraint(
        equalTo: rootView.leadingAnchor,
        constant: 12
      ),
      scrollView.trailingAnchor.constraint(
        equalTo: rootView.trailingAnchor,
        constant: -12
      ),
      scrollView.topAnchor.constraint(
        equalTo: scopeBar.bottomAnchor,
        constant: 10
      ),
      resultsBottom,
      separator.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      separator.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      separator.topAnchor.constraint(equalTo: scopeBar.bottomAnchor, constant: 6),
      bottomSeparator.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      bottomSeparator.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      bottomSeparator.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
      shortcutLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      shortcutLabel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      shortcutLabel.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -14),
      freshnessLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      freshnessTrailing,
      permissionButton.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      permissionButton.centerYAnchor.constraint(equalTo: freshnessLabel.centerYAnchor),
      freshnessLabel.bottomAnchor.constraint(equalTo: shortcutLabel.topAnchor, constant: -5),

      statusContainer.leadingAnchor.constraint(
        equalTo: rootView.leadingAnchor,
        constant: 20
      ),
      statusContainer.trailingAnchor.constraint(
        equalTo: rootView.trailingAnchor,
        constant: -20
      ),
      statusContainer.topAnchor.constraint(
        equalTo: scopeBar.bottomAnchor,
        constant: 10
      ),
      statusContainer.bottomAnchor.constraint(
        equalTo: rootView.bottomAnchor,
        constant: -58
      ),
    ])

    view = rootView
    bindSession()
    render()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    resetCommandShortcutHints()
  }

  override func flagsChanged(with event: NSEvent) {
    handleFlagsChanged(event)
    super.flagsChanged(with: event)
  }

  func setPrimary(_ isPrimary: Bool) {
    if isPrimary, !self.isPrimary {
      showsFirstUseHint = recordSearchHint()
    }
    if !isPrimary {
      showsCommandShortcuts = false
    }
    self.isPrimary = isPrimary
    searchField.isEnabled = isPrimary
    let targetAlpha: CGFloat = isPrimary ? 1 : 0.72
    if !WinnowMotion.reduceMotion, view.window?.isVisible == true {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitFast
        context.timingFunction = WinnowMotion.easeOut
        searchField.animator().alphaValue = targetAlpha
      }
    } else {
      searchField.alphaValue = targetAlpha
    }
    updateShortcutHint()
    updateScopeBar()
  }

  func focusSearchField() {
    guard isPrimary else {
      return
    }
    makeSearchFieldFirstResponder()
    DispatchQueue.main.async { [weak self] in
      self?.makeSearchFieldFirstResponder()
    }
  }

  func controlTextDidChange(_ notification: Notification) {
    guard isPrimary else {
      return
    }
    guard session.query != searchField.stringValue else {
      return
    }
    hoveredSelectionID = nil
    revealSelectionOnNextRender = true
    session.updateQuery(searchField.stringValue)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
    -> Bool
  {
    guard isPrimary, !textView.hasMarkedText() else { return false }
    switch commandSelector {
    case #selector(NSResponder.moveDown(_:)):
      moveSelection(by: 1)
    case #selector(NSResponder.moveUp(_:)):
      moveSelection(by: -1)
    case #selector(NSResponder.insertTab(_:)):
      cycleCurrentScopeLayer(by: 1)
    case #selector(NSResponder.insertBacktab(_:)):
      cycleCurrentScopeLayer(by: -1)
    case #selector(NSResponder.insertNewline(_:)):
      activateSelectedWindow()
    case #selector(NSResponder.cancelOperation(_:)):
      handleEscape()
    case #selector(NSResponder.deleteBackward(_:)):
      return false
    case #selector(NSResponder.moveLeft(_:)):
      guard textView.string.isEmpty else { return false }
      navigateHierarchy(direction: -1)
    case #selector(NSResponder.moveRight(_:)):
      guard textView.string.isEmpty else { return false }
      navigateHierarchy(direction: 1)
    default:
      return false
    }
    return true
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    numberOfChildrenOfItem item: Any?
  ) -> Int {
    guard let item else {
      return renderedEntries.count
    }
    return (item as? WindowSearchNode)?.children.count ?? 0
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    child index: Int,
    ofItem item: Any?
  ) -> Any {
    guard let item else {
      return renderedEntries[index]
    }
    guard let node = item as? WindowSearchNode else {
      preconditionFailure("Unexpected search result node")
    }
    return node.children[index]
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    isItemExpandable item: Any
  ) -> Bool {
    (item as? WindowSearchNode)?.isExpandable == true
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    shouldSelectItem item: Any
  ) -> Bool {
    (item as? WindowSearchNode)?.isSelectable == true
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
    (item as? WindowSearchNode)?.isSection == true
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    shouldShowOutlineCellForItem item: Any
  ) -> Bool {
    (item as? WindowSearchNode)?.isSection != true
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    shouldExpandItem item: Any
  ) -> Bool {
    (item as? WindowSearchNode)?.isExpandable == true
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    shouldCollapseItem item: Any
  ) -> Bool {
    (item as? WindowSearchNode)?.isExpandable == true
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    recordExpansion(notification, expanded: true)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    recordExpansion(notification, expanded: false)
  }

  private func recordExpansion(_ notification: Notification, expanded: Bool) {
    guard !isSynchronizingOutline,
      let node = notification.userInfo?["NSObject"] as? WindowSearchNode
    else { return }
    session.setApplicationExpanded(nodeID: node.id, expanded: expanded)
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    viewFor tableColumn: NSTableColumn?,
    item: Any
  ) -> NSView? {
    guard let node = item as? WindowSearchNode else {
      return nil
    }

    if node.isSection {
      let identifier = NSUserInterfaceItemIdentifier("SearchSectionCell")
      let cell =
        outlineView.makeView(withIdentifier: identifier, owner: self) as? SearchSectionCell
        ?? SearchSectionCell(frame: .zero)
      cell.identifier = identifier
      cell.titleLabel.stringValue = node.displayTitle
      return cell
    }

    let identifier = NSUserInterfaceItemIdentifier("SearchResultCell")
    let cell =
      outlineView.makeView(withIdentifier: identifier, owner: self) as? SearchResultCell
      ?? SearchResultCell(frame: .zero)
    cell.identifier = identifier
    let window = node.activationWindow
    let isChild = session.parentApplication(of: node.id) != nil
    cell.titleLabel.stringValue =
      node.isApplication
      ? (window?.applicationName ?? node.displayTitle)
      : (window.map { $0.title.isEmpty ? $0.applicationName : $0.title } ?? node.displayTitle)
    cell.titleLabel.font = .systemFont(
      ofSize: node.isApplication ? 12 : 14,
      weight: node.isApplication ? .semibold : .medium)
    cell.titleLabel.textColor = node.isApplication ? .secondaryLabelColor : .labelColor
    switch node.kind {
    case .application: cell.setBadge("应用", color: .systemIndigo)
    case .window: cell.setBadge("窗口", color: .systemBlue)
    case .tab: cell.setBadge("标签", color: .systemTeal)
    case .site where node.site?.source == .user: cell.setBadge("网站", color: .systemPurple)
    case .site: cell.setBadge("书签", color: .systemOrange)
    case .link: cell.setBadge("链接", color: .systemGreen)
    case .work:
      if let work = node.work {
        let color: NSColor =
          switch work.status {
          case .blocked, .waiting: .systemRed
          case .possible, .review: .systemOrange
          case .running: .systemGreen
          case .unread: .systemBlue
          case .unknown, .ended: .systemGray
          }
        cell.setBadge(work.status.label, color: color)
      }
    case .modeSwitch:
      cell.setBadge("工作中心", color: .systemIndigo)
    case .section: break
    }
    var details: [String] = []
    if node.kind == .modeSwitch {
      let shortcutText = modeSwitchShortcut()?.displayString ?? "点击模式按钮"
      details.append("按 ↵ 或 \(shortcutText) 转到工作中心查看匹配项")
    }
    if let work = node.work {
      cell.setSourceBadge(
        work.source.rawValue, hex: sourceBadgeHex(work.source))
      details = [work.source == .bosun ? "任务" : "", work.project].filter {
        !$0.isEmpty
      }
      if work.source == .bosun, let taskID = work.id.split(separator: ":").last {
        details.append(String(taskID))
      }
      if work.status == .possible { details.append("模型推测") }
      details += work.workspaces.map(Self.formattedWorkspacePath)
      details.append(WorkRelativeTime.string(from: work.updated, now: Date()))
      details.append(
        work.url != nil
          ? (work.source == .bosun ? "直达任务" : "直达会话")
          : (work.terminalHint != nil
            ? "直达终端"
            : (work.isCLI
              ? "复制恢复命令"
              : (work.source == .antigravity
                ? antigravityRowBadge(for: SettingsStore.shared.antigravityNavigationMode)
                : "仅打开应用"))))
    } else {
      cell.setSourceBadge(nil, hex: nil)
    }
    if let tab = node.tab {
      if let breadcrumb = node.breadcrumb { details.append(breadcrumb) }
      details.append(tab.url)
    }
    if let site = node.site {
      if let host = URLNormalizer.host(site.url) { details.append(host) }
      if site.source == .chromeBookmarkBackup { details.append("备份") }
      if let group = site.group, !group.isEmpty { details.append(group) }
    }
    if let linkURL = node.linkURL {
      details.append("在默认浏览器打开")
      cell.toolTip = linkURL.absoluteString
    }
    if !node.isApplication, !isChild, let window,
      cell.titleLabel.stringValue != window.applicationName
    {
      details.append(window.applicationName)
    }
    if let window = node.window {
      if window.isMinimized { details.append("已最小化") }
      if case .stale = window.discoveryFreshness { details.append("上次记录") }
      if window.discoveryConfidence == .probable { details.append("可能匹配") }
      if window.discoveryConfidence == .inventoryOnly { details.append("权限受限") }
    }
    cell.setDetailText(details.joined(separator: " · "))
    cell.countLabel.stringValue =
      node.isApplication
      ? "\(node.children.count) 个窗口"
      : (node.isExpandable ? "\(node.children.count) 个标签页" : "")
    cell.icon.image =
      window.flatMap { applicationIcon(for: $0) }
      ?? (node.tab ?? node.descendants.lazy.compactMap(\.tab).first).flatMap { tab in
        browserIcon(for: tab.browserBundleIdentifier)
      }
      ?? NSImage(
        systemSymbolName: iconName(for: node),
        accessibilityDescription: node.site == nil ? "窗口" : "网站")
    cell.toolTip =
      node.work.map { "\($0.title)\n\(details.joined(separator: " · "))" }
      ?? node.site.map { "\($0.title)\n\($0.url)" }
      ?? node.linkURL?.absoluteString
      ?? node.tab.map { "\($0.browserName) — \($0.title)\n\($0.url)" }
      ?? node.window.map { "\($0.applicationName) — \($0.title)" }
    if let window = node.window, case .stale = window.discoveryFreshness {
      cell.toolTip =
        (cell.toolTip ?? "")
        + "\n此应用未响应最近一次刷新，当前显示上次记录的窗口。"
    }
    return cell
  }

  private static func formattedWorkspacePath(_ rawPath: String) -> String {
    let decoded: String
    if rawPath.hasPrefix("file://"), let url = URL(string: rawPath), url.isFileURL {
      decoded = url.path
    } else {
      decoded = rawPath
    }
    let home = NSHomeDirectory()
    if decoded == home { return "~" }
    if decoded.hasPrefix(home + "/") {
      return "~" + decoded.dropFirst(home.count)
    }
    return decoded
  }

  private func iconName(for node: WindowSearchNode) -> String {
    if node.kind == .modeSwitch { return "arrow.right.circle" }
    if let item = node.work {
      return item.source == .bosun ? "checklist" : "bubble.left.and.text.bubble.right"
    }
    if node.site != nil { return "globe" }
    if node.linkURL != nil { return "arrow.up.right.square" }
    if node.tab != nil { return "globe" }
    return "macwindow"
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isSynchronizingOutline else { return }
    hoveredSelectionID = nil
    let row = outlineView.selectedRow
    guard
      row >= 0,
      let node = outlineView.item(atRow: row) as? WindowSearchNode
    else {
      return
    }
    session.selectNode(id: node.id)
    updateShortcutHint()
  }

  private func configureSearchField() {
    searchField.placeholderString = "搜索或粘贴网址，w 搜窗口，tb 搜标签，bm 搜书签…"
    searchField.delegate = self
    searchField.font = .systemFont(ofSize: 15.5, weight: .regular)
    searchField.isBezeled = true
    searchField.drawsBackground = false
    searchField.focusRingType = .none
    searchField.setAccessibilityLabel("搜索窗口、标签页、网站、会话或任务")
    searchField.setAccessibilityHelp("输入 w 加空格搜索窗口，tb 加空格搜索标签页，bm 加空格搜索书签")
    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.onMoveSelection = { [weak self] offset in
      self?.moveSelection(by: offset)
    }
    searchField.onCycleScope = { [weak self] delta in
      self?.cycleCurrentScopeLayer(by: delta)
    }
    searchField.onNavigateHierarchy = { [weak self] direction in
      guard let self, self.searchField.stringValue.isEmpty else { return }
      self.navigateHierarchy(direction: direction)
    }
    searchField.onConfirmSelection = { [weak self] in
      self?.activateSelectedWindow()
    }
    searchField.onCloseShortcut = { [weak self] event in
      self?.handleCloseShortcut(event) == true
    }
    searchField.onScopeShortcut = { [weak self] event in
      self?.handleScopeShortcut(event) == true
    }
    searchField.onCancel = { [weak self] in
      self?.handleEscape()
    }
  }

  private func configureModeSwitcher() {
    modeSwitcher.translatesAutoresizingMaskIntoConstraints = false
    let stack = NSStackView()
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false

    for mode in LauncherMode.allCases {
      let button = ScopePillButton()
      button.usesSharedPillHighlight = true
      button.locksWidthToBold = true
      button.identifier = NSUserInterfaceItemIdentifier("mode.\(mode.rawValue)")
      button.target = self
      button.action = #selector(selectModeAction(_:))
      modeButtons[mode] = button
      stack.addArrangedSubview(button)
    }

    modeSwitcher.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: modeSwitcher.leadingAnchor, constant: 3),
      stack.trailingAnchor.constraint(equalTo: modeSwitcher.trailingAnchor, constant: -3),
      stack.topAnchor.constraint(equalTo: modeSwitcher.topAnchor, constant: 2),
      stack.bottomAnchor.constraint(equalTo: modeSwitcher.bottomAnchor, constant: -2),
    ])
  }

  private func configureScopeBar() {
    scopeBar.orientation = .horizontal
    scopeBar.alignment = .centerY
    scopeBar.spacing = 4
    scopeBar.detachesHiddenViews = true
    scopeBar.setAccessibilityRole(.tabGroup)
    scopeBar.setAccessibilityLabel("搜索范围")
    scopeBar.translatesAutoresizingMaskIntoConstraints = false

    for scope in SearchScope.topLevelScopes {
      let button = ScopePillButton()
      button.usesSharedPillHighlight = true
      button.identifier = NSUserInterfaceItemIdentifier("scope.\(scope.rawValue)")
      button.target = self
      button.action = #selector(selectTopLevelScope(_:))
      button.onHoverChange = { [weak self] btn, hovered in
        self?.handleScopeButtonHover(btn, hovered: hovered)
      }
      topLevelScopeButtons[scope] = button
      scopeBar.addArrangedSubview(button)
    }

    for filter in WorkScopeFilter.allCases {
      let button = ScopePillButton()
      button.usesSharedPillHighlight = true
      button.identifier = NSUserInterfaceItemIdentifier("work.\(filter.rawValue)")
      button.target = self
      button.action = #selector(selectWorkFilter(_:))
      button.onHoverChange = { [weak self] btn, hovered in
        self?.handleScopeButtonHover(btn, hovered: hovered)
      }
      button.isHidden = true
      workFilterButtons[filter] = button
      scopeBar.addArrangedSubview(button)
    }
  }

  private func handleScopeButtonHover(_ button: ScopePillButton, hovered: Bool) {
    if hovered {
      if button.isSelectedState {
        // Never stack the hover highlight underneath the active selection pill.
        hoveredScopeButton = nil
        hideScopeHoverPill()
        return
      }
      let wasHidden = hoveredScopeButton == nil || scopeHoverPillView.isHidden
      hoveredScopeButton = button
      let targetFrame = view.convert(button.bounds, from: button)
      guard targetFrame.width > 0, targetFrame.height > 0 else { return }
      scopeHoverPillView.isHidden = false
      if wasHidden || WinnowMotion.reduceMotion {
        // First entry fades in right where the pointer landed (no fly-in from origin).
        scopeHoverPillView.frame = targetFrame
        if WinnowMotion.reduceMotion {
          scopeHoverPillView.alphaValue = 1
        } else {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = WinnowMotion.appKitFast
            context.timingFunction = WinnowMotion.easeOut
            scopeHoverPillView.animator().alphaValue = 1
          }
        }
      } else {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = WinnowMotion.appKitFast
          context.timingFunction = WinnowMotion.easeOut
          context.allowsImplicitAnimation = true
          scopeHoverPillView.animator().frame = targetFrame
          scopeHoverPillView.animator().alphaValue = 1
        }
      }
    } else if hoveredScopeButton === button {
      hoveredScopeButton = nil
      hideScopeHoverPill()
    }
  }

  private func hideScopeHoverPill() {
    if WinnowMotion.reduceMotion {
      scopeHoverPillView.alphaValue = 0
      scopeHoverPillView.isHidden = true
    } else {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitFastExit
        context.timingFunction = WinnowMotion.easeOut
        scopeHoverPillView.animator().alphaValue = 0
      } completionHandler: { [weak self] in
        Task { @MainActor in
          guard let self, self.hoveredScopeButton == nil else { return }
          self.scopeHoverPillView.isHidden = true
        }
      }
    }
  }

  private func updateScopeActivePill(targetButton: ScopePillButton?, animated: Bool) {
    guard let targetButton, !targetButton.isHidden else {
      scopeActivePillView.isHidden = true
      return
    }
    if hoveredScopeButton === targetButton {
      hoveredScopeButton = nil
      hideScopeHoverPill()
    }
    let targetFrame = view.convert(targetButton.bounds, from: targetButton)
    guard targetFrame.width > 0, targetFrame.height > 0 else { return }
    let shouldAnimate = animated && hasPlacedScopePill && !WinnowMotion.reduceMotion
    scopeActivePillView.isHidden = false
    if shouldAnimate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = WinnowMotion.appKitModerate
        context.timingFunction = WinnowMotion.easeOut
        context.allowsImplicitAnimation = true
        scopeActivePillView.animator().frame = targetFrame
      }
    } else {
      scopeActivePillView.frame = targetFrame
    }
    hasPlacedScopePill = true
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    let inWorkCenter = session.isInWorkCenterView
    if let modeButton = modeButtons[inWorkCenter ? .workCenter : .switcher] {
      modeSwitcher.updateActivePill(targetButton: modeButton, animated: false)
    }
    let activeScopeButton: ScopePillButton? =
      inWorkCenter
      ? workFilterButtons[session.activeWorkFilter]
      : topLevelScopeButtons[session.effectiveScope]
    updateScopeActivePill(targetButton: activeScopeButton, animated: false)
    scrollView.updateBottomFadeMask()
  }

  private func updateScopeBar() {
    let inWorkCenter = session.isInWorkCenterView
    let workCount = session.topLevelWorkCount()
    let showShortcuts = showsCommandShortcuts && isPrimary
    let modeShortcutText = modeSwitchShortcut()?.displayString
    modeSwitcher.toolTip =
      modeShortcutText.map { "在「切换」与「工作」间转换（\($0)）" } ?? "在「切换」与「工作」间转换"

    modeButtons[.switcher]?.configure(
      title: LauncherMode.switcher.label,
      count: nil,
      selected: !inWorkCenter,
      dimmed: false)
    modeButtons[.workCenter]?.configure(
      title: LauncherMode.workCenter.label,
      count: workCount > 0 ? workCount : nil,
      selected: inWorkCenter,
      dimmed: false)

    if inWorkCenter {
      searchField.placeholderString = "筛选会话或任务，@wait / @review / @run…"
      let counts = session.workFilterCounts()
      let activeFilter = session.activeWorkFilter
      for scope in SearchScope.topLevelScopes {
        topLevelScopeButtons[scope]?.isHidden = true
      }
      for (index, filter) in WorkScopeFilter.allCases.enumerated() {
        guard let button = workFilterButtons[filter] else { continue }
        button.isHidden = false
        let count = counts[filter] ?? 0
        button.configure(
          title: filter.label, count: count,
          shortcutHint: showShortcuts ? "⌘\(index + 1)" : nil,
          selected: filter == activeFilter, dimmed: count == 0)
      }
    } else {
      searchField.placeholderString = "搜索或粘贴网址，w/tb/bm/wk/@ 前缀切换…"
      let counts = session.topLevelFacetCounts()
      let activeScope = session.effectiveScope
      for filter in WorkScopeFilter.allCases {
        workFilterButtons[filter]?.isHidden = true
      }
      for (index, scope) in SearchScope.topLevelScopes.enumerated() {
        guard let button = topLevelScopeButtons[scope] else { continue }
        button.isHidden = false
        let count = counts[scope] ?? 0
        button.configure(
          title: scope.label, count: count,
          shortcutHint: showShortcuts ? "⌘\(index + 1)" : nil,
          selected: scope == activeScope, dimmed: count == 0)
      }
    }

    let modeSwitched = lastScopeModeWasWork != nil && lastScopeModeWasWork != inWorkCenter
    lastScopeModeWasWork = inWorkCenter
    let animatePills = view.window?.isVisible == true && !WinnowMotion.reduceMotion
    if modeSwitched {
      hoveredScopeButton = nil
      scopeHoverPillView.alphaValue = 0
      scopeHoverPillView.isHidden = true
    }
    modeSwitcher.layoutSubtreeIfNeeded()
    scopeBar.layoutSubtreeIfNeeded()
    if let modeButton = modeButtons[inWorkCenter ? .workCenter : .switcher] {
      modeSwitcher.updateActivePill(
        targetButton: modeButton, animated: animatePills && modeSwitched)
    }
    let activeScopeButton: ScopePillButton? =
      inWorkCenter
      ? workFilterButtons[session.activeWorkFilter]
      : topLevelScopeButtons[session.effectiveScope]
    updateScopeActivePill(targetButton: activeScopeButton, animated: animatePills && !modeSwitched)
  }

  private func applyScope(_ scope: SearchScope) {
    if !isPrimary { onRequestPrimary?() }
    guard isPrimary else {
      updateScopeBar()
      return
    }
    if let editor = view.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
      updateScopeBar()
      return
    }
    hoveredSelectionID = nil
    revealSelectionOnNextRender = true
    if session.hasQueryScopePrefix { session.updateQuery(session.searchTerm) }
    session.setScope(scope)
    updateScopeBar()
    updateShortcutHint()
    focusSearchField()
  }

  private func switchMode(_ mode: LauncherMode) {
    if !isPrimary { onRequestPrimary?() }
    guard isPrimary else {
      updateScopeBar()
      return
    }
    if let editor = view.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
      updateScopeBar()
      return
    }
    hoveredSelectionID = nil
    revealSelectionOnNextRender = true
    session.setMode(mode, preserveQuery: true)
    updateScopeBar()
    updateShortcutHint()
    focusSearchField()
  }

  private func toggleMode() {
    switchMode(session.activeMode == .switcher ? .workCenter : .switcher)
  }

  private func applyWorkFilter(_ filter: WorkScopeFilter) {
    if !isPrimary { onRequestPrimary?() }
    guard isPrimary else {
      updateScopeBar()
      return
    }
    if let editor = view.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
      updateScopeBar()
      return
    }
    hoveredSelectionID = nil
    revealSelectionOnNextRender = true
    if session.isWorkQuery { session.updateQuery(session.searchTerm) }
    session.setWorkFilter(filter)
    updateScopeBar()
    updateShortcutHint()
    focusSearchField()
  }

  @objc
  private func selectModeAction(_ sender: NSButton) {
    guard let mode = modeButtons.first(where: { $0.value === sender })?.key else {
      return
    }
    switchMode(mode)
  }

  @objc
  private func selectTopLevelScope(_ sender: NSButton) {
    guard let scope = topLevelScopeButtons.first(where: { $0.value === sender })?.key else {
      return
    }
    applyScope(scope)
  }

  @objc
  private func selectWorkFilter(_ sender: NSButton) {
    guard let filter = workFilterButtons.first(where: { $0.value === sender })?.key else {
      return
    }
    applyWorkFilter(filter)
  }

  @objc
  private func requestWindowPermission() {
    if !isPrimary { onRequestPrimary?() }
    guard isPrimary else { return }
    onRequestAccessibility?()
  }

  private func configureOutlineView() {
    let column = NSTableColumn(
      identifier: NSUserInterfaceItemIdentifier("SearchResults")
    )
    column.resizingMask = .autoresizingMask
    outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    outlineView.autoresizesOutlineColumn = false
    outlineView.autoresizingMask = [.width]
    outlineView.addTableColumn(column)
    outlineView.outlineTableColumn = column
    outlineView.headerView = nil
    outlineView.dataSource = self
    outlineView.delegate = self
    outlineView.allowsEmptySelection = true
    outlineView.allowsMultipleSelection = false
    outlineView.backgroundColor = .clear
    outlineView.focusRingType = .none
    outlineView.style = .plain
    outlineView.floatsGroupRows = false
    outlineView.indentationPerLevel = 18
    outlineView.intercellSpacing = NSSize(width: 0, height: 2)
    outlineView.rowHeight = 46
    outlineView.target = self
    outlineView.action = #selector(activateClickedRow)
    outlineView.acceptsKeyboardInput = { [weak self] in
      self?.isPrimary == true
    }
    outlineView.onMoveSelection = { [weak self] offset in
      self?.moveSelection(by: offset)
    }
    outlineView.onCycleScope = { [weak self] delta in
      self?.cycleCurrentScopeLayer(by: delta)
    }
    outlineView.onNavigateHierarchy = { [weak self] direction in
      self?.navigateHierarchy(direction: direction)
    }
    outlineView.onConfirmSelection = { [weak self] in
      self?.activateSelectedWindow()
    }
    outlineView.onCloseShortcut = { [weak self] event in
      self?.handleCloseShortcut(event) == true
    }
    outlineView.onScopeShortcut = { [weak self] event in
      self?.handleScopeShortcut(event) == true
    }
    outlineView.onReturnToSearch = { [weak self] event in
      guard let self, self.isPrimary else { return }
      self.makeSearchFieldFirstResponder()
      if let event, let editor = self.searchField.currentEditor() as? NSTextView {
        editor.keyDown(with: event)
      }
    }
    outlineView.onFocusChange = { [weak self] focused in
      self?.resultsHaveFocus = focused
      self?.updateShortcutHint()
    }
    outlineView.onHoverNode = { [weak self] node in
      self?.selectHoveredNode(node)
    }
    outlineView.onCancel = { [weak self] in
      self?.handleEscape()
    }

    scrollView.contentView = WindowResultsClipView()
    scrollView.documentView = outlineView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.horizontalScrollElasticity = .none
    scrollView.autohidesScrollers = true
    scrollView.translatesAutoresizingMaskIntoConstraints = false
  }

  private func configureStatusView() {
    statusContainer.translatesAutoresizingMaskIntoConstraints = false

    progressIndicator.style = .spinning
    progressIndicator.controlSize = .small
    progressIndicator.translatesAutoresizingMaskIntoConstraints = false

    statusLabel.alignment = .center
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.font = .systemFont(ofSize: 14)
    statusLabel.maximumNumberOfLines = 2
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    statusLabel.translatesAutoresizingMaskIntoConstraints = false

    statusButton.bezelStyle = .rounded
    statusButton.target = self
    statusButton.action = #selector(performStatusAction)
    statusButton.translatesAutoresizingMaskIntoConstraints = false

    let stack = NSStackView(
      views: [progressIndicator, statusLabel, statusButton]
    )
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    statusContainer.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(
        equalTo: statusContainer.centerXAnchor
      ),
      stack.centerYAnchor.constraint(
        equalTo: statusContainer.centerYAnchor
      ),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: statusContainer.leadingAnchor
      ),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: statusContainer.trailingAnchor
      ),
    ])
  }

  private func bindSession() {
    session.$query
      .removeDuplicates()
      .sink { [weak self] query in
        guard let self, self.searchField.stringValue != query else {
          return
        }
        self.searchField.stringValue = query
      }
      .store(in: &cancellables)

    session.objectWillChange
      .sink { [weak self] in
        guard let self, !self.renderScheduled else { return }
        self.renderScheduled = true
        DispatchQueue.main.async {
          self.renderScheduled = false
          self.render()
        }
      }
      .store(in: &cancellables)

    NotificationCenter.default.publisher(for: SettingsStore.workSourceColorsDidChangeNotification)
      .sink { [weak self] _ in
        self?.reloadSourceBadges()
      }
      .store(in: &cancellables)

    NotificationCenter.default.publisher(for: SettingsStore.shortcutsDidChangeNotification)
      .sink { [weak self] _ in
        // 模式切换行的说明文字含快捷键，需要重新配置单元格。
        self?.reloadSourceBadges()
        self?.updateScopeBar()
        self?.updateShortcutHint()
      }
      .store(in: &cancellables)

    NotificationCenter.default.publisher(
      for: SettingsStore.antigravityNavigationModeDidChangeNotification
    )
    .sink { [weak self] _ in
      self?.reloadSourceBadges()
      self?.updateShortcutHint()
    }
    .store(in: &cancellables)
  }

  private func antigravityRowBadge(for mode: AntigravityNavigationMode) -> String {
    switch mode {
    case .fullWithSearch: "直达会话"
    case .windowAndSidebar: "精确直达"
    case .appOnly: "仅打开应用"
    }
  }

  private func reloadSourceBadges() {
    guard !renderedEntries.isEmpty else { return }
    forceReloadOnNextRender = true
    render()
  }

  private func render() {
    isSynchronizingOutline = true
    // 内容没变时保留当前节点对象，不 reload：避免后台刷新（标签页、工作项、窗口新鲜度）
    // 重新配置所有单元格、打断滚动位置。数据源始终读 renderedEntries，保证与大纲视图一致。
    let nextEntries = session.displayEntries
    if forceReloadOnNextRender
      || !WindowSearchNode.haveSameContent(renderedEntries, nextEntries)
    {
      forceReloadOnNextRender = false
      renderedEntries = nextEntries
      outlineView.reloadData()
    }
    func synchronizeExpansion(_ nodes: [WindowSearchNode]) {
      for node in nodes where node.isExpandable {
        if session.isExpanded(node) {
          if !outlineView.isItemExpanded(node) { outlineView.expandItem(node) }
          synchronizeExpansion(node.children)
        } else if outlineView.isItemExpanded(node) {
          outlineView.collapseItem(node)
        }
      }
    }
    synchronizeExpansion(renderedEntries)
    scrollView.syncDocumentWidth()
    scrollView.updateBottomFadeMask()
    synchronizeSelection()
    isSynchronizingOutline = false
    updateScopeBar()
    updateShortcutHint()
    let resultHeight = (0..<outlineView.numberOfRows).reduce(CGFloat(0)) { height, row in
      guard let item = outlineView.item(atRow: row) else { return height }
      return height + self.outlineView(outlineView, heightOfRowByItem: item) + 2
    }
    let includesWorkNotices = session.isWorkScope || session.effectiveScope == .all
    // 检索中提示只在工作视图展示；切换模式下历史只用于“在工作中心查看”的计数，
    // 每次按键都显示会让页脚和面板高度闪烁。
    let historyLoadingNotice =
      session.isWorkScope && session.isSearchingHistory && session.historyWarning.isEmpty
      ? "正在检索本机历史元数据…" : ""
    let workNotice =
      includesWorkNotices
      ? [session.workAlert, session.historyWarning, historyLoadingNotice].filter { !$0.isEmpty }
        .joined(separator: "；")
      : ""
    let showsHistorySummary =
      includesWorkNotices && workNotice.isEmpty && !session.historyCoverage.isEmpty
    let needsWindowPermission = session.needsWindowPermission
    permissionButton.isHidden = !needsWindowPermission
    if needsWindowPermission {
      freshnessTrailingConstraint?.isActive = false
      freshnessTrailingToPermissionConstraint?.isActive = true
    } else {
      freshnessTrailingToPermissionConstraint?.isActive = false
      freshnessTrailingConstraint?.isActive = true
    }
    let hasDiscoveryWarning =
      needsWindowPermission || session.unavailableApplicationCount > 0
      || !session.unavailableBrowsers.isEmpty || !workNotice.isEmpty || showsHistorySummary
    let footerHeight: CGFloat = hasDiscoveryWarning ? 58 : 38
    resultsBottomConstraint?.constant = -footerHeight
    let height =
      session.contentState == .results
      ? max(180, resultHeight + 104 + footerHeight) : 240
    if preferredHeight != height {
      preferredHeight = height
      onPreferredHeightChange?(height)
    }

    let contentState = session.contentState
    var discoveryWarnings: [String] = []
    if needsWindowPermission { discoveryWarnings.append("窗口不可用：需要辅助功能权限。") }
    if !workNotice.isEmpty {
      discoveryWarnings.append(workNotice)
    } else if showsHistorySummary {
      discoveryWarnings.append("历史仅检索本机可读元数据")
    }
    if session.unavailableApplicationCount > 0 {
      discoveryWarnings.append(
        "\(session.unavailableApplicationCount) 个应用刷新失败")
    }
    if !session.unavailableBrowsers.isEmpty {
      discoveryWarnings.append(
        "标签页暂不可用：\(session.unavailableBrowsers.joined(separator: ", "))")
    }
    freshnessLabel.stringValue = discoveryWarnings.joined(separator: " ")

    var tooltipParts: [String] = []
    if needsWindowPermission { tooltipParts.append("窗口不可用：需要辅助功能权限。") }
    if includesWorkNotices {
      if !session.workWarning.isEmpty { tooltipParts.append(session.workWarning) }
      if !session.historyCoverage.isEmpty {
        tooltipParts.append(session.historyCoverage)
      } else if !session.historyWarning.isEmpty {
        tooltipParts.append(session.historyWarning)
      }
    }
    if session.unavailableApplicationCount > 0 {
      tooltipParts.append("\(session.unavailableApplicationCount) 个应用刷新失败")
    }
    if !session.unavailableBrowsers.isEmpty {
      tooltipParts.append(
        "标签页暂不可用：\(session.unavailableBrowsers.joined(separator: ", "))。\n"
          + "重新打开搜索可重试。若未启用浏览器控制权限，请在“系统设置 > 隐私与安全性 > 自动化”中检查。浏览器无响应时标签页也可能暂不可用。"
      )
    }
    let tooltip = tooltipParts.joined(separator: "\n")
    freshnessLabel.toolTip = tooltip.isEmpty ? nil : tooltip
    freshnessLabel.lineBreakMode = .byTruncatingTail
    freshnessLabel.isHidden = !hasDiscoveryWarning
    let showsResults = contentState == .results
    scrollView.isHidden = !showsResults
    bottomSeparator.isHidden = !showsResults
    statusContainer.isHidden = showsResults
    if showsResults {
      scrollView.updateBottomFadeMask()
    }

    progressIndicator.stopAnimation(nil)
    progressIndicator.isHidden = true
    statusButton.isHidden = true

    switch contentState {
    case .idle:
      statusLabel.stringValue = "就绪"
    case .loading:
      statusLabel.stringValue = "正在查找窗口…"
      progressIndicator.isHidden = false
      progressIndicator.startAnimation(nil)
    case .results:
      break
    case .emptyWindows:
      statusLabel.stringValue = "未找到可切换的窗口或标签页"
    case .noMatches:
      statusLabel.stringValue =
        session.isWorkScope
        ? "已接入的工作来源中没有匹配项" : webSearchQuery.map { "没有匹配；↵ 用默认浏览器搜索 “\($0)”" } ?? "没有匹配"
    case .accessibilityPermissionRequired:
      statusLabel.stringValue = "需要辅助功能权限才能查找窗口"
      statusButton.title = "授予辅助功能权限"
      statusButton.isHidden = false
    case .failed:
      statusLabel.stringValue = "窗口发现失败"
      statusButton.title = "重试"
      statusButton.isHidden = false
    }
  }

  private func synchronizeSelection() {
    let selectionChanged = lastSynchronizedSelectionID != session.selectedNodeID
    lastSynchronizedSelectionID = session.selectedNodeID
    guard let selectedNodeID = session.selectedNodeID else {
      revealSelectionOnNextRender = false
      outlineView.deselectAll(nil)
      return
    }

    for row in 0..<outlineView.numberOfRows {
      guard
        let node = outlineView.item(atRow: row) as? WindowSearchNode,
        node.id == selectedNodeID
      else {
        continue
      }
      if outlineView.selectedRow != row {
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      }
      if selectedNodeID != hoveredSelectionID,
        selectionChanged || revealSelectionOnNextRender
      {
        outlineView.scrollRowToVisible(row)
      }
      revealSelectionOnNextRender = false
      return
    }
    revealSelectionOnNextRender = false
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
    SearchResultRowView()
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    guard let node = item as? WindowSearchNode else { return 46 }
    if node.isSection { return 28 }
    return node.isApplication ? 36 : 42
  }

  /// 标签页节点的浏览器图标按 bundle ID 缓存，避免每次配置单元格都查询 LaunchServices。
  private func browserIcon(for bundleIdentifier: String) -> NSImage? {
    if let cached = browserIcons[bundleIdentifier] { return cached }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    browserIcons[bundleIdentifier] = icon
    return icon
  }

  private func applicationIcon(for window: WindowItem) -> NSImage? {
    if let cached = applicationIcons[window.processIdentifier] { return cached }
    let app = NSRunningApplication(processIdentifier: window.processIdentifier)
    let bundleURL =
      app?.bundleURL
      ?? window.applicationBundleIdentifier.flatMap {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
      }
    let icon = bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app?.icon
    if let icon { applicationIcons[window.processIdentifier] = icon }
    return icon
  }

  private func updateShortcutHint() {
    shortcutLabel.isHidden = session.contentState != .results
    let modeSwitchLabel = modeSwitchShortcut()?.displayString ?? "点击模式按钮"
    if let work = session.selectedNode?.work {
      let action =
        work.url != nil
        ? (work.source == .bosun ? "前往任务" : "前往会话")
        : (work.terminalHint != nil
          ? "前往终端"
          : (work.isCLI
            ? "复制恢复命令"
            : (work.source == .antigravity
              && SettingsStore.shared.antigravityNavigationMode.enablesDirectNavigation
              ? "前往会话"
              : "打开 \(work.source.rawValue) 并复制标题")))
      shortcutLabel.stringValue =
        session.isInWorkCenterView
        ? "↵ \(action)    ⇥/⇧⇥ 切筛选    ⇧↵ 独立窗口    \(modeSwitchLabel) 切换模式"
        : "↵ \(action)    @ 全部    @wait 等待回复    @review 待验收"
      return
    }
    if session.isInWorkCenterView {
      shortcutLabel.stringValue = "⇥/⇧⇥ 切筛选    ⇧↵ 打开独立窗口    \(modeSwitchLabel) 切换模式    esc 关闭"
      return
    }
    if showsFirstUseHint, session.query.isEmpty, !resultsHaveFocus {
      shortcutLabel.stringValue = "⇥/⇧⇥ 切筛选 · \(modeSwitchLabel) 切工作中心 · ⌘1–4 直达"
      return
    }
    let node = session.selectedNode
    let closeAction: String
    if node.flatMap({ CloseCommandTarget(node: $0) }) == nil {
      closeAction = ""
    } else if node?.tab != nil {
      closeAction = "Ctrl+Q 关闭标签"
    } else if node?.isApplication == true {
      closeAction = "Ctrl+Q 退出应用"
    } else if node?.window != nil {
      closeAction = "Ctrl+Q 关闭窗口"
    } else {
      closeAction = ""
    }
    if resultsHaveFocus, isPrimary {
      let confirmAction = confirmActionLabel(for: node)
      shortcutLabel.stringValue =
        ["↑↓ 选择", confirmAction, closeAction]
        .filter { !$0.isEmpty }
        .joined(separator: "    ")
      return
    }
    if let node, node.isApplication || (node.window == nil && node.isExpandable) {
      let hierarchyAction = session.isExpanded(node) ? "← 收起" : "→ 展开"
      shortcutLabel.stringValue =
        [hierarchyAction, "↵ 展开/收起", closeAction, "esc 关闭"]
        .filter { !$0.isEmpty }
        .joined(separator: "    ")
    } else if let node, let parent = session.parentNode(of: node.id), !parent.isSection {
      shortcutLabel.stringValue =
        ["← 收起分组", confirmActionLabel(for: node), closeAction]
        .filter { !$0.isEmpty }
        .joined(separator: "    ")
    } else {
      shortcutLabel.stringValue =
        ["↑↓ 选择", confirmActionLabel(for: node), closeAction, "esc 关闭"]
        .filter { !$0.isEmpty }
        .joined(separator: "    ")
    }
  }

  private func confirmActionLabel(for node: WindowSearchNode?) -> String {
    if node?.kind == .modeSwitch { return "↵ 切换模式" }
    if node?.site != nil || node?.linkURL != nil { return "↵ 打开" }
    if node?.isApplication == true || (node?.window == nil && node?.isExpandable == true) {
      return "↵ 展开/收起"
    }
    return "↵ 切换"
  }

  private func activateSelectedWindow() {
    guard isPrimary else { return }
    if let targetMode = session.selectedNode?.targetMode {
      switchMode(targetMode)
      return
    }
    if let work = session.selectedNode?.work {
      onOpenWork?(work)
      return
    }
    if let site = session.selectedNode?.site {
      onOpenSite?(site)
      return
    }
    if let linkURL = session.selectedNode?.linkURL {
      onOpenLink?(linkURL)
      return
    }
    if let tab = session.selectedNode?.tab {
      onActivateTab?(tab)
      return
    }
    if let node = session.selectedNode,
      node.isApplication || (node.window == nil && node.isExpandable)
    {
      session.setApplicationExpanded(nodeID: node.id, expanded: !session.isExpanded(node))
      return
    }
    guard let window = session.selectedWindow else {
      if let webSearchQuery { onSearchWeb?(webSearchQuery) }
      return
    }
    onActivateWindow?(window)
  }

  private var webSearchQuery: String? {
    guard !session.isInWorkCenterView, !session.hasQueryScopePrefix,
      session.effectiveScope == .all || session.effectiveScope == .sites
    else { return nil }
    let query = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || query.hasPrefix("@") ? nil : query
  }

  func handleScopeShortcut(_ event: NSEvent) -> Bool {
    guard isPrimary, let window = view.window, event.windowNumber == window.windowNumber else {
      return false
    }
    if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return false }

    if let shortcut = modeSwitchShortcut(), shortcut.matches(event) {
      toggleMode()
      return true
    }

    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let characters = event.charactersIgnoringModifiers?.lowercased()

    if modifiers.isEmpty && event.keyCode == 48 {
      cycleCurrentScopeLayer(by: 1)
      return true
    }

    switch modifiers {
    case .command:
      if let characters, let index = ["1", "2", "3", "4", "5", "6"].firstIndex(of: characters) {
        if session.isInWorkCenterView {
          let filters = WorkScopeFilter.allCases
          if filters.indices.contains(index) {
            applyWorkFilter(filters[index])
            return true
          }
        } else {
          let scopes = SearchScope.topLevelScopes
          if scopes.indices.contains(index) {
            applyScope(scopes[index])
            return true
          }
        }
      }
      if event.keyCode == 51 {
        hoveredSelectionID = nil
        revealSelectionOnNextRender = true
        session.updateQuery("")
        updateScopeBar()
        updateShortcutHint()
        focusSearchField()
        return true
      }
      if event.keyCode == 36 || event.keyCode == 76, canOpenStandaloneWorkCenter {
        session.showWorkCenter?()
        return true
      }
    case .shift:
      if event.keyCode == 36 || event.keyCode == 76, canOpenStandaloneWorkCenter {
        session.showWorkCenter?()
        return true
      }
    case [.command, .shift]:
      if characters == "[" || characters == "{" || event.keyCode == 33 {
        cycleCurrentScopeLayer(by: -1)
        return true
      }
      if characters == "]" || characters == "}" || event.keyCode == 30 {
        cycleCurrentScopeLayer(by: 1)
        return true
      }
    case .control:
      if characters == "n" {
        moveSelection(by: 1)
        return true
      }
      if characters == "p" {
        moveSelection(by: -1)
        return true
      }
    default:
      break
    }
    return false
  }

  func handleFlagsChanged(_ event: NSEvent) {
    guard isPrimary else {
      resetCommandShortcutHints()
      return
    }
    if let editor = view.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
      resetCommandShortcutHints()
      return
    }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    setShowsCommandShortcuts(modifiers == .command)
  }

  func resetCommandShortcutHints() {
    setShowsCommandShortcuts(false)
  }

  private func setShowsCommandShortcuts(_ shouldShow: Bool) {
    guard showsCommandShortcuts != shouldShow else { return }
    showsCommandShortcuts = shouldShow
    updateScopeBar()
  }

  private var canOpenStandaloneWorkCenter: Bool {
    session.selectedNode?.work != nil || session.isInWorkCenterView
  }

  private func cycleCurrentScopeLayer(by delta: Int) {
    if session.isInWorkCenterView {
      let filters = WorkScopeFilter.allCases
      let current = filters.firstIndex(of: session.activeWorkFilter) ?? 0
      let next = (current + delta + filters.count) % filters.count
      applyWorkFilter(filters[next])
    } else {
      let scopes = SearchScope.topLevelScopes
      let current = scopes.firstIndex(of: session.effectiveScope) ?? 0
      let next = (current + delta + scopes.count) % scopes.count
      applyScope(scopes[next])
    }
  }

  private func handleEscape() {
    guard isPrimary else { return }
    onCancel?()
  }

  func handleCloseShortcut(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .control,
      event.charactersIgnoringModifiers?.lowercased() == "q" || event.characters == "\u{11}",
      isPrimary, let window = view.window, event.windowNumber == window.windowNumber,
      let responder = window.firstResponder,
      responder === outlineView || responder === searchField
        || responder === searchField.currentEditor()
    else { return false }
    if !event.isARepeat, let node = session.selectedNode,
      CloseCommandTarget(node: node) != nil
    {
      onCloseSelection?(node)
    }
    return true
  }

  func handleBacktab(_ event: NSEvent) -> Bool {
    guard event.keyCode == 48,
      event.modifierFlags.intersection([.command, .control, .option, .shift]) == .shift,
      isPrimary, let window = view.window, event.windowNumber == window.windowNumber
    else { return false }
    if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() {
      return false
    }
    cycleCurrentScopeLayer(by: -1)
    return true
  }

  private func navigateHierarchy(direction: Int) {
    guard isPrimary else { return }
    hoveredSelectionID = nil
    session.navigateHierarchy(direction: direction)
  }

  private func moveSelection(by offset: Int, enteringCollapsedNodes: Bool = false) {
    guard isPrimary else { return }
    hoveredSelectionID = nil
    session.moveSelection(by: offset, enteringCollapsedNodes: enteringCollapsedNodes)
    if session.contentState == .results {
      view.window?.makeFirstResponder(outlineView)
    }
    updateShortcutHint()
  }

  private func selectHoveredNode(_ node: WindowSearchNode) {
    guard node.isSelectable, session.contentState == .results, NSApp.modalWindow == nil,
      view.window?.attachedSheet == nil
    else { return }
    if !isPrimary { onRequestPrimary?() }
    guard isPrimary else { return }
    hoveredSelectionID = node.id
    session.selectNode(id: node.id)
    isSynchronizingOutline = true
    synchronizeSelection()
    isSynchronizingOutline = false
    updateShortcutHint()
  }

  private func makeSearchFieldFirstResponder() {
    guard isPrimary, let window = view.window else {
      return
    }
    window.makeFirstResponder(searchField)
  }

  @objc
  private func activateClickedRow() {
    let row = outlineView.clickedRow
    guard
      row >= 0,
      let node = outlineView.item(atRow: row) as? WindowSearchNode,
      node.isSelectable
    else {
      return
    }
    session.selectNode(id: node.id)
    activateSelectedWindow()
  }

  @objc
  private func performStatusAction() {
    switch session.contentState {
    case .accessibilityPermissionRequired:
      onRequestAccessibility?()
    case .failed:
      onRetryDiscovery?()
    default:
      break
    }
  }

  @objc
  private func requestPrimary() {
    guard !isPrimary else {
      return
    }
    onRequestPrimary?()
  }
}
