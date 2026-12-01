//
//  ImmersiveControls.swift
//  Cog
//
//  The building blocks of the immersive mode: buttons, the slider used for
//  seeking and volume, artwork views, the blurred backdrop and the category
//  rail. Each takes its colors from an ImmersivePalette.
//

import AppKit

final class ImmersiveFlippedView: NSView {
	override var isFlipped: Bool { true }
}

// MARK: - Icon button

/// A borderless SF Symbol button with a round hover highlight and a press
/// animation. `isFilled` draws it as a solid accent circle (the play button).
final class ImmersiveIconButton: NSButton {
	// Each does its work only when the value changes: the player sets them
	// several times a second.
	var symbolName: String {
		didSet { if symbolName != oldValue { updateImage() } }
	}
	var isActive = false {
		didSet { if isActive != oldValue { updateColors() } }
	}
	var isFilled = false {
		didSet { if isFilled != oldValue { updateColors() } }
	}
	/// Drawn as one of the top bar's capsules, rather than bare.
	var hasChrome = false {
		didSet { if hasChrome != oldValue { updateColors() } }
	}
	/// A short label in the corner, such as "A" for albums on the shuffle and
	/// repeat buttons.
	var badge: String? {
		didSet { if badge != oldValue { updateBadge() } }
	}
	override var isEnabled: Bool {
		didSet { updateColors() }
	}

	private let pointSize: CGFloat
	private let weight: NSFont.Weight
	private var palette = ImmersiveThemeManager.shared.palette
	private var hovering = false
	private var trackingArea: NSTrackingArea?
	private let badgeField = NSTextField(labelWithString: "")

	init(symbol: String, pointSize: CGFloat = 15, weight: NSFont.Weight = .medium, toolTip: String? = nil) {
		self.symbolName = symbol
		self.pointSize = pointSize
		self.weight = weight
		super.init(frame: .zero)
		isBordered = false
		title = ""
		imagePosition = .imageOnly
		imageScaling = .scaleNone
		setButtonType(.momentaryChange)
		wantsLayer = true
		focusRingType = .none
		self.toolTip = toolTip
		setAccessibilityLabel(toolTip)

		badgeField.font = ImmersiveFont.rounded(8, .heavy)
		badgeField.alignment = .center
		badgeField.isHidden = true
		badgeField.translatesAutoresizingMaskIntoConstraints = false
		addSubview(badgeField)
		NSLayoutConstraint.activate([
			badgeField.centerXAnchor.constraint(equalTo: centerXAnchor, constant: pointSize * 0.62),
			badgeField.centerYAnchor.constraint(equalTo: centerYAnchor, constant: pointSize * 0.5)
		])

		updateImage()
		updateColors()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		updateColors()
	}

	private func updateImage() {
		let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
		image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?.withSymbolConfiguration(configuration)
	}

	private func updateBadge() {
		badgeField.stringValue = badge ?? ""
		badgeField.isHidden = badge == nil
	}

	private func updateColors(animated: Bool = false) {
		layer?.borderWidth = 0
		if isFilled {
			contentTintColor = palette.onAccent
			immersiveFade(layer, to: (hovering && isEnabled ? palette.accentHover : palette.accent).cgColor, duration: animated ? 0.15 : 0)
		} else if hasChrome {
			contentTintColor = isEnabled ? palette.text : palette.tertiaryText
			ImmersiveChrome.style(layer, palette)
			if hovering && isEnabled {
				layer?.backgroundColor = ImmersiveChrome.hoverFill(palette)
			}
		} else {
			contentTintColor = isActive ? palette.accent : (hovering ? palette.text : palette.secondaryText)
			layer?.backgroundColor = hovering && isEnabled ? palette.hover.cgColor : NSColor.clear.cgColor
		}
		badgeField.textColor = isActive ? palette.accent : palette.secondaryText
	}

	override func layout() {
		super.layout()
		layer?.cornerRadius = min(bounds.width, bounds.height) / 2
	}

	// The button draws its own background over its whole frame, so the frame
	// is the size it is given. AppKit otherwise adds the symbol's insets to
	// it: the theme button came out 34 points wide and 41 tall.
	override var alignmentRectInsets: NSEdgeInsets {
		NSEdgeInsetsZero
	}

	// Made once: the area keeps to the visible part by itself, and taking
	// it away while the mouse is inside loses the mouse-exited event.
	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		guard trackingArea == nil else { return }
		let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
		addTrackingArea(area)
		trackingArea = area
	}

	override func mouseEntered(with event: NSEvent) {
		setHovering(true)
	}

	override func mouseExited(with event: NSEvent) {
		setHovering(false)
	}

	// A hidden view is not told that the mouse has left it: the Back button
	// hides under the pointer when it is clicked, and came back lit.
	override func viewDidHide() {
		super.viewDidHide()
		setHovering(false)
	}

	private func setHovering(_ value: Bool) {
		guard value != hovering else { return }
		hovering = value
		updateColors(animated: true)
	}

	private var isPointerInside: Bool {
		guard let window, !isHiddenOrHasHiddenAncestor else { return false }
		return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
	}

	// Clicks on the badge are the button's.
	override func hitTest(_ point: NSPoint) -> NSView? {
		!isHidden && frame.contains(point) ? self : nil
	}

	override func mouseDown(with event: NSEvent) {
		guard isEnabled else { return }
		animateScale(to: 0.88, duration: 0.08)
		super.mouseDown(with: event) // tracks the mouse until it is released
		animateScale(to: 1, duration: 0.22)
		// The click may have moved the button, hidden it, or opened a menu.
		setHovering(isPointerInside)
	}

	private func animateScale(to scale: CGFloat, duration: CFTimeInterval) {
		guard let layer else { return }
		let target = immersiveCenteredScale(scale, in: bounds)
		let animation = CABasicAnimation(keyPath: "transform")
		animation.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
		animation.toValue = NSValue(caTransform3D: target)
		animation.duration = duration
		animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
		layer.transform = target
		layer.add(animation, forKey: "press")
	}
}

