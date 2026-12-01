//
//  ImmersiveWindowController.swift
//  Cog
//
//  The immersive mode: a second main window, in the style of an Android
//  music player, that takes the classic window's place the way the mini
//  player does. The classic window gets an "Immersive" button at the top
//  right and the immersive window a "Classic" one; Window ▸ Immersive Mode
//  (⌃⌘I) switches too. Playback, the playlist and the settings are shared:
//  only the window changes.
//

import AppKit
import CogPlaylist

// MARK: - Mode switching

@objc(ImmersiveModeController)
@MainActor
final class ImmersiveModeController: NSObject, NSMenuItemValidation {
	@objc static let shared = ImmersiveModeController()
	private static let defaultsKey = "immersiveMode"

	private weak var app: AppController?
	private var windowController: ImmersiveWindowController?
	@objc private(set) var isActive = false
	/// Set when a mini player replaced the immersive window, to come back to it.
	private var resumeAfterMiniPlayer = false
	private var isSwitching = false

	@objc(setUpWithAppController:)
	func setUp(appController: AppController) {
		app = appController
		installMainWindowButton()

		let center = NotificationCenter.default
		for window in [appController.miniWindow, appController.miniPlusWindow].compactMap({ $0 }) {
			center.addObserver(self, selector: #selector(miniPlayerDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
		}
		if let main = appController.mainWindow {
			center.addObserver(self, selector: #selector(mainWindowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: main)
			center.addObserver(self, selector: #selector(mainWindowDidExitFullScreen(_:)), name: NSWindow.didExitFullScreenNotification, object: main)
		}

		// Called from AppController's awakeFromNib: the menu bar and the
		// windows settle first.
		perform(#selector(finishSetUp), with: nil, afterDelay: 0)
	}

	@objc private func finishSetUp() {
		installMenuItem()
		guard let app else { return }
		guard UserDefaults.standard.bool(forKey: Self.defaultsKey) else { return }
		if !app.miniMode && !app.miniPlusMode {
			enter(animated: false)
		} else {
			// Quit in a mini player that had taken over from immersive
			// mode: come back to it after the mini player, as before.
			resumeAfterMiniPlayer = true
		}
	}

	// MARK: Full screen
	//
	// A window in full screen has a Space of its own; ordering it out leaves
	// that Space behind, empty. So a window leaves full screen first, and
	// the switch goes on when it has.

	private var enterAfterMainExitsFullScreen = false
	private var afterImmersiveExitsFullScreen: [() -> Void] = []

	@objc private func mainWindowDidExitFullScreen(_ notification: Notification) {
		guard enterAfterMainExitsFullScreen else { return }
		enterAfterMainExitsFullScreen = false
		enter(animated: false)
	}

	/// Runs `action` once the immersive window is out of full screen: now,
	/// if it is not in it.
	func whenImmersiveIsOutOfFullScreen(_ action: @escaping () -> Void) {
		guard let window = windowController?.window, window.styleMask.contains(.fullScreen) else {
			action()
			return
		}
		// Each waits its turn; the window leaves full screen once.
		afterImmersiveExitsFullScreen.append(action)
		if afterImmersiveExitsFullScreen.count == 1 {
			window.toggleFullScreen(nil)
		}
	}

	func immersiveWindowDidExitFullScreen() {
		let actions = afterImmersiveExitsFullScreen
		afterImmersiveExitsFullScreen = []
		for action in actions {
			action()
		}
	}

	/// Still in full screen: what waited for it to end doesn't happen.
	func immersiveWindowDidFailToExitFullScreen() {
		afterImmersiveExitsFullScreen = []
	}

	@objc func toggleImmersiveMode(_ sender: Any?) {
		if isActive {
			leave(animated: true)
		} else {
			enter(animated: true)
		}
	}

	/// Shows the immersive window again when the Dock icon is clicked.
	/// Returns whether it did.
	@objc func handleReopen() -> Bool {
		guard isActive, let window = windowController?.window else { return false }
		window.makeKeyAndOrderFront(nil)
		return true
	}

	func enter(animated: Bool) {
		guard !isActive, !isSwitching, let app, let main = app.mainWindow else { return }
		// Leaving a mini player below shows the classic window, which would
		// otherwise call back in here.
		resumeAfterMiniPlayer = false
		cancelRelease()
		if app.miniPlusMode { app.miniPlusMode = false }
		if app.miniMode { app.miniMode = false }

		let controller = windowController ?? {
			let made = ImmersiveWindowController(playback: ImmersivePlayback(app: app))
			// Opened where the window let go of was left.
			if let place = releasedPlace {
				made.restore(browserPlace: place)
			}
			releasedPlace = nil
			return made
		}()
		windowController = controller
		guard let window = controller.window else { return }
		if main.styleMask.contains(.fullScreen) {
			enterAfterMainExitsFullScreen = true
			main.toggleFullScreen(nil)
			return
		}
		// The first time, where the classic window is, but no smaller than
		// this window may be; after that, where it was left. The classic
		// window keeps its own size.
		if !controller.hasOwnFrame {
			var frame = main.frame
			let top = frame.maxY
			frame.size.width = max(frame.width, window.minSize.width)
			frame.size.height = max(frame.height, window.minSize.height)
			frame.origin.y = top - frame.height
			window.setFrame(frame, display: false)
			controller.hasOwnFrame = true
		}

		isActive = true
		resumeAfterMiniPlayer = false
		UserDefaults.standard.set(true, forKey: Self.defaultsKey)
		controller.willAppear()

		guard animated, main.isVisible else {
			window.alphaValue = 1
			window.makeKeyAndOrderFront(nil)
			main.orderOut(nil)
			controller.didComeOnScreen()
			return
		}
		isSwitching = true
		window.alphaValue = 0
		window.order(.above, relativeTo: main.windowNumber)
		NSAnimationContext.runAnimationGroup { context in
			context.duration = 0.28
			window.animator().alphaValue = 1
		}
		perform(#selector(finishEntering), with: nil, afterDelay: 0.3)
	}

	@objc private func finishEntering() {
		isSwitching = false
		guard isActive, let window = windowController?.window else { return }
		window.alphaValue = 1
		window.makeKeyAndOrderFront(nil)
		app?.mainWindow?.orderOut(nil)
		windowController?.didComeOnScreen()
	}

	func leave(animated: Bool) {
		guard isActive, !isSwitching, let app, let main = app.mainWindow, let window = windowController?.window else { return }
		if window.styleMask.contains(.fullScreen) {
			whenImmersiveIsOutOfFullScreen { [weak self] in
				self?.leave(animated: false)
			}
			return
		}
		isActive = false
		UserDefaults.standard.set(false, forKey: Self.defaultsKey)
		main.alphaValue = 1
		// Its covers, let go of while it was put away, before it shows.
		Self.classicGrids(in: main.contentView).forEach { $0.restoreCovers() }

		guard animated, window.isVisible else {
			main.makeKeyAndOrderFront(nil)
			window.orderOut(nil)
			windowController?.didDisappear()
			scheduleRelease()
			return
		}
		isSwitching = true
		main.order(.below, relativeTo: window.windowNumber)
		NSAnimationContext.runAnimationGroup { context in
			context.duration = 0.28
			window.animator().alphaValue = 0
		}
		perform(#selector(finishLeaving), with: nil, afterDelay: 0.3)
	}

	private static func classicGrids(in view: NSView?) -> [FileTreeGridView] {
		guard let view else { return [] }
		if let grid = view as? FileTreeGridView { return [grid] }
		return view.subviews.flatMap { classicGrids(in: $0) }
	}

	@objc private func finishLeaving() {
		isSwitching = false
		guard !isActive, let window = windowController?.window else { return }
		window.orderOut(nil)
		window.alphaValue = 1
		windowController?.didDisappear()
		scheduleRelease()
		app?.mainWindow?.makeKeyAndOrderFront(nil)
	}

	// MARK: Letting go of the window

	/// How long the immersive window is kept after it is put away, for
	/// coming straight back to it.
	private static let releaseDelay: TimeInterval = 60

	/// After a while in Cog's own window or a mini player, the immersive
	/// window and everything in it (its tiles, rows, covers and lyrics) are
	/// let go of. The next one opens in the same place on screen, on the
	/// same page, scrolled as it was; a library search isn't kept.
	private func scheduleRelease() {
		cancelRelease()
		perform(#selector(releaseWindow), with: nil, afterDelay: Self.releaseDelay)
	}

	private func cancelRelease() {
		NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(releaseWindow), object: nil)
	}

	@objc private func releaseWindow() {
		guard !isActive, !isSwitching, let controller = windowController, let window = controller.window, !window.isVisible else { return }
		controller.didDisappear()
		releasedPlace = controller.browserPlace
		// Its place on screen, kept under its name for the next window,
		// which takes the same name.
		window.setFrameAutosaveName("")
		window.saveFrame(usingName: ImmersiveWindowController.frameName)
		window.close()
		windowController = nil
	}

	/// The page the window let go of was showing.
	private var releasedPlace: ImmersiveBrowserView.Place?

	@objc private func miniPlayerDidBecomeKey(_ notification: Notification) {
		guard isActive, let window = windowController?.window else { return }
		// The mini player took over; step aside, and come back after it.
		isActive = false
		resumeAfterMiniPlayer = true
		whenImmersiveIsOutOfFullScreen { [weak self] in
			window.orderOut(nil)
			self?.windowController?.didDisappear()
			self?.scheduleRelease()
		}
	}

	@objc private func mainWindowDidBecomeKey(_ notification: Notification) {
		// The classic window was brought up some other way while immersive
		// mode was on, such as by a sheet for Open or Save Playlist: it is
		// the window in use now, and the two are not left up together.
		if isActive, !isSwitching, let window = windowController?.window {
			isActive = false
			UserDefaults.standard.set(false, forKey: Self.defaultsKey)
			whenImmersiveIsOutOfFullScreen { [weak self] in
				window.orderOut(nil)
				self?.windowController?.didDisappear()
				self?.scheduleRelease()
			}
			return
		}
		guard resumeAfterMiniPlayer, let app, !app.miniMode, !app.miniPlusMode else { return }
		resumeAfterMiniPlayer = false
		enter(animated: true)
	}

	// MARK: Entry points

	private func installMainWindowButton() {
		guard let main = app?.mainWindow else { return }
		let name = NSLocalizedString("Immersive", comment: "Button switching to the immersive mode")
		let toolTip = NSLocalizedString("Switch to the immersive mode (⌃⌘I)", comment: "Immersive button tooltip")
		let button: NSButton
		let content: NSView
		if #available(macOS 26, *) {
			// One of the toolbar's glass circles beside it: AppKit's glass
			// button comes in fixed sizes, all smaller than the toolbar's.
			let size = ImmersiveTitlebarButtonHost.glassSize
			let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
			let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: name)?.withSymbolConfiguration(configuration) ?? NSImage()
			button = NSButton(image: image, target: self, action: #selector(toggleImmersiveMode(_:)))
			button.isBordered = false
			button.frame = NSRect(x: 0, y: 0, width: size, height: size)
			button.autoresizingMask = [.width, .height]
			let hover = ImmersiveTitlebarHoverView(frame: button.frame)
			hover.autoresizingMask = [.width, .height]
			hover.wantsLayer = true
			hover.addSubview(button)
			let glass = NSGlassEffectView(frame: button.frame)
			glass.cornerRadius = size / 2
			glass.contentView = hover
			// Lights up when pressed, as the toolbar's buttons do (macOS 27
			// on). By name, so that an SDK without it still builds.
			if glass.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
				glass.setValue(true, forKey: "effectIsInteractive")
			}
			content = glass
		} else {
			let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: name) ?? NSImage()
			button = NSButton(image: image, target: self, action: #selector(toggleImmersiveMode(_:)))
			button.bezelStyle = .texturedRounded
			button.sizeToFit()
			content = button
		}
		button.imagePosition = .imageOnly
		button.setAccessibilityLabel(name)
		button.toolTip = toolTip

		let accessory = NSTitlebarAccessoryViewController()
		accessory.view = ImmersiveTitlebarButtonHost(content: content)
		accessory.layoutAttribute = .trailing
		main.addTitlebarAccessoryViewController(accessory)
	}

	private func installMenuItem() {
		// Beside Toggle Mini Mode (in the Window menu), wherever that is.
		guard let mainMenu = NSApp.mainMenu else { return }
		let miniModeAction = NSSelectorFromString("toggleMiniMode:")
		for top in mainMenu.items {
			guard let menu = top.submenu,
			      let index = menu.items.firstIndex(where: { $0.action == miniModeAction }) else { continue }
			let item = NSMenuItem(title: NSLocalizedString("Immersive Mode", comment: "Window menu item, beside Toggle Mini Mode"),
			                      action: #selector(toggleImmersiveMode(_:)), keyEquivalent: "i")
			item.keyEquivalentModifierMask = [.command, .control]
			item.target = self
			menu.insertItem(item, at: index + 1)
			return
		}
	}

	func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
		if menuItem.action == #selector(toggleImmersiveMode(_:)) {
			menuItem.state = isActive ? .on : .off
		}
		return true
	}
}

// MARK: - Title bar button

/// Holds the Immersive button in the main window's title bar, level with the
/// toolbar's items. AppKit centers an accessory in the title bar, a point and
/// a half lower than the toolbar; the window's own buttons are on the
/// toolbar's line, so the button follows them. AppKit gives the accessory
/// the title bar's height, which changes with the toolbar shown or hidden.
final class ImmersiveTitlebarButtonHost: NSView {
	/// The toolbar's glass circles, measured on macOS 26.
	static let glassSize: CGFloat = 36
	private let content: NSView

	init(content: NSView) {
		self.content = content
		super.init(frame: NSRect(x: 0, y: 0, width: content.frame.width + 14, height: content.frame.height))
		content.frame.origin = NSPoint(x: 4, y: 0)
		addSubview(content)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		needsLayout = true
	}

	override func resizeSubviews(withOldSize oldSize: NSSize) {
		super.resizeSubviews(withOldSize: oldSize)
		needsLayout = true
	}

	override func layout() {
		super.layout()
		// The glass circle shrinks to fit a title bar without the toolbar.
		if #available(macOS 26, *), let glass = content as? NSGlassEffectView {
			let side = max(20, min(Self.glassSize, bounds.height - 6))
			if glass.frame.width != side {
				glass.setFrameSize(NSSize(width: side, height: side))
				glass.cornerRadius = side / 2
			}
		}
		let height = content.frame.height
		var y = (bounds.height - height) / 2
		if let window, let close = window.standardWindowButton(.closeButton), close.window === window,
		   let closeParent = close.superview {
			let line = closeParent.convert(close.frame, to: nil).midY
			y = line - convert(bounds, to: nil).minY - height / 2
		}
		y = min(max(0, y), bounds.height - height)
		let scale = window?.backingScaleFactor ?? 2
		content.setFrameOrigin(NSPoint(x: 4, y: (y * scale).rounded() / scale))
	}
}

/// Under the Immersive button, the faint fill the toolbar's glass circles
/// take while the pointer is over them.
final class ImmersiveTitlebarHoverView: NSView {
	private var trackingArea: NSTrackingArea?
	private var hovering = false {
		didSet {
			if hovering != oldValue { needsDisplay = true }
		}
	}

	override var wantsUpdateLayer: Bool {
		true
	}

	override func updateLayer() {
		// Resolved here, in the view's appearance: darker in light mode,
		// lighter in dark mode.
		layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.07).cgColor : nil
	}

	override func layout() {
		super.layout()
		layer?.cornerRadius = min(bounds.width, bounds.height) / 2
	}

	// Made once: the area keeps to the visible part by itself.
	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		if trackingArea == nil {
			let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
			addTrackingArea(area)
			trackingArea = area
		}
		refreshHovering()
	}

