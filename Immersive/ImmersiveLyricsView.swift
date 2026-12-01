//
//  ImmersiveLyricsView.swift
//  Cog
//
//  The playing song's lyrics in the immersive player, in the manner of
//  Apple Music and YouTube Music on a TV: large, bold lines, the one being
//  sung bright and the rest dim, gliding up one after another as the song
//  goes on. Click a line to go there; scroll to look ahead, and the lyrics
//  catch up again a few seconds later.
//
//  The lyrics are Cog's own, found as the Lyrics window finds them: the
//  song's tags, a .lrc file beside it, then LRCLIB when that is turned on.
//

import AppKit
import CogPlaylist

// MARK: - Finding the lyrics

enum ImmersiveLyricsContent: Equatable {
	case synced(SyncedLyrics)
	case plain(String)
	/// Nothing to show, and why; `offersLookup` when LRCLIB is off.
	case message(String, offersLookup: Bool)
}

/// What the lyrics depend on: a change of any of these asks again.
struct ImmersiveLyricsQuestion: Equatable, Sendable {
	var entry: ObjectIdentifier
	var own: String?
	var file: URL?
	var title: String?
	var artist: String?
	var album: String?
	var duration: Double
	var lookupEnabled: Bool

	@MainActor
	init(entry: PlaylistEntry) {
		self.entry = ObjectIdentifier(entry)
		own = entry.unsyncedlyrics
		file = Self.lrcFile(of: entry)
		title = entry.rawTitle
		artist = entry.artist
		album = entry.album
		// NaN until the song's properties are known, and NaN never equals
		// itself: the question would be asked again on every refresh.
		let length = entry.length.doubleValue
		duration = length.isFinite ? length : 0
		lookupEnabled = LyricsLookup.shared.isEnabled
	}

	/// Where a .lrc file would be: beside the song, under its name. A track
	/// of a cue sheet or archive has none of its own.
	static func lrcFile(of entry: PlaylistEntry) -> URL? {
		guard let url = entry.url, url.isFileURL, url.fragment == nil else { return nil }
		return url.deletingPathExtension().appendingPathExtension("lrc")
	}
}

@MainActor
enum ImmersiveLyricsSource {
	/// Calls `completion` with the lyrics, once or (while LRCLIB is asked)
	/// twice, on the main actor.
	static func load(_ question: ImmersiveLyricsQuestion, completion: @escaping (ImmersiveLyricsContent) -> Void) {
		let own = question.own ?? ""
		if let synced = SyncedLyrics(own) {
			completion(.synced(synced))
			return
		}
		guard let file = question.file else {
			afterFile(question, own: own, completion: completion)
			return
		}
		let box = ImmersiveUncheckedBox(completion)
		Task.detached(priority: .userInitiated) {
			let text = read(file)
			await MainActor.run {
				if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					box.value(content(of: text))
				} else {
					afterFile(question, own: own, completion: box.value)
				}
			}
		}
	}

	private static func afterFile(_ question: ImmersiveLyricsQuestion, own: String,
	                              completion: @escaping (ImmersiveLyricsContent) -> Void) {
		if !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
			completion(content(of: own))
			return
		}
		let lookup = LyricsLookup.shared
		let shown = lookup.displayText(title: question.title, artist: question.artist, album: question.album,
		                               duration: question.duration) { answer in
			completion(content(of: answer))
		}
		guard let shown else {
			completion(.message(NSLocalizedString("No lyrics for this song.", comment: "Immersive lyrics: none found"),
			                    offersLookup: !lookup.isEnabled))
			return
		}
		completion(content(of: shown))
	}

	/// LRCLIB's notes ("Asking LRCLIB…", "no lyrics", …) are shown as notes,
	/// not as lyrics.
	private static let notes: Set<String> = [
		NSLocalizedString("Asking LRCLIB…", comment: "Lyrics window placeholder while LRCLIB is queried"),
		NSLocalizedString("LRCLIB lists this track as instrumental.", comment: "Lyrics window: LRCLIB says the track has no words"),
		NSLocalizedString("LRCLIB has no lyrics for this track.", comment: "Lyrics window: LRCLIB has no record for the track"),
		NSLocalizedString("Could not reach LRCLIB.", comment: "Lyrics window: LRCLIB is unreachable or busy"),
		NSLocalizedString("LRCLIB could not answer for this track.", comment: "Lyrics window: LRCLIB returned an error")
	]

	static func content(of text: String) -> ImmersiveLyricsContent {
		if notes.contains(text) {
			return .message(text, offersLookup: false)
		}
		if let synced = SyncedLyrics(text) {
			return .synced(synced)
		}
		let plain = SyncedLyrics.plainText(from: text).trimmingCharacters(in: .whitespacesAndNewlines)
		if plain.isEmpty {
			return .message(NSLocalizedString("No lyrics for this song.", comment: "Immersive lyrics: none found"), offersLookup: false)
		}
		return .plain(plain)
	}

	private nonisolated static func read(_ file: URL) -> String? {
		// Inside the folder's access: in a sandbox, the file can't be seen
		// before it.
		let broker = SandboxBroker.shared()
		let access = broker.beginFolderAccess(file)
		defer { broker.endFolderAccess(access) }
		guard FileManager.default.fileExists(atPath: file.path) else { return nil }
		if let text = try? String(contentsOf: file, encoding: .utf8) {
			return text
		}
		return try? String(contentsOf: file, encoding: .isoLatin1)
	}
}