// MARK: - Top bar style

/// The look the top bar's controls share, so that they read as one set: a
/// capsule as tall as the others, a faint fill and a hairline edge.
enum ImmersiveChrome {
	static let height: CGFloat = 34

	static func style(_ layer: CALayer?, _ palette: ImmersivePalette) {
		layer?.backgroundColor = palette.hover.cgColor
		layer?.borderWidth = 1
		layer?.borderColor = palette.separator.cgColor
	}

	/// A capsule's fill under the pointer: twice as strong as at rest (the
	/// separator's 8% would match the edge).
	static func hoverFill(_ palette: ImmersivePalette) -> CGColor {
		palette.hover.withAlphaComponent(min(1, palette.hover.alphaComponent * 2.2)).cgColor
	}
}

extension ImmersivePalette {
	/// The accent under the pointer, on the buttons filled with it.
	var accentHover: NSColor {
		accent.blended(withFraction: 0.16, of: .black) ?? accent
	}
}

/// Gives a layer a new fill, faded in over `duration`: a view's own layer
/// doesn't animate by itself.
func immersiveFade(_ layer: CALayer?, to color: CGColor, duration: CFTimeInterval) {
	guard let layer else { return }
	let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor
	layer.backgroundColor = color
	layer.removeAnimation(forKey: "fill")
	guard duration > 0, let from else { return }
	let animation = CABasicAnimation(keyPath: "backgroundColor")
	animation.fromValue = from
	animation.toValue = color
	animation.duration = duration
	animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
	layer.add(animation, forKey: "fill")
}

// MARK: - Hover

/// A button that knows when the pointer is over it, for the top bar's
/// buttons that light up as the theme button does.
class ImmersiveHoverButton: NSButton {
	private(set) var hovering = false
	private var trackingArea: NSTrackingArea?

	/// Called when `hovering` changes.
	func hoveringDidChange() {}

	// Made once: the area keeps to the visible part by itself, and taking
	// it away while the mouse is inside loses the mouse-exited event.
	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		guard trackingArea == nil else { return }
		let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
		addTrackingArea(area)
		trackingArea = area
	}

	override func mouseEntered(with event: NSEvent) {
		setHovering(true)
	}

	override func mouseExited(with event: NSEvent) {
		setHovering(false)
	}

	override func viewDidHide() {
		super.viewDidHide()
		setHovering(false)
	}

	// A click may take the window away (Classic does), and a window that
	// goes is not told that the mouse has left: it looks again when it is
	// back.
	override func viewWillMove(toWindow newWindow: NSWindow?) {
		super.viewWillMove(toWindow: newWindow)
		if let window {
			NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
		}
		if let newWindow {
			NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: newWindow)
		}
	}

	@objc private func windowDidBecomeKey(_ notification: Notification) {
		refreshHovering()
	}

	/// Looks where the pointer is now: after a click, which may have moved
	/// the button or opened a menu.
	func refreshHovering() {
		guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
			setHovering(false)
			return
		}
		setHovering(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
	}

	private func setHovering(_ value: Bool) {
		guard value != hovering else { return }
		hovering = value
		hoveringDidChange()
	}
}

// MARK: - Pill button

/// A rounded text button: solid accent for the main action, outlined for others.
final class ImmersivePillButton: ImmersiveHoverButton {
	private let isPrimary: Bool
	private var palette = ImmersiveThemeManager.shared.palette
	private let iconView = NSImageView()
	private let nameField = NSTextField(labelWithString: "")
	private let content = NSStackView()

	/// The symbol and the name are laid out as one centered group by these
	/// views; the button cell put the symbol at the left edge and centered
	/// the name in what was left.
	init(title: String, symbol: String?, primary: Bool) {
		isPrimary = primary
		super.init(frame: .zero)
		isBordered = false
		self.title = ""
		wantsLayer = true
		focusRingType = .none
		setButtonType(.momentaryChange)
		setAccessibilityLabel(title)

		nameField.stringValue = title
		nameField.font = ImmersiveFont.rounded(13, .semibold)
		content.orientation = .horizontal
		content.alignment = .centerY
		content.spacing = 7
		if let symbol {
			let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
			iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
			iconView.setContentHuggingPriority(.required, for: .horizontal)
			content.addArrangedSubview(iconView)
		}
		content.addArrangedSubview(nameField)
		content.translatesAutoresizingMaskIntoConstraints = false
		addSubview(content)
		NSLayoutConstraint.activate([
			content.centerXAnchor.constraint(equalTo: centerXAnchor),
			content.centerYAnchor.constraint(equalTo: centerYAnchor)
		])
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// A new name and symbol, as for a button that switches between two
	/// things.
	func update(title: String, symbol: String?) {
		nameField.stringValue = title
		setAccessibilityLabel(title)
		if let symbol {
			let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
			iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
		}
		invalidateIntrinsicContentSize()
	}

	override var intrinsicContentSize: NSSize {
		NSSize(width: ceil(content.fittingSize.width) + 32, height: ImmersiveChrome.height)
	}

	// Clicks on the symbol or the name are the button's.
	override func hitTest(_ point: NSPoint) -> NSView? {
		!isHidden && frame.contains(point) ? self : nil
	}

	override func layout() {
		super.layout()
		layer?.cornerRadius = bounds.height / 2
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		let color = isPrimary ? palette.onAccent : palette.text
		nameField.textColor = color
		iconView.contentTintColor = color
		updateFill(animated: false)
	}

	private func updateFill(animated: Bool) {
		let lit = hovering && isEnabled
		if isPrimary {
			immersiveFade(layer, to: (lit ? palette.accentHover : palette.accent).cgColor, duration: animated ? 0.15 : 0)
			layer?.borderWidth = 0
		} else {
			ImmersiveChrome.style(layer, palette)
			if lit {
				layer?.backgroundColor = ImmersiveChrome.hoverFill(palette)
			}
		}
	}

	override func hoveringDidChange() {
		updateFill(animated: true)
	}

	override func mouseDown(with event: NSEvent) {
		alphaValue = 0.75
		super.mouseDown(with: event)
		alphaValue = 1
		refreshHovering()
	}
}

// MARK: - Text button

/// A small text button in a heading's row, such as Up Next's Clear: text in
/// the accent color, with the faint fill the bare icon buttons light up
/// with under the pointer.
final class ImmersiveTextButton: ImmersiveHoverButton {
	private var palette = ImmersiveThemeManager.shared.palette
	private let nameField = NSTextField(labelWithString: "")

