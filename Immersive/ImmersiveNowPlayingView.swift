//
//  ImmersiveNowPlayingView.swift
//  Cog
//
//  The immersive mode's player: the playing track's cover, large, its title,
//  artist and album, a seek bar, the transport controls, the volume and what
//  plays next. The cover shrinks a little while paused, as on a phone.
//

import AppKit
import CogPlaylist

/// Talks to Cog's playback and playlist controllers for the immersive views.
@MainActor
final class ImmersivePlayback {
	let app: AppController

	/// Counts changes to the playlist's order (sorting, dragging, another
	/// playlist shown), which leave its count as it was.
	private(set) var arrangementChanges = 0
	private var arrangementObservation: NSKeyValueObservation?

	init(app: AppController) {
		self.app = app
		arrangementObservation = app.playlistController.observe(\.arrangedObjects) { [weak self] _, _ in
			// Counted on the main thread, wherever the change was made.
			DispatchQueue.main.async { [weak self] in
				MainActor.assumeIsolated {
					self?.arrangementChanges &+= 1
				}
			}
		}
	}

	var playbackController: PlaybackController { app.playbackController }
	var playlistController: PlaylistController { app.playlistController }

	var currentEntry: PlaylistEntry? { playlistController.currentEntry }
	var status: CogStatus { playbackController.playbackStatus }
	var isPlaying: Bool { status == .playing }
	var position: Double { playbackController.position() }
	var isSeekable: Bool { playbackController.seekable() }
	var length: Double { currentEntry?.length.doubleValue ?? 0 }
	var shuffle: ShuffleMode { playlistController.shuffle() }
	var repeatMode: RepeatMode { playlistController.`repeat`() }

	/// 0 to 100, on the volume slider's scale.
	var volume: Double {
		get { playbackController.volume() }
		set { playbackController.setVolume(newValue) }
	}

	/// Adds `urls` the way the file browser does (so the "When opening files"
	/// setting applies) and, if that starts playback, starts at `start`.
	func play(_ urls: [URL], sorted: Bool, startingAt start: URL?) {
		guard !urls.isEmpty else { return }
		// Songs already in the playlist, in this order, are played there,
		// when that is what adding them would do. Adding them again for
		// each song picked filled the playlist with copies of the album,
		// and Cog read the tags and covers of all its songs each time: a
		// large album took gigabytes for a moment and hundreds of megabytes
		// for good.
		if !sorted, playsWhereAlreadyListed(count: urls.count), let entry = existingEntry(for: urls, startingAt: start) {
			// Shuffle goes on from the song picked, as when the songs are
			// added: left as it was, the song could be anywhere in the order.
			if shuffle != .off {
				playlistController.playbackOrder.resetShuffle(in: entry.playlist, current: entry)
				// The new order changes nothing else Up Next looks at when
				// the song picked is the one playing.
				arrangementChanges &+= 1
			}
			playbackController.play(entry)
			return
		}
		var input: [String: Any] = ["entries": urls,
		                            "sort": sorted,
		                            "origin": URLOrigin.external.rawValue]
		if let start {
			input["startURL"] = start
		}
		app.playlistLoader.addURLs(inBackground: input)
	}

	/// Whether adding `count` songs that are already listed would only play
	/// them: Cog's "When opening files" setting adds and plays, or clears
	/// and plays a playlist that holds nothing else. With Shift (or
	/// Command-Control), Cog's other choice applies, and the songs are added.
	private func playsWhereAlreadyListed(count: Int) -> Bool {
		let flags = NSEvent.modifierFlags
		if flags.contains(.shift) || flags.contains([.command, .control]) { return false }
		// Matched against the songs shown, a search would join songs that
		// aren't next to each other.
		guard playlistController.filterPredicate == nil else { return false }
		switch UserDefaults.standard.string(forKey: "openingFilesBehavior") {
		case "enqueueAndPlay":
			return true
		case "clearAndPlay":
			return (playlistController.arrangedObjects as? [PlaylistEntry])?.count == count
		default:
			return false
		}
	}

	/// The playlist's songs as keys, kept while its order is unchanged:
	/// reading them all goes through Core Data, for every song picked.
	private var listedKeys: (changes: Int, keys: [String])?

	/// The entry for `start` (or the first of `urls`) in a run of the shown
	/// playlist that holds exactly `urls`, one after another.
	private func existingEntry(for urls: [URL], startingAt start: URL?) -> PlaylistEntry? {
		guard let shown = playlistController.arrangedObjects as? [PlaylistEntry], shown.count >= urls.count else { return nil }
		let wanted = urls.map(Self.key)
		let keys: [String]
		let kept = listedKeys.flatMap { $0.changes == arrangementChanges && $0.keys.count == shown.count ? $0.keys : nil }
		if let kept {
			keys = kept
		} else {
			keys = shown.map { $0.url.map(Self.key) ?? "" }
			listedKeys = (arrangementChanges, keys)
		}
		let offset = start.flatMap { wanted.firstIndex(of: Self.key($0)) } ?? 0
		for index in 0 ... keys.count - wanted.count where keys[index] == wanted[0] {
			guard keys[index ..< index + wanted.count].elementsEqual(wanted) else { continue }
			// The kept keys can be a moment behind the playlist: the run
			// found is checked against the songs themselves.
			let run = shown[index ..< index + wanted.count]
			guard run.map({ $0.url.map(Self.key) ?? "" }).elementsEqual(wanted) else {
				listedKeys = nil
				return kept == nil ? nil : existingEntry(for: urls, startingAt: start)
			}
			return shown[index + offset]
		}
		return nil
	}

	private static func key(_ url: URL) -> String {
		(url.isFileURL ? url.standardizedFileURL : url).absoluteString
	}

	func play(_ entry: PlaylistEntry) {
		playbackController.play(entry)
	}

	func playPause() {
		playbackController.playPauseResume(nil)
	}

	func next() {
		playbackController.next(nil)
	}

	func previous() {
		playbackController.prev(nil)
	}

	func seek(to seconds: Double) {
		playbackController.seek(nil, toTime: seconds)
	}

	func toggleShuffle() {
		playlistController.toggleShuffle(nil)
	}

	/// Empties the playlist Up Next comes from, as Cog's Remove All does:
	/// the song playing plays to its end, and nothing follows it. That
	/// playlist is shown first, when another one is.
	func clearUpNext() {
		if let playing = playlistController.playingPlaylist, playing !== playlistController.shownPlaylist {
			playlistController.show(playing)
		}
		playlistController.clear(nil)
		// Up Next looks again, whichever playlist was emptied.
		arrangementChanges &+= 1
	}