// MARK: - View

/// The lyrics, drawn as text layers in a layer of their own (AppKit leaves
/// those alone), in y-up coordinates.
final class ImmersiveLyricsView: NSView {
	/// Where playback is, in seconds; nil while nothing plays.
	var position: (() -> Double?)?
	var onSeek: ((Double) -> Void)?

	/// Bigger in the stage than in the card.
	var fontSize: CGFloat = 22 {
		didSet {
			guard fontSize != oldValue else { return }
			rebuildLines()
		}
	}
	var horizontalInset: CGFloat = 22 {
		didSet {
			guard horizontalInset != oldValue else { return }
			laidOutSize = .zero
			laidOutWidth = 0
			needsLayout = true
		}
	}

	private struct Line {
		let layer: CATextLayer
		let time: Double?
		let text: String
		var top: CGFloat = 0
		var height: CGFloat = 0
	}

	private var content: ImmersiveLyricsContent = .message("", offersLookup: false)
	private var question: ImmersiveLyricsQuestion?
	private var generation = 0
	private var lines: [Line] = []
	private var current: Int?
	/// The content's y (from its top) shown at the top of the view.
	private var offset: CGFloat = 0
	private var laidOutWidth: CGFloat = 0
	private var laidOutSize: CGSize = .zero
	private var heldUntil: Double = 0
	private var timer: Timer?
	/// Playing and on screen: the timer runs, for synced lyrics.
	private var isActive = false

	private let clipLayer = CALayer()
	private let contentLayer = CALayer()
	private let fadeMask = CAGradientLayer()
	private let messageField = NSTextField(wrappingLabelWithString: "")
	private let lookupButton = NSButton()
	private var palette = ImmersiveThemeManager.shared.palette

	/// Lines ahead start a little early: the eye needs a moment.
	private static let lead = 0.15
	private static let holdAfterScrolling = 4.0
	private static let tickInterval = 0.1

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.masksToBounds = true
		clipLayer.masksToBounds = true
		clipLayer.mask = fadeMask
		clipLayer.addSublayer(contentLayer)
		layer?.addSublayer(clipLayer)
		fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
		fadeMask.locations = [0, 0.1, 0.9, 1]

		messageField.alignment = .center
		messageField.font = ImmersiveFont.rounded(15, .semibold)
		messageField.isSelectable = false
		addSubview(messageField)