	init(title: String, toolTip: String?) {
		super.init(frame: .zero)
		isBordered = false
		self.title = ""
		wantsLayer = true
		focusRingType = .none
		setButtonType(.momentaryChange)
		self.toolTip = toolTip
		setAccessibilityLabel(title)
		nameField.stringValue = title
		nameField.font = ImmersiveFont.rounded(11, .semibold)
		nameField.translatesAutoresizingMaskIntoConstraints = false
		addSubview(nameField)
		NSLayoutConstraint.activate([
			nameField.centerXAnchor.constraint(equalTo: centerXAnchor),
			nameField.centerYAnchor.constraint(equalTo: centerYAnchor)
		])
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// The text's width and a margin each side for the fill.
	static let margin: CGFloat = 8

	override var intrinsicContentSize: NSSize {
		NSSize(width: ceil(nameField.fittingSize.width) + 2 * Self.margin, height: 20)
	}

	// Clicks on the text are the button's.
	override func hitTest(_ point: NSPoint) -> NSView? {
		!isHidden && frame.contains(point) ? self : nil
	}

	override func layout() {
		super.layout()
		layer?.cornerRadius = bounds.height / 2
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		nameField.textColor = palette.accent
		updateFill(animated: false)
	}

	private func updateFill(animated: Bool) {
		let lit = hovering && isEnabled
		immersiveFade(layer, to: (lit ? palette.hover : NSColor.clear).cgColor, duration: animated ? 0.15 : 0)
	}

	override func hoveringDidChange() {
		updateFill(animated: true)
	}

	override func mouseDown(with event: NSEvent) {
		alphaValue = 0.75
		super.mouseDown(with: event)
		alphaValue = 1
		refreshHovering()
	}
}

// MARK: - Search scope

enum ImmersiveSearchScope {
	case page
	case library
}

/// "This Page | Library", left of the search field. The highlight slides to
/// the chosen side, and turns the accent color for Library.
final class ImmersiveScopeControl: NSView {
	var onChange: ((ImmersiveSearchScope) -> Void)?
	private(set) var scope: ImmersiveSearchScope = .page
	private let highlight = NSView()
	private let pageButton: ImmersiveScopeSegment
	private let libraryButton: ImmersiveScopeSegment
	private var palette = ImmersiveThemeManager.shared.palette

	override init(frame frameRect: NSRect) {
		pageButton = ImmersiveScopeSegment(title: NSLocalizedString("This Page", comment: "Immersive search scope"), symbol: "rectangle.grid.2x2")
		libraryButton = ImmersiveScopeSegment(title: NSLocalizedString("Library", comment: "Immersive search scope"), symbol: "books.vertical")
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.cornerRadius = ImmersiveChrome.height / 2
		highlight.wantsLayer = true
		highlight.layer?.cornerRadius = ImmersiveChrome.height / 2 - 3
		addSubview(highlight)
		pageButton.toolTip = NSLocalizedString("Search what this page shows (⌘F)", comment: "Immersive search scope tooltip")
		libraryButton.toolTip = NSLocalizedString("Search every artist, album, folder and song (⇧⌘F)", comment: "Immersive search scope tooltip")
		for (button, value) in [(pageButton, ImmersiveSearchScope.page), (libraryButton, .library)] {
			button.target = self
			button.action = value == .page ? #selector(pickPage(_:)) : #selector(pickLibrary(_:))
			button.translatesAutoresizingMaskIntoConstraints = false
			addSubview(button)
		}
		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: ImmersiveChrome.height),
			pageButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
			pageButton.topAnchor.constraint(equalTo: topAnchor, constant: 3),
			pageButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
			libraryButton.leadingAnchor.constraint(equalTo: pageButton.trailingAnchor),
			libraryButton.topAnchor.constraint(equalTo: topAnchor, constant: 3),
			libraryButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
			libraryButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3)
		])
		highlight.translatesAutoresizingMaskIntoConstraints = false
		setScope(.page, animated: false)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// The highlight is pinned to the chosen side, and slides when the
	/// layout is animated: reading the side's frame to move it there gave a
	/// frame from before the labels changed weight.
	private var highlightConstraints: [NSLayoutConstraint] = []

	func setScope(_ newScope: ImmersiveSearchScope, animated: Bool) {
		scope = newScope
		apply(palette)
		let side = scope == .page ? pageButton : libraryButton
		NSLayoutConstraint.deactivate(highlightConstraints)
		highlightConstraints = [
			highlight.leadingAnchor.constraint(equalTo: side.leadingAnchor),
			highlight.trailingAnchor.constraint(equalTo: side.trailingAnchor),
			highlight.topAnchor.constraint(equalTo: side.topAnchor),
			highlight.bottomAnchor.constraint(equalTo: side.bottomAnchor)
		]
		NSLayoutConstraint.activate(highlightConstraints)
		guard animated, window != nil else { return }
		NSAnimationContext.runAnimationGroup { context in
			context.duration = 0.24
			context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
			context.allowsImplicitAnimation = true
			self.layoutSubtreeIfNeeded()
		}
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		// The same capsule as the buttons beside it. (Its fill was the hover
		// color at half opacity: by day, half-black.)
		ImmersiveChrome.style(layer, palette)
		highlight.layer?.backgroundColor = (scope == .library ? palette.accent : palette.surface).cgColor
		highlight.layer?.shadowOpacity = scope == .library ? 0 : 0.12
		highlight.layer?.shadowRadius = 2
		highlight.layer?.shadowOffset = CGSize(width: 0, height: -1)
		pageButton.style(color: scope == .page ? palette.text : palette.secondaryText, chosen: scope == .page, palette: palette)
		libraryButton.style(color: scope == .library ? palette.onAccent : palette.secondaryText, chosen: scope == .library, palette: palette)
	}

	@objc private func pickPage(_ sender: Any?) {
		guard scope != .page else { return }
		setScope(.page, animated: true)
		onChange?(.page)
	}

	@objc private func pickLibrary(_ sender: Any?) {
		guard scope != .library else { return }
		setScope(.library, animated: true)
		onChange?(.library)
	}
}