	override func mouseEntered(with event: NSEvent) {
		hovering = true
	}

	override func mouseExited(with event: NSEvent) {
		hovering = false
	}

	// The window goes away under the pointer when the button is clicked and
	// is not told that the mouse has left; it looks again when it is back.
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

	private func refreshHovering() {
		guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
			hovering = false
			return
		}
		hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
	}
}

// MARK: - Window

final class ImmersiveWindow: NSWindow {
	var onSpace: (() -> Void)?
	var onFind: (() -> Void)?
	var onFindInLibrary: (() -> Void)?
	var onBack: (() -> Void)?
	var onTogglePlayerView: (() -> Void)?
	var onToggleLyrics: (() -> Void)?

	override func keyDown(with event: NSEvent) {
		let modifiers = event.modifierFlags.intersection([.command, .control, .option])
		if modifiers.isEmpty, event.charactersIgnoringModifiers == " " {
			onSpace?()
			return
		}
		// Back, when the list doesn't have the keyboard (after a search, say).
		if modifiers.isEmpty, event.charactersIgnoringModifiers?.utf16.first == UInt16(NSDeleteCharacter) {
			onBack?()
			return
		}
		super.keyDown(with: event)
	}

	override func performKeyEquivalent(with event: NSEvent) -> Bool {
		// Not while the classic window is the one in use.
		guard isKeyWindow else { return super.performKeyEquivalent(with: event) }
		let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
		let key = event.charactersIgnoringModifiers?.lowercased()
		if modifiers == [.command], key == "f" {
			onFind?()
			return true
		}
		if modifiers == [.command, .shift], key == "f" {
			onFindInLibrary?()
			return true
		}
		if modifiers == [.command], key == "[" {
			onBack?()
			return true
		}
		if modifiers == [.command, .control], key == "p" {
			onTogglePlayerView?()
			return true
		}
		// Cog's Show Lyrics opens the classic lyrics pane; here, the lyrics
		// are the player's own.
		if modifiers == [.command, .shift], key == "l" {
			onToggleLyrics?()
			return true
		}
		return super.performKeyEquivalent(with: event)
	}
}