	/// Plays `urls` shuffled, from a song picked at random. When the
	/// playlist will hold only them (it is cleared for them, or holds just
	/// them already), with Cog's shuffle of all songs, turned on for it, so
	/// they stay in the playlist in their own order. When they join other
	/// songs, Cog's shuffle would take those in too: they are added shuffled
	/// instead, and shuffle is left as it is.
	func playShuffled(_ urls: [URL]) {
		guard let start = urls.randomElement() else { return }
		let flags = NSEvent.modifierFlags
		let altered = flags.contains(.shift) || flags.contains([.command, .control])
		let behavior = UserDefaults.standard.string(forKey: "openingFilesBehavior")
		let holdsOnlyThem = behavior == "enqueueAndPlay" && playlistController.filterPredicate == nil
			&& (playlistController.arrangedObjects as? NSArray)?.count == urls.count
			&& existingEntry(for: urls, startingAt: nil) != nil
		guard !altered, behavior == "clearAndPlay" || holdsOnlyThem else {
			play(urls.shuffled(), sorted: false, startingAt: nil)
			return
		}
		if shuffle != .all {
			playlistController.setShuffle(.all)
		}
		play(urls, sorted: false, startingAt: start)
	}

	func toggleRepeat() {
		playlistController.toggleRepeat(nil)
	}

	/// What plays next, in order, as far as it can be told without asking
	/// Cog for it (asking moves the queue and the shuffle order on), by
	/// `PlaybackOrder.nextEntry`'s rules: the queued songs, then, unless
	/// playback stops when the queue empties, the playlist after the last of
	/// them (or the playing song) by Cog's rules for repeat (round to the
	/// start for all, back to the album's first song for an album; one round
	/// at most), or the shuffle order after it. With "repeat this song", the
	/// queue alone.
	func upcoming(limit: Int) -> [PlaylistEntry] {
		let queue = playlistController.queueList()
		var result = queue
		guard let arranged = playlistController.arrangedObjects as? [PlaylistEntry] else { return Array(result.prefix(limit)) }
		guard let current = currentEntry else { return Array((result + arranged).prefix(limit)) }
		guard repeatMode != .repeatOne,
		      queue.isEmpty || !UserDefaults.standard.bool(forKey: "stopWhenQueueEmpties") else {
			return Array(result.prefix(limit))
		}
		// Where the playlist goes on from: after the queue, its last song's
		// place; the playing song removed, the song that followed it.
		var from = queue.last ?? current
		var includesFrom = false
		if queue.isEmpty, current.deLeted, shuffle == .off {
			// None after it: Cog starts the playlist again.
			guard let next = playlistController.playbackOrder.nextEntryAfterDeleted ?? current.playlist?.orderedEntries.first else {
				return []
			}
			from = next
			includesFrom = true
		}
		guard let playlist = from.playlist else { return Array(result.prefix(limit)) }
		// Cog goes by that song's playlist, in its stored order: the table
		// shows that order, unless a search leaves songs out of it or
		// another playlist is shown. Read from the store only then.
		let shown = playlistController.filterPredicate == nil && playlist === playlistController.shownPlaylist
			? arranged : playlist.orderedEntries
		if shuffle == .off {
			guard let index = shown.firstIndex(where: { $0 === from }) else { return Array(result.prefix(limit)) }
			if includesFrom {
				result.append(from)
			}
			// Each song once at most: repeating an album whose tags aren't
			// all read yet, or a song with no album, can go round without
			// coming back to the playing song, which never ended.
			var position = index
			var seen: Set<Int> = [index]
			while result.count < limit,
			      let next = Self.position(after: position, in: shown, repeatMode: repeatMode),
			      seen.insert(next).inserted {
				result.append(shown[next])
				position = next
			}
		} else {
			// Each song's place in the shuffle order, once Cog has made one.
			// Read once per song: each read goes through Core Data. A song
			// removed while it played keeps its place.
			let places = shown.map(\.shuffleIndex)
			let fromPlace = from.shuffleIndex
			if Set(places).count == places.count {
				let later = zip(places, shown).filter { $0.0 > fromPlace }.sorted { $0.0 < $1.0 }
				result += later.prefix(max(0, limit - result.count)).map(\.1)
			}
		}
		return Array(result.prefix(limit))
	}

	/// Where Cog goes after `position` in `shown`, shuffle off: as
	/// `PlaybackOrder.nextEntry` does, without moving anything on.
	private static func position(after position: Int, in shown: [PlaylistEntry], repeatMode: RepeatMode) -> Int? {
		let next = position + 1
		if repeatMode == .repeatAlbum {
			let album = shown[position].album
			let sameAlbum = next < shown.count
				&& (shown[next].album.map { $0.caseInsensitiveCompare(album ?? "") == .orderedSame } ?? false)
			if sameAlbum { return next }
			// Back to the album's first song; a song with no album, again.
			guard let album else { return position }
			let first = album.isEmpty
				? shown.firstIndex { ($0.album ?? "").isEmpty }
				: shown.firstIndex { $0.album == album }
			return first ?? position
		}
		if next < shown.count { return next }
		return repeatMode == .repeatAll && !shown.isEmpty ? 0 : nil
	}

	/// Changes when what plays next may have: the playlist or its order,
	/// the playing song, the queue or its order, shuffle or repeat.
	var queueSignature: String {
		let count = (playlistController.arrangedObjects as? NSArray)?.count ?? 0
		let current = currentEntry.map { ObjectIdentifier($0).hashValue } ?? 0
		var queue = Hasher()
		for entry in playlistController.queueList() {
			queue.combine(ObjectIdentifier(entry))
		}
		return "\(arrangementChanges):\(count):\(current):\(queue.finalize()):\(shuffle.rawValue):\(repeatMode.rawValue)"
	}
}

func immersiveTimeText(_ seconds: Double) -> String {
	guard seconds.isFinite, seconds >= 0 else { return "0:00" }
	let total = Int(seconds.rounded(.down))
	let hours = total / 3600
	let minutes = (total % 3600) / 60
	let secs = total % 60
	if hours > 0 {
		return String(format: "%d:%02d:%02d", hours, minutes, secs)
	}
	return String(format: "%d:%02d", minutes, secs)
}

// MARK: - Now playing

/// The player island. Its parts are placed by `ImmersivePlayerLayout`, by
/// hand rather than by constraints: they move between three arrangements
/// (card, compact, stage), animated, and a layout worked out from the size
/// alone can be checked for every size.
final class ImmersiveNowPlayingView: NSView {
	typealias Style = ImmersivePlayerLayout.Style

	var onRevealAlbum: (() -> Void)?
	var onRevealArtist: ((String) -> Void)?

	/// Set while the window's own animation resizes the player, so it keeps
	/// one arrangement on the way.
	var forcedStyle: Style? {
		didSet {
			guard forcedStyle != oldValue else { return }
			needsLayout = true
		}
	}
	/// The player view: the island has the window to itself, and takes the
	/// stage arrangement when there is room.
	private(set) var allowsStage = false
	/// Whether the window can be seen: the visualizer and the lyrics run
	/// only then.
	var isOnScreen = false {
		didSet {
			guard isOnScreen != oldValue else { return }
			updateRunning()
		}
	}
	private(set) var currentLayout = ImmersivePlayerLayout()