/// One side of the scope control.
final class ImmersiveScopeSegment: ImmersiveHoverButton {
	private let iconView = NSImageView()
	private let nameField = NSTextField(labelWithString: "")
	private var color = NSColor.secondaryLabelColor
	private var isChosen = false
	private var palette = ImmersiveThemeManager.shared.palette

	init(title: String, symbol: String) {
		super.init(frame: .zero)
		isBordered = false
		self.title = ""
		wantsLayer = true
		focusRingType = .none
		setButtonType(.momentaryChange)
		setAccessibilityLabel(title)
		let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
		iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
		nameField.stringValue = title
		let content = NSStackView(views: [iconView, nameField])
		content.orientation = .horizontal
		content.alignment = .centerY
		content.spacing = 7
		content.translatesAutoresizingMaskIntoConstraints = false
		addSubview(content)
		NSLayoutConstraint.activate([
			content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
			content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
			content.centerYAnchor.constraint(equalTo: centerYAnchor)
		])
		updateColors()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override var intrinsicContentSize: NSSize {
		NSSize(width: NSView.noIntrinsicMetric, height: ImmersiveChrome.height - 6)
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		!isHidden && frame.contains(point) ? self : nil
	}

	override func layout() {
		super.layout()
		// The highlight's shape, which is this side's frame.
		layer?.cornerRadius = bounds.height / 2
	}

	/// The side's color, and whether it is the chosen one: the other side
	/// lights up under the pointer, as the buttons beside it do.
	func style(color: NSColor, chosen: Bool, palette: ImmersivePalette) {
		self.color = color
		isChosen = chosen
		self.palette = palette
		nameField.font = ImmersiveFont.rounded(13, chosen ? .semibold : .medium)
		updateColors()
	}

	private func updateColors() {
		let lit = hovering && !isChosen
		let textColor = lit ? palette.text : color
		nameField.textColor = textColor
		iconView.contentTintColor = textColor
		layer?.backgroundColor = lit ? palette.hover.cgColor : nil
	}

	override func hoveringDidChange() {
		updateColors()
	}

	override func mouseDown(with event: NSEvent) {
		super.mouseDown(with: event)
		refreshHovering()
	}
}

// MARK: - Search field

/// The search field, in the top bar's capsule. AppKit's own bezel is a
/// white or black box whatever the theme, so the field is drawn bare inside
/// it, with the magnifier beside it.
final class ImmersiveSearchBox: NSView {
	let field: NSSearchField = ImmersiveSearchField()
	private let icon = NSImageView()
	private var palette = ImmersiveThemeManager.shared.palette
	/// Outlined in the accent color: the search covers the whole library.
	var isHighlighted = false {
		didSet { if isHighlighted != oldValue { apply(palette) } }
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.cornerRadius = ImmersiveChrome.height / 2
		let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
		icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
		field.isBezeled = false
		field.isBordered = false
		field.drawsBackground = false
		field.focusRingType = .none
		field.font = ImmersiveFont.rounded(13, .medium)
		field.centersPlaceholder = false
		(field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
		for view in [icon, field] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
		}
		icon.setContentHuggingPriority(.required, for: .horizontal)
		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: ImmersiveChrome.height),
			icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
			icon.centerYAnchor.constraint(equalTo: centerYAnchor),
			field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
			field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
			// One line tall and centered: a field without a bezel draws its
			// text at its top, whatever its height, and its natural height is
			// a search field's, taller than the line.
			field.centerYAnchor.constraint(equalTo: centerYAnchor),
			field.heightAnchor.constraint(equalToConstant: ceil(NSLayoutManager().defaultLineHeight(for: ImmersiveFont.rounded(13, .medium))))
		])
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// The placeholder, in the theme's colors.
	var placeholder: String = "" {
		didSet { if placeholder != oldValue { apply(palette) } }
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		ImmersiveChrome.style(layer, palette)
		if isHighlighted {
			layer?.borderWidth = 1.5
			layer?.borderColor = palette.accent.cgColor
		}
		icon.contentTintColor = isHighlighted ? palette.accent : palette.secondaryText
		field.textColor = palette.text
		field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
			.foregroundColor: palette.secondaryText,
			.font: ImmersiveFont.rounded(13, .medium)
		])
	}

	// A click anywhere in the capsule starts typing, the magnifier's too;
	// while typing, it leaves the text as it is.
	override func hitTest(_ point: NSPoint) -> NSView? {
		let hit = super.hitTest(point)
		return hit === icon ? self : hit
	}

	override func mouseDown(with event: NSEvent) {
		guard field.currentEditor() == nil else { return }
		window?.makeFirstResponder(field)
	}
}

/// A search field with no room kept for the magnifier: the box draws its own.
final class ImmersiveSearchField: NSSearchField {
	override class var cellClass: AnyClass? {
		get { ImmersiveSearchFieldCell.self }
		set {}
	}
}

final class ImmersiveSearchFieldCell: NSSearchFieldCell {
	override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
		.zero
	}

	override func searchTextRect(forBounds rect: NSRect) -> NSRect {
		let cancel = cancelButtonRect(forBounds: rect)
		let right = cancel.width > 0 ? cancel.minX - 2 : rect.maxX
		return NSRect(x: rect.minX, y: rect.minY, width: max(0, right - rect.minX), height: rect.height)
	}
}