/// The immersive window: the category rail on the left, the library in the
/// middle and the player on the right, over the blurred cover of the
/// playing track.
@MainActor
final class ImmersiveWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
	private let playback: ImmersivePlayback
	private let backdrop = ImmersiveBackdropView()
	private let foreground = NSView()
	/// Holds the rail and the library, and ends where the island begins:
	/// while the library folds away it doesn't show through the island.
	private let libraryClip = NSView()
	private let topBar = NSView()
	private let rail = ImmersiveCategoryRail()
	private let browser = ImmersiveBrowserView()
	private let nowPlaying: ImmersiveNowPlayingView
	private let searchBox = ImmersiveSearchBox()
	private var searchField: NSSearchField { searchBox.field }
	private let scopeControl = ImmersiveScopeControl()
	private var searchScope: ImmersiveSearchScope = .page
	private let themeButton = ImmersiveIconButton(symbol: "circle.lefthalf.filled", pointSize: 14, weight: .semibold,
	                                              toolTip: NSLocalizedString("Theme and colors", comment: "Immersive theme button"))
	private let classicButton = ImmersivePillButton(title: NSLocalizedString("Classic", comment: "Button switching back to the classic view"),
	                                                symbol: "list.bullet.rectangle", primary: false)
	private let playerButton = ImmersivePillButton(title: NSLocalizedString("Player", comment: "Button showing the player alone"),
	                                               symbol: "music.note", primary: false)

	// The player view: the library folds away and the window closes in on
	// the player, which keeps its place on screen.
	private static let playerViewKey = "immersivePlayerView"
	private static let playerSizeKey = "immersivePlayerViewSize"
	private static let librarySizeKey = "immersiveLibraryViewSize"
	private static let libraryMinimumSize = NSSize(width: 960, height: 600)
	private static let playerMinimumSize = NSSize(width: 360, height: 440)
	private static let islandWidth: CGFloat = 356
	private static let islandMargin: CGFloat = 14
	private static let railWidth: CGFloat = 196
	private static let browserGap: CGFloat = 6
	private(set) var isPlayerView = UserDefaults.standard.bool(forKey: ImmersiveWindowController.playerViewKey)
	private var isSwitchingView = false
	private var islandWidthConstraint: NSLayoutConstraint?
	private var islandLeadingConstraint: NSLayoutConstraint?
	private var browserTrailingConstraint: NSLayoutConstraint?
	private var browserWidthConstraint: NSLayoutConstraint?
	private var viewAnimator: ImmersiveStepAnimation?
	private var fullScreenEnteredInPlayerView: Bool?
	/// The search field, when ⌘F asked for it from the player view.
	private var focusAfterUnfold: NSView?

	static let frameName = "CogImmersiveWindow"
	/// False until the window has been placed once; after that it is put
	/// back where it was left.
	var hasOwnFrame = false

	private var timer: Timer?
	private var artworkEntryLoaded = false
	private weak var artworkEntry: PlaylistEntry?
	private var artworkGeneration = 0
	private var lastPlayingPath: String?
	private let artworkQueue = DispatchQueue(label: "org.cogx.cog.immersive-artwork", qos: .userInitiated)

	init(playback: ImmersivePlayback) {
		self.playback = playback
		nowPlaying = ImmersiveNowPlayingView(playback: playback)
		let window = ImmersiveWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
		                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
		                             backing: .buffered, defer: false)
		window.titleVisibility = .hidden
		window.titlebarAppearsTransparent = true
		window.isReleasedWhenClosed = false
		window.tabbingMode = .disallowed
		window.collectionBehavior = [.fullScreenPrimary]
		window.minSize = UserDefaults.standard.bool(forKey: Self.playerViewKey) ? Self.playerMinimumSize : Self.libraryMinimumSize
		// Mission Control and VoiceOver show it, though the title bar doesn't.
		window.title = NSLocalizedString("CogTitle", comment: "")
		window.isExcludedFromWindowsMenu = true
		super.init(window: window)
		hasOwnFrame = window.setFrameUsingName(Self.frameName)
		// A frame saved in the other view may be smaller than this one allows.
		if hasOwnFrame, window.frame.width < window.minSize.width || window.frame.height < window.minSize.height {
			var frame = window.frame
			let top = frame.maxY
			frame.size.width = max(frame.width, window.minSize.width)
			frame.size.height = max(frame.height, window.minSize.height)
			frame.origin.y = top - frame.height
			window.setFrame(frame, display: false)
		}
		window.setFrameAutosaveName(Self.frameName)
		window.delegate = self
		window.onSpace = { [weak self] in
			self?.playback.playPause()
		}
		window.onFind = { [weak self] in
			guard let self, !self.isSwitchingView else { return }
			self.focusAfterUnfold = self.isPlayerView ? self.searchField : nil
			self.setPlayerView(false, animated: true)
			self.scopeControl.setScope(.page, animated: true)
			self.setSearchScope(.page)
			if self.focusAfterUnfold == nil { self.window?.makeFirstResponder(self.searchField) }
		}
		window.onFindInLibrary = { [weak self] in
			guard let self, !self.isSwitchingView else { return }
			self.focusAfterUnfold = self.isPlayerView ? self.searchField : nil
			self.setPlayerView(false, animated: true)
			self.scopeControl.setScope(.library, animated: true)
			self.setSearchScope(.library)
			if self.focusAfterUnfold == nil { self.window?.makeFirstResponder(self.searchField) }
		}
		buildInterface()
		observe()
		applyTheme(animated: false)
		if isPlayerView {
			showPlayerViewAtOnce()
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	// MARK: Interface

	private func buildInterface() {
		guard let window else { return }
		let root = NSView()
		root.wantsLayer = true
		window.contentView = root

		for view in [backdrop, foreground] {
			view.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(view)
		}
		foreground.wantsLayer = true
		// The clip below the top bar, so it never takes the bar's clicks.
		for view in [libraryClip, topBar, nowPlaying] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			foreground.addSubview(view)
		}
		libraryClip.wantsLayer = true
		libraryClip.layer?.masksToBounds = true
		if #available(macOS 14, *) {
			libraryClip.clipsToBounds = true
		}
		for view in [rail, browser] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			libraryClip.addSubview(view)
		}
		for view in [scopeControl, searchBox, playerButton, themeButton, classicButton] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			topBar.addSubview(view)
		}

		searchField.delegate = self
		searchField.target = self
		searchField.action = #selector(searchChanged(_:))
		searchField.sendsSearchStringImmediately = true
		themeButton.hasChrome = true
		scopeControl.onChange = { [weak self] scope in
			self?.setSearchScope(scope)
		}
		browser.onLibrarySearchLeft = { [weak self] in
			self?.searchField.stringValue = ""
		}
		browser.onFilterCleared = { [weak self] in
			guard let self, self.searchScope == .page else { return }
			self.searchField.stringValue = ""
		}
		(window as? ImmersiveWindow)?.onBack = { [weak self] in
			// Not in the player view: the library page isn't there to see.
			guard let self, !self.isPlayerView, !self.isSwitchingView else { return }
			self.browser.goBack(nil)
		}

		themeButton.target = self
		themeButton.action = #selector(showThemeMenu(_:))
		classicButton.target = self
		classicButton.action = #selector(switchToClassic(_:))
		classicButton.toolTip = NSLocalizedString("Back to the classic view (⌃⌘I)", comment: "Classic button tooltip")
		playerButton.target = self
		playerButton.action = #selector(togglePlayerView(_:))
		updatePlayerButton()
		(window as? ImmersiveWindow)?.onTogglePlayerView = { [weak self] in
			self?.togglePlayerView(nil)
		}
		(window as? ImmersiveWindow)?.onToggleLyrics = { [weak self] in
			self?.nowPlaying.toggleLyrics()
		}

		rail.onSelect = { [weak self] category in
			guard let self else { return }
			self.searchField.stringValue = ""
			self.browser.show(category: category)
		}
		rail.rescanButton.target = self
		rail.rescanButton.action = #selector(rescan(_:))
		rail.select(browser.category, animated: false)

		browser.onPlay = { [weak self] urls, sorted, start in
			self?.playback.play(urls, sorted: sorted, startingAt: start)
		}
		browser.onShuffle = { [weak self] urls in
			self?.playback.playShuffled(urls)
		}
		browser.onPlayPause = { [weak self] in
			self?.playback.playPause()
		}
		browser.onCategoryChange = { [weak self] category in
			self?.rail.select(category, animated: true)
			self?.searchField.stringValue = ""
		}

		nowPlaying.onRevealAlbum = { [weak self] in
			guard let self, !self.isSwitchingView, let path = self.playback.currentEntry?.url?.standardizedFileURL.path,
			      ImmersiveLibrary.shared.album(containing: path) != nil else { return }
			self.searchField.stringValue = ""
			self.browser.revealAlbum(containing: path)
			// From the player view, the library opens to show it.
			self.setPlayerView(false, animated: true)
		}
		nowPlaying.onRevealArtist = { [weak self] name in
			guard let self, !self.isSwitchingView, ImmersiveLibrary.shared.artist(named: name) != nil else { return }
			self.searchField.stringValue = ""
			self.browser.open(.artist(name))
			self.setPlayerView(false, animated: true)
		}

		NSLayoutConstraint.activate([
			backdrop.topAnchor.constraint(equalTo: root.topAnchor),
			backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			foreground.topAnchor.constraint(equalTo: root.topAnchor),
			foreground.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			foreground.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			foreground.trailingAnchor.constraint(equalTo: root.trailingAnchor),

			topBar.topAnchor.constraint(equalTo: foreground.topAnchor),
			topBar.leadingAnchor.constraint(equalTo: foreground.leadingAnchor),
			topBar.trailingAnchor.constraint(equalTo: foreground.trailingAnchor),
			topBar.heightAnchor.constraint(equalToConstant: 52),

			classicButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
			classicButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor, constant: 2),
			themeButton.trailingAnchor.constraint(equalTo: classicButton.leadingAnchor, constant: -10),
			themeButton.centerYAnchor.constraint(equalTo: classicButton.centerYAnchor),
			themeButton.widthAnchor.constraint(equalToConstant: ImmersiveChrome.height),
			themeButton.heightAnchor.constraint(equalToConstant: ImmersiveChrome.height),
			playerButton.trailingAnchor.constraint(equalTo: themeButton.leadingAnchor, constant: -10),
			playerButton.centerYAnchor.constraint(equalTo: classicButton.centerYAnchor),
			searchBox.trailingAnchor.constraint(equalTo: playerButton.leadingAnchor, constant: -10),
			searchBox.centerYAnchor.constraint(equalTo: classicButton.centerYAnchor),
			searchBox.widthAnchor.constraint(equalToConstant: 256),
			scopeControl.trailingAnchor.constraint(equalTo: searchBox.leadingAnchor, constant: -10),
			scopeControl.centerYAnchor.constraint(equalTo: classicButton.centerYAnchor),

			libraryClip.topAnchor.constraint(equalTo: topBar.bottomAnchor),
			libraryClip.bottomAnchor.constraint(equalTo: foreground.bottomAnchor),
			libraryClip.leadingAnchor.constraint(equalTo: foreground.leadingAnchor),
			libraryClip.trailingAnchor.constraint(equalTo: nowPlaying.leadingAnchor, constant: -Self.browserGap),

			rail.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
			rail.leadingAnchor.constraint(equalTo: foreground.leadingAnchor),
			rail.bottomAnchor.constraint(equalTo: foreground.bottomAnchor),
			rail.widthAnchor.constraint(equalToConstant: Self.railWidth),

			nowPlaying.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
			nowPlaying.trailingAnchor.constraint(equalTo: foreground.trailingAnchor, constant: -Self.islandMargin),
			nowPlaying.bottomAnchor.constraint(equalTo: foreground.bottomAnchor, constant: -Self.islandMargin),

			browser.topAnchor.constraint(equalTo: topBar.bottomAnchor),
			browser.leadingAnchor.constraint(equalTo: rail.trailingAnchor),
			browser.bottomAnchor.constraint(equalTo: foreground.bottomAnchor)
		])
		// The library view's: the island at its width, the library beside it.
		// The player view's: the island from the left margin, the library at
		// a width of its own, out of sight.
		islandWidthConstraint = nowPlaying.widthAnchor.constraint(equalToConstant: Self.islandWidth)
		browserTrailingConstraint = browser.trailingAnchor.constraint(equalTo: nowPlaying.leadingAnchor, constant: -Self.browserGap)
		islandLeadingConstraint = nowPlaying.leadingAnchor.constraint(equalTo: foreground.leadingAnchor, constant: Self.islandMargin)
		browserWidthConstraint = browser.widthAnchor.constraint(equalToConstant: 600)
		islandWidthConstraint?.isActive = true
		browserTrailingConstraint?.isActive = true
	}

	private func observe() {
		let center = NotificationCenter.default
		center.addObserver(self, selector: #selector(themeDidChange(_:)), name: ImmersiveThemeManager.didChangeNotification, object: nil)
		center.addObserver(self, selector: #selector(libraryDidChange(_:)), name: ImmersiveLibrary.didChangeNotification, object: nil)
		center.addObserver(self, selector: #selector(libraryProgress(_:)), name: ImmersiveLibrary.progressNotification, object: nil)
		// The displays asleep, or another user's session in front: nothing of
		// the window can be seen, whatever its occlusion state says.
		let workspace = NSWorkspace.shared.notificationCenter
		for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
			workspace.addObserver(self, selector: #selector(screensDidSleep(_:)), name: name, object: nil)
		}
		for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
			workspace.addObserver(self, selector: #selector(screensDidWake(_:)), name: name, object: nil)
		}
	}

	// MARK: Showing and hiding

	/// Where the library browser is, for the next window to open at.
	var browserPlace: ImmersiveBrowserView.Place {
		browser.place
	}

	func restore(browserPlace place: ImmersiveBrowserView.Place) {
		// Laid out first, so that the page can be scrolled to where it was.
		window?.layoutIfNeeded()
		browser.restore(place)
	}

	func willAppear() {
		browser.restoreCovers()
		ImmersiveLibrary.shared.refreshIfNeeded()
		browser.reloadIfStale()
		updateLibraryStatus()
		startTimer()
	}

	/// Shown and in front: the tip about opening files, a moment after, once
	/// the window has come in.
	func didComeOnScreen() {
		NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(offerClearAndPlay), object: nil)
		perform(#selector(offerClearAndPlay), with: nil, afterDelay: 0.4)
	}

	private static let openingFilesTipKey = "immersiveOpeningFilesTipAnswered"

	/// Asked until it is answered: Cog adds what is played after the
	/// playlist's songs, so Up Next kept every album played before. Not
	/// asked when the playlist is cleared for what is played already.
	@objc private func offerClearAndPlay() {
		let defaults = UserDefaults.standard
		guard !defaults.bool(forKey: Self.openingFilesTipKey),
		      defaults.string(forKey: "openingFilesBehavior") != "clearAndPlay",
		      ImmersiveModeController.shared.isActive,
		      let window, window.isVisible, window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
		let alert = NSAlert()
		alert.messageText = NSLocalizedString("Clear the playlist when you play?", comment: "Immersive opening files tip title")
		alert.informativeText = NSLocalizedString("Each album you play is added after the songs already in the playlist, so Up Next fills up with everything you played before.\n\nWith “Clear Playlist and Play”, playing an album replaces the playlist. You can change this later in Settings > Playlist, under “When opening files”.", comment: "Immersive opening files tip")
		alert.addButton(withTitle: NSLocalizedString("Clear Playlist and Play", comment: "Immersive opening files tip button changing the setting"))
		let never = alert.addButton(withTitle: NSLocalizedString("Don’t Show Again", comment: "Immersive opening files tip button"))
		// Escape answers it too, as leaving the setting as it is.
		never.keyEquivalent = "\u{1b}"
		let key = Self.openingFilesTipKey
		alert.beginSheetModal(for: window) { response in
			let defaults = UserDefaults.standard
			defaults.set(true, forKey: key)
			if response == .alertFirstButtonReturn {
				defaults.set("clearAndPlay", forKey: "openingFilesBehavior")
			}
		}
	}

	private func startTimer() {
		if timer == nil {
			let timer = Timer(timeInterval: 0.25, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
			// Leeway for the system to fire it with other work.
			timer.tolerance = 0.05
			RunLoop.main.add(timer, forMode: .common)
			self.timer = timer
		}
		nowPlaying.isOnScreen = true
		tick(nil)
	}

	func didDisappear() {
		timer?.invalidate()
		timer = nil
		nowPlaying.isOnScreen = false
		// Put away, not just covered by another window: the tiles' covers
		// are let go of until it is shown again.
		if window?.isVisible != true {
			browser.releaseCovers()
		}
	}

	func windowShouldClose(_ sender: NSWindow) -> Bool {
		// Closing hides the window, as closing the classic one does; the Dock
		// icon brings it back.
		ImmersiveModeController.shared.whenImmersiveIsOutOfFullScreen { [weak self] in
			sender.orderOut(nil)
			self?.didDisappear()
		}
		return false
	}

	func windowWillEnterFullScreen(_ notification: Notification) {
		// AppKit's own animation takes over the frame from here.
		viewAnimatorFinish()
		fullScreenEnteredInPlayerView = isPlayerView
	}

	func windowWillExitFullScreen(_ notification: Notification) {
		viewAnimatorFinish()
	}

	func windowWillMiniaturize(_ notification: Notification) {
		viewAnimatorFinish()
	}

	func windowDidFailToExitFullScreen(_ window: NSWindow) {
		ImmersiveModeController.shared.immersiveWindowDidFailToExitFullScreen()
	}

	/// Brought back from the Dock while the classic window was in use: this
	/// is the window in use now, as the classic one is when it comes back.
	func windowDidDeminiaturize(_ notification: Notification) {
		let mode = ImmersiveModeController.shared
		if !mode.isActive {
			mode.enter(animated: false)
		}
	}

	func windowDidExitFullScreen(_ notification: Notification) {
		// AppKit puts back the frame from before full screen: the other
		// view's, if the view was changed in full screen.
		if let window, let entered = fullScreenEnteredInPlayerView {
			let minimum = isPlayerView ? Self.playerMinimumSize : Self.libraryMinimumSize
			var size = window.frame.size
			if entered != isPlayerView {
				// That frame is the size the other view was left at.
				Self.store(size, forKey: entered ? Self.playerSizeKey : Self.librarySizeKey)
				let key = isPlayerView ? Self.playerSizeKey : Self.librarySizeKey
				size = Self.storedSize(forKey: key) ?? (isPlayerView
					? NSSize(width: Self.islandWidth + 2 * Self.islandMargin, height: size.height)
					: NSSize(width: 1280, height: size.height))
			}
			let target = frame(from: window.frame, size: size, minimum: minimum)
			if target != window.frame {
				window.setFrame(target, display: true)
			}
		}
		fullScreenEnteredInPlayerView = nil
		ImmersiveModeController.shared.immersiveWindowDidExitFullScreen()
	}

	/// The player is not kept up to date while nothing of the window can be
	/// seen: minimized, hidden, covered, or on another Space. Nor is a
	/// window left up after immersive mode ended (one still in full screen,
	/// say): it stops out of sight too, and is kept up to date while seen.
	func windowDidChangeOcclusionState(_ notification: Notification) {
		guard let window else { return }
		if window.occlusionState.contains(.visible) {
			// Only while it is up: an ordered-out window stays stopped.
			if window.isVisible {
				browser.restoreCovers()
				startTimer()
			}
		} else {
			didDisappear()
		}
	}

	@objc private func screensDidSleep(_ notification: Notification) {
		didDisappear()
	}

	@objc private func screensDidWake(_ notification: Notification) {
		guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
		startTimer()
	}

	func windowDidBecomeKey(_ notification: Notification) {
		if timer == nil, ImmersiveModeController.shared.isActive {
			willAppear()
		}
	}

	// MARK: Updates

	@objc private func tick(_ timer: Timer?) {
		// Put up while nothing of it could be seen (the app launched hidden,
		// say), the window is never told that it can't be: it stops here,
		// and starts again when its occlusion state says it can be seen.
		if timer != nil, let window, !window.occlusionState.contains(.visible) {
			didDisappear()
			return
		}
		nowPlaying.refresh()

		let entry = playback.currentEntry
		// The cover is looked up again once the song's tags are read: it
		// starts playing before they are when it isn't the first one added.
		let loaded = entry?.metadataLoaded ?? false
		guard entry !== artworkEntry || loaded != artworkEntryLoaded else { return }
		artworkEntry = entry
		artworkEntryLoaded = loaded
		loadArtwork(for: entry)
		let path = entry?.url?.standardizedFileURL.path
		if path != lastPlayingPath {
			lastPlayingPath = path
			browser.playingPath = path
		}
	}

	/// The cover of the playing track: its embedded artwork, or else the
	/// folder's. It feeds the player, the backdrop and the dynamic colors.
	private func loadArtwork(for entry: PlaylistEntry?) {
		artworkGeneration += 1
		let generation = artworkGeneration
		guard let entry else {
			finishArtwork(nil, generation: generation)
			return
		}
		let data = entry.albumArtInternal
		let folder = entry.url?.deletingLastPathComponent()
		artworkQueue.async {
			let image = data.flatMap { Self.decodeArtwork($0) }
			let box = ImmersiveUncheckedBox(image)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					if let image = box.value {
						self.finishArtwork(image, generation: generation)
					} else if let folder {
						FolderArtworkLoader.shared.loadThumbnail(for: folder) { [weak self] image in
							self?.finishArtwork(image, generation: generation)
						}
					} else {
						self.finishArtwork(nil, generation: generation)
					}
				}
			}
		}
	}

	private nonisolated static func decodeArtwork(_ data: Data) -> CGImage? {
		guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: 1024
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
	}

	private func finishArtwork(_ image: CGImage?, generation: Int) {
		guard generation == artworkGeneration else { return }
		nowPlaying.showArtwork(image)
		guard let image else {
			backdrop.setArtwork(nil)
			ImmersiveThemeManager.shared.setArtworkColors(nil)
			return
		}
		let box = ImmersiveUncheckedBox(image)
		artworkQueue.async {
			let colors = ImmersiveArtworkAnalysis.colors(of: box.value)
			let blurred = ImmersiveUncheckedBox(ImmersiveArtworkAnalysis.backdrop(of: box.value))
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard generation == self.artworkGeneration else { return }
					self.backdrop.setArtwork(blurred.value)
					ImmersiveThemeManager.shared.setArtworkColors(colors)
				}
			}
		}
	}

	@objc private func themeDidChange(_ notification: Notification) {
		applyTheme(animated: true)
	}

	private func applyTheme(animated: Bool) {
		let palette = ImmersiveThemeManager.shared.palette
		// Set again only when it changes: a new appearance redraws every view,
		// and the dynamic colors change with every song.
		let appearance: NSAppearance.Name = palette.isDark ? .darkAqua : .aqua
		if window?.appearance?.name != appearance {
			window?.appearance = NSAppearance(named: appearance)
		}
		window?.backgroundColor = palette.background
		if animated {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.5
			foreground.layer?.add(fade, forKey: "theme")
		}
		backdrop.apply(palette, animated: animated)
		themeButton.apply(palette)
		classicButton.apply(palette)
		playerButton.apply(palette)
		scopeControl.apply(palette)
		searchBox.apply(palette)
		updateSearchIndicator()
		rail.apply(palette)
		browser.apply(palette)
		nowPlaying.apply(palette)
	}

	@objc private func libraryDidChange(_ notification: Notification) {
		browser.reload()
		updateLibraryStatus()
	}

	@objc private func libraryProgress(_ notification: Notification) {
		updateLibraryStatus()
	}

	private func updateLibraryStatus() {
		let library = ImmersiveLibrary.shared
		let folder = ImmersiveLibrary.rootURL?.lastPathComponent ?? ""
		let status: String
		if library.isRootUnavailable && !library.isScanning {
			status = NSLocalizedString("Music folder not found", comment: "Immersive library: the folder can't be read")
		} else if library.isScanning {
			let progress = library.scanProgress
			if progress.total > 0 {
				status = String(format: NSLocalizedString("Scanning… %@ of %@", comment: "Immersive scan progress"),
				                Self.number(progress.done), Self.number(progress.total))
			} else {
				status = NSLocalizedString("Looking for music…", comment: "Immersive scan starting")
			}
		} else {
			let snapshot = library.snapshot
			status = String(format: NSLocalizedString("%@ songs · %@ albums", comment: "Immersive library size"),
			                Self.number(snapshot.tracks.count), Self.number(snapshot.albums.count))
		}
		if library.skippedCount > 0 {
			rail.toolTip = String(format: NSLocalizedString("%ld files stop Pinion when their tags are read, and are listed by name. They are in %@.", comment: "Immersive skipped files"),
			                      library.skippedCount, ImmersiveLibrary.skippedURL?.path ?? "")
		} else {
			rail.toolTip = nil
		}
		rail.setStatus(status, folder: folder)
		rail.rescanButton.isEnabled = !library.isScanning
	}

	private static func number(_ value: Int) -> String {
		NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
	}

	// MARK: Actions

	@objc private func switchToClassic(_ sender: Any?) {
		ImmersiveModeController.shared.leave(animated: true)
	}

	/// With Option held, every file's tags are read again.
	@objc private func rescan(_ sender: Any?) {
		let full = NSApp.currentEvent?.modifierFlags.contains(.option) == true
		ImmersiveLibrary.shared.scan(full: full)
	}

	@objc private func searchChanged(_ sender: NSSearchField) {
		switch searchScope {
		case .page: browser.setFilter(sender.stringValue)
		case .library: browser.searchLibrary(sender.stringValue)
		}
	}

	/// What the search field searches: what the page shows (the default), or
	/// the whole library, on a results page of its own. The field says
	/// which, and is outlined in the accent color for the library.
	private func setSearchScope(_ scope: ImmersiveSearchScope) {
		guard scope != searchScope else { return }
		searchScope = scope
		let text = searchField.stringValue
		switch scope {
		case .page:
			browser.endLibrarySearch()
			browser.setFilter(text)
		case .library:
			browser.setFilter("")
			browser.searchLibrary(text)
		}
		updateSearchIndicator()
	}

	private func updateSearchIndicator() {
		searchBox.placeholder = searchScope == .library
			? NSLocalizedString("Search the whole library", comment: "Immersive search placeholder, library scope")
			: NSLocalizedString("Search this page", comment: "Immersive search placeholder")
		searchBox.isHighlighted = searchScope == .library
	}

	@objc private func showThemeMenu(_ sender: NSButton) {
		let theme = ImmersiveThemeManager.shared
		let menu = NSMenu()

		let modeHeading = NSMenuItem(title: NSLocalizedString("Theme", comment: "Immersive theme menu heading"), action: nil, keyEquivalent: "")
		modeHeading.isEnabled = false
		menu.addItem(modeHeading)
		for mode in ImmersiveAppearanceMode.allCases {
			let item = NSMenuItem(title: mode.title, action: #selector(chooseAppearance(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = mode.rawValue
			item.state = theme.appearanceMode == mode ? .on : .off
			let symbol: String
			switch mode {
			case .system: symbol = "circle.lefthalf.filled"
			case .day: symbol = "sun.max"
			case .night: symbol = "moon"
			}
			item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
			menu.addItem(item)
		}

		menu.addItem(.separator())
		let colorHeading = NSMenuItem(title: NSLocalizedString("Colors", comment: "Immersive color menu heading"), action: nil, keyEquivalent: "")
		colorHeading.isEnabled = false
		menu.addItem(colorHeading)
		for scheme in ImmersiveColorScheme.allCases {
			let item = NSMenuItem(title: scheme.title, action: #selector(chooseScheme(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = scheme.rawValue
			item.state = theme.colorScheme == scheme ? .on : .off
			if scheme == .dynamic {
				item.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
			} else {
				let configuration = NSImage.SymbolConfiguration(paletteColors: [scheme.swatch])
				item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
			}
			menu.addItem(item)
			if scheme == .dynamic {
				menu.addItem(.separator())
			}
		}

		menu.addItem(.separator())
		let backdropItem = NSMenuItem(title: NSLocalizedString("Artwork Backdrop", comment: "Immersive menu: blurred cover behind everything"),
		                              action: #selector(toggleBackdrop(_:)), keyEquivalent: "")
		backdropItem.target = self
		backdropItem.state = theme.showsArtworkBackdrop ? .on : .off
		menu.addItem(backdropItem)

		menu.addItem(.separator())
		let visualizerHeading = NSMenuItem(title: NSLocalizedString("Visualizer", comment: "Immersive theme menu heading"), action: nil, keyEquivalent: "")
		visualizerHeading.isEnabled = false
		menu.addItem(visualizerHeading)
		let visualizerOff = NSMenuItem(title: NSLocalizedString("Off", comment: "Immersive visualizer: hidden"),
		                               action: #selector(chooseVisualizer(_:)), keyEquivalent: "")
		visualizerOff.target = self
		visualizerOff.representedObject = ""
		visualizerOff.state = ImmersiveVisualizerSettings.isEnabled ? .off : .on
		visualizerOff.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)
		menu.addItem(visualizerOff)
		for preset in ImmersiveVisualizerPreset.allCases {
			let item = NSMenuItem(title: preset.title, action: #selector(chooseVisualizer(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = preset.rawValue
			item.state = ImmersiveVisualizerSettings.isEnabled && ImmersiveVisualizerSettings.preset == preset ? .on : .off
			item.image = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)
			menu.addItem(item)
		}

		menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
	}

	@objc private func chooseAppearance(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let mode = ImmersiveAppearanceMode(rawValue: raw) else { return }
		ImmersiveThemeManager.shared.appearanceMode = mode
	}

	@objc private func chooseScheme(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let scheme = ImmersiveColorScheme(rawValue: raw) else { return }
		ImmersiveThemeManager.shared.colorScheme = scheme
	}

	@objc private func toggleBackdrop(_ sender: NSMenuItem) {
		ImmersiveThemeManager.shared.showsArtworkBackdrop.toggle()
	}

	/// An empty name turns the visualizer off.
	@objc private func chooseVisualizer(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String else { return }
		if let preset = ImmersiveVisualizerPreset(rawValue: raw) {
			nowPlaying.choosePreset(preset)
			nowPlaying.setVisualizerEnabled(true)
		} else {
			nowPlaying.setVisualizerEnabled(false)
		}
	}

	// MARK: Search field

	/// Return in the search field hands the keyboard to the list, so that
	/// Space plays and pauses again and the arrows move through the songs.
	func controlTextDidEndEditing(_ obj: Notification) {
		// 16 is NSTextMovement.return: not for Tab, nor when ⌘F puts the
		// cursor back in the field.
		guard (obj.userInfo?["NSTextMovement"] as? Int) == 16 else { return }
		// After the field has finished ending its editing, or it takes the
		// keyboard back.
		perform(#selector(focusList), with: nil, afterDelay: 0)
	}

	@objc private func focusList() {
		browser.focusList()
	}
}

// MARK: - Player view

extension ImmersiveWindowController {
	@objc func togglePlayerView(_ sender: Any?) {
		setPlayerView(!isPlayerView, animated: true)
	}

	func viewAnimatorFinish() {
		viewAnimator?.finish()
	}

	/// The arrangement the island keeps while the window changes size: the
	/// one that fits the smaller of its sizes before and after, so it
	/// doesn't change on the way. The island glides to it first.
	private func holdIslandStyle(from startFrame: NSRect, to endFrame: NSRect, animated: Bool, then: @escaping () -> Void) {
		let start = nowPlaying.frame.size
		let endWidth = endFrame.width - 2 * Self.islandMargin
		let endHeight = start.height + (endFrame.height - startFrame.height)
		let smaller = CGSize(width: min(start.width, endWidth), height: min(start.height, endHeight))
		nowPlaying.forcedStyle = nowPlaying.style(for: smaller)
		nowPlaying.relayout(animated: animated, completion: then)
	}

	private func updatePlayerButton() {
		if isPlayerView {
			playerButton.update(title: NSLocalizedString("Library", comment: "Button showing the library beside the player"), symbol: "square.grid.2x2")
			playerButton.toolTip = NSLocalizedString("Show the library again (⌃⌘P)", comment: "Library button tooltip")
		} else {
			playerButton.update(title: NSLocalizedString("Player", comment: "Button showing the player alone"), symbol: "music.note")
			playerButton.toolTip = NSLocalizedString("Show the player alone, in a smaller window (⌃⌘P)", comment: "Player button tooltip")
		}
	}

	/// The views that fold away in the player view.
	private var libraryViews: [NSView] {
		[rail, browser, scopeControl, searchBox]
	}

	/// The player view as it was left, at launch: no animation.
	func showPlayerViewAtOnce() {
		browserTrailingConstraint?.isActive = false
		browserWidthConstraint?.isActive = true
		islandWidthConstraint?.isActive = false
		islandLeadingConstraint?.constant = Self.islandMargin
		islandLeadingConstraint?.isActive = true
		for view in libraryViews {
			view.alphaValue = 0
			view.isHidden = true
		}
		updatePlayerButton()
		nowPlaying.setAllowsStage(true, animated: false)
	}

	/// The player alone, or the library beside it again. Out of full
	/// screen the window closes in on the player, or opens out from it,
	/// with its right and top edges where they are.
	func setPlayerView(_ on: Bool, animated: Bool) {
		guard on != isPlayerView, !isSwitchingView, let window else { return }
		let animated = animated && window.isVisible
		isPlayerView = on
		UserDefaults.standard.set(on, forKey: Self.playerViewKey)
		updatePlayerButton()
		isSwitchingView = true
		if on {
			// The list and the search field give up the keyboard.
			window.makeFirstResponder(nil)
			foldLibrary(animated: animated)
		} else {
			// The stage becomes the card again first, then the library opens.
			nowPlaying.setAllowsStage(false, animated: animated) { [weak self] in
				self?.unfoldLibrary(animated: animated)
			}
		}
	}

	private func foldLibrary(animated: Bool) {
		guard let window else { return }
		let fullScreen = window.styleMask.contains(.fullScreen)
		let startFrame = window.frame
		if !fullScreen {
			Self.store(startFrame.size, forKey: Self.librarySizeKey)
		}
		let endFrame = fullScreen ? startFrame : frame(from: startFrame, size: Self.storedSize(forKey: Self.playerSizeKey)
			?? NSSize(width: Self.islandWidth + 2 * Self.islandMargin, height: startFrame.height), minimum: Self.playerMinimumSize)
		holdIslandStyle(from: startFrame, to: endFrame, animated: animated) { [weak self] in
			self?.foldLibrary(from: startFrame, to: endFrame, fullScreen: fullScreen, animated: animated)
		}
	}

	private func foldLibrary(from startFrame: NSRect, to endFrame: NSRect, fullScreen: Bool, animated: Bool) {
		guard let window else { return }
		// Full screen may have begun meanwhile: then the frame is AppKit's.
		let fullScreen = fullScreen || window.styleMask.contains(.fullScreen)
		let startFrame = fullScreen ? window.frame : startFrame
		let endFrame = fullScreen ? window.frame : endFrame
		foreground.layoutSubtreeIfNeeded()
		// The library stays the width it is, out of the way, so it is not
		// laid out again at every step.
		browserWidthConstraint?.constant = browser.frame.width
		browserTrailingConstraint?.isActive = false
		browserWidthConstraint?.isActive = true
		let startLeading = nowPlaying.frame.minX
		islandWidthConstraint?.isActive = false
		islandLeadingConstraint?.constant = startLeading
		islandLeadingConstraint?.isActive = true
		window.minSize = Self.playerMinimumSize

		let views = libraryViews
		// The island's left edge on screen, from where it is to where it ends.
		let islandFrom = startFrame.minX + startLeading
		let islandTo = endFrame.minX + Self.islandMargin
		animate(animated, step: { [weak self] progress in
			guard let self else { return }
			for view in views {
				view.alphaValue = max(0, 1 - progress * 1.8)
			}
			self.step(window, from: startFrame, to: endFrame, progress, fullScreen: fullScreen, islandFrom: islandFrom, islandTo: islandTo)
		}, completion: { [weak self] in
			guard let self else { return }
			for view in views {
				view.alphaValue = 0
				view.isHidden = true
			}
			self.nowPlaying.forcedStyle = nil
			self.isSwitchingView = false
			// A big window: the stage takes over.
			self.nowPlaying.setAllowsStage(true, animated: animated)
		})
	}

	private func unfoldLibrary(animated: Bool) {
		guard let window else { return }
		let fullScreen = window.styleMask.contains(.fullScreen)
		let startFrame = window.frame
		if !fullScreen {
			Self.store(startFrame.size, forKey: Self.playerSizeKey)
		}
		let endFrame = fullScreen ? startFrame : frame(from: startFrame, size: Self.storedSize(forKey: Self.librarySizeKey)
			?? NSSize(width: 1280, height: startFrame.height), minimum: Self.libraryMinimumSize)
		holdIslandStyle(from: startFrame, to: endFrame, animated: animated) { [weak self] in
			self?.unfoldLibrary(from: startFrame, to: endFrame, fullScreen: fullScreen, animated: animated)
		}
	}

	private func unfoldLibrary(from startFrame: NSRect, to endFrame: NSRect, fullScreen: Bool, animated: Bool) {
		guard let window else { return }
		// Full screen may have begun meanwhile: then the frame is AppKit's.
		let fullScreen = fullScreen || window.styleMask.contains(.fullScreen)
		let startFrame = fullScreen ? window.frame : startFrame
		let endFrame = fullScreen ? window.frame : endFrame
		foreground.layoutSubtreeIfNeeded()
		// The library at its final width from the start: it is laid out once.
		let endWidth = endFrame.width
		browserWidthConstraint?.constant = max(0, endWidth - Self.railWidth - Self.browserGap - Self.islandWidth - Self.islandMargin)
		let views = libraryViews
		for view in views {
			view.alphaValue = 0
			view.isHidden = false
		}
		let startLeading = islandLeadingConstraint?.constant ?? Self.islandMargin
		let endLeading = endWidth - Self.islandMargin - Self.islandWidth
		let islandFrom = startFrame.minX + startLeading
		let islandTo = endFrame.minX + endLeading

		animate(animated, step: { [weak self] progress in
			guard let self else { return }
			for view in views {
				view.alphaValue = max(0, min(1, (progress - 0.35) / 0.65))
			}
			self.step(window, from: startFrame, to: endFrame, progress, fullScreen: fullScreen, islandFrom: islandFrom, islandTo: islandTo)
		}, completion: { [weak self] in
			guard let self else { return }
			self.islandLeadingConstraint?.isActive = false
			self.islandWidthConstraint?.isActive = true
			self.browserWidthConstraint?.isActive = false
			self.browserTrailingConstraint?.isActive = true
			window.minSize = Self.libraryMinimumSize
			for view in views {
				view.alphaValue = 1
			}
			self.nowPlaying.forcedStyle = nil
			self.isSwitchingView = false
			// ⌘F asked for the search field while it was folded away.
			if let focus = self.focusAfterUnfold {
				self.focusAfterUnfold = nil
				window.makeFirstResponder(focus)
			}
		})
	}

	/// One step: the window's frame, and the island's place in it worked
	/// out from where the island is to be on screen, so it doesn't shift
	/// by a point as the two are rounded.
	private func step(_ window: NSWindow, from start: NSRect, to end: NSRect, _ progress: CGFloat, fullScreen: Bool,
	                  islandFrom: CGFloat, islandTo: CGFloat) {
		let frame = Self.steppedFrame(from: start, to: end, progress)
		islandLeadingConstraint?.constant = Self.mix(islandFrom, islandTo, progress).rounded() - frame.minX
		if fullScreen || start == end {
			foreground.layoutSubtreeIfNeeded()
			return
		}
		window.setFrame(frame, display: true)
	}

	/// Each edge rounded by itself: the edges that don't move stay put.
	static func steppedFrame(from start: NSRect, to end: NSRect, _ progress: CGFloat) -> NSRect {
		let minX = mix(start.minX, end.minX, progress).rounded()
		let maxX = mix(start.maxX, end.maxX, progress).rounded()
		let minY = mix(start.minY, end.minY, progress).rounded()
		let maxY = mix(start.maxY, end.maxY, progress).rounded()
		return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
	}

	private func animate(_ animated: Bool, step: @escaping (CGFloat) -> Void, completion: @escaping () -> Void) {
		viewAnimator?.finish()
		guard animated else {
			step(1)
			completion()
			return
		}
		viewAnimator = ImmersiveStepAnimation(duration: 0.5, step: step) { [weak self] in
			self?.viewAnimator = nil
			completion()
		}
	}

	/// `size` with the window's right and top edges kept, inside the screen.
	private func frame(from frame: NSRect, size: NSSize, minimum: NSSize) -> NSRect {
		var size = NSSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
		guard let screen = (window?.screen ?? NSScreen.main)?.visibleFrame else {
			return NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height)
		}
		size.width = min(size.width, screen.width)
		size.height = min(size.height, screen.height)
		var result = NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height)
		if result.minX < screen.minX { result.origin.x = screen.minX }
		if result.maxX > screen.maxX { result.origin.x = screen.maxX - result.width }
		if result.minY < screen.minY { result.origin.y = screen.minY }
		if result.maxY > screen.maxY { result.origin.y = screen.maxY - result.height }
		return result
	}

	private static func mix(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat {
		from + (to - from) * progress
	}

	private static func store(_ size: NSSize, forKey key: String) {
		UserDefaults.standard.set(NSStringFromSize(size), forKey: key)
	}

	private static func storedSize(forKey key: String) -> NSSize? {
		guard let text = UserDefaults.standard.string(forKey: key) else { return nil }
		let size = NSSizeFromString(text)
		return size.width > 0 && size.height > 0 ? size : nil
	}
}

/// Runs `step` with an eased progress from 0 to 1, about every frame, then
/// `completion`. The window's own frame animation can't be kept in step
/// with the player inside it; this moves both on the same tick.
@MainActor
final class ImmersiveStepAnimation: NSObject {
	private let duration: Double
	private let start = CACurrentMediaTime()
	private let step: (CGFloat) -> Void
	private var completion: (() -> Void)?
	private var timer: Timer?

	init(duration: Double, step: @escaping (CGFloat) -> Void, completion: @escaping () -> Void) {
		self.duration = duration
		self.step = step
		self.completion = completion
		super.init()
		let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}

	@objc private func tick(_ timer: Timer?) {
		let progress = min(1, (CACurrentMediaTime() - start) / duration)
		step(ImmersiveEasing.standard(CGFloat(progress)))
		if progress >= 1 {
			end()
		}
	}

	/// Jumps to the end, as when another change begins before this one
	/// has finished.
	func finish() {
		guard timer != nil else { return }
		step(1)
		end()
	}

	private func end() {
		timer?.invalidate()
		timer = nil
		let completion = completion
		self.completion = nil
		completion?()
	}
}

/// The curve of the player view's fold: quick to start, settling gently.
enum ImmersiveEasing {
	/// cubic-bezier(0.4, 0, 0.2, 1).
	static func standard(_ t: CGFloat) -> CGFloat {
		bezier(t, 0.4, 0, 0.2, 1)
	}

	/// The y of a CSS-style cubic Bézier timing curve at x = `t`.
	static func bezier(_ t: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGFloat {
		let t = min(max(t, 0), 1)
		func curve(_ s: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
			let u = 1 - s
			return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
		}
		// Find s with x(s) = t by bisection: x is increasing for these curves.
		var low: CGFloat = 0
		var high: CGFloat = 1
		var s = t
		for _ in 0..<30 {
			let x = curve(s, x1, x2)
			if abs(x - t) < 0.0001 { break }
			if x < t { low = s } else { high = s }
			s = (low + high) / 2
		}
		return curve(s, y1, y2)
	}
}