	private let playback: ImmersivePlayback
	private let card = ImmersiveFlippedView()
	private let artContainer = ImmersiveScaledView()
	private let artworkView = ImmersiveArtworkView()
	private let titleField = NSTextField(wrappingLabelWithString: "")
	private let artistButton = NSButton()
	private let albumField = NSTextField(labelWithString: "")
	private let visualizerView = ImmersiveVisualizerView()
	private let seekSlider = ImmersiveSlider()
	private let elapsedField = NSTextField(labelWithString: "0:00")
	private let remainingField = NSTextField(labelWithString: "0:00")
	private let shuffleButton = ImmersiveIconButton(symbol: "shuffle", pointSize: 14, weight: .semibold,
	                                                toolTip: NSLocalizedString("Shuffle", comment: "Immersive shuffle button"))
	private let previousButton = ImmersiveIconButton(symbol: "backward.fill", pointSize: 20, weight: .medium,
	                                                 toolTip: NSLocalizedString("Previous", comment: "Immersive previous button"))
	private let playButton = ImmersiveIconButton(symbol: "play.fill", pointSize: 24, weight: .semibold,
	                                             toolTip: NSLocalizedString("Play or pause", comment: "Immersive play button"))
	private let nextButton = ImmersiveIconButton(symbol: "forward.fill", pointSize: 20, weight: .medium,
	                                             toolTip: NSLocalizedString("Next", comment: "Immersive next button"))
	private let repeatButton = ImmersiveIconButton(symbol: "repeat", pointSize: 14, weight: .semibold,
	                                               toolTip: NSLocalizedString("Repeat", comment: "Immersive repeat button"))
	private let lyricsButton = ImmersiveIconButton(symbol: "quote.bubble", pointSize: 13, weight: .semibold,
	                                               toolTip: NSLocalizedString("Lyrics (⇧⌘L)", comment: "Immersive lyrics button"))
	private let visualizerButton = ImmersiveIconButton(symbol: "waveform", pointSize: 13, weight: .semibold,
	                                                   toolTip: NSLocalizedString("Visualizer; right-click for its styles", comment: "Immersive visualizer button"))
	private let volumeLowIcon = NSImageView()
	private let volumeHighIcon = NSImageView()
	private let volumeSlider = ImmersiveSlider()
	private let upNextField = NSTextField(labelWithString: NSLocalizedString("UP NEXT", comment: "Immersive queue heading"))
	private let summaryField = NSTextField(labelWithString: "")
	private let clearButton = ImmersiveTextButton(title: NSLocalizedString("Clear", comment: "Immersive Up Next button clearing the playlist"),
	                                              toolTip: NSLocalizedString("Clear the playlist. The song playing plays to its end.", comment: "Immersive Up Next clear button tooltip"))
	private let queueScroll = NSScrollView()
	private let queueStack = NSStackView()
	private var queueRows: [ImmersiveQueueRow] = []
	private let lyricsView = ImmersiveLyricsView()

	private var palette = ImmersiveThemeManager.shared.palette
	private weak var shownEntry: PlaylistEntry?
	private var shownArtist = ""
	private var wasPlaying: Bool?
	private var queueSignature = ""
	private var isAnimatingLayout = false
	private var layoutGeneration = 0
	/// Views that fade in and out, and whether each is wanted.
	private var wanted: [ObjectIdentifier: Bool] = [:]

	private static let showsLyricsKey = "immersiveShowsLyrics"
	private(set) var showsLyrics = UserDefaults.standard.bool(forKey: ImmersiveNowPlayingView.showsLyricsKey)