// MARK: - Slider

/// A slim rounded bar with an accent fill; it thickens and shows a knob under
/// the mouse. Used for the seek bar and the volume.
final class ImmersiveSlider: NSView {
	/// 0 to 1. Changes from outside are ignored while the user drags.
	var value: Double = 0 {
		didSet {
			// Set on every tick of the player: redrawn only when it moved.
			guard value != oldValue else { return }
			if !isTracking { needsLayout = true }
		}
	}
	/// Called while dragging, with the value under the mouse.
	var onScrub: ((Double) -> Void)?
	/// Called when the mouse is released (or continuously, if `isContinuous`).
	var onCommit: ((Double) -> Void)?
	var isContinuous = false
	var isEnabled = true {
		didSet {
			// Also set on every tick of the player: laid out only when it changed.
			guard isEnabled != oldValue else { return }
			needsLayout = true
		}
	}

	private let trackLayer = CALayer()
	private let fillLayer = CALayer()
	private let knobLayer = CALayer()
	private var dragValue: Double?
	private var hovering = false
	private var trackingArea: NSTrackingArea?
	/// True while the bar is being dragged.
	var isTracking: Bool { dragValue != nil }

	override func viewDidHide() {
		super.viewDidHide()
		hovering = false
		needsLayout = true
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.addSublayer(trackLayer)
		layer?.addSublayer(fillLayer)
		layer?.addSublayer(knobLayer)
		knobLayer.shadowOpacity = 0.3
		knobLayer.shadowRadius = 3
		knobLayer.shadowOffset = CGSize(width: 0, height: -1)
		apply(ImmersiveThemeManager.shared.palette)
		setAccessibilityElement(true)
		setAccessibilityRole(.slider)
	}

	// VoiceOver: the value as a percentage, and steps of 5% up or down.
	override func accessibilityValue() -> Any? {
		NSNumber(value: Int((value * 100).rounded()))
	}

	override func accessibilityPerformIncrement() -> Bool {
		step(by: 0.05)
	}

	override func accessibilityPerformDecrement() -> Bool {
		step(by: -0.05)
	}

	private func step(by amount: Double) -> Bool {
		guard isEnabled else { return false }
		value = min(1, max(0, value + amount))
		onCommit?(value)
		return true
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override var intrinsicContentSize: NSSize {
		NSSize(width: NSView.noIntrinsicMetric, height: 18)
	}

	func apply(_ palette: ImmersivePalette) {
		trackLayer.backgroundColor = (palette.isDark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.10)).cgColor
		fillLayer.backgroundColor = palette.accent.cgColor
		knobLayer.backgroundColor = palette.accent.cgColor
	}

	override func layout() {
		super.layout()
		let shown = min(max(dragValue ?? value, 0), 1)
		let active = (hovering || isTracking) && isEnabled
		let height: CGFloat = active ? 6 : 4
		let y = (bounds.height - height) / 2
		let knob: CGFloat = 12

		CATransaction.begin()
		CATransaction.setAnimationDuration(0.15)
		trackLayer.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
		trackLayer.cornerRadius = height / 2
		fillLayer.frame = CGRect(x: 0, y: y, width: bounds.width * CGFloat(shown), height: height)
		fillLayer.cornerRadius = height / 2
		knobLayer.frame = CGRect(x: bounds.width * CGFloat(shown) - knob / 2, y: (bounds.height - knob) / 2, width: knob, height: knob)
		knobLayer.cornerRadius = knob / 2
		knobLayer.opacity = active ? 1 : 0
		fillLayer.opacity = isEnabled ? 1 : 0.4
		CATransaction.commit()
	}

	private func value(at event: NSEvent) -> Double {
		let point = convert(event.locationInWindow, from: nil)
		guard bounds.width > 0 else { return 0 }
		return Double(min(max(point.x / bounds.width, 0), 1))
	}

	override func mouseDown(with event: NSEvent) {
		guard isEnabled else { return }
		dragValue = value(at: event)
		scrubbed()
	}

	override func mouseDragged(with event: NSEvent) {
		guard isEnabled, dragValue != nil else { return }
		dragValue = value(at: event)
		scrubbed()
	}

	override func mouseUp(with event: NSEvent) {
		guard let released = dragValue else { return }
		dragValue = nil
		needsLayout = true
		// Disabled during the drag: nothing to commit to.
		guard isEnabled else { return }
		value = released
		onCommit?(released)
	}

	/// Ends a drag without committing it; the bar shows `value` again.
	func cancelTracking() {
		guard dragValue != nil else { return }
		dragValue = nil
		needsLayout = true
	}

	override func scrollWheel(with event: NSEvent) {
		// Only the continuous slider (volume) follows the scroll wheel.
		guard isContinuous, isEnabled else {
			super.scrollWheel(with: event)
			return
		}
		let delta = Double(event.scrollingDeltaX - event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)
		value = min(max(value + delta, 0), 1)
		onCommit?(value)
	}

	private func scrubbed() {
		guard let dragValue else { return }
		onScrub?(dragValue)
		if isContinuous {
			onCommit?(dragValue)
		}
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layout()
		CATransaction.commit()
	}

	// Made once: the area keeps to the visible part by itself, and taking
	// it away while the mouse is inside loses the mouse-exited event.
	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		guard trackingArea == nil else { return }
		let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
		addTrackingArea(area)
		trackingArea = area
	}

	override func mouseEntered(with event: NSEvent) {
		hovering = true
		needsLayout = true
	}

	override func mouseExited(with event: NSEvent) {
		hovering = false
		needsLayout = true
	}
}

// MARK: - Backdrop

