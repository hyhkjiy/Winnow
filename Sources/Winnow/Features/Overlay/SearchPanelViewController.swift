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
  var onAdvanceSelection: (() -> Void)?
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
      onAdvanceSelection?()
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
  var onAdvanceSelection: (() -> Void)?
  var onNavigateHierarchy: ((Int) -> Void)?
  var onConfirmSelection: (() -> Void)?
  var onCloseShortcut: ((NSEvent) -> Bool)?
  var onScopeShortcut: ((NSEvent) -> Bool)?
  var onPopWorkCenter: (() -> Bool)?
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
      onAdvanceSelection?()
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
      if onPopWorkCenter?() != true {
        onReturnToSearch?(event)
      }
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
  override func tile() {
    super.tile()
    syncDocumentWidth()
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

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    onCloseShortcut?(event) == true || onScopeShortcut?(event) == true
      || super.performKeyEquivalent(with: event)
  }

  override var wantsUpdateLayer: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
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
    NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8, yRadius: 8).fill()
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

private final class ScopePillButton: NSButton {
  private var isHovered = false
  private var isSelectedPill = false
  private var isDimmedEmpty = false
  private var hoverTrackingArea: NSTrackingArea?

  override var wantsUpdateLayer: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    setButtonType(.momentaryChange)
    wantsLayer = true
    layer?.cornerRadius = 6
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: NSSize {
    let textSize = attributedTitle.size()
    return NSSize(width: ceil(textSize.width) + 18, height: 24)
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
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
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
    alphaValue = (dimmed && !selected) ? (shortcutHint == nil ? 0.45 : 0.75) : 1
    setAccessibilityRole(role)
    setAccessibilityLabel(count.map { "\(title)，\($0) 项" } ?? title)
    setAccessibilityValue(role == .radioButton ? (selected ? 1 : 0) : nil)
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }
}

private final class WorkBackButton: NSButton {
  private var isHovered = false
  private var hoverTrackingArea: NSTrackingArea?