	init(playback: ImmersivePlayback) {
		self.playback = playback
		super.init(frame: .zero)
		setUp()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	private func setUp() {
		wantsLayer = true
		card.wantsLayer = true
		card.layer?.cornerRadius = 22
		addSubview(card)

		for view in [artContainer, titleField, artistButton, albumField, visualizerView, seekSlider, elapsedField, remainingField,
		             shuffleButton, previousButton, playButton, nextButton, repeatButton,
		             lyricsButton, volumeLowIcon, volumeSlider, volumeHighIcon, visualizerButton,
		             upNextField, summaryField, clearButton, queueScroll, lyricsView] as [NSView] {
			card.addSubview(view)
		}
		for view in [titleField, artistButton, albumField] as [NSView] {
			view.wantsLayer = true
		}

		artContainer.wantsLayer = true
		artContainer.layer?.shadowColor = NSColor.black.cgColor
		artContainer.layer?.shadowOpacity = 0.4
		artContainer.layer?.shadowRadius = 26
		artContainer.layer?.shadowOffset = CGSize(width: 0, height: -10)
		artworkView.autoresizingMask = [.width, .height]
		artworkView.cornerRadius = 18
		artContainer.addSubview(artworkView)
		let artClick = NSClickGestureRecognizer(target: self, action: #selector(artClicked(_:)))
		artContainer.addGestureRecognizer(artClick)
		artContainer.toolTip = NSLocalizedString("Show this album", comment: "Immersive cover tooltip")
		// For VoiceOver, the cover is a button, as a click makes it.
		artContainer.setAccessibilityElement(true)
		artContainer.setAccessibilityRole(.button)
		artContainer.setAccessibilityLabel(artContainer.toolTip)
		artContainer.onPress = { [weak self] in
			self?.onRevealAlbum?()
		}

		titleField.maximumNumberOfLines = 2
		titleField.lineBreakMode = .byTruncatingTail
		titleField.cell?.truncatesLastVisibleLine = true
		artistButton.isBordered = false
		artistButton.target = self
		artistButton.action = #selector(artistClicked(_:))
		// One line, cut short with "…" when too long, rather than wrapped.
		artistButton.usesSingleLineMode = true
		artistButton.lineBreakMode = .byTruncatingTail
		(artistButton.cell as? NSButtonCell)?.wraps = false
		artistButton.toolTip = NSLocalizedString("Show this artist", comment: "Immersive artist tooltip")
		albumField.lineBreakMode = .byTruncatingTail

		for field in [elapsedField, remainingField] {
			field.font = ImmersiveFont.digits(11, .medium)
		}
		remainingField.alignment = .right
		seekSlider.onScrub = { [weak self] value in
			guard let self else { return }
			self.showTimes(position: value * self.playback.length)
		}
		seekSlider.onCommit = { [weak self] value in
			guard let self else { return }
			// The drag ends on the song it began on (refresh() lets go of it
			// when the next one starts), and only within a known length.
			let length = self.playback.length
			guard self.playback.currentEntry === self.shownEntry, self.playback.isSeekable,
			      length.isFinite, length > 0 else { return }
			self.playback.seek(to: value * length)
		}
		seekSlider.setAccessibilityLabel(NSLocalizedString("Playback position", comment: "Immersive seek bar, for VoiceOver"))
		volumeSlider.setAccessibilityLabel(NSLocalizedString("Volume", comment: "Signal Inspector stage: Cog's volume"))

		playButton.isFilled = true
		shuffleButton.target = self
		shuffleButton.action = #selector(shuffleClicked(_:))
		previousButton.target = self
		previousButton.action = #selector(previousClicked(_:))
		playButton.target = self
		playButton.action = #selector(playClicked(_:))
		nextButton.target = self
		nextButton.action = #selector(nextClicked(_:))
		repeatButton.target = self
		repeatButton.action = #selector(repeatClicked(_:))
		lyricsButton.target = self
		lyricsButton.action = #selector(lyricsClicked(_:))
		lyricsButton.isActive = showsLyrics
		visualizerButton.target = self
		visualizerButton.action = #selector(visualizerClicked(_:))
		visualizerButton.isActive = ImmersiveVisualizerSettings.isEnabled
		visualizerButton.menu = makeVisualizerMenu()

		let small = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
		volumeLowIcon.image = NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: nil)?.withSymbolConfiguration(small)
		volumeHighIcon.image = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)?.withSymbolConfiguration(small)
		volumeSlider.isContinuous = true
		volumeSlider.onCommit = { [weak self] value in
			self?.playback.volume = value * 100
		}

		visualizerView.preset = ImmersiveVisualizerSettings.preset
		visualizerView.onChoosePreset = { [weak self] preset in
			self?.choosePreset(preset)
		}
		visualizerView.onHide = { [weak self] in
			self?.setVisualizerEnabled(false)
		}

		lyricsView.position = { [weak self] in
			guard let self, self.playback.currentEntry != nil else { return nil }
			return self.playback.position
		}
		lyricsView.onSeek = { [weak self] seconds in
			// Only within the playing song, and only to a time in it: a
			// damaged timestamp could otherwise point far past its end.
			guard let self, let entry = self.playback.currentEntry, self.lyricsView.isShowingLyrics(of: entry),
			      seconds.isFinite, seconds >= 0 else { return }
			let length = self.playback.length
			guard length.isFinite, length > 0, seconds < length else { return }
			self.playback.seek(to: seconds)
		}
		NotificationCenter.default.addObserver(self, selector: #selector(lyricsLookupDidTurnOn(_:)),
		                                       name: ImmersiveLyricsView.lookupDidTurnOnNotification, object: lyricsView)

		upNextField.font = ImmersiveFont.rounded(10.5, .bold)
		summaryField.font = ImmersiveFont.rounded(10.5, .semibold)
		summaryField.alignment = .right
		summaryField.lineBreakMode = .byTruncatingHead
		clearButton.target = self
		clearButton.action = #selector(clearClicked(_:))
		queueStack.orientation = .vertical
		// .leading plus a width constraint per row (see rebuildQueue): .width
		// only makes the rows as wide as each other, so they shrank to their
		// text and sat at the right edge.
		queueStack.alignment = .leading
		queueStack.spacing = 0
		queueStack.translatesAutoresizingMaskIntoConstraints = false
		let document = ImmersiveFlippedView()
		document.translatesAutoresizingMaskIntoConstraints = false
		document.addSubview(queueStack)
		queueScroll.documentView = document
		queueScroll.drawsBackground = false
		queueScroll.hasVerticalScroller = true
		queueScroll.autohidesScrollers = true
		queueScroll.contentView.drawsBackground = false
		queueHoverTracker = PointerHoverTracker(scrollView: queueScroll, itemAt: { [weak self] point in
			self?.queueRows.first { $0.bounds.contains($0.convert(point, from: nil)) }
		}, visibleItems: { [weak self] in
			self?.queueRows ?? []
		})
		NSLayoutConstraint.activate([
			document.topAnchor.constraint(equalTo: queueScroll.contentView.topAnchor),
			document.leadingAnchor.constraint(equalTo: queueScroll.contentView.leadingAnchor),
			document.trailingAnchor.constraint(equalTo: queueScroll.contentView.trailingAnchor),
			queueStack.topAnchor.constraint(equalTo: document.topAnchor),
			queueStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
			queueStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
			queueStack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
		])

		// Nothing that fades is shown until the first layout says so.
		for view in fadingViews {
			view.isHidden = true
			view.alphaValue = 0
		}
		applyTypography(for: .card, alignment: .center, animated: false)
		apply(palette)
		showNothingPlaying()
	}

	private var fadingViews: [NSView] {
		[visualizerView, upNextField, summaryField, clearButton, queueScroll, lyricsView]
	}

	// MARK: Layout

	override func layout() {
		super.layout()
		if card.frame != bounds {
			card.frame = bounds
		}
		// An animated change of arrangement lays itself out at the end.
		guard !isAnimatingLayout else { return }
		apply(makeLayout(), animated: false)
	}

	private func makeLayout() -> ImmersivePlayerLayout {
		makeLayout(size: card.bounds.size, allowsStage: allowsStage, forcedStyle: forcedStyle)
	}

	/// The arrangement the island would take at `size` beside the library.
	func style(for size: CGSize) -> Style {
		makeLayout(size: size, allowsStage: false, forcedStyle: nil).style
	}

	private func makeLayout(size: CGSize, allowsStage: Bool, forcedStyle: Style?) -> ImmersivePlayerLayout {
		ImmersivePlayerLayout.make(ImmersivePlayerLayout.Input(
			size: size,
			showsLyrics: showsLyrics,
			showsVisualizer: ImmersiveVisualizerSettings.isEnabled,
			allowsStage: allowsStage,
			hasAlbumLine: !albumField.stringValue.isEmpty,
			forcedStyle: forcedStyle,
			titleHeight: { [unowned self] width, lines, style in self.titleHeight(width: width, lines: lines, style: style) },
			artistWidth: { [unowned self] style in self.artistWidth(style) }))
	}

	/// Moves everything to the arrangement the player's size and settings
	/// call for, gliding there when `animated`.
	func relayout(animated: Bool, completion: (() -> Void)? = nil) {
		if card.frame != bounds {
			card.frame = bounds
		}
		let layout = makeLayout()
		if layout == currentLayout, !isAnimatingLayout {
			completion?()
			return
		}
		apply(layout, animated: animated && window != nil, completion: completion)
	}

	/// The player view, or the island beside the library.
	func setAllowsStage(_ allows: Bool, animated: Bool, completion: (() -> Void)? = nil) {
		allowsStage = allows
		relayout(animated: animated, completion: completion)
	}

	private static func titleFont(_ style: Style) -> NSFont {
		switch style {
		case .card: return ImmersiveFont.rounded(21, .bold)
		case .compact: return ImmersiveFont.rounded(15.5, .bold)
		case .stage: return ImmersiveFont.rounded(28, .bold)
		}
	}

	private static func artistFont(_ style: Style) -> NSFont {
		switch style {
		case .card: return ImmersiveFont.rounded(15, .semibold)
		case .compact: return ImmersiveFont.rounded(13, .semibold)
		case .stage: return ImmersiveFont.rounded(18, .semibold)
		}
	}

	private static func albumFont(_ style: Style) -> NSFont {
		switch style {
		case .card: return ImmersiveFont.rounded(13, .medium)
		case .compact: return ImmersiveFont.rounded(12, .medium)
		case .stage: return ImmersiveFont.rounded(14.5, .medium)
		}
	}