/// The window background: the theme color, the blurred cover of the playing
/// track over it, a soft accent glow and a scrim that keeps text readable.
/// Color and cover changes cross-fade.
final class ImmersiveBackdropView: NSView {
	private let artLayer = CALayer()
	private let glowLayer = CAGradientLayer()
	private let scrimLayer = CAGradientLayer()
	private var palette = ImmersiveThemeManager.shared.palette

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		artLayer.contentsGravity = .resizeAspectFill
		artLayer.masksToBounds = true
		artLayer.magnificationFilter = .linear
		glowLayer.type = .radial
		glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
		glowLayer.endPoint = CGPoint(x: 1.1, y: 1.1)
		scrimLayer.startPoint = CGPoint(x: 0.5, y: 1)
		scrimLayer.endPoint = CGPoint(x: 0.5, y: 0)
		layer?.addSublayer(artLayer)
		layer?.addSublayer(glowLayer)
		layer?.addSublayer(scrimLayer)
		apply(palette, animated: false)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override func layout() {
		super.layout()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		// A little larger than the window, so the blurred edges stay out of sight.
		artLayer.frame = bounds.insetBy(dx: -40, dy: -40)
		glowLayer.frame = CGRect(x: bounds.width * 0.35, y: bounds.height * 0.1, width: bounds.width * 0.9, height: bounds.height * 1.1)
		scrimLayer.frame = bounds
		CATransaction.commit()
	}

	func setArtwork(_ image: CGImage?) {
		let fade = CATransition()
		fade.type = .fade
		fade.duration = 0.9
		artLayer.add(fade, forKey: "artwork")
		artLayer.contents = image
		updateArtOpacity(duration: 0.9)
	}

	func apply(_ palette: ImmersivePalette, animated: Bool) {
		self.palette = palette
		CATransaction.begin()
		CATransaction.setDisableActions(!animated)
		CATransaction.setAnimationDuration(0.8)
		// The view's own layer doesn't animate by itself as the others do.
		if animated, let layer {
			let fade = CABasicAnimation(keyPath: "backgroundColor")
			fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
			fade.duration = 0.8
			layer.add(fade, forKey: "background")
		}
		layer?.backgroundColor = palette.background.cgColor
		glowLayer.colors = [palette.glow.cgColor, palette.glow.withAlphaComponent(0).cgColor]
		scrimLayer.colors = [palette.scrimTop.cgColor, palette.scrimBottom.cgColor]
		artLayer.opacity = artLayer.contents == nil ? 0 : palette.backdropOpacity
		CATransaction.commit()
	}

	private func updateArtOpacity(duration: CFTimeInterval) {
		CATransaction.begin()
		CATransaction.setAnimationDuration(duration)
		artLayer.opacity = artLayer.contents == nil ? 0 : palette.backdropOpacity
		CATransaction.commit()
	}
}

// MARK: - Artwork

/// A cover, cropped to fill a rounded square or a circle, that fades in when
/// it arrives; a symbol stands in until then, or when there is none.
final class ImmersiveArtworkView: NSView {
	var cornerRadius: CGFloat = 10 {
		didSet { needsLayout = true }
	}
	var isCircular = false {
		didSet { needsLayout = true }
	}
	var placeholderSymbol = "music.note" {
		didSet { updatePlaceholder() }
	}

	private let imageLayer = CALayer()
	private let placeholderView = NSImageView()
	private var palette = ImmersiveThemeManager.shared.palette
	private var loadOperation: Operation?
	private var requestedURL: URL?
	private var requestedSize = FolderArtworkLoader.fullPixelSize
	private(set) var hasArtwork = false
	/// The longest edge, in pixels, the cover is decoded to. Set it for the
	/// size the view will have before loading; a view laid out bigger than
	/// that loads its cover again, sharper.
	var pixelSize = FolderArtworkLoader.fullPixelSize

	/// Decodes covers for a view `points` wide.
	func showsCovers(points: CGFloat) {
		pixelSize = FolderArtworkLoader.pixelSize(points: points, in: self)
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.masksToBounds = true
		imageLayer.contentsGravity = .resizeAspectFill
		imageLayer.masksToBounds = true
		layer?.addSublayer(imageLayer)

		placeholderView.translatesAutoresizingMaskIntoConstraints = false
		placeholderView.imageScaling = .scaleProportionallyUpOrDown
		addSubview(placeholderView)
		NSLayoutConstraint.activate([
			placeholderView.centerXAnchor.constraint(equalTo: centerXAnchor),
			placeholderView.centerYAnchor.constraint(equalTo: centerYAnchor),
			placeholderView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.36),
			placeholderView.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.36)
		])
		updatePlaceholder()
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override func layout() {
		super.layout()
		CATransaction.begin()
		// Inside an animation of the view's frame, the image follows it.
		CATransaction.setDisableActions(!NSAnimationContext.current.allowsImplicitAnimation)
		imageLayer.frame = bounds
		layer?.cornerRadius = isCircular ? min(bounds.width, bounds.height) / 2 : cornerRadius
		CATransaction.commit()
		// Made bigger than its cover was decoded for, as when the tiles are
		// zoomed: the cover again, at the size it is shown.
		if let url = requestedURL, hasArtwork, bounds.width > 0 {
			let needed = FolderArtworkLoader.pixelSize(points: max(bounds.width, bounds.height), in: self)
			if needed > requestedSize {
				pixelSize = needed
				load(url)
			}
		}
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		layer?.backgroundColor = palette.placeholder.cgColor
		placeholderView.contentTintColor = palette.tertiaryText
	}

	private func updatePlaceholder() {
		placeholderView.image = Self.placeholderImage(placeholderSymbol)
	}

	/// One image per symbol for every view: each image keeps the bitmap it
	/// was last drawn into, and five views to a tile each kept their own.
	private static var placeholderImages: [String: NSImage] = [:]

	private static func placeholderImage(_ symbol: String) -> NSImage? {
		if let image = placeholderImages[symbol] { return image }
		let configuration = NSImage.SymbolConfiguration(pointSize: 40, weight: .light)
		let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
		placeholderImages[symbol] = image
		return image
	}

	/// Shows an image directly (the now-playing cover).
	func show(_ image: CGImage?, animated: Bool) {
		cancelLoad()
		requestedURL = nil
		display(image, animated: animated)
	}

	/// Shows the artwork of a folder or file, through the file browser's
	/// artwork loader and its cache.
	func load(_ url: URL?) {
		let size = pixelSize
		guard url != requestedURL || size != requestedSize || !hasArtwork else { return }
		// The same cover, sharper: the one shown stays until it comes.
		let sharper = url == requestedURL && hasArtwork
		cancelLoad()
		requestedURL = url
		requestedSize = size
		guard let url else {
			display(nil, animated: false)
			return
		}
		if let cached = FolderArtworkLoader.shared.cachedThumbnail(for: url, size: size) {
			display(cached, animated: false)
			return
		}
		if !sharper {
			display(nil, animated: false)
			placeholderView.isHidden = true // until we know there is no artwork
		}
		loadOperation = FolderArtworkLoader.shared.loadThumbnail(for: url, size: size) { [weak self] image in
			guard let self, self.requestedURL == url, self.requestedSize == size else { return }
			self.display(image, animated: !sharper)
		}
	}

	func cancelLoad() {
		loadOperation?.cancel()
		loadOperation = nil
	}

	func reset() {
		cancelLoad()
		requestedURL = nil
		releasedURL = nil
		display(nil, animated: false)
	}

	/// On another screen, such as from a standard one to a Retina one, the
	/// cover may need more pixels: layout looks again.
	override func viewDidChangeBackingProperties() {
		super.viewDidChangeBackingProperties()
		needsLayout = true
	}

	/// The cover put away while its window is not shown.
	private var releasedURL: URL?

	/// Lets go of the cover while the window is not shown.
	func releaseCover() {
		guard let url = requestedURL else { return }
		reset()
		releasedURL = url
	}

	/// The cover put away by releaseCover, again.
	func restoreCover() {
		guard let url = releasedURL else { return }
		releasedURL = nil
		load(url)
	}

	private func display(_ image: CGImage?, animated: Bool) {
		if animated {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.3
			imageLayer.add(fade, forKey: "contents")
		}
		CATransaction.begin()
		CATransaction.setDisableActions(!animated)
		imageLayer.contents = image
		CATransaction.commit()
		hasArtwork = image != nil
		placeholderView.isHidden = image != nil
	}
}