		lookupButton.isBordered = false
		lookupButton.wantsLayer = true
		lookupButton.layer?.cornerRadius = 14
		lookupButton.target = self
		lookupButton.action = #selector(turnOnLookup(_:))
		lookupButton.toolTip = NSLocalizedString("Turns on Cog's “Look up missing lyrics on LRCLIB” setting: the song's title, artist, album and length are sent to lrclib.net.",
		                                         comment: "Immersive lyrics lookup button tooltip")
		addSubview(lookupButton)
		messageField.isHidden = true
		lookupButton.isHidden = true
		apply(palette)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	// MARK: Content

	/// Whether the lyrics shown are `entry`'s: a click seeks only then.
	func isShowingLyrics(of entry: PlaylistEntry) -> Bool {
		question?.entry == ObjectIdentifier(entry)
	}

	/// Shows `entry`'s lyrics, asking for them if anything they depend on
	/// has changed.
	@MainActor
	func show(entry: PlaylistEntry?) {
		guard let entry else {
			question = nil
			generation += 1
			show(.message(NSLocalizedString("Nothing playing", comment: "Immersive empty player"), offersLookup: false))
			return
		}
		guard entry.metadataLoaded else {
			// Asked once the tags are read: the title and length are needed.
			if question?.entry != ObjectIdentifier(entry) {
				question = nil
				generation += 1
				show(.message("", offersLookup: false))
			}
			return
		}
		let asked = ImmersiveLyricsQuestion(entry: entry)
		guard asked != question else { return }
		let sameSong = question?.entry == asked.entry
		question = asked
		generation += 1
		let generation = generation
		if !sameSong {
			show(.message("", offersLookup: false))
		}
		ImmersiveLyricsSource.load(asked) { [weak self] content in
			guard let self, self.generation == generation else { return }
			self.show(content)
		}
	}

	private func show(_ content: ImmersiveLyricsContent) {
		guard content != self.content else { return }
		self.content = content
		current = nil
		heldUntil = 0
		// Arriving mid-song, they open at the line being sung rather than
		// gliding there from the start.
		if case let .synced(synced) = content, isActive, let seconds = position?() {
			current = synced.lineIndex(at: seconds + Self.lead)
		}
		switch content {
		case let .message(text, offersLookup):
			messageField.stringValue = text
			messageField.isHidden = text.isEmpty
			lookupButton.isHidden = !offersLookup
		case .synced, .plain:
			messageField.isHidden = true
			lookupButton.isHidden = true
		}
		rebuildLines()
		updateTimer()
		window?.invalidateCursorRects(for: self)
	}

	private func rebuildLines() {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		for line in lines {
			line.layer.removeFromSuperlayer()
		}
		lines = []
		switch content {
		case let .synced(synced):
			lines = synced.lines.map { makeLine(text: $0.text.isEmpty ? "♪" : $0.text, time: $0.time) }
		case let .plain(text):
			// Any line ending: tags often carry Windows ones.
			lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { makeLine(text: String($0), time: nil) }
		case .message:
			break
		}
		for line in lines {
			contentLayer.addSublayer(line.layer)
		}
		CATransaction.commit()
		// New lines are measured, whatever the width was before.
		laidOutSize = .zero
		laidOutWidth = 0
		needsLayout = true
	}