	private func titleHeight(width: CGFloat, lines: Int, style: Style) -> CGFloat {
		let font = Self.titleFont(style)
		let text = titleField.stringValue.isEmpty ? " " : titleField.stringValue
		let lineHeight = ceil(font.ascender - font.descender + font.leading) + 1
		let measured = (text as NSString).boundingRect(with: NSSize(width: max(10, width - 4), height: .greatestFiniteMagnitude),
		                                               options: [.usesLineFragmentOrigin, .usesFontLeading],
		                                               attributes: [.font: font]).height
		return min(CGFloat(max(1, lines)) * lineHeight, max(lineHeight, ceil(measured) + 1))
	}

	private func artistWidth(_ style: Style) -> CGFloat {
		(shownArtist as NSString).size(withAttributes: [.font: Self.artistFont(style)]).width + 6
	}

	private func apply(_ layout: ImmersivePlayerLayout, animated: Bool, completion: (() -> Void)? = nil) {
		let previous = currentLayout
		currentLayout = layout
		if layout.style != previous.style || layout.alignment != previous.alignment || layout.titleLines != previous.titleLines {
			applyTypography(for: layout.style, alignment: layout.alignment, animated: animated)
		}
		configureLyrics(for: layout)
		// Kept until the last change under way has finished, so that one
		// made meanwhile doesn't lose what was to follow the first.
		if let completion {
			pendingCompletions.append(completion)
		}

		layoutGeneration += 1
		let generation = layoutGeneration
		guard animated else {
			isAnimatingLayout = false
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			place(layout)
			CATransaction.commit()
			settleVisibility()
			updateRunning()
			runPendingCompletions()
			return
		}
		isAnimatingLayout = true
		NSAnimationContext.runAnimationGroup({ context in
			context.duration = 0.46
			context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.88, 0.28, 1)
			context.allowsImplicitAnimation = true
			self.place(layout)
		}, completionHandler: { [weak self] in
			MainActor.assumeIsolated {
				guard let self, self.layoutGeneration == generation else { return }
				self.isAnimatingLayout = false
				self.settleVisibility()
				self.updateRunning()
				// Whatever changed meanwhile, such as the window's size.
				self.needsLayout = true
				self.runPendingCompletions()
			}
		})
		// What fades in starts at once.
		updateRunning()
	}

	private var pendingCompletions: [() -> Void] = []

	private func runPendingCompletions() {
		let completions = pendingCompletions
		pendingCompletions = []
		for completion in completions {
			completion()
		}
	}

	/// Sets every frame and which views show; animated by the caller's
	/// context, if any.
	private func place(_ layout: ImmersivePlayerLayout) {
		func set(_ view: NSView, _ frame: CGRect) {
			if view.frame != frame {
				view.frame = frame
			}
		}
		set(artContainer, layout.cover)
		artworkView.cornerRadius = layout.coverCornerRadius
		// The cover's image layer and its paused scale follow in the same
		// animation, rather than jump when they are next laid out.
		artContainer.needsLayout = true
		artworkView.needsLayout = true
		artContainer.layoutSubtreeIfNeeded()
		let small = layout.style == .compact
		artContainer.layer?.shadowRadius = small ? 8 : 26
		artContainer.layer?.shadowOffset = CGSize(width: 0, height: small ? -3 : -10)
		set(titleField, layout.title)
		set(artistButton, layout.artist)
		set(albumField, layout.album)
		set(visualizerView, layout.visualizer)
		set(seekSlider, layout.seek)
		set(elapsedField, layout.elapsed)
		set(remainingField, layout.remaining)
		set(shuffleButton, layout.shuffle)
		set(previousButton, layout.previous)
		set(playButton, layout.play)
		set(nextButton, layout.next)
		set(repeatButton, layout.repeatButton)
		set(lyricsButton, layout.lyricsButton)
		set(volumeLowIcon, layout.volumeLow)
		set(volumeSlider, layout.volume)
		set(volumeHighIcon, layout.volumeHigh)
		set(visualizerButton, layout.visualizerButton)

		let header = layout.panelHeader
		let headingWidth = ceil(upNextField.fittingSize.width)
		set(upNextField, CGRect(x: header.minX, y: header.minY, width: headingWidth, height: max(header.height, 1)))
		// Clear's text ends where the header does; its fill goes past it.
		let clearWidth = clearButton.intrinsicContentSize.width
		let clearText = clearWidth - 2 * ImmersiveTextButton.margin
		set(clearButton, CGRect(x: header.maxX - clearWidth + ImmersiveTextButton.margin, y: header.midY - 10, width: clearWidth, height: 20))
		set(summaryField, CGRect(x: header.minX + headingWidth + 8, y: header.minY,
		                         width: max(0, header.width - headingWidth - 8 - clearText - 10), height: max(header.height, 1)))
		set(queueScroll, layout.panelBody)
		set(lyricsView, layout.panelBody)

		let upNext = layout.panel == .upNext
		fade(visualizerView, shown: layout.visualizer.height > 0)
		fade(upNextField, shown: upNext && header.height > 0)
		fade(summaryField, shown: upNext && header.height > 0 && !summaryField.stringValue.isEmpty)
		fade(clearButton, shown: upNext && header.height > 0 && !queueEntries.isEmpty)
		fade(queueScroll, shown: upNext)
		fade(lyricsView, shown: layout.panel == .lyrics)
	}

	private func fade(_ view: NSView, shown: Bool) {
		wanted[ObjectIdentifier(view)] = shown
		if shown {
			if view.isHidden {
				view.isHidden = false
			}
			if view.alphaValue != 1 {
				view.alphaValue = 1
			}
		} else if view.alphaValue != 0 {
			view.alphaValue = 0
		}
	}

	/// Hides what has faded out, so it takes no clicks.
	private func settleVisibility() {
		for view in fadingViews where wanted[ObjectIdentifier(view)] == false {
			view.alphaValue = 0
			view.isHidden = true
		}
	}

	/// Fonts and alignment of the song's names for an arrangement; the text
	/// cross-fades when animated.
	private func applyTypography(for style: Style, alignment: ImmersivePlayerLayout.TextAlignment, animated: Bool) {
		if animated {
			for view in [titleField, artistButton, albumField] as [NSView] {
				let fade = CATransition()
				fade.type = .fade
				fade.duration = 0.3
				view.layer?.add(fade, forKey: "typography")
			}
		}
		let textAlignment: NSTextAlignment = alignment == .left ? .left : .center
		titleField.font = Self.titleFont(style)
		titleField.alignment = textAlignment
		titleField.maximumNumberOfLines = style == .compact ? 1 : 2
		artistButton.alignment = textAlignment
		albumField.font = Self.albumFont(style)
		albumField.alignment = textAlignment
		updateArtistTitle()
	}

	private func configureLyrics(for layout: ImmersivePlayerLayout) {
		if layout.style == .stage {
			lyricsView.fontSize = min(36, max(26, floor(layout.panelBody.width / 24)))
			lyricsView.horizontalInset = 14
		} else {
			lyricsView.fontSize = 21
			lyricsView.horizontalInset = 24
		}
	}

	// MARK: Theme

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		card.layer?.backgroundColor = palette.surface.cgColor
		card.layer?.borderWidth = 1
		card.layer?.borderColor = palette.separator.cgColor
		artContainer.layer?.shadowOpacity = palette.isDark ? 0.5 : 0.22
		artworkView.apply(palette)
		titleField.textColor = palette.text
		updateArtistTitle()
		albumField.textColor = palette.secondaryText
		elapsedField.textColor = palette.secondaryText
		remainingField.textColor = palette.secondaryText
		seekSlider.apply(palette)
		volumeSlider.apply(palette)
		volumeLowIcon.contentTintColor = palette.tertiaryText
		volumeHighIcon.contentTintColor = palette.tertiaryText
		for button in [shuffleButton, previousButton, playButton, nextButton, repeatButton, lyricsButton, visualizerButton] {
			button.apply(palette)
		}
		visualizerView.apply(palette)
		lyricsView.apply(palette)
		upNextField.textColor = palette.tertiaryText
		summaryField.textColor = palette.tertiaryText
		clearButton.apply(palette)
		for row in queueRows {
			row.apply(palette)
		}
	}

	private func updateArtistTitle() {
		artistButton.attributedTitle = NSAttributedString(string: shownArtist, attributes: [
			.font: Self.artistFont(currentLayout.style),
			.foregroundColor: palette.accent
		])
	}

	// MARK: Updates

	/// Called a few times a second while the window is shown.
	func refresh() {
		let entry = playback.currentEntry
		// A song starts playing before its tags are read when it is not the
		// first of those added; it is shown again once they are.
		let loaded = entry?.metadataLoaded ?? false
		if entry !== shownEntry || loaded != shownEntryLoaded {
			let isNewTrack = entry !== shownEntry
			if isNewTrack {
				// Where the old song was being dragged to means nothing in this one.
				seekSlider.cancelTracking()
			}
			shownEntry = entry
			shownEntryLoaded = loaded
			if let entry {
				showEntry(entry, animated: isNewTrack)
			} else {
				showNothingPlaying()
			}
			// The title's length and the album line change the arrangement.
			needsLayout = true
		}

		let playing = playback.isPlaying
		if playing != wasPlaying {
			let animated = wasPlaying != nil
			wasPlaying = playing
			playButton.symbolName = playing ? "pause.fill" : "play.fill"
			setArtScale(playing || entry == nil ? 1 : 0.9, animated: animated)
			updateRunning()
		}

		let length = playback.length
		let position = playback.position
		seekSlider.isEnabled = entry != nil && length > 0 && playback.isSeekable
		// While the bar is being dragged it shows where the drag is, not
		// where playback is.
		if !seekSlider.isTracking {
			seekSlider.value = length > 0 ? position / length : 0
			showTimes(position: position)
		}

		// Shuffle and repeat are set only when they change: setting a
		// button's symbol makes a new image, and its tooltip starts over.
		let shuffle = playback.shuffle
		let repeatMode = playback.repeatMode
		if shuffle != shownShuffle {
			shownShuffle = shuffle
			showShuffle(shuffle)
		}
		if repeatMode != shownRepeat {
			shownRepeat = repeatMode
			showRepeat(repeatMode)
		}

		let volume = playback.volume / 100
		if abs(volumeSlider.value - volume) > 0.0005 {
			volumeSlider.value = volume
		}

		let loadedRows = queueEntries.reduce(0) { $0 + ($1.metadataLoaded ? 1 : 0) }
		let signature = "\(playback.queueSignature):\(loadedRows)"
		if signature != queueSignature {
			if queueSignature.hasPrefix(playback.queueSignature + ":") {
				// Only tags read since: the rows show them where they are, and
				// the time left is counted by the throttle below.
				for row in queueRows {
					row.refresh()
				}
				summaryTotal = nil
			} else {
				rebuildQueue()
			}
			queueSignature = signature
		} else {
			// While Cog reads tags, its total is nil and lengths keep coming
			// in: the time left is added up again every two seconds. After,
			// once a second at most, whenever the total changes.
			let total = playback.playlistController.totalTime
			let interval: CFTimeInterval = total == nil ? 2 : 1
			if total == nil || total != summaryTotal, CACurrentMediaTime() - summaryTime >= interval {
				// What plays next can change as tags come in, with nothing
				// above changing: repeating or shuffling albums goes by the
				// album tag, and a new shuffle order is numbered anew. Songs
				// just added showed two or three rows until the next song.
				let upcoming = playback.upcoming(limit: Int.max)
				if upcoming.prefix(Self.queueLimit).elementsEqual(queueEntries, by: ===) {
					updateSummary(upcoming)
				} else {
					rebuildQueue(keepingScroll: queueEntries.first === upcoming.first)
				}
			}
		}

		if showsLyrics {
			lyricsView.show(entry: entry)
			// Paused, the lyrics' own timer is off: a seek still moves them.
			if !playing, isOnScreen, currentLayout.panel == .lyrics {
				lyricsView.follow(animated: true)
			}
		}
	}

	/// Starts and stops the visualizer and the lyrics' timing.
	private func updateRunning() {
		let playing = playback.isPlaying
		visualizerView.isRunning = isOnScreen && playing && ImmersiveVisualizerSettings.isEnabled && !visualizerView.isHidden
		lyricsView.setActive(isOnScreen && playing && currentLayout.panel == .lyrics)
	}

	private var shownEntryLoaded = false
	private var shownShuffle: ShuffleMode?
	private var shownRepeat: RepeatMode?
	private var queueEntries: [PlaylistEntry] = []

	private func showShuffle(_ mode: ShuffleMode) {
		switch mode {
		case .albums:
			shuffleButton.isActive = true
			shuffleButton.badge = "A"
			shuffleButton.toolTip = NSLocalizedString("Shuffle: albums", comment: "Immersive shuffle state")
		case .all:
			shuffleButton.isActive = true
			shuffleButton.badge = nil
			shuffleButton.toolTip = NSLocalizedString("Shuffle: all songs", comment: "Immersive shuffle state")
		default:
			shuffleButton.isActive = false
			shuffleButton.badge = nil
			shuffleButton.toolTip = NSLocalizedString("Shuffle: off", comment: "Immersive shuffle state")
		}
		// The state, for VoiceOver too.
		shuffleButton.setAccessibilityValue(shuffleButton.toolTip)
	}

	private func showRepeat(_ mode: RepeatMode) {
		switch mode {
		case .repeatOne:
			repeatButton.symbolName = "repeat.1"
			repeatButton.isActive = true
			repeatButton.badge = nil
			repeatButton.toolTip = NSLocalizedString("Repeat: this song", comment: "Immersive repeat state")
		case .repeatAlbum:
			repeatButton.symbolName = "repeat"
			repeatButton.isActive = true
			repeatButton.badge = "A"
			repeatButton.toolTip = NSLocalizedString("Repeat: this album", comment: "Immersive repeat state")
		case .repeatAll:
			repeatButton.symbolName = "repeat"
			repeatButton.isActive = true
			repeatButton.badge = nil
			repeatButton.toolTip = NSLocalizedString("Repeat: all", comment: "Immersive repeat state")
		default:
			repeatButton.symbolName = "repeat"
			repeatButton.isActive = false
			repeatButton.badge = nil
			repeatButton.toolTip = NSLocalizedString("Repeat: off", comment: "Immersive repeat state")
		}
		// The state, for VoiceOver too.
		repeatButton.setAccessibilityValue(repeatButton.toolTip)
	}

	/// Shows the cover worked out for the playing track.
	func showArtwork(_ image: CGImage?) {
		artworkView.show(image, animated: true)
	}

	private func showEntry(_ entry: PlaylistEntry, animated: Bool) {
		let title = entry.title
		titleField.stringValue = title.isEmpty ? (entry.url?.lastPathComponent ?? "") : title
		let artist = (entry.artist?.isEmpty == false ? entry.artist : entry.albumartist) ?? ""
		shownArtist = artist
		updateArtistTitle()
		artistButton.isHidden = artist.isEmpty
		var albumLine = entry.album ?? ""
		if entry.year > 0 {
			albumLine += albumLine.isEmpty ? "\(entry.year)" : "  ·  \(entry.year)"
		}
		albumField.stringValue = albumLine
		titleField.toolTip = titleField.stringValue

		// A new song's title slides up into place.
		guard animated else { return }
		for view in [titleField, artistButton, albumField] as [NSView] {
			guard let layer = view.layer else { continue }
			let fade = CABasicAnimation(keyPath: "opacity")
			fade.fromValue = 0
			fade.toValue = 1
			let rise = CABasicAnimation(keyPath: "transform")
			rise.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, -8, 0))
			rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
			let group = CAAnimationGroup()
			group.animations = [fade, rise]
			group.duration = 0.35
			group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
			layer.add(group, forKey: "track")
		}
	}

	private func showNothingPlaying() {
		titleField.stringValue = NSLocalizedString("Nothing playing", comment: "Immersive empty player")
		shownArtist = NSLocalizedString("Pick an album to start", comment: "Immersive empty player hint")
		updateArtistTitle()
		artistButton.isHidden = false
		albumField.stringValue = ""
		artworkView.show(nil, animated: true)
	}

	private func showTimes(position: Double) {
		let length = playback.length
		let elapsed = immersiveTimeText(position)
		let remaining = length > 0 ? "-" + immersiveTimeText(max(0, length - position)) : immersiveTimeText(0)
		// Set on every tick: redrawn only when the text changed.
		if elapsedField.stringValue != elapsed { elapsedField.stringValue = elapsed }
		if remainingField.stringValue != remaining { remainingField.stringValue = remaining }
	}

	private func setArtScale(_ scale: CGFloat, animated: Bool) {
		guard let layer = artContainer.layer else { return }
		let target = immersiveCenteredScale(scale, in: artContainer.bounds)
		if animated {
			let spring = CASpringAnimation(keyPath: "transform")
			spring.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
			spring.toValue = NSValue(caTransform3D: target)
			spring.damping = 16
			spring.stiffness = 180
			spring.mass = 1
			spring.duration = spring.settlingDuration
			layer.add(spring, forKey: "scale")
		}
		layer.transform = target
		artContainer.scale = scale
	}

	/// The most rows Up Next shows.
	private static let queueLimit = 40

	private func rebuildQueue(keepingScroll: Bool = false) {
		let entries = playback.upcoming(limit: Self.queueLimit)
		queueEntries = entries
		for row in queueRows {
			queueStack.removeArrangedSubview(row)
			row.removeFromSuperview()
		}
		queueRows = entries.map { entry in
			let row = ImmersiveQueueRow(entry: entry)
			row.onPlay = { [weak self] entry in
				self?.playback.play(entry)
			}
			row.apply(palette)
			return row
		}
		for row in queueRows {
			queueStack.addArrangedSubview(row)
			row.widthAnchor.constraint(equalTo: queueStack.widthAnchor).isActive = true
		}
		updateSummary(playback.upcoming(limit: Int.max))
		// At once too, as the summary is.
		let clearShown = currentLayout.panel == .upNext && currentLayout.panelHeader.height > 0 && !entries.isEmpty
		wanted[ObjectIdentifier(clearButton)] = clearShown
		clearButton.isHidden = !clearShown
		clearButton.alphaValue = clearShown ? 1 : 0
		if !keepingScroll {
			queueScroll.contentView.scroll(to: .zero)
			queueScroll.reflectScrolledClipView(queueScroll.contentView)
		}
		queueHoverTracker?.itemsDidMove()
	}

	private var summaryTotal: String?
	private var summaryTime: CFTimeInterval = 0

	/// "12 songs · 48 min": what is still to come after this song.
	private func updateSummary(_ upcoming: [PlaylistEntry]) {
		summaryTotal = playback.playlistController.totalTime
		summaryTime = CACurrentMediaTime()
		let summary = ImmersiveUpcomingSummary(upcoming)
		summaryField.stringValue = summary.text
		summaryField.toolTip = summary.toolTip
		// This field alone, at once: the others may be fading.
		let shown = currentLayout.panel == .upNext && currentLayout.panelHeader.height > 0 && !summary.text.isEmpty
		wanted[ObjectIdentifier(summaryField)] = shown
		summaryField.isHidden = !shown
		summaryField.alphaValue = shown ? 1 : 0
	}

	/// Lights the Up Next row under the pointer.
	private var queueHoverTracker: PointerHoverTracker?

	// MARK: Lyrics and visualizer

	func toggleLyrics() {
		showsLyrics.toggle()
		UserDefaults.standard.set(showsLyrics, forKey: Self.showsLyricsKey)
		lyricsButton.isActive = showsLyrics
		if showsLyrics {
			lyricsView.show(entry: playback.currentEntry)
		}
		relayout(animated: true)
	}

	@objc private func lyricsLookupDidTurnOn(_ notification: Notification) {
		lyricsView.show(entry: playback.currentEntry)
	}

	func setVisualizerEnabled(_ enabled: Bool) {
		guard enabled != ImmersiveVisualizerSettings.isEnabled else { return }
		ImmersiveVisualizerSettings.isEnabled = enabled
		visualizerButton.isActive = enabled
		relayout(animated: true)
	}

	func choosePreset(_ preset: ImmersiveVisualizerPreset) {
		ImmersiveVisualizerSettings.preset = preset
		visualizerView.preset = preset
		visualizerButton.menu = makeVisualizerMenu()
	}

	private func makeVisualizerMenu() -> NSMenu {
		let menu = NSMenu()
		for preset in ImmersiveVisualizerPreset.allCases {
			let item = NSMenuItem(title: preset.title, action: #selector(presetChosen(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = preset.rawValue
			item.state = preset == ImmersiveVisualizerSettings.preset ? .on : .off
			item.image = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)
			menu.addItem(item)
		}
		return menu
	}

	@objc private func presetChosen(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let preset = ImmersiveVisualizerPreset(rawValue: raw) else { return }
		choosePreset(preset)
		setVisualizerEnabled(true)
	}

	// MARK: Actions

	@objc private func clearClicked(_ sender: Any?) {
		playback.clearUpNext()
		refresh()
	}

	@objc private func artClicked(_ sender: Any?) {
		onRevealAlbum?()
	}

	@objc private func artistClicked(_ sender: Any?) {
		guard shownEntry != nil, !shownArtist.isEmpty else { return }
		let albumArtist = shownEntry?.albumartist ?? ""
		onRevealArtist?(albumArtist.isEmpty ? shownArtist : albumArtist)
	}

	@objc private func shuffleClicked(_ sender: Any?) {
		playback.toggleShuffle()
		refresh()
	}

	@objc private func previousClicked(_ sender: Any?) {
		playback.previous()
	}

	@objc private func playClicked(_ sender: Any?) {
		playback.playPause()
	}

	@objc private func nextClicked(_ sender: Any?) {
		playback.next()
	}

	@objc private func repeatClicked(_ sender: Any?) {
		playback.toggleRepeat()
		refresh()
	}

	@objc private func lyricsClicked(_ sender: Any?) {
		toggleLyrics()
	}

	@objc private func visualizerClicked(_ sender: Any?) {
		setVisualizerEnabled(!ImmersiveVisualizerSettings.isEnabled)
	}
}