/// Up to four covers in a 2 × 2 grid, for genre and year tiles.
final class ImmersiveMosaicView: NSView {
	private let tiles: [ImmersiveArtworkView]

	override init(frame frameRect: NSRect) {
		tiles = [ImmersiveArtworkView(), ImmersiveArtworkView(), ImmersiveArtworkView(), ImmersiveArtworkView()]
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.masksToBounds = true
		for tile in tiles {
			tile.cornerRadius = 0
			addSubview(tile)
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	var cornerRadius: CGFloat = 12 {
		didSet { layer?.cornerRadius = cornerRadius }
	}

	override func layout() {
		super.layout()
		layer?.cornerRadius = cornerRadius
		let count = tiles.filter { !$0.isHidden }.count
		if count <= 1 {
			tiles[0].frame = bounds
			return
		}
		let half = CGSize(width: bounds.width / 2, height: bounds.height / 2)
		tiles[0].frame = CGRect(origin: CGPoint(x: 0, y: half.height), size: half)
		tiles[1].frame = CGRect(origin: CGPoint(x: half.width, y: half.height), size: half)
		tiles[2].frame = CGRect(origin: .zero, size: half)
		tiles[3].frame = CGRect(origin: CGPoint(x: half.width, y: 0), size: half)
	}

	/// Shows the covers at `urls` in a collage `points` wide.
	func load(_ urls: [URL], points: CGFloat) {
		let shown = urls.count >= 4 ? 4 : 1
		for (index, tile) in tiles.enumerated() {
			tile.isHidden = index >= shown
			// A quarter of the tile needs a quarter of the pixels.
			tile.showsCovers(points: shown == 4 ? points / 2 : points)
			tile.load(index < shown && index < urls.count ? urls[index] : nil)
		}
		needsLayout = true
	}

	func apply(_ palette: ImmersivePalette) {
		tiles.forEach { $0.apply(palette) }
	}

	func reset() {
		tiles.forEach { $0.reset() }
	}
}

/// A view drawn by a gradient layer, for scrims over artwork.
final class ImmersiveGradientView: NSView {
	var gradientLayer: CAGradientLayer? { layer as? CAGradientLayer }

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override func makeBackingLayer() -> CALayer {
		CAGradientLayer()
	}

	// Clicks go to the tile underneath.
	override func hitTest(_ point: NSPoint) -> NSView? {
		nil
	}
}

// MARK: - Category rail

/// The library categories, down the left side. The highlight slides to the
/// chosen one.
final class ImmersiveCategoryRail: NSView {
	var onSelect: ((ImmersiveCategory) -> Void)?

	private(set) var selected: ImmersiveCategory = .albums
	private var buttons: [ImmersiveCategory: ImmersiveRailButton] = [:]
	private let highlight = NSView()
	private let stack = NSStackView()
	private let statusField = NSTextField(labelWithString: "")
	private let folderField = NSTextField(labelWithString: "")
	let rescanButton = ImmersiveIconButton(symbol: "arrow.clockwise", pointSize: 11, weight: .semibold,
	                                       toolTip: NSLocalizedString("Scan the music folder for changes. Option-click to read every file's tags again.", comment: "Immersive rescan button"))
	private var palette = ImmersiveThemeManager.shared.palette

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		highlight.wantsLayer = true
		highlight.layer?.cornerRadius = 10
		addSubview(highlight)

		stack.orientation = .vertical
		// .leading plus a width constraint per button: .width only makes the
		// buttons as wide as each other, not as the rail, so they sat at its
		// right edge, as narrow as their names.
		stack.alignment = .leading
		stack.spacing = 2
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		let heading = NSTextField(labelWithString: NSLocalizedString("LIBRARY", comment: "Immersive category rail heading"))
		heading.font = ImmersiveFont.rounded(10.5, .bold)
		heading.translatesAutoresizingMaskIntoConstraints = false
		heading.identifier = NSUserInterfaceItemIdentifier("heading")
		addSubview(heading)

		for category in ImmersiveCategory.allCases {
			let button = ImmersiveRailButton(category: category)
			button.target = self
			button.action = #selector(buttonClicked(_:))
			buttons[category] = button
			stack.addArrangedSubview(button)
			button.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
		}

		for field in [statusField, folderField] {
			field.font = ImmersiveFont.plain(11)
			field.lineBreakMode = .byTruncatingMiddle
			field.translatesAutoresizingMaskIntoConstraints = false
			field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
			addSubview(field)
		}
		rescanButton.translatesAutoresizingMaskIntoConstraints = false
		addSubview(rescanButton)

		NSLayoutConstraint.activate([
			heading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
			heading.topAnchor.constraint(equalTo: topAnchor, constant: 8),

			stack.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

			// The counts get the whole width; the rescan button sits on the
			// folder's line.
			folderField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 26),
			folderField.trailingAnchor.constraint(lessThanOrEqualTo: rescanButton.leadingAnchor, constant: -4),
			folderField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
			statusField.leadingAnchor.constraint(equalTo: folderField.leadingAnchor),
			statusField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
			statusField.bottomAnchor.constraint(equalTo: folderField.topAnchor, constant: -3),

			rescanButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
			rescanButton.centerYAnchor.constraint(equalTo: folderField.centerYAnchor),
			rescanButton.widthAnchor.constraint(equalToConstant: 26),
			rescanButton.heightAnchor.constraint(equalToConstant: 26)
		])
		highlight.translatesAutoresizingMaskIntoConstraints = false
		select(selected, animated: false)
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// The highlight is pinned to the chosen category, and slides when the
	/// layout is animated.
	private var highlightConstraints: [NSLayoutConstraint] = []

	func select(_ category: ImmersiveCategory, animated: Bool) {
		selected = category
		for (key, button) in buttons {
			button.isChosen = key == category
		}
		guard let button = buttons[category] else { return }
		NSLayoutConstraint.deactivate(highlightConstraints)
		highlightConstraints = [
			highlight.leadingAnchor.constraint(equalTo: button.leadingAnchor),
			highlight.trailingAnchor.constraint(equalTo: button.trailingAnchor),
			highlight.topAnchor.constraint(equalTo: button.topAnchor),
			highlight.bottomAnchor.constraint(equalTo: button.bottomAnchor)
		]
		NSLayoutConstraint.activate(highlightConstraints)
		guard animated, window != nil else { return }
		NSAnimationContext.runAnimationGroup { context in
			context.duration = 0.28
			context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
			context.allowsImplicitAnimation = true
			self.layoutSubtreeIfNeeded()
		}
	}

	func setStatus(_ status: String, folder: String) {
		statusField.stringValue = status
		folderField.stringValue = folder
		folderField.toolTip = folder
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		highlight.layer?.backgroundColor = palette.accentSoft.cgColor
		for button in buttons.values {
			button.apply(palette)
		}
		for case let field as NSTextField in subviews where field.identifier?.rawValue == "heading" {
			field.textColor = palette.tertiaryText
		}
		statusField.textColor = palette.secondaryText
		folderField.textColor = palette.tertiaryText
		rescanButton.apply(palette)
	}

	@objc private func buttonClicked(_ sender: ImmersiveRailButton) {
		select(sender.category, animated: true)
		onSelect?(sender.category)
	}
}

/// One category in the rail: its symbol and name, laid out by its own views
/// rather than the button cell, which centered them and cut the name short.
final class ImmersiveRailButton: NSButton {
	let category: ImmersiveCategory
	var isChosen = false {
		didSet { apply(palette) }
	}
	private var palette = ImmersiveThemeManager.shared.palette
	private var hovering = false
	private var trackingArea: NSTrackingArea?
	private let iconView = NSImageView()
	private let nameField = NSTextField(labelWithString: "")