  override var wantsUpdateLayer: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    setButtonType(.momentaryChange)
    wantsLayer = true
    layer?.cornerRadius = 7
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    attributedTitle = NSAttributedString(
      string: "← 返回 · 工作中心",
      attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor.systemIndigo,
      ])
    setAccessibilityLabel("返回全部搜索")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: NSSize {
    let textSize = attributedTitle.size()
    return NSSize(width: ceil(textSize.width) + 16, height: 24)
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
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func updateLayer() {
    layer?.backgroundColor = NSColor.systemIndigo.withAlphaComponent(isHovered ? 0.18 : 0.12).cgColor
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
  private let searchField = WindowSearchField()
  private let workBackButton = WorkBackButton()
  private let scopeBar = NSStackView()
  private var topLevelScopeButtons: [SearchScope: ScopePillButton] = [:]
  private let scopeWorkSeparator = NSBox()
  private let workCenterButton = ScopePillButton()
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
  private let freshnessLabel = NSTextField(labelWithString: "")
  private let statusButton = NSButton()
  private let progressIndicator = NSProgressIndicator()
  private var cancellables = Set<AnyCancellable>()
  private var resultsBottomConstraint: NSLayoutConstraint?
  private var searchFieldLeadingConstraint: NSLayoutConstraint?
  private var searchFieldLeadingAfterBackConstraint: NSLayoutConstraint?
  private var freshnessTrailingConstraint: NSLayoutConstraint?
  private var freshnessTrailingToPermissionConstraint: NSLayoutConstraint?
  private var renderScheduled = false
  private var renderedEntries: [WindowSearchNode] = []
  private var isSynchronizingOutline = false
  private var preferredHeight: CGFloat?
  private var resultsHaveFocus = false
  private var hoveredSelectionID: WindowSearchNodeID?
  private var showsFirstUseHint = false
  private var revealSelectionOnNextRender = false
  private var lastSynchronizedSelectionID: WindowSearchNodeID?
  private(set) var isPrimary = false

  private let recordSearchHint: () -> Bool

  init(
    session: SearchSession,
    recordSearchHint: @escaping () -> Bool = {
      SettingsStore.shared.recordSearchHintPresentation()
    }
  ) {
    self.recordSearchHint = recordSearchHint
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
    rootView.layer?.cornerRadius = 16
    rootView.layer?.masksToBounds = true
    rootView.layer?.borderWidth = 1

    configureSearchField()
    configureOutlineView()
    configureStatusView()

    rootView.addSubview(searchField)
    configureWorkBackButton()
    rootView.addSubview(workBackButton)
    configureScopeBar()
    rootView.addSubview(scopeBar)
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
    let searchFieldLeading = searchField.leadingAnchor.constraint(
      equalTo: rootView.leadingAnchor,
      constant: 20
    )
    let searchFieldLeadingAfterBack = searchField.leadingAnchor.constraint(
      equalTo: workBackButton.trailingAnchor,
      constant: 8
    )
    searchFieldLeadingConstraint = searchFieldLeading
    searchFieldLeadingAfterBackConstraint = searchFieldLeadingAfterBack
    let freshnessTrailing = freshnessLabel.trailingAnchor.constraint(
      equalTo: rootView.trailingAnchor, constant: -20)
    let freshnessTrailingToPermission = freshnessLabel.trailingAnchor.constraint(
      equalTo: permissionButton.leadingAnchor, constant: -8)
    freshnessTrailingConstraint = freshnessTrailing
    freshnessTrailingToPermissionConstraint = freshnessTrailingToPermission
    NSLayoutConstraint.activate([
      workBackButton.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      workBackButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
      workBackButton.heightAnchor.constraint(equalToConstant: 24),
      searchFieldLeading,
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
    searchField.alphaValue = isPrimary ? 1 : 0.72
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
      advanceSelection()
    case #selector(NSResponder.insertNewline(_:)):
      activateSelectedWindow()
    case #selector(NSResponder.cancelOperation(_:)):
      handleEscape()
    case #selector(NSResponder.deleteBackward(_:)):
      guard handleEmptyBackspace(textView: textView) else { return false }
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
      return session.displayEntries.count
    }
    return (item as? WindowSearchNode)?.children.count ?? 0
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    child index: Int,
    ofItem item: Any?
  ) -> Any {
    guard let item else {
      return session.displayEntries[index]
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
    case .section: break
    }
    var details: [String] = []
    if let work = node.work {
      cell.setSourceBadge(
        work.source.rawValue, hex: SettingsStore.shared.sourceBadgeHex(for: work.source))
      details = [work.source == .bosun ? "任务" : "", work.project].filter {
        !$0.isEmpty
      }
      if work.source == .bosun, let taskID = work.id.split(separator: ":").last {
        details.append(String(taskID))
      }
      if work.status == .possible { details.append("模型推测") }
      details += work.workspaces
      details.append(work.updated.formatted(.relative(presentation: .named)))
      details.append(
        work.url != nil
          ? (work.source == .bosun ? "直达任务" : "直达会话")
          : (work.terminalHint != nil ? "直达终端" : (work.isCLI ? "复制恢复命令" : "仅打开应用")))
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
      if window.isMinimized { details.append("Minimized") }
      if case .stale = window.discoveryFreshness { details.append("Last known") }
      if window.discoveryConfidence == .probable { details.append("Likely match") }
      if window.discoveryConfidence == .inventoryOnly { details.append("Limited access") }
    }
    cell.setDetailText(details.joined(separator: " · "))
    cell.countLabel.stringValue =
      node.isApplication
      ? "\(node.children.count) windows"
      : (node.isExpandable ? "\(node.children.count) tabs" : "")
    cell.icon.image =
      window.flatMap { applicationIcon(for: $0) }
      ?? (node.tab ?? node.descendants.compactMap(\.tab).first).flatMap { tab in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: tab.browserBundleIdentifier)
          .map { NSWorkspace.shared.icon(forFile: $0.path) }
      }
      ?? NSImage(
        systemSymbolName: iconName(for: node),
        accessibilityDescription: node.site == nil ? "Window" : "Website")
    cell.toolTip =
      node.work.map { "\($0.title)\n\(details.joined(separator: " · "))" }
      ?? node.site.map { "\($0.title)\n\($0.url)" }
      ?? node.linkURL?.absoluteString
      ?? node.tab.map { "\($0.browserName) — \($0.title)\n\($0.url)" }
      ?? node.window.map { "\($0.applicationName) — \($0.title)" }
    if let window = node.window, case .stale = window.discoveryFreshness {
      cell.toolTip =
        (cell.toolTip ?? "")
        + "\nThis app did not respond to the latest refresh. Showing its last known window."
    }
    return cell
  }

  private func iconName(for node: WindowSearchNode) -> String {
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
    searchField.font = .systemFont(ofSize: 18)
    searchField.isBezeled = true
    searchField.drawsBackground = false
    searchField.focusRingType = .none
    searchField.setAccessibilityLabel("搜索窗口、标签页、网站、会话或任务")
    searchField.setAccessibilityHelp("输入 w 加空格搜索窗口，tb 加空格搜索标签页，bm 加空格搜索书签")
    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.onMoveSelection = { [weak self] offset in
      self?.moveSelection(by: offset)
    }
    searchField.onAdvanceSelection = { [weak self] in
      self?.advanceSelection()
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

  private func configureWorkBackButton() {
    workBackButton.isHidden = true
    workBackButton.target = self
    workBackButton.action = #selector(exitWorkCenterAction)
    workBackButton.translatesAutoresizingMaskIntoConstraints = false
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
      button.identifier = NSUserInterfaceItemIdentifier("scope.\(scope.rawValue)")
      button.target = self
      button.action = #selector(selectTopLevelScope(_:))
      topLevelScopeButtons[scope] = button
      scopeBar.addArrangedSubview(button)
    }

    scopeWorkSeparator.boxType = .separator
    scopeWorkSeparator.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      scopeWorkSeparator.widthAnchor.constraint(equalToConstant: 1),
      scopeWorkSeparator.heightAnchor.constraint(equalToConstant: 12),
    ])
    scopeBar.addArrangedSubview(scopeWorkSeparator)
    if let lastTop = topLevelScopeButtons[.sites] {
      scopeBar.setCustomSpacing(8, after: lastTop)
    }
    scopeBar.setCustomSpacing(8, after: scopeWorkSeparator)

    workCenterButton.identifier = NSUserInterfaceItemIdentifier("work-center.entry")
    workCenterButton.target = self
    workCenterButton.action = #selector(enterWorkCenterAction)
    workCenterButton.toolTip = "进入工作中心（⌘5）"
    scopeBar.addArrangedSubview(workCenterButton)

    for filter in WorkScopeFilter.allCases {
      let button = ScopePillButton()
      button.identifier = NSUserInterfaceItemIdentifier("work.\(filter.rawValue)")
      button.target = self
      button.action = #selector(selectWorkFilter(_:))
      button.isHidden = true
      workFilterButtons[filter] = button
      scopeBar.addArrangedSubview(button)
    }
  }

  private func updateScopeBar() {
    let inWorkCenter = session.isInWorkCenterView
    workBackButton.isHidden = !inWorkCenter
    if inWorkCenter {
      searchFieldLeadingConstraint?.isActive = false
      searchFieldLeadingAfterBackConstraint?.isActive = true
      searchField.placeholderString = "筛选会话或任务，支持 @wait / @review / @run…"
    } else {
      searchFieldLeadingAfterBackConstraint?.isActive = false
      searchFieldLeadingConstraint?.isActive = true
      searchField.placeholderString = "搜索或粘贴网址，w 搜窗口，tb 搜标签，bm 搜书签…"
    }

    if inWorkCenter {
      let counts = session.workFilterCounts()
      let activeFilter = session.activeWorkFilter
      for scope in SearchScope.topLevelScopes {
        topLevelScopeButtons[scope]?.isHidden = true
      }
      scopeWorkSeparator.isHidden = true
      workCenterButton.isHidden = true
      for filter in WorkScopeFilter.allCases {
        guard let button = workFilterButtons[filter] else { continue }
        button.isHidden = false
        let count = counts[filter] ?? 0
        button.configure(
          title: filter.label, count: count, selected: filter == activeFilter, dimmed: count == 0)
      }
    } else {
      let counts = session.topLevelFacetCounts()
      let workCount = session.topLevelWorkCount()
      let activeScope = session.effectiveScope
      let showShortcuts = showsCommandShortcuts && isPrimary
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
      let showsWorkCenter = workCount > 0 || session.showWorkCenter != nil
      scopeWorkSeparator.isHidden = !showsWorkCenter
      workCenterButton.isHidden = !showsWorkCenter
      if showsWorkCenter {
        workCenterButton.configure(
          title: "工作中心",
          count: workCount,
          trailingSymbol: "›",
          shortcutHint: showShortcuts ? "⌘5" : nil,
          selected: false,
          dimmed: workCount == 0,
          role: .button)
      }
    }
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

  private func enterWorkCenter(filter: WorkScopeFilter = .all) {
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
    if session.hasQueryScopePrefix, !session.isWorkQuery {
      session.updateQuery(session.searchTerm)
    }
    session.enterWorkCenter(filter: filter)
    updateScopeBar()
    updateShortcutHint()
    focusSearchField()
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

  private func exitWorkCenter(to scope: SearchScope = .all) {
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
    session.exitWorkCenter(to: scope)
    updateScopeBar()
    updateShortcutHint()
    focusSearchField()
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
  private func exitWorkCenterAction() {
    if !isPrimary { onRequestPrimary?() }
    exitWorkCenter()
  }

  @objc
  private func enterWorkCenterAction() {
    enterWorkCenter()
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
    outlineView.onAdvanceSelection = { [weak self] in
      self?.advanceSelection()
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
    outlineView.onPopWorkCenter = { [weak self] in
      guard let self, self.session.isWorkCenterOpen, self.session.query.isEmpty else {
        return false
      }
      self.exitWorkCenter()
      return true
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
  }

  private func reloadSourceBadges() {
    guard !renderedEntries.isEmpty else { return }
    renderedEntries = []
    render()
  }

  private func render() {
    isSynchronizingOutline = true
    if renderedEntries != session.displayEntries {
      renderedEntries = session.displayEntries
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
    synchronizeExpansion(session.displayEntries)
    scrollView.syncDocumentWidth()
    synchronizeSelection()
    isSynchronizingOutline = false
    updateScopeBar()
    updateShortcutHint()
    let resultHeight = (0..<outlineView.numberOfRows).reduce(CGFloat(0)) { height, row in
      guard let item = outlineView.item(atRow: row) else { return height }
      return height + self.outlineView(outlineView, heightOfRowByItem: item) + 2
    }
    let includesWorkNotices = session.isWorkScope || session.effectiveScope == .all
    let workNotice =
      includesWorkNotices
      ? [session.workAlert, session.historyWarning].filter { !$0.isEmpty }.joined(separator: "；")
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
        "\(session.unavailableApplicationCount) app(s) could not be refreshed.")
    }
    if !session.unavailableBrowsers.isEmpty {
      discoveryWarnings.append(
        "Tabs unavailable: \(session.unavailableBrowsers.joined(separator: ", ")).")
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
      tooltipParts.append("\(session.unavailableApplicationCount) app(s) could not be refreshed.")
    }
    if !session.unavailableBrowsers.isEmpty {
      tooltipParts.append(
        "Tabs unavailable: \(session.unavailableBrowsers.joined(separator: ", ")).\n"
          + "Reopen search to retry. Check System Settings > Privacy & Security > Automation "
          + "if browser access is not enabled. Browser tabs can also be unavailable when a browser does not respond."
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

    progressIndicator.stopAnimation(nil)
    progressIndicator.isHidden = true
    statusButton.isHidden = true

    switch contentState {
    case .idle:
      statusLabel.stringValue = "Ready"
    case .loading:
      statusLabel.stringValue = "Finding windows…"
      progressIndicator.isHidden = false
      progressIndicator.startAnimation(nil)
    case .results:
      break
    case .emptyWindows:
      statusLabel.stringValue = "No switchable windows or tabs found"
    case .noMatches:
      statusLabel.stringValue =
        session.isWorkScope
        ? "已接入的工作来源中没有匹配项" : webSearchQuery.map { "没有匹配；↵ 用默认浏览器搜索 “\($0)”" } ?? "没有匹配"
    case .accessibilityPermissionRequired:
      statusLabel.stringValue =
        "Accessibility permission is required to find windows."
      statusButton.title = "Request Accessibility Permission"
      statusButton.isHidden = false
    case .failed:
      statusLabel.stringValue = "Window discovery failed"
      statusButton.title = "Try Again"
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
    if let work = session.selectedNode?.work {
      let action =
        work.url != nil
        ? (work.source == .bosun ? "前往任务" : "前往会话")
        : (work.terminalHint != nil
          ? "前往终端"
          : (work.isCLI ? "复制恢复命令" : "打开 \(work.source.rawValue) 并复制标题"))
      shortcutLabel.stringValue =
        session.isInWorkCenterView
        ? "↵ \(action)    ⇧⌘[/] 切筛选    ⇧↵ 独立窗口    ⌫/esc 返回"
        : "↵ \(action)    @ 全部    @wait 等待回复    @review 待验收"
      return
    }
    if session.isInWorkCenterView {
      shortcutLabel.stringValue = "⇧⌘[/] 切筛选    ⇧↵ 打开独立窗口    ⌫/esc 返回全部"
      return
    }
    if showsFirstUseHint, session.query.isEmpty, !resultsHaveFocus {
      shortcutLabel.stringValue = "⌘1–4 切检索域 · ⌘5 工作中心 · 粘贴网址可直接打开"
      return
    }
    let node = session.selectedNode
    let closeAction: String
    if node.flatMap({ CloseCommandTarget(node: $0) }) == nil {
      closeAction = ""
    } else if node?.tab != nil {
      closeAction = "Ctrl+Q Close tab"
    } else if node?.isApplication == true {
      closeAction = "Ctrl+Q Quit app"
    } else if node?.window != nil {
      closeAction = "Ctrl+Q Close window"
    } else {
      closeAction = ""
    }
    if resultsHaveFocus, isPrimary {
      let confirmAction = confirmActionLabel(for: node)
      shortcutLabel.stringValue = "↑↓/⇥ Navigate    \(confirmAction)    \(closeAction)"
      return
    }
    if let node, node.isApplication || (node.window == nil && node.isExpandable) {
      shortcutLabel.stringValue =
        session.isExpanded(node)
        ? "← Collapse    ↵ Toggle    \(closeAction)    esc Close"
        : "→ Expand    ↵ Toggle    \(closeAction)    esc Close"
    } else if let node, let parent = session.parentNode(of: node.id), !parent.isSection {
      shortcutLabel.stringValue =
        "← Collapse group    \(confirmActionLabel(for: node))    \(closeAction)"
    } else {
      shortcutLabel.stringValue =
        "↑↓ Navigate    \(confirmActionLabel(for: node))    \(closeAction)    esc Close"
    }
  }

  private func confirmActionLabel(for node: WindowSearchNode?) -> String {
    if node?.site != nil || node?.linkURL != nil { return "↵ Open" }
    if node?.isApplication == true || (node?.window == nil && node?.isExpandable == true) {
      return "↵ Toggle"
    }
    return "↵ Switch"
  }

  private func activateSelectedWindow() {
    guard isPrimary else { return }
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
    guard !session.hasQueryScopePrefix,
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
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let characters = event.charactersIgnoringModifiers?.lowercased()

    switch modifiers {
    case .command:
      if let characters,
        let scope = ["1": SearchScope.all, "2": .windows, "3": .tabs, "4": .sites][characters]
      {
        applyScope(scope)
        return true
      }
      if characters == "5" {
        enterWorkCenter()
        return true
      }
      if characters == "[" && session.isInWorkCenterView {
        exitWorkCenter()
        return true
      }
      if event.keyCode == 51 {
        hoveredSelectionID = nil
        revealSelectionOnNextRender = true
        session.updateQuery("")
        session.exitWorkCenter(to: .all)
        updateScopeBar()
        updateShortcutHint()
        focusSearchField()
        return true
      }
      if (event.keyCode == 36 || event.keyCode == 76), canOpenStandaloneWorkCenter {
        session.showWorkCenter?()
        return true
      }
    case .shift:
      if (event.keyCode == 36 || event.keyCode == 76), canOpenStandaloneWorkCenter {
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
      if event.keyCode == 48 {
        cycleCurrentScopeLayer(by: 1)
        return true
      }
      if characters == "n" {
        moveSelection(by: 1)
        return true
      }
      if characters == "p" {
        moveSelection(by: -1)
        return true
      }
    case [.control, .shift]:
      if event.keyCode == 48 {
        cycleCurrentScopeLayer(by: -1)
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

  private func handleEmptyBackspace(textView: NSTextView) -> Bool {
    guard session.isWorkCenterOpen, textView.string.isEmpty, session.query.isEmpty,
      !textView.hasMarkedText()
    else { return false }
    exitWorkCenter()
    return true
  }

  private func handleEscape() {
    guard isPrimary else { return }
    if session.isInWorkCenterView {
      exitWorkCenter()
      return
    }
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
    moveSelection(by: -1)
    return true
  }

  private func navigateHierarchy(direction: Int) {
    guard isPrimary else { return }
    hoveredSelectionID = nil
    session.navigateHierarchy(direction: direction)
  }

  private func advanceSelection() {
    moveSelection(by: 1, enteringCollapsedNodes: true)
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