// MARK: - Time left

/// How much is still to come after the playing song.
struct ImmersiveUpcomingSummary {
	var count = 0
	var seconds = 0.0
	/// Songs whose length isn't known yet: their tags haven't been read.
	var unknown = 0

	@MainActor
	init(_ entries: [PlaylistEntry]) {
		for entry in entries {
			count += 1
			let length = entry.metadataLoaded ? entry.length.doubleValue : 0
			if length.isFinite, length > 0 {
				seconds += length
			} else {
				unknown += 1
			}
		}
	}

	var text: String {
		guard count > 0 else { return "" }
		let songs = String.localizedStringWithFormat(
			NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"), count)
		guard seconds >= 1 else { return songs }
		return songs + "  ·  " + immersiveDurationText(seconds) + (unknown > 0 ? "+" : "")
	}

	var toolTip: String? {
		guard count > 0 else { return nil }
		var tip = String(format: NSLocalizedString("Still to play after this song: %@", comment: "Immersive Up Next summary tooltip"),
		                 immersiveDurationText(seconds))
		if unknown > 0 {
			tip += "\n" + String.localizedStringWithFormat(NSLocalizedString("%ld songs not counted: their length isn't known yet.", comment: "Immersive Up Next summary tooltip"), unknown)
		}
		return tip
	}
}

/// "48 min", "2 hr 41 min", "3 days 4 hr".
func immersiveDurationText(_ seconds: Double) -> String {
	guard seconds.isFinite, seconds >= 0 else { return "" }
	let formatter = DateComponentsFormatter()
	formatter.unitsStyle = .short
	formatter.maximumUnitCount = 2
	if seconds < 60 {
		formatter.allowedUnits = [.second]
	} else {
		formatter.allowedUnits = [.day, .hour, .minute]
	}
	return formatter.string(from: seconds.rounded(.down)) ?? ""
}

// MARK: - Scaled view

/// The cover's holder, drawn a little smaller while paused. Auto Layout
/// puts a view's layer back to full size whenever it sets the view's frame,
/// so the scale is put on again here, after each layout.
final class ImmersiveScaledView: NSView {
	var scale: CGFloat = 1
	/// What a press does, for VoiceOver.
	var onPress: (() -> Void)?