	init(category: ImmersiveCategory) {
		self.category = category
		super.init(frame: .zero)
		isBordered = false
		title = ""
		wantsLayer = true
		focusRingType = .none
		setButtonType(.momentaryChange)
		translatesAutoresizingMaskIntoConstraints = false
		setAccessibilityLabel(category.title)

		let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
		iconView.image = NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
		iconView.imageScaling = .scaleProportionallyDown
		nameField.stringValue = category.title
		nameField.lineBreakMode = .byTruncatingTail
		nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		for view in [iconView, nameField] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
		}
		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: 36),
			iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
			iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
			iconView.widthAnchor.constraint(equalToConstant: 22),
			iconView.heightAnchor.constraint(equalToConstant: 20),
			nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
			nameField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
			nameField.centerYAnchor.constraint(equalTo: centerYAnchor)
		])
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override var intrinsicContentSize: NSSize {
		NSSize(width: NSView.noIntrinsicMetric, height: 36)
	}

	// Clicks on the symbol or the name are the button's.
	override func hitTest(_ point: NSPoint) -> NSView? {
		!isHidden && frame.contains(point) ? self : nil
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		let color = isChosen ? palette.accent : (hovering ? palette.text : palette.secondaryText)
		nameField.font = ImmersiveFont.rounded(14, isChosen ? .semibold : .medium)
		nameField.textColor = color
		iconView.contentTintColor = color
		layer?.cornerRadius = 10
		layer?.backgroundColor = (hovering && !isChosen ? palette.hover : NSColor.clear).cgColor
	}

	// Made once: the area keeps to the visible part by itself, and taking
	// it away while the mouse is inside loses the mouse-exited event.
	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		guard trackingArea == nil else { return }
		let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
		addTrackingArea(area)
		trackingArea = area
	}

	override func mouseEntered(with event: NSEvent) {
		hovering = true
		apply(palette)
	}

	override func mouseExited(with event: NSEvent) {
		hovering = false
		apply(palette)
	}

	override func viewDidHide() {
		super.viewDidHide()
		hovering = false
		apply(palette)
	}
}