	private func makeLine(text: String, time: Double?) -> Line {
		let layer = CATextLayer()
		layer.isWrapped = true
		layer.alignmentMode = .left
		layer.truncationMode = .none
		layer.contentsScale = window?.backingScaleFactor ?? 2
		layer.anchorPoint = .zero
		// Instant changes, unless animated on purpose.
		layer.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "contents": NSNull()]
		layer.string = attributed(text)
		return Line(layer: layer, time: time, text: text)
	}

	private func attributed(_ text: String) -> NSAttributedString {
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineHeightMultiple = 1.04
		return NSAttributedString(string: text.isEmpty ? " " : text, attributes: [
			.font: ImmersiveFont.rounded(fontSize, .bold),
			.foregroundColor: palette.text,
			.paragraphStyle: paragraph
		])
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		messageField.textColor = palette.secondaryText
		lookupButton.attributedTitle = NSAttributedString(
			string: NSLocalizedString("Find Lyrics on LRCLIB", comment: "Immersive lyrics: turn on the lookup"),
			attributes: [.font: ImmersiveFont.rounded(12.5, .semibold), .foregroundColor: palette.onAccent])
		lookupButton.layer?.backgroundColor = palette.accent.cgColor
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		for line in lines {
			line.layer.string = attributed(line.text)
		}
		CATransaction.commit()
	}

	override func viewDidChangeBackingProperties() {
		super.viewDidChangeBackingProperties()
		let scale = window?.backingScaleFactor ?? 2
		for line in lines where line.layer.contentsScale != scale {
			line.layer.contentsScale = scale
			line.layer.setNeedsDisplay()
		}
	}

	// MARK: Layout

	override func layout() {
		super.layout()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		clipLayer.frame = bounds
		fadeMask.frame = clipLayer.bounds
		contentLayer.frame = clipLayer.bounds
		CATransaction.commit()

		let messageWidth = max(40, bounds.width - 48)
		let messageHeight = messageField.isHidden ? 0 : ceil(messageField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: messageWidth, height: 400)).height ?? 20)
		let buttonSize = lookupButton.isHidden ? .zero : NSSize(width: ceil(lookupButton.attributedTitle.size().width) + 28, height: 28)
		let total = messageHeight + (lookupButton.isHidden ? 0 : 14 + buttonSize.height)
		let top = (bounds.height + total) / 2
		messageField.frame = NSRect(x: (bounds.width - messageWidth) / 2, y: top - messageHeight, width: messageWidth, height: messageHeight)
		lookupButton.frame = NSRect(x: ((bounds.width - buttonSize.width) / 2).rounded(), y: (top - total).rounded(),
		                            width: buttonSize.width, height: buttonSize.height)

		// Only when the size has changed: a layout pass for any other reason
		// would cut the lines' glide short.
		guard bounds.size != laidOutSize else { return }
		laidOutSize = bounds.size
		let width = max(40, bounds.width - 2 * horizontalInset)
		if width != laidOutWidth {
			laidOutWidth = width
			measureLines(width: width)
		}
		offset = CACurrentMediaTime() < heldUntil ? clamped(offset) : clamped(restingOffset)
		place(animated: false)
	}

	private func measureLines(width: CGFloat) {
		var top: CGFloat = 0
		let spacing = fontSize * 0.62
		for index in lines.indices {
			let string = lines[index].layer.string as? NSAttributedString ?? NSAttributedString(string: "")
			// CATextLayer breaks lines a little differently: it gets a little
			// more room than was measured.
			let measured = string.boundingRect(with: NSSize(width: width - 6, height: .greatestFiniteMagnitude),
			                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height
			// CoreText draws a little lower than TextKit measures: room for the
			// last line's descenders.
			let height = lines[index].text.isEmpty ? fontSize * 0.5 : ceil(measured + fontSize * 0.25)
			lines[index].top = top
			lines[index].height = height
			top += height + spacing
		}
	}

	private var contentHeight: CGFloat {
		guard let last = lines.last else { return 0 }
		return last.top + last.height
	}

	/// Where the line being sung sits: a little above the middle.
	private var anchor: CGFloat {
		bounds.height * 0.32
	}

	private var isSynced: Bool {
		if case .synced = content { return true }
		return false
	}

	/// The offset that shows the current line at the anchor, or the start.
	private var restingOffset: CGFloat {
		guard !lines.isEmpty else { return 0 }
		if isSynced {
			return lines[current ?? 0].top - anchor
		}
		return -24
	}

	private var offsetRange: ClosedRange<CGFloat> {
		guard !lines.isEmpty else { return 0...0 }
		let low = isSynced ? lines[0].top - anchor : -24
		let high = max(low, contentHeight - bounds.height * (isSynced ? 0.5 : 0.85))
		return low...high
	}

	/// Puts each line where the offset says, gliding there one after
	/// another when `animated`, the way Apple Music's lyrics move.
	private func place(animated: Bool) {
		let x = horizontalInset
		let width = laidOutWidth
		let now = CACurrentMediaTime()
		let focus = current ?? 0
		// At rest on whole pixels: text between pixels is drawn soft.
		let scale = window?.backingScaleFactor ?? 2
		func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
		// Only the lines in or near the view keep their text drawn: each
		// line's drawing is the width of the view, and songs have dozens.
		let shown = !isHiddenOrHasHiddenAncestor
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		for (index, line) in lines.enumerated() {
			let layer = line.layer
			let topInView = line.top - offset
			let target = CGPoint(x: pixel(x), y: pixel(bounds.height - topInView - line.height))
			let size = CGSize(width: width, height: line.height)
			let wasAt = (layer.presentation() ?? layer).position
			let wasTop = bounds.height - wasAt.y - line.height
			// Lines leaving the view glide out too, rather than vanish.
			let onScreen = isVisible(top: topInView, height: line.height) || isVisible(top: wasTop, height: line.height)
			let gliding = layer.animation(forKey: "glide") != nil
			if layer.bounds.size != size {
				layer.bounds = CGRect(origin: .zero, size: size)
			}
			let keepsDrawing = shown && onScreen
			if !keepsDrawing {
				Self.letGoOfDrawing(layer)
			} else if layer.isHidden {
				layer.isHidden = false
				layer.setNeedsDisplay()
			}
			layer.position = target
			if animated, keepsDrawing, abs(wasAt.y - target.y) > 0.5 {
				let move = CABasicAnimation(keyPath: "position")
				move.fromValue = NSValue(point: wasAt)
				move.toValue = NSValue(point: target)
				move.duration = 0.62
				// The lines after the one being sung follow a moment later; a
				// line already on its way carries straight on.
				let distance = max(0, index - focus + 1)
				move.beginTime = now + (gliding ? 0 : min(Double(distance), 6) * 0.035)
				move.fillMode = .backwards
				move.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.26, 1)
				layer.add(move, forKey: "glide")
			} else {
				layer.removeAnimation(forKey: "glide")
			}
			let opacity = self.opacity(of: index)
			if layer.opacity != opacity {
				if animated {
					let fade = CABasicAnimation(keyPath: "opacity")
					fade.fromValue = (layer.presentation() ?? layer).opacity
					fade.toValue = opacity
					fade.duration = 0.4
					layer.add(fade, forKey: "fade")
				}
				layer.opacity = opacity
			}
		}
		CATransaction.commit()
	}

	/// A line far from the view: hidden, its drawing let go of until it
	/// comes near again.
	private static func letGoOfDrawing(_ layer: CALayer) {
		guard !layer.isHidden else { return }
		layer.removeAnimation(forKey: "glide")
		layer.isHidden = true
		layer.contents = nil
	}

	/// Hidden (another panel shown), no line keeps its drawing.
	override func viewDidHide() {
		super.viewDidHide()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		lines.forEach { Self.letGoOfDrawing($0.layer) }
		CATransaction.commit()
	}

	override func viewDidUnhide() {
		super.viewDidUnhide()
		place(animated: false)
	}

	private func isVisible(top: CGFloat, height: CGFloat) -> Bool {
		top + height > -bounds.height * 0.5 && top < bounds.height * 1.5
	}

	private func opacity(of index: Int) -> Float {
		guard isSynced else { return 0.9 }
		guard let current else { return index == 0 ? 0.55 : 0.32 }
		if index == current { return 1 }
		return index < current ? 0.26 : 0.36
	}

	// MARK: Following playback

	/// Set by the player: playing, and the lyrics on screen.
	func setActive(_ active: Bool) {
		guard active != isActive else { return }
		isActive = active
		updateTimer()
		if active {
			follow(animated: false)
		}
	}

	private func updateTimer() {
		let wanted = isActive && isSynced && window != nil
		if wanted, timer == nil {
			// The timer holds the view until it is stopped: when playback
			// pauses, the lyrics are hidden, or the view leaves the window.
			let timer = Timer(timeInterval: Self.tickInterval, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
			// A hundredth of a second of leeway, well inside the lines' lead.
			timer.tolerance = 0.01
			RunLoop.main.add(timer, forMode: .common)
			self.timer = timer
		} else if !wanted, let timer {
			timer.invalidate()
			self.timer = nil
		}
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		updateTimer()
		viewDidChangeBackingProperties()
	}

	@objc private func tick(_ timer: Timer?) {
		follow(animated: true)
	}

	/// Moves to the line being sung, unless the lyrics were scrolled by hand
	/// a moment ago.
	func follow(animated: Bool) {
		// Not before the lines have been laid out: they would glide in from
		// the corner.
		guard case let .synced(synced) = content, laidOutSize != .zero, let seconds = position?() else { return }
		let index = synced.lineIndex(at: seconds + Self.lead)
		let held = CACurrentMediaTime() < heldUntil
		if index != current {
			current = index
			if !held {
				heldUntil = 0
				offset = clamped(restingOffset)
			}
			place(animated: animated)
		} else if !held, heldUntil > 0 {
			// Back to the line being sung after scrolling.
			heldUntil = 0
			offset = clamped(restingOffset)
			place(animated: animated)
		}
	}

	private func clamped(_ value: CGFloat) -> CGFloat {
		min(max(value, offsetRange.lowerBound), offsetRange.upperBound)
	}

	// MARK: Scrolling and clicking

	override func scrollWheel(with event: NSEvent) {
		guard !lines.isEmpty, event.scrollingDeltaY != 0 else {
			super.scrollWheel(with: event)
			return
		}
		let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
		offset = clamped(offset - delta)
		heldUntil = CACurrentMediaTime() + Self.holdAfterScrolling
		place(animated: false)
	}

	/// Taken here, so the click's mouse-up comes here too.
	override func mouseDown(with event: NSEvent) {}

	override func mouseUp(with event: NSEvent) {
		guard isSynced, event.clickCount == 1 else { return }
		let point = convert(event.locationInWindow, from: nil)
		// Where the lines are drawn, which differs from where they are going
		// while they glide.
		guard let line = lines.first(where: { ($0.layer.presentation() ?? $0.layer).frame.insetBy(dx: 0, dy: -fontSize * 0.3).contains(point) }),
		      let time = line.time else { return }
		heldUntil = 0
		onSeek?(time)
	}

	override func resetCursorRects() {
		super.resetCursorRects()
		if isSynced {
			addCursorRect(bounds, cursor: .pointingHand)
		}
	}

	@objc private func turnOnLookup(_ sender: Any?) {
		UserDefaults.standard.set(true, forKey: LyricsLookup.enabledKey)
		// Asked again: the question includes whether the lookup is on.
		NotificationCenter.default.post(name: Self.lookupDidTurnOnNotification, object: self)
	}

	static let lookupDidTurnOnNotification = Notification.Name("ImmersiveLyricsLookupDidTurnOn")

	override func isAccessibilityElement() -> Bool {
		true
	}

	override func accessibilityRole() -> NSAccessibility.Role? {
		.staticText
	}

	override func accessibilityValue() -> Any? {
		switch content {
		case let .synced(synced): return synced.lines.map(\.text).joined(separator: "\n")
		case let .plain(text): return text
		case let .message(text, _): return text
		}
	}
}