	override func accessibilityPerformPress() -> Bool {
		guard let onPress else { return false }
		onPress()
		return true
	}

	override func layout() {
		super.layout()
		if let layer, layer.animation(forKey: "scale") == nil {
			layer.transform = immersiveCenteredScale(scale, in: bounds)
		}
	}
}

// MARK: - Queue row

/// A song in "Up Next"; double-click plays it.
final class ImmersiveQueueRow: NSView, PointerHoverable {
	var onPlay: ((PlaylistEntry) -> Void)?

	private weak var entry: PlaylistEntry?
	private let titleField = NSTextField(labelWithString: "")
	private let subtitleField = NSTextField(labelWithString: "")
	private let durationField = NSTextField(labelWithString: "")
	private var hovering = false
	private var palette = ImmersiveThemeManager.shared.palette

	init(entry: PlaylistEntry) {
		self.entry = entry
		super.init(frame: .zero)
		wantsLayer = true
		layer?.cornerRadius = 8
		translatesAutoresizingMaskIntoConstraints = false
		for field in [titleField, subtitleField] {
			field.translatesAutoresizingMaskIntoConstraints = false
			field.lineBreakMode = .byTruncatingTail
			field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
			addSubview(field)
		}
		titleField.font = ImmersiveFont.rounded(13, .medium)
		subtitleField.font = ImmersiveFont.rounded(11.5, .regular)
		durationField.font = ImmersiveFont.digits(11.5, .medium)
		durationField.alignment = .right
		durationField.translatesAutoresizingMaskIntoConstraints = false
		durationField.setContentHuggingPriority(.required, for: .horizontal)
		durationField.setContentCompressionResistancePriority(.required, for: .horizontal)
		addSubview(durationField)
		toolTip = NSLocalizedString("Double-click to play", comment: "Immersive queue row tooltip")
		setAccessibilityElement(true)
		setAccessibilityRole(.button)
		refresh()
		NSLayoutConstraint.activate([
			heightAnchor.constraint(equalToConstant: 42),
			durationField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
			durationField.centerYAnchor.constraint(equalTo: centerYAnchor),
			titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
			// As wide as their text, up to the time: a label draws into a
			// bitmap as wide as itself.
			titleField.trailingAnchor.constraint(lessThanOrEqualTo: durationField.leadingAnchor, constant: -10),
			titleField.topAnchor.constraint(equalTo: topAnchor, constant: 5),
			subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
			subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: durationField.leadingAnchor, constant: -10),
			subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 0)
		])
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	/// Shows the song's tags as they are now; they may have been read since.
	func refresh() {
		guard let entry else { return }
		titleField.stringValue = entry.title
		subtitleField.stringValue = entry.artist ?? ""
		// As the classic playlist shows it: nothing until the tags are read.
		let length = entry.length.doubleValue
		durationField.stringValue = length.isFinite && length > 0 ? immersiveTimeText(length) : ""
		setAccessibilityLabel([entry.title, entry.artist, durationField.stringValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
	}

	override func accessibilityPerformPress() -> Bool {
		guard let entry else { return false }
		onPlay?(entry)
		return true
	}

	// Hidden under a still pointer, it gets no mouse-exited event.
	override func viewDidHide() {
		super.viewDidHide()
		setPointerHover(false)
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		titleField.textColor = palette.text
		subtitleField.textColor = palette.secondaryText
		durationField.textColor = palette.tertiaryText
		layer?.backgroundColor = (hovering ? palette.hover : NSColor.clear).cgColor
	}

	func setPointerHover(_ hovered: Bool) {
		guard hovered != hovering else { return }
		hovering = hovered
		apply(palette)
	}

	override func mouseDown(with event: NSEvent) {
		if event.clickCount == 2, let entry {
			onPlay?(entry)
		}
	}
}
