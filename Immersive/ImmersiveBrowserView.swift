//
//  ImmersiveBrowserView.swift
//  Cog
//
//  The immersive mode's library: a grid of covers for each category, and
//  pages for an album, an artist, a genre, a year or a folder, in the manner
//  of Android players such as Poweramp.
//
//  - Click a tile to open it; its ▶ button (on hover) plays it.
//  - Double-click a song to play its album or folder from that song.
//  - Back (the chevron, Delete or ⌘[) returns to the page before. ⌘↑ and
//    ⌘↓ stay Cog's volume shortcuts.
//  - Pinch, or the ⋯ menu, sizes the tiles.
//  Pages slide in and out; a new category's tiles fade in one after another.
//

import AppKit

// MARK: - Categories and pages

enum ImmersiveCategory: String, CaseIterable {
	case folders
	case albums
	case artists
	case genres
	case years
	case songs

	var title: String {
		switch self {
		case .folders: return NSLocalizedString("Folders", comment: "Immersive category")
		case .albums: return NSLocalizedString("Albums", comment: "Immersive category")
		case .artists: return NSLocalizedString("Artists", comment: "Immersive category")
		case .genres: return NSLocalizedString("Genres", comment: "Immersive category")
		case .years: return NSLocalizedString("Years", comment: "Immersive category")
		case .songs: return NSLocalizedString("Songs", comment: "Immersive category")
		}
	}

	var symbol: String {
		switch self {
		case .folders: return "folder"
		case .albums: return "square.stack"
		case .artists: return "music.mic"
		case .genres: return "guitars"
		case .years: return "calendar"
		case .songs: return "music.note"
		}
	}
}

enum ImmersiveAlbumSort: String, CaseIterable {
	case title
	case artist
	case year
	case added

	var title: String {
		switch self {
		case .title: return NSLocalizedString("Title", comment: "Immersive album sort")
		case .artist: return NSLocalizedString("Artist", comment: "Immersive album sort")
		case .year: return NSLocalizedString("Year", comment: "Immersive album sort")
		case .added: return NSLocalizedString("Recently Added", comment: "Immersive album sort")
		}
	}
}

/// A page of the browser.
enum ImmersiveBrowserLevel {
	case category(ImmersiveCategory)
	case folder(URL)
	case album(String) // album id
	case artist(String) // artist name
	case genre(String)
	case year(String)
	/// Results for the words, from the whole library.
	case search(String)

	var isSearch: Bool {
		if case .search = self { return true }
		return false
	}
}

struct ImmersiveTile {
	enum Style {
		case square
		case circle
		case mosaic
	}

	let title: String
	let subtitle: String
	let style: Style
	let artworkURLs: [URL]
	let placeholderSymbol: String
	let target: ImmersiveBrowserLevel?
	/// What the play button plays, worked out when it is pressed.
	let playURLs: () -> [URL]
	/// Whether a folder among them is listed and sorted by the playlist
	/// loader: one the library doesn't know.
	let sortsWhenPlayed: Bool
}

struct ImmersiveRow {
	let url: URL
	let number: String
	let title: String
	let subtitle: String
	/// The songs that play when this one is double-clicked, in order.
	let context: () -> [URL]
}

struct ImmersiveHeader {
	let kind: String
	let title: String
	let subtitle: String
	let subtitleTarget: ImmersiveBrowserLevel?
	let detail: String
	let artworkURL: URL?
	let circular: Bool
	let placeholderSymbol: String
	let playURLs: [URL]
}

struct ImmersivePageContent {
	var title = ""
	var subtitle = ""
	var header: ImmersiveHeader?
	var tiles: [ImmersiveTile] = []
	var rows: [ImmersiveRow] = []
	/// Shown as "Play All" beside the title (genres and years).
	var playAll: [URL] = []
}

@MainActor
protocol ImmersiveThemable: AnyObject {
	func apply(_ palette: ImmersivePalette)
}

// MARK: - Browser

final class ImmersiveBrowserView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
	private enum Section: Int, CaseIterable {
		case header
		case tiles
		case rows
	}

	private enum Transition {
		case none
		case push
		case pop
		case fade
	}

	static let tileSizeKey = "immersiveTileSize"
	static let albumSortKey = "immersiveAlbumSort"
	private static let tileSizeRange: ClosedRange<Double> = 120...320

	/// Plays URLs: (urls, let the loader sort them, the song to start at).
	var onPlay: (([URL], Bool, URL?) -> Void)?
	/// Plays these songs shuffled.
	var onShuffle: (([URL]) -> Void)?
	var onPlayPause: (() -> Void)?
	/// Called when the page's category changes, so the rail follows.
	var onCategoryChange: ((ImmersiveCategory) -> Void)?
	/// Called when Back leaves the library search results.
	var onLibrarySearchLeft: (() -> Void)?

	private let collectionView = ImmersiveCollectionView()
	private let scrollView = NSScrollView()
	private let titleArea = NSView()
	private let backButton = ImmersiveIconButton(symbol: "chevron.left", pointSize: 13, weight: .bold,
	                                             toolTip: NSLocalizedString("Back (⌘[)", comment: "Immersive back button"))
	private let titleField = NSTextField(labelWithString: "")
	private let subtitleField = NSTextField(labelWithString: "")
	private let playAllButton = ImmersivePillButton(title: NSLocalizedString("Play All", comment: "Immersive play all button"), symbol: "play.fill", primary: false)
	private let optionsButton = ImmersiveIconButton(symbol: "ellipsis", pointSize: 14, weight: .bold,
	                                                toolTip: NSLocalizedString("View options", comment: "Immersive view options button"))
	private let emptyField = NSTextField(wrappingLabelWithString: "")

	private var stack: [ImmersiveBrowserLevel] = [.category(.albums)]
	private var scrollOffsets: [CGFloat] = []
	/// The library and music folder the page was built from.
	private var builtGeneration = -1
	private var builtRoot: URL?
	private var content = ImmersivePageContent()
	private var shownTiles: [ImmersiveTile] = []
	private var shownRows: [ImmersiveRow] = []
	private var filterText = ""
	private var palette = ImmersiveThemeManager.shared.palette
	private var lastLayoutWidth: CGFloat = 0
	private var entranceStart: CFTimeInterval = 0
	private var entranceCount = 0
	private var tilesHaveSubtitles = true
	/// Goes up each time another page is shown, so that the second click of a
	/// double-click on a tile is not taken for a click on the page it opened.
	private(set) var pageSerial = 0
	/// Called when moving to another page drops the page filter.
	var onFilterCleared: (() -> Void)?
	private lazy var audioExtensions = ImmersiveLibraryScanner.audioExtensions()

	/// The playing song's path, marked in the song lists.
	var playingPath: String? {
		didSet {
			guard playingPath != oldValue else { return }
			for item in collectionView.visibleItems() {
				if let row = item as? ImmersiveRowItem {
					row.isPlaying = row.path != nil && row.path == playingPath
				}
			}
		}
	}

	var category: ImmersiveCategory {
		if case let .category(category)? = stack.first {
			return category
		}
		return .albums
	}

	/// Kept here, not read from the defaults each time: the layout asks for
	/// it once per tile.
	private lazy var storedTileSize: Double = {
		let stored = UserDefaults.standard.double(forKey: Self.tileSizeKey)
		return stored > 0 ? min(max(stored, Self.tileSizeRange.lowerBound), Self.tileSizeRange.upperBound) : 176
	}()

	private var tileSize: Double {
		get { storedTileSize }
		set {
			storedTileSize = min(max(newValue, Self.tileSizeRange.lowerBound), Self.tileSizeRange.upperBound)
			UserDefaults.standard.set(storedTileSize, forKey: Self.tileSizeKey)
		}
	}

	private var albumSort: ImmersiveAlbumSort {
		get { ImmersiveAlbumSort(rawValue: UserDefaults.standard.string(forKey: Self.albumSortKey) ?? "") ?? .title }
		set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.albumSortKey) }
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setUp()
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	private func setUp() {
		wantsLayer = true

		for view in [titleArea, scrollView, emptyField] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			addSubview(view)
		}
		titleArea.wantsLayer = true
		for view in [backButton, titleField, subtitleField, playAllButton, optionsButton] as [NSView] {
			view.translatesAutoresizingMaskIntoConstraints = false
			titleArea.addSubview(view)
		}

		backButton.target = self
		backButton.action = #selector(goBack(_:))
		optionsButton.target = self
		optionsButton.action = #selector(showOptions(_:))
		playAllButton.target = self
		playAllButton.action = #selector(playAll(_:))

		titleField.lineBreakMode = .byTruncatingTail
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		subtitleField.font = ImmersiveFont.rounded(12.5, .medium)
		subtitleField.lineBreakMode = .byTruncatingTail
		subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		emptyField.alignment = .center
		emptyField.font = ImmersiveFont.rounded(14, .medium)
		emptyField.isHidden = true

		let backWidth = backButton.widthAnchor.constraint(equalToConstant: 30)
		NSLayoutConstraint.activate([
			titleArea.topAnchor.constraint(equalTo: topAnchor),
			titleArea.leadingAnchor.constraint(equalTo: leadingAnchor),
			titleArea.trailingAnchor.constraint(equalTo: trailingAnchor),
			titleArea.heightAnchor.constraint(equalToConstant: 62),

			backButton.leadingAnchor.constraint(equalTo: titleArea.leadingAnchor, constant: 22),
			backButton.centerYAnchor.constraint(equalTo: titleField.centerYAnchor),
			backWidth,
			backButton.heightAnchor.constraint(equalToConstant: 30),

			titleField.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 6),
			titleField.topAnchor.constraint(equalTo: titleArea.topAnchor, constant: 4),
			titleField.trailingAnchor.constraint(lessThanOrEqualTo: playAllButton.leadingAnchor, constant: -12),
			subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor, constant: 1),
			subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 0),
			subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: playAllButton.leadingAnchor, constant: -12),

			optionsButton.trailingAnchor.constraint(equalTo: titleArea.trailingAnchor, constant: -22),
			optionsButton.centerYAnchor.constraint(equalTo: titleField.centerYAnchor, constant: 6),
			optionsButton.widthAnchor.constraint(equalToConstant: 30),
			optionsButton.heightAnchor.constraint(equalToConstant: 30),
			playAllButton.trailingAnchor.constraint(equalTo: optionsButton.leadingAnchor, constant: -8),
			playAllButton.centerYAnchor.constraint(equalTo: optionsButton.centerYAnchor),

			scrollView.topAnchor.constraint(equalTo: titleArea.bottomAnchor),
			scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
			scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
			scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

			emptyField.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
			emptyField.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor, constant: -30),
			emptyField.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
		])
		backWidthConstraint = backWidth

		let layout = NSCollectionViewFlowLayout()
		layout.scrollDirection = .vertical
		collectionView.collectionViewLayout = layout
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.isSelectable = true
		collectionView.allowsMultipleSelection = false
		collectionView.backgroundColors = [.clear]
		collectionView.browser = self
		collectionView.register(ImmersiveHeaderItem.self, forItemWithIdentifier: ImmersiveHeaderItem.identifier)
		collectionView.register(ImmersiveTileItem.self, forItemWithIdentifier: ImmersiveTileItem.identifier)
		collectionView.register(ImmersiveRowItem.self, forItemWithIdentifier: ImmersiveRowItem.identifier)

		scrollView.documentView = collectionView
		scrollView.drawsBackground = false
		scrollView.hasVerticalScroller = true
		scrollView.autohidesScrollers = true
		scrollView.wantsLayer = true
		scrollView.contentView.drawsBackground = false
		// The clip view narrows when a scroll bar appears ("Show scroll bars:
		// Always", or a mouse connected) without this view changing size.
		scrollView.contentView.postsFrameChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(clipViewFrameDidChange(_:)),
		                                       name: NSView.frameDidChangeNotification, object: scrollView.contentView)
		hoverTracker = PointerHoverTracker(scrollView: scrollView, itemAt: { [weak self] point in
			guard let self else { return nil }
			let place = self.collectionView.convert(point, from: nil)
			guard let indexPath = self.collectionView.indexPathForItem(at: place) else { return nil }
			return self.collectionView.item(at: indexPath) as? PointerHoverable
		}, visibleItems: { [weak self] in
			self?.collectionView.visibleItems().compactMap { $0 as? PointerHoverable } ?? []
		})

		let restored = ImmersiveCategory(rawValue: UserDefaults.standard.string(forKey: "immersiveCategory") ?? "") ?? .albums
		stack = startStack(for: restored)
		scrollOffsets = Array(repeating: 0, count: stack.count)
		apply(palette)
	}

	/// A category's first page. Folders opens in the start folder chosen
	/// with "Open Here at Startup", with the folders above it behind Back.
	private func startStack(for category: ImmersiveCategory) -> [ImmersiveBrowserLevel] {
		var levels: [ImmersiveBrowserLevel] = [.category(category)]
		guard category == .folders, let root = ImmersiveLibrary.rootURL,
		      let components = FileTreeStartFolder.components(inside: root) else { return levels }
		var url = root
		for component in components {
			url = url.appendingPathComponent(component, isDirectory: true)
			levels.append(.folder(url))
		}
		return levels
	}

	private var backWidthConstraint: NSLayoutConstraint?

	// Re-fit the columns whenever the room for them changes: the window is
	// resized, or a scroll bar appears or goes. A scroll bar appears just
	// after a long page is shown, once its contents are known, so without
	// the second the tiles keep the width they had without it, one column
	// fewer fits, and the flow layout spreads them apart.
	override func layout() {
		super.layout()
		refitColumns()
	}

	@objc private func clipViewFrameDidChange(_ notification: Notification) {
		refitColumns()
	}

	/// Lights the tile or row under the pointer.
	private var hoverTracker: PointerHoverTracker?

	private func refitColumns() {
		// Both the layout width and the margin kept for the scroll bar.
		let width = contentWidth * 4096 + rightInset
		if abs(width - lastLayoutWidth) > 0.5 {
			lastLayoutWidth = width
			collectionView.collectionViewLayout?.invalidateLayout()
			hoverTracker?.itemsDidMove()
		}
	}

	// MARK: Theme

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		titleField.textColor = palette.text
		subtitleField.textColor = palette.secondaryText
		emptyField.textColor = palette.secondaryText
		backButton.apply(palette)
		optionsButton.apply(palette)
		playAllButton.apply(palette)
		for item in collectionView.visibleItems() {
			(item as? ImmersiveThemable)?.apply(palette)
		}
	}

	// MARK: Navigation

	func show(category: ImmersiveCategory) {
		UserDefaults.standard.set(category.rawValue, forKey: "immersiveCategory")
		filterText = ""
		let levels = startStack(for: category)
		show(levels, offsets: Array(repeating: 0, count: levels.count), transition: .fade)
	}

	func open(_ level: ImmersiveBrowserLevel) {
		saveScrollOffset()
		clearFilter()
		show(stack + [level], offsets: scrollOffsets + [0], transition: .push)
	}

	/// The words typed to filter a page apply to that page alone: they are
	/// dropped on the way to another, or an album opened from a filtered
	/// list would show none of its songs.
	private func clearFilter() {
		guard !filterText.isEmpty else { return }
		filterText = ""
		onFilterCleared?()
	}

	/// Gives the keyboard to the list.
	func focusList() {
		window?.makeFirstResponder(collectionView)
	}

	/// Opens the album holding `path`, from the Albums category.
	func revealAlbum(containing path: String) {
		guard let album = ImmersiveLibrary.shared.album(containing: path) else { return }
		UserDefaults.standard.set(ImmersiveCategory.albums.rawValue, forKey: "immersiveCategory")
		filterText = ""
		show([.category(.albums), .album(album.id)], offsets: [0, 0], transition: .push)
		onCategoryChange?(.albums)
	}

	@objc func goBack(_ sender: Any?) {
		guard stack.count > 1 else { return }
		let leaving = stack.last
		clearFilter()
		show(Array(stack.dropLast()), offsets: Array(scrollOffsets.dropLast()), transition: .pop)
		if leaving?.isSearch == true {
			onLibrarySearchLeft?()
		}
	}

	/// Shows the library's results for `text` on a page of their own, over
	/// the page the search started from; Back returns to it. Typing again
	/// replaces the results, even from a page opened from them.
	func searchLibrary(_ text: String) {
		let query = text.trimmingCharacters(in: .whitespaces)
		guard !query.isEmpty else {
			endLibrarySearch()
			return
		}
		filterText = ""
		if let index = stack.firstIndex(where: { $0.isSearch }) {
			let isOnTop = index == stack.count - 1
			show(Array(stack.prefix(index)) + [.search(query)], offsets: Array(scrollOffsets.prefix(index)) + [0],
			     transition: isOnTop ? .none : .fade)
		} else {
			saveScrollOffset()
			show(stack + [.search(query)], offsets: scrollOffsets + [0], transition: .push)
		}
	}

	/// Leaves the library search results, back to the page it started from.
	func endLibrarySearch() {
		guard let index = stack.firstIndex(where: { $0.isSearch }), index > 0 else { return }
		show(Array(stack.prefix(index)), offsets: Array(scrollOffsets.prefix(index)), transition: .pop)
	}

	/// The library changed: rebuild the page in place.
	func reload() {
		// Pages of another music folder's folders are gone: back to the
		// category's first page.
		if ImmersiveLibrary.rootURL != builtRoot, builtRoot != nil, case .category(let category)? = stack.first,
		   stack.contains(where: { if case .folder = $0 { return true } else { return false } }) {
			let levels = startStack(for: category)
			show(levels, offsets: Array(repeating: 0, count: levels.count), transition: .none)
			return
		}
		show(stack, offsets: scrollOffsets, transition: .none, keepScroll: true)
	}

	/// As `reload`, but only if something it shows may have changed: the
	/// library, the music folder, or the folder a Folders page lists.
	func reloadIfStale() {
		let showsFolder: Bool
		if case .folder? = stack.last { showsFolder = true } else { showsFolder = false }
		guard showsFolder || ImmersiveLibrary.shared.generation != builtGeneration || ImmersiveLibrary.rootURL != builtRoot else { return }
		reload()
	}

	func setFilter(_ text: String) {
		filterText = text.trimmingCharacters(in: .whitespaces)
		applyFilter()
		collectionView.reloadData()
		updateEmptyState()
		hoverTracker?.itemsDidMove()
	}

	private func saveScrollOffset() {
		guard !scrollOffsets.isEmpty else { return }
		scrollOffsets[scrollOffsets.count - 1] = scrollView.contentView.bounds.origin.y
	}

	private func show(_ newStack: [ImmersiveBrowserLevel], offsets: [CGFloat], transition: Transition, keepScroll: Bool = false) {
		if !keepScroll {
			pageSerial &+= 1
		}
		let keptOffset = scrollView.contentView.bounds.origin.y
		stack = newStack
		scrollOffsets = offsets
		builtGeneration = ImmersiveLibrary.shared.generation
		builtRoot = ImmersiveLibrary.rootURL
		content = buildContent(for: newStack.last ?? .category(.albums))
		applyFilter()
		updateTitleArea(animated: transition != .none)

		switch transition {
		case .push, .pop:
			let slide = CATransition()
			slide.type = .push
			slide.subtype = transition == .push ? .fromRight : .fromLeft
			slide.duration = 0.34
			slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
			scrollView.layer?.add(slide, forKey: "page")
		case .fade:
			entranceStart = CACurrentMediaTime()
			entranceCount = 0
		case .none:
			break
		}

		collectionView.reloadData()
		updateEmptyState()
		collectionView.layoutSubtreeIfNeeded()
		let offset: CGFloat = keepScroll ? keptOffset : (transition == .pop ? (offsets.last ?? 0) : 0)
		scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
		scrollView.reflectScrolledClipView(scrollView.contentView)
		hoverTracker?.itemsDidMove()
	}

	private func updateTitleArea(animated: Bool) {
		if animated {
			let fade = CATransition()
			fade.type = .fade
			fade.duration = 0.25
			titleArea.layer?.add(fade, forKey: "title")
		}
		let isRoot = stack.count <= 1
		titleField.font = isRoot ? ImmersiveFont.rounded(28, .bold) : ImmersiveFont.rounded(20, .bold)
		titleField.stringValue = content.title
		subtitleField.stringValue = content.subtitle
		backButton.isHidden = isRoot
		backWidthConstraint?.constant = isRoot ? 0 : 30
		playAllButton.isHidden = content.playAll.isEmpty
	}

	private func updateEmptyState() {
		let empty = shownTiles.isEmpty && shownRows.isEmpty && content.header == nil
		emptyField.isHidden = !empty
		guard empty else { return }
		let library = ImmersiveLibrary.shared
		if case .search(let query)? = stack.last {
			emptyField.stringValue = library.snapshot.tracks.isEmpty && library.isScanning
				? NSLocalizedString("Reading your music folder…\nSearch again when the first scan finishes.", comment: "Immersive library search during first scan")
				: String(format: NSLocalizedString("Nothing in your library matches “%@”.", comment: "Immersive empty library search"), query)
		} else if !filterText.isEmpty {
			emptyField.stringValue = String(format: NSLocalizedString("Nothing on this page matches “%@”.\nSwitch the search to Library (⇧⌘F) to look everywhere.", comment: "Immersive empty search"), filterText)
		} else if case .category(let category)? = stack.last, category != .folders, library.snapshot.tracks.isEmpty {
			emptyField.stringValue = library.isScanning
				? NSLocalizedString("Reading your music folder…\nAlbums appear here as soon as the first scan finishes.", comment: "Immersive first scan")
				: NSLocalizedString("No songs found in the music folder.\nChoose it in the file browser of the classic view.", comment: "Immersive empty library")
		} else if case .category(.folders)? = stack.last, ImmersiveLibrary.rootURL == nil {
			emptyField.stringValue = NSLocalizedString("No music folder is chosen.\nChoose it in the file browser of the classic view.", comment: "Immersive: no root folder")
		} else if case .folder? = stack.last {
			emptyField.stringValue = NSLocalizedString("This folder is empty.", comment: "Immersive empty page")
		} else if case .category(.folders)? = stack.last {
			emptyField.stringValue = NSLocalizedString("This folder is empty.", comment: "Immersive empty page")
		} else {
			// An album, artist, genre or year that a rescan no longer found.
			emptyField.stringValue = NSLocalizedString("This is no longer in your library.", comment: "Immersive: page of something removed")
		}
	}

	// MARK: Content

	private func buildContent(for level: ImmersiveBrowserLevel) -> ImmersivePageContent {
		let snapshot = ImmersiveLibrary.shared.snapshot
		var page = ImmersivePageContent()
		switch level {
		case .category(let category):
			page.title = category.title
			switch category {
			case .folders:
				if let root = ImmersiveLibrary.rootURL {
					page = folderContent(root)
					page.title = category.title
					page.header = nil
				}
			case .albums:
				let albums = sortedAlbums(snapshot.albums)
				page.tiles = albums.map { albumTile($0) }
				page.subtitle = countText(albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums"))
			case .artists:
				page.tiles = snapshot.artists.map { artist in
					ImmersiveTile(title: artist.name,
					              subtitle: countText(artist.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums")),
					              style: .circle,
					              artworkURLs: artist.albums.prefix(1).map(\.artworkURL),
					              placeholderSymbol: "music.mic",
					              target: .artist(artist.name),
					              playURLs: { artist.albums.flatMap { $0.tracks.map(\.url) } },
					              sortsWhenPlayed: false)
				}
				page.subtitle = countText(snapshot.artists.count, NSLocalizedString("%ld artists", comment: "Immersive: number of artists"))
			case .genres:
				page.tiles = snapshot.genres.map { group in groupTile(group, level: .genre(group.name)) }
				page.subtitle = countText(snapshot.genres.count, NSLocalizedString("%ld genres", comment: "Immersive: number of genres"))
			case .years:
				page.tiles = snapshot.years.map { group in groupTile(group, level: .year(group.name)) }
				page.subtitle = countText(snapshot.years.count, NSLocalizedString("%ld years", comment: "Immersive: number of years"))
			case .songs:
				let tracks = snapshot.tracksByTitle
				page.rows = tracks.map { track in
					let subtitle = [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — ")
					return ImmersiveRow(url: track.url, number: "", title: track.title, subtitle: subtitle) {
						ImmersiveLibrary.shared.album(containing: track.path)?.tracks.map(\.url) ?? [track.url]
					}
				}
				page.subtitle = countText(tracks.count, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))
			}

		case .folder(let url):
			page = folderContent(url)

		case .album(let id):
			guard let album = ImmersiveLibrary.shared.album(id: id) else { break }
			page.title = album.title
			page.subtitle = album.artist
			let details = [album.year > 0 ? String(album.year) : nil,
			               album.genre.isEmpty ? nil : album.genre,
			               countText(album.tracks.count, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))].compactMap { $0 }
			page.header = ImmersiveHeader(kind: NSLocalizedString("ALBUM", comment: "Immersive album page label"),
			                              title: album.title,
			                              subtitle: album.artist,
			                              subtitleTarget: .artist(album.artist),
			                              detail: details.joined(separator: "  ·  "),
			                              artworkURL: album.artworkURL,
			                              circular: false,
			                              placeholderSymbol: "square.stack",
			                              playURLs: album.tracks.map(\.url))
			let urls = album.tracks.map(\.url)
			let showsDisc = Set(album.tracks.map(\.disc)).count > 1
			page.rows = album.tracks.enumerated().map { index, track in
				let number: String
				if track.track > 0 {
					number = showsDisc && track.disc > 0 ? "\(track.disc).\(track.track)" : "\(track.track)"
				} else {
					number = "\(index + 1)"
				}
				let subtitle = track.artist.caseInsensitiveCompare(album.artist) == .orderedSame ? "" : track.artist
				return ImmersiveRow(url: track.url, number: number, title: track.title, subtitle: subtitle) { urls }
			}

		case .artist(let name):
			guard let artist = ImmersiveLibrary.shared.artist(named: name) else { break }
			page.title = artist.name
			page.subtitle = countText(artist.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums"))
			page.header = ImmersiveHeader(kind: NSLocalizedString("ARTIST", comment: "Immersive artist page label"),
			                              title: artist.name,
			                              subtitle: "",
			                              subtitleTarget: nil,
			                              detail: countText(artist.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums")) + "  ·  " +
			                              	countText(artist.trackCount, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)")),
			                              artworkURL: artist.albums.first?.artworkURL,
			                              circular: true,
			                              placeholderSymbol: "music.mic",
			                              playURLs: artist.albums.flatMap { $0.tracks.map(\.url) })
			page.tiles = artist.albums.map { album in
				var tile = albumTile(album)
				tile = ImmersiveTile(title: tile.title, subtitle: album.year > 0 ? String(album.year) : "",
				                     style: tile.style, artworkURLs: tile.artworkURLs, placeholderSymbol: tile.placeholderSymbol,
				                     target: tile.target, playURLs: tile.playURLs, sortsWhenPlayed: false)
				return tile
			}

		case .genre(let name):
			if let group = snapshot.genres.first(where: { $0.name == name }) {
				page = groupPage(group)
			}

		case .search(let query):
			page = searchContent(query, in: snapshot)

		case .year(let name):
			if let group = snapshot.years.first(where: { $0.name == name }) {
				page = groupPage(group)
			}
		}
		return page
	}

	private func albumTile(_ album: LibraryAlbum) -> ImmersiveTile {
		ImmersiveTile(title: album.title,
		              subtitle: album.artist,
		              style: .square,
		              artworkURLs: [album.artworkURL],
		              placeholderSymbol: "square.stack",
		              target: .album(album.id),
		              playURLs: { album.tracks.map(\.url) },
		              sortsWhenPlayed: false)
	}

	private func groupTile(_ group: LibraryGroup, level: ImmersiveBrowserLevel) -> ImmersiveTile {
		ImmersiveTile(title: group.name,
		              subtitle: countText(group.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums")),
		              style: .mosaic,
		              artworkURLs: group.albums.prefix(4).map(\.artworkURL),
		              placeholderSymbol: "square.stack",
		              target: level,
		              playURLs: { group.albums.flatMap { $0.tracks.map(\.url) } },
		              sortsWhenPlayed: false)
	}

	private func groupPage(_ group: LibraryGroup) -> ImmersivePageContent {
		var page = ImmersivePageContent()
		page.title = group.name
		let songs = group.albums.reduce(0) { $0 + $1.tracks.count }
		page.subtitle = countText(group.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums")) + "  ·  " + countText(songs, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))
		page.tiles = group.albums.map { albumTile($0) }
		page.playAll = group.albums.flatMap { $0.tracks.map(\.url) }
		return page
	}

	/// The library's names as they are matched: lower case, without accents,
	/// one string per artist, album, song and folder. Worked out once per
	/// library change, not on every keystroke.
	private struct SearchIndex {
		let generation: Int
		let artistKeys: [String]
		let albumKeys: [String]
		let trackKeys: [String]
		/// Folders holding songs and the folders above them, by name.
		let folders: [(path: String, key: String)]
	}

	private var searchIndex: SearchIndex?

	private static func searchKey(_ text: String) -> String {
		text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
	}

	private func currentSearchIndex(for snapshot: LibrarySnapshot) -> SearchIndex {
		let generation = ImmersiveLibrary.shared.generation
		if let searchIndex, searchIndex.generation == generation {
			return searchIndex
		}
		var folderPaths = Set<String>()
		let rootPath = ImmersiveLibrary.rootURL?.standardizedFileURL.path ?? "/"
		let rootLength = rootPath.utf8.count
		for track in snapshot.tracks {
			var path = track.folderPath
			while path.utf8.count > rootLength, path.hasPrefix(rootPath), folderPaths.insert(path).inserted {
				path = (path as NSString).deletingLastPathComponent
			}
		}
		let folders = folderPaths
			.map { (path: $0, name: ($0 as NSString).lastPathComponent) }
			.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
			.map { (path: $0.path, key: Self.searchKey($0.name)) }
		let index = SearchIndex(
			generation: generation,
			artistKeys: snapshot.artists.map { Self.searchKey($0.name) },
			albumKeys: snapshot.albums.map { Self.searchKey([$0.title, $0.artist, $0.year > 0 ? String($0.year) : ""].joined(separator: "\n")) },
			trackKeys: snapshot.tracks.map { Self.searchKey([$0.title, $0.artist, $0.albumArtist, $0.album].joined(separator: "\n")) },
			folders: folders)
		searchIndex = index
		return index
	}

	/// Every artist, album, folder and song matching all of the words, each
	/// word in any of its names, ignoring case, accents and character width.
	private func searchContent(_ query: String, in snapshot: LibrarySnapshot) -> ImmersivePageContent {
		var page = ImmersivePageContent()
		page.title = String(format: NSLocalizedString("“%@”", comment: "Immersive library search page title"), query)
		let index = currentSearchIndex(for: snapshot)
		let words = Self.searchKey(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
		func matches(_ key: String) -> Bool {
			words.allSatisfy { key.contains($0) }
		}

		let artists = zip(snapshot.artists, index.artistKeys).filter { matches($0.1) }.map(\.0)
		let albums = zip(snapshot.albums, index.albumKeys).filter { matches($0.1) }.map(\.0)
		let tracks = zip(snapshot.tracks, index.trackKeys).filter { matches($0.1) }.map(\.0)
		let folders = index.folders.filter { matches($0.key) }.map(\.path)

		let artistLimit = 40, albumLimit = 120, folderLimit = 60, songLimit = 400
		page.tiles = artists.prefix(artistLimit).map { artist in
			ImmersiveTile(title: artist.name,
			              subtitle: NSLocalizedString("Artist", comment: "Immersive search result kind") + " · " +
			              	countText(artist.albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums")),
			              style: .circle,
			              artworkURLs: artist.albums.prefix(1).map(\.artworkURL),
			              placeholderSymbol: "music.mic",
			              target: .artist(artist.name),
			              playURLs: { artist.albums.flatMap { $0.tracks.map(\.url) } },
			              sortsWhenPlayed: false)
		}
		page.tiles += albums.prefix(albumLimit).map { albumTile($0) }
		page.tiles += folders.prefix(folderLimit).map { path in
			let url = URL(fileURLWithPath: path, isDirectory: true)
			return ImmersiveTile(title: url.lastPathComponent,
			                     subtitle: NSLocalizedString("Folder", comment: "Immersive search result kind") + " · " +
			                     	url.deletingLastPathComponent().lastPathComponent,
			                     style: .square, artworkURLs: [url], placeholderSymbol: "folder",
			                     target: .folder(url), playURLs: { [url] }, sortsWhenPlayed: true)
		}
		let shownTracks = Array(tracks.prefix(songLimit))
		page.rows = shownTracks.map { track in
			let subtitle = [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — ")
			return ImmersiveRow(url: track.url, number: "", title: track.title, subtitle: subtitle) {
				ImmersiveLibrary.shared.album(containing: track.path)?.tracks.map(\.url) ?? [track.url]
			}
		}
		page.playAll = shownTracks.map(\.url)

		var parts = [NSLocalizedString("In the whole library", comment: "Immersive library search page subtitle")]
		if !artists.isEmpty { parts.append(countText(artists.count, NSLocalizedString("%ld artists", comment: "Immersive: number of artists"))) }
		if !albums.isEmpty { parts.append(countText(albums.count, NSLocalizedString("%ld albums", comment: "Immersive: number of albums"))) }
		if !folders.isEmpty { parts.append(countText(folders.count, NSLocalizedString("%ld folders", comment: "Immersive: number of folders"))) }
		if !tracks.isEmpty { parts.append(countText(tracks.count, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))) }
		if artists.count > artistLimit || albums.count > albumLimit || folders.count > folderLimit || tracks.count > songLimit {
			parts.append(NSLocalizedString("type more to narrow it down", comment: "Immersive library search: too many results"))
		}
		page.subtitle = parts.joined(separator: "  ·  ")
		return page
	}

	private func folderContent(_ folder: URL) -> ImmersivePageContent {
		var page = ImmersivePageContent()
		page.title = folder.lastPathComponent
		// Through the sandbox broker, like every other read of the user's files.
		let broker = SandboxBroker.shared()
		let access = broker.beginFolderAccess(folder)
		defer { broker.endFolderAccess(access) }
		let items = (try? FileManager.default.contentsOfDirectory(at: folder,
		                                                          includingPropertiesForKeys: [.isDirectoryKey],
		                                                          options: [.skipsHiddenFiles])) ?? []
		let sorted = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
		var subfolders: [URL] = []
		var songs: [URL] = []
		for item in sorted {
			if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
				subfolders.append(item)
			} else if audioExtensions.contains(item.pathExtension.lowercased()) {
				songs.append(item)
			}
		}

		page.tiles = subfolders.map { subfolder in
			ImmersiveTile(title: subfolder.lastPathComponent, subtitle: "", style: .square,
			              artworkURLs: [subfolder], placeholderSymbol: "folder",
			              target: .folder(subfolder), playURLs: { [subfolder] }, sortsWhenPlayed: true)
		}

		let tracks = ImmersiveLibrary.shared.snapshot.tracksByPath
		// Songs in disc and track order, as an album page shows them, when
		// every one has a track number; otherwise in file-name order.
		let ordered = Self.inPlayOrder(songs.map { ($0, tracks[$0.standardizedFileURL.path]) })
		let urls = ordered.map { $0.0 }
		// Disc numbers too when the folder holds several discs, or the
		// second disc's numbers start again from 1 under the first's.
		let showsDisc = Set(ordered.compactMap { $0.1?.disc }.filter { $0 > 0 }).count > 1
		page.rows = ordered.enumerated().map { index, pair in
			let (url, track) = pair
			let number: String
			if let track, track.track > 0 {
				number = showsDisc && track.disc > 0 ? "\(track.disc).\(track.track)" : "\(track.track)"
			} else {
				number = "\(index + 1)"
			}
			return ImmersiveRow(url: url, number: number,
			                    title: track?.title ?? url.deletingPathExtension().lastPathComponent,
			                    subtitle: track?.artist ?? "") { urls }
		}

		var parts: [String] = []
		if !subfolders.isEmpty { parts.append(countText(subfolders.count, NSLocalizedString("%ld folders", comment: "Immersive: number of folders"))) }
		if !songs.isEmpty { parts.append(countText(songs.count, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))) }
		page.subtitle = parts.joined(separator: "  ·  ")

		if !songs.isEmpty {
			let first = ordered.first?.1
			let details = [first.flatMap { $0.year > 0 ? String($0.year) : nil }, countText(songs.count, NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"))].compactMap { $0 }
			let artist = first.map { $0.albumArtist.isEmpty ? $0.artist : $0.albumArtist } ?? ""
			page.header = ImmersiveHeader(kind: NSLocalizedString("FOLDER", comment: "Immersive folder page label"),
			                              title: first.map { $0.album.isEmpty ? folder.lastPathComponent : $0.album } ?? folder.lastPathComponent,
			                              subtitle: artist.isEmpty ? folder.deletingLastPathComponent().lastPathComponent : artist,
			                              subtitleTarget: ImmersiveLibrary.shared.artist(named: artist) != nil ? .artist(artist) : nil,
			                              detail: details.joined(separator: "  ·  "),
			                              artworkURL: folder,
			                              circular: false,
			                              placeholderSymbol: "folder",
			                              playURLs: urls)
		}
		return page
	}

	private func sortedAlbums(_ albums: [LibraryAlbum]) -> [LibraryAlbum] {
		switch albumSort {
		case .title:
			return albums
		case .artist:
			return albums.sorted { a, b in
				let order = LibrarySnapshot.sortName(a.artist).localizedStandardCompare(LibrarySnapshot.sortName(b.artist))
				if order != .orderedSame { return order == .orderedAscending }
				return a.year < b.year
			}
		case .year:
			return albums.sorted { a, b in
				if a.year != b.year { return a.year > b.year }
				return a.title.localizedStandardCompare(b.title) == .orderedAscending
			}
		case .added:
			return albums.sorted { $0.added > $1.added }
		}
	}

	/// "1 album", "12 albums": the catalog has the singular and plural.
	private func countText(_ count: Int, _ format: String) -> String {
		String.localizedStringWithFormat(format, count)
	}

	private func applyFilter() {
		// Room for a second line under the tiles only when one has it, so
		// folder pages don't leave a blank line under every name.
		tilesHaveSubtitles = content.tiles.contains { !$0.subtitle.isEmpty }
		guard !filterText.isEmpty else {
			shownTiles = content.tiles
			shownRows = content.rows
			return
		}
		let needle = filterText
		func matches(_ strings: String...) -> Bool {
			strings.contains { $0.localizedCaseInsensitiveContains(needle) }
		}
		// An artist's, genre's or year's second line is a count ("3 albums"), not a name.
		shownTiles = content.tiles.filter { $0.style == .square ? matches($0.title, $0.subtitle) : matches($0.title) }
		shownRows = content.rows.filter { matches($0.title, $0.subtitle) }
	}

	// MARK: Actions

	func activateTile(at index: Int) {
		guard shownTiles.indices.contains(index), let target = shownTiles[index].target else { return }
		open(target)
	}

	func playTile(at index: Int) {
		guard shownTiles.indices.contains(index) else { return }
		let tile = shownTiles[index]
		play(tile)
	}

	/// A folder plays as its songs, in the order its pages have them, put in
	/// order away from the main thread (a whole library takes a moment), or,
	/// when the library doesn't know it, as the folder, sorted by the loader.
	private func play(_ tile: ImmersiveTile) {
		guard tile.sortsWhenPlayed, case .folder(let folder)? = tile.target else {
			onPlay?(tile.playURLs(), tile.sortsWhenPlayed, nil)
			return
		}
		let tracks = ImmersiveLibrary.shared.snapshot.tracksByPath
		Task { [weak self] in
			let urls = await Task.detached(priority: .userInitiated) {
				Self.playOrder(ofFolder: folder, in: tracks)
			}.value
			self?.onPlay?(urls, urls.contains(where: \.hasDirectoryPath), nil)
		}
	}

	/// A folder's songs as its pages play them: each folder's own in disc
	/// and track order (see `inPlayOrder`), the folders one after another in
	/// Finder's order, the folder's own songs first. From the library's
	/// index, in memory: listing a large folder from disk took seconds. The
	/// index leaves out songs it hasn't read yet, and those that stop Cog
	/// when read. The folder itself when the index has none of its songs.
	nonisolated static func playOrder(ofFolder folder: URL, in tracks: [String: LibraryTrack]) -> [URL] {
		let path = folder.standardizedFileURL.path
		let prefix = path.hasSuffix("/") ? path : path + "/"
		var byFolder: [String: [LibraryTrack]] = [:]
		for (trackPath, track) in tracks where trackPath.hasPrefix(prefix) {
			byFolder[(trackPath as NSString).deletingLastPathComponent, default: []].append(track)
		}
		// As a folder, for the loader to sort.
		guard !byFolder.isEmpty else { return [URL(fileURLWithPath: path, isDirectory: true)] }
		// Split once each, not in every comparison.
		let folders = byFolder.keys.map { ($0, $0.split(separator: "/").map(String.init)) }.sorted { a, b in
			for (p, q) in zip(a.1, b.1) where p != q {
				return p.localizedStandardCompare(q) == .orderedAscending
			}
			return a.1.count < b.1.count
		}
		return folders.flatMap { folder -> [URL] in
			let songs = (byFolder[folder.0] ?? []).map { (($0.path as NSString).lastPathComponent, $0) }
				.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
			return inPlayOrder(songs.map { ($0.1.url, $0.1) }).map(\.0)
		}
	}

	/// Songs, in file-name order, in disc and track order instead, as an
	/// album page shows them, when every one has a track number.
	nonisolated static func inPlayOrder(_ songs: [(URL, LibraryTrack?)]) -> [(URL, LibraryTrack?)] {
		guard songs.allSatisfy({ ($0.1?.track ?? 0) > 0 }) else { return songs }
		return songs.enumerated().sorted { a, b in
			let ta = a.element.1, tb = b.element.1
			let keyA = (max(ta?.disc ?? 1, 1), ta?.track ?? 0), keyB = (max(tb?.disc ?? 1, 1), tb?.track ?? 0)
			return keyA != keyB ? keyA < keyB : a.offset < b.offset
		}.map(\.element)
	}

	func playRow(at index: Int) {
		guard shownRows.indices.contains(index) else { return }
		let row = shownRows[index]
		onPlay?(row.context(), false, row.url)
	}

	func playSelection() {
		guard let indexPath = collectionView.selectionIndexPaths.first, indexPath.section == Section.rows.rawValue else { return }
		playRow(at: indexPath.item)
	}

	func playPause() {
		onPlayPause?()
	}

	// MARK: Contextual menu

	/// The menu for the tile at `index`, or for the page when nil.
	func contextMenu(forTileAt index: Int?) -> NSMenu? {
		let menu = NSMenu()
		var folder: URL?
		if let index, shownTiles.indices.contains(index) {
			let tile = shownTiles[index]
			// The tile itself is kept, not its place: the page can be
			// rebuilt by a finished scan while the menu is open.
			menuTile = tile
			let play = NSMenuItem(title: NSLocalizedString("Play", comment: "Immersive tile menu"), action: #selector(playFromMenu(_:)), keyEquivalent: "")
			play.target = self
			menu.addItem(play)
			if case .folder(let url)? = tile.target {
				folder = url
			}
		} else if case .folder(let url)? = stack.last {
			folder = url
		}
		if let folder {
			if !menu.items.isEmpty {
				menu.addItem(.separator())
			}
			let start = NSMenuItem(title: NSLocalizedString("Open Here at Startup", comment: "Immersive folder menu"), action: #selector(toggleStartFolder(_:)), keyEquivalent: "")
			start.target = self
			start.representedObject = folder
			start.state = FileTreeStartFolder.isStartFolder(folder) ? .on : .off
			start.toolTip = NSLocalizedString("Folders opens inside this folder, here and in the classic view when Pinion starts. Choose it again to stop.", comment: "Immersive folder menu tooltip")
			menu.addItem(start)
			let finder = NSMenuItem(title: NSLocalizedString("Show in Finder", comment: "Immersive folder menu"), action: #selector(showInFinder(_:)), keyEquivalent: "")
			finder.target = self
			finder.representedObject = folder
			menu.addItem(finder)
		}
		return menu.items.isEmpty ? nil : menu
	}

	private var menuTile: ImmersiveTile?

	@objc private func playFromMenu(_ sender: NSMenuItem) {
		guard let tile = menuTile else { return }
		play(tile)
	}

	/// Down arrow with nothing selected selects the first song.
	func selectFirstRowIfNoneSelected() -> Bool {
		guard collectionView.selectionIndexPaths.isEmpty, !shownRows.isEmpty else { return false }
		let first = IndexPath(item: 0, section: Section.rows.rawValue)
		collectionView.selectItems(at: [first], scrollPosition: .nearestHorizontalEdge)
		return true
	}

	@objc private func toggleStartFolder(_ sender: NSMenuItem) {
		guard let url = sender.representedObject as? URL else { return }
		FileTreeStartFolder.path = FileTreeStartFolder.isStartFolder(url) ? nil : url.standardizedFileURL.path
	}

	@objc private func showInFinder(_ sender: NSMenuItem) {
		guard let url = sender.representedObject as? URL else { return }
		NSWorkspace.shared.activateFileViewerSelecting([url])
	}

	/// Where the browser is: its pages and how far each was scrolled, for a
	/// window made again to open where the last one was left. A library
	/// search is left out, as the search field starts empty.
	struct Place {
		fileprivate let stack: [ImmersiveBrowserLevel]
		fileprivate let offsets: [CGFloat]
	}

	var place: Place {
		var offsets = scrollOffsets
		if !offsets.isEmpty {
			offsets[offsets.count - 1] = scrollView.contentView.bounds.origin.y
		}
		let kept = stack.firstIndex(where: \.isSearch) ?? stack.count
		return Place(stack: Array(stack.prefix(kept)), offsets: Array(offsets.prefix(kept)))
	}

	func restore(_ place: Place) {
		guard !place.stack.isEmpty, place.stack.count == place.offsets.count else { return }
		show(place.stack, offsets: place.offsets, transition: .none)
		scrollView.contentView.scroll(to: NSPoint(x: 0, y: place.offsets.last ?? 0))
		scrollView.reflectScrolledClipView(scrollView.contentView)
		hoverTracker?.itemsDidMove()
	}

	/// The covers on the tiles shown, let go of while the window is put
	/// away (in Cog's own window, the mini player, or minimized) and shown
	/// again when it comes back, mostly from the artwork loader's cache.
	func releaseCovers() {
		for item in collectionView.visibleItems() {
			Self.artworkViews(in: item.view).forEach { $0.releaseCover() }
		}
	}

	func restoreCovers() {
		for item in collectionView.visibleItems() {
			Self.artworkViews(in: item.view).forEach { $0.restoreCover() }
		}
	}

	private static func artworkViews(in view: NSView) -> [ImmersiveArtworkView] {
		if let artwork = view as? ImmersiveArtworkView { return [artwork] }
		return view.subviews.flatMap { artworkViews(in: $0) }
	}

	func zoom(by magnification: CGFloat) {
		tileSize = tileSize * Double(1 + magnification)
		collectionView.collectionViewLayout?.invalidateLayout()
		hoverTracker?.itemsDidMove()
	}

	private func setTileSize(_ size: Double, animated: Bool) {
		tileSize = size
		if animated {
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.3
				context.allowsImplicitAnimation = true
				self.collectionView.animator().collectionViewLayout?.invalidateLayout()
				self.collectionView.layoutSubtreeIfNeeded()
			}
		} else {
			collectionView.collectionViewLayout?.invalidateLayout()
		}
		hoverTracker?.itemsDidMove()
	}

	@objc private func playAll(_ sender: Any?) {
		onPlay?(content.playAll, false, nil)
	}

	@objc private func showOptions(_ sender: NSButton) {
		let menu = NSMenu()
		let sizeHeading = NSMenuItem(title: NSLocalizedString("Tile Size", comment: "Immersive options menu heading"), action: nil, keyEquivalent: "")
		sizeHeading.isEnabled = false
		menu.addItem(sizeHeading)
		let sizes: [(String, Double)] = [
			(NSLocalizedString("Small", comment: "Immersive tile size"), 136),
			(NSLocalizedString("Medium", comment: "Immersive tile size"), 176),
			(NSLocalizedString("Large", comment: "Immersive tile size"), 236)
		]
		for (title, size) in sizes {
			let item = NSMenuItem(title: title, action: #selector(chooseTileSize(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = size
			item.state = abs(tileSize - size) < 12 ? .on : .off
			menu.addItem(item)
		}
		let pinchHint = NSMenuItem(title: NSLocalizedString("Pinch on the trackpad for any size", comment: "Immersive options menu hint"), action: nil, keyEquivalent: "")
		pinchHint.isEnabled = false
		menu.addItem(pinchHint)

		if category == .albums, stack.count == 1 {
			menu.addItem(.separator())
			let sortHeading = NSMenuItem(title: NSLocalizedString("Sort Albums By", comment: "Immersive options menu heading"), action: nil, keyEquivalent: "")
			sortHeading.isEnabled = false
			menu.addItem(sortHeading)
			for sort in ImmersiveAlbumSort.allCases {
				let item = NSMenuItem(title: sort.title, action: #selector(chooseAlbumSort(_:)), keyEquivalent: "")
				item.target = self
				item.representedObject = sort.rawValue
				item.state = sort == albumSort ? .on : .off
				menu.addItem(item)
			}
		}
		menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
	}

	@objc private func chooseTileSize(_ sender: NSMenuItem) {
		guard let size = sender.representedObject as? Double else { return }
		setTileSize(size, animated: true)
	}

	@objc private func chooseAlbumSort(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let sort = ImmersiveAlbumSort(rawValue: raw) else { return }
		albumSort = sort
		content = buildContent(for: stack.last ?? .category(.albums))
		applyFilter()
		entranceStart = CACurrentMediaTime()
		entranceCount = 0
		collectionView.reloadData()
		hoverTracker?.itemsDidMove()
	}

	// MARK: Data source

	func numberOfSections(in collectionView: NSCollectionView) -> Int {
		Section.allCases.count
	}

	func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
		switch Section(rawValue: section) {
		case .header: return content.header == nil ? 0 : 1
		case .tiles: return shownTiles.count
		case .rows: return shownRows.count
		case nil: return 0
		}
	}

	func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
		switch Section(rawValue: indexPath.section) {
		case .header:
			let item = collectionView.makeItem(withIdentifier: ImmersiveHeaderItem.identifier, for: indexPath)
			if let header = item as? ImmersiveHeaderItem, let model = content.header {
				header.configure(with: model, palette: palette)
				header.onPlay = { [weak self] shuffled in
					guard let self else { return }
					if shuffled {
						self.onShuffle?(model.playURLs)
					} else {
						self.onPlay?(model.playURLs, false, nil)
					}
				}
				header.onSubtitle = { [weak self] in
					if let target = model.subtitleTarget {
						self?.open(target)
					}
				}
			}
			return item
		case .tiles:
			let item = collectionView.makeItem(withIdentifier: ImmersiveTileItem.identifier, for: indexPath)
			if let tile = item as? ImmersiveTileItem, shownTiles.indices.contains(indexPath.item) {
				tile.artworkPoints = tileMetrics.width
				tile.configure(with: shownTiles[indexPath.item], palette: palette)
				let index = indexPath.item
				tile.onPlay = { [weak self] in
					self?.playTile(at: index)
				}
			}
			return item
		default:
			let item = collectionView.makeItem(withIdentifier: ImmersiveRowItem.identifier, for: indexPath)
			if let row = item as? ImmersiveRowItem, shownRows.indices.contains(indexPath.item) {
				let model = shownRows[indexPath.item]
				row.configure(with: model, palette: palette)
				row.isPlaying = model.url.standardizedFileURL.path == playingPath
			}
			return item
		}
	}

	func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
		indexPaths.filter { $0.section == Section.rows.rawValue }
	}

	/// A tile scrolled away waits to be used again without its covers.
	func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
		Self.artworkViews(in: item.view).forEach { $0.reset() }
	}

	/// Tiles of a newly shown category rise and fade in, one after another.
	func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
		guard CACurrentMediaTime() - entranceStart < 0.5, let layer = item.view.layer else { return }
		let delay = Double(min(entranceCount, 24)) * 0.022
		entranceCount += 1

		let fade = CABasicAnimation(keyPath: "opacity")
		fade.fromValue = 0
		fade.toValue = 1
		let rise = CABasicAnimation(keyPath: "transform")
		rise.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, -14, 0))
		rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
		let group = CAAnimationGroup()
		group.animations = [fade, rise]
		group.duration = 0.38
		group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
		group.fillMode = .backwards
		group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
		layer.add(group, forKey: "entrance")
	}

	// MARK: Layout

	/// The width the items are laid out in: the same whether or not a
	/// scroll bar is showing (see GridLayoutWidth).
	private var contentWidth: CGFloat {
		max(200, GridLayoutWidth.stable(for: scrollView))
	}

	/// The room kept for the scroll bar, while it is not showing.
	private var rightInset: CGFloat {
		Self.sideInset + max(0, scrollView.contentView.bounds.width - contentWidth)
	}

	private var tileMetrics: (width: CGFloat, columns: Int) {
		let inset = Self.sideInset * 2
		let available = contentWidth - inset
		let target = CGFloat(tileSize)
		let columns = max(1, Int((available + Self.tileSpacing) / (target + Self.tileSpacing)))
		let width = floor((available - CGFloat(columns - 1) * Self.tileSpacing) / CGFloat(columns))
		return (width, columns)
	}

	private static let sideInset: CGFloat = 24
	private static let tileSpacing: CGFloat = 20

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
		let fullWidth = contentWidth - Self.sideInset * 2
		switch Section(rawValue: indexPath.section) {
		case .header:
			return NSSize(width: fullWidth, height: ImmersiveHeaderItem.height(for: fullWidth))
		case .tiles:
			let width = tileMetrics.width
			return NSSize(width: width, height: width + (tilesHaveSubtitles ? ImmersiveTileItem.labelHeight : ImmersiveTileItem.singleLabelHeight))
		default:
			return NSSize(width: fullWidth, height: ImmersiveRowItem.height)
		}
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
		let count = self.collectionView(collectionView, numberOfItemsInSection: section)
		guard count > 0 else { return NSEdgeInsetsZero }
		switch Section(rawValue: section) {
		case .header: return NSEdgeInsets(top: 4, left: Self.sideInset, bottom: 18, right: rightInset)
		case .tiles: return NSEdgeInsets(top: 6, left: Self.sideInset, bottom: 24, right: rightInset)
		default: return NSEdgeInsets(top: 0, left: Self.sideInset, bottom: 28, right: rightInset)
		}
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat {
		section == Section.tiles.rawValue ? 22 : 0
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
		section == Section.tiles.rawValue ? Self.tileSpacing : 0
	}
}

// MARK: - Collection view

final class ImmersiveCollectionView: NSCollectionView {
	weak var browser: ImmersiveBrowserView?

	override var acceptsFirstResponder: Bool { true }

	/// The page the first click of a run of clicks was made on.
	private var clickPageSerial = -1

	/// The second click of a double-click on a tile: the tile opened on the
	/// first, so this one would land on whatever the new page has there,
	/// and open, play or shuffle it.
	private func isStrayClick(_ event: NSEvent) -> Bool {
		event.type == .leftMouseDown && event.clickCount > 1 && clickPageSerial != (browser?.pageSerial ?? -1)
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		// Taken here, so that it doesn't reach a button of the new page either.
		if let event = NSApp.currentEvent, isStrayClick(event), super.hitTest(point) != nil {
			return self
		}
		return super.hitTest(point)
	}

	override func mouseDown(with event: NSEvent) {
		window?.makeFirstResponder(self)
		if event.clickCount <= 1 {
			clickPageSerial = browser?.pageSerial ?? -1
		} else if isStrayClick(event) {
			return
		}
		let point = convert(event.locationInWindow, from: nil)
		let indexPath = indexPathForItem(at: point)
		// Tiles open on a single click, as on a phone.
		if let indexPath, indexPath.section == 1 {
			browser?.activateTile(at: indexPath.item)
			return
		}
		super.mouseDown(with: event)
		if event.clickCount == 2, let indexPath, indexPath.section == 2 {
			browser?.playRow(at: indexPath.item)
		}
	}

	override func magnify(with event: NSEvent) {
		browser?.zoom(by: event.magnification)
	}

	override func menu(for event: NSEvent) -> NSMenu? {
		let point = convert(event.locationInWindow, from: nil)
		if let indexPath = indexPathForItem(at: point) {
			return indexPath.section == 1 ? browser?.contextMenu(forTileAt: indexPath.item) : nil
		}
		return browser?.contextMenu(forTileAt: nil)
	}

	override func keyDown(with event: NSEvent) {
		let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
		let characters = event.charactersIgnoringModifiers ?? ""
		if characters.count == 1, let c = characters.utf16.first {
			if modifiers.isEmpty && (c == UInt16(NSCarriageReturnCharacter) || c == UInt16(NSEnterCharacter)) {
				browser?.playSelection()
				return
			}
			if modifiers.isEmpty && c == 0x20 {
				browser?.playPause()
				return
			}
			if modifiers.isEmpty && c == UInt16(NSDownArrowFunctionKey), browser?.selectFirstRowIfNoneSelected() == true {
				return
			}
			if (modifiers.isEmpty && c == UInt16(NSDeleteCharacter)) ||
			   (modifiers == [.command] && characters == "[") {
				browser?.goBack(self)
				return
			}
		}
		super.keyDown(with: event)
	}
}

// MARK: - Header

/// The top of an album, artist or folder page: a large cover, the name, and
/// Play and Shuffle.
final class ImmersiveHeaderItem: NSCollectionViewItem, ImmersiveThemable {
	static let identifier = NSUserInterfaceItemIdentifier("ImmersiveHeaderItem")

	/// The cover's height, but never less than the text beside it needs.
	static func height(for width: CGFloat) -> CGFloat {
		max(artworkSize(for: width) + 16, 180)
	}

	private static func artworkSize(for width: CGFloat) -> CGFloat {
		min(232, max(140, width * 0.3))
	}

	var onPlay: ((Bool) -> Void)?
	var onSubtitle: (() -> Void)?

	private let artContainer = NSView()
	private let artworkView = ImmersiveArtworkView()
	private let kindField = NSTextField(labelWithString: "")
	private let titleField = NSTextField(wrappingLabelWithString: "")
	private let subtitleButton = NSButton()
	private let detailField = NSTextField(labelWithString: "")
	private let playButton = ImmersivePillButton(title: NSLocalizedString("Play", comment: "Immersive header play button"), symbol: "play.fill", primary: true)
	private let shuffleButton = ImmersivePillButton(title: NSLocalizedString("Shuffle", comment: "Immersive header shuffle button"), symbol: "shuffle", primary: false)
	private var artSize: NSLayoutConstraint?
	private var model: ImmersiveHeader?

	override func loadView() {
		let root = NSView()
		view = root
		root.wantsLayer = true
		for subview in [artContainer, kindField, titleField, subtitleButton, detailField, playButton, shuffleButton] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}
		artworkView.translatesAutoresizingMaskIntoConstraints = false
		artContainer.addSubview(artworkView)
		artContainer.wantsLayer = true
		artContainer.layer?.shadowColor = NSColor.black.cgColor
		artContainer.layer?.shadowOpacity = 0.35
		artContainer.layer?.shadowRadius = 18
		artContainer.layer?.shadowOffset = CGSize(width: 0, height: -8)
		artworkView.cornerRadius = 14

		kindField.font = ImmersiveFont.rounded(11, .heavy)
		titleField.font = ImmersiveFont.rounded(30, .bold)
		titleField.maximumNumberOfLines = 1
		titleField.lineBreakMode = .byTruncatingTail
		titleField.cell?.truncatesLastVisibleLine = true
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		subtitleButton.isBordered = false
		subtitleButton.target = self
		subtitleButton.action = #selector(subtitleClicked(_:))
		subtitleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		detailField.font = ImmersiveFont.rounded(13, .medium)
		detailField.lineBreakMode = .byTruncatingTail
		playButton.target = self
		playButton.action = #selector(playClicked(_:))
		shuffleButton.target = self
		shuffleButton.action = #selector(shuffleClicked(_:))

		let size = artContainer.widthAnchor.constraint(equalToConstant: 200)
		artSize = size
		NSLayoutConstraint.activate([
			artContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			artContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
			size,
			artContainer.heightAnchor.constraint(equalTo: artContainer.widthAnchor),
			artworkView.leadingAnchor.constraint(equalTo: artContainer.leadingAnchor),
			artworkView.trailingAnchor.constraint(equalTo: artContainer.trailingAnchor),
			artworkView.topAnchor.constraint(equalTo: artContainer.topAnchor),
			artworkView.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor),

			kindField.leadingAnchor.constraint(equalTo: artContainer.trailingAnchor, constant: 28),
			kindField.bottomAnchor.constraint(equalTo: titleField.topAnchor, constant: -6),
			titleField.leadingAnchor.constraint(equalTo: kindField.leadingAnchor),
			titleField.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
			titleField.bottomAnchor.constraint(equalTo: subtitleButton.topAnchor, constant: -4),
			subtitleButton.leadingAnchor.constraint(equalTo: kindField.leadingAnchor),
			subtitleButton.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
			subtitleButton.bottomAnchor.constraint(equalTo: detailField.topAnchor, constant: -6),
			detailField.leadingAnchor.constraint(equalTo: kindField.leadingAnchor),
			detailField.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
			detailField.bottomAnchor.constraint(equalTo: playButton.topAnchor, constant: -18),
			playButton.leadingAnchor.constraint(equalTo: kindField.leadingAnchor),
			// From the item's foot, not the cover's: beside a small cover
			// the text would otherwise run off the top.
			playButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
			shuffleButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 10),
			shuffleButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor)
		])
	}

	func configure(with model: ImmersiveHeader, palette: ImmersivePalette) {
		self.model = model
		let side = Self.artworkSize(for: view.bounds.width > 0 ? view.bounds.width : 800)
		artSize?.constant = side
		artworkView.showsCovers(points: side)
		kindField.stringValue = model.kind
		titleField.stringValue = model.title
		detailField.stringValue = model.detail
		artworkView.isCircular = model.circular
		artworkView.placeholderSymbol = model.placeholderSymbol
		artworkView.load(model.artworkURL)
		subtitleButton.isHidden = model.subtitle.isEmpty
		apply(palette)
	}

	override func viewDidLayout() {
		super.viewDidLayout()
		let size = Self.artworkSize(for: view.bounds.width)
		if artSize?.constant != size {
			artSize?.constant = size
		}
		titleField.preferredMaxLayoutWidth = max(100, view.bounds.width - size - 28)
		// A long title takes a second line where there is room for one.
		let lines = view.bounds.height >= 224 ? 2 : 1
		if titleField.maximumNumberOfLines != lines {
			titleField.maximumNumberOfLines = lines
			titleField.lineBreakMode = lines == 2 ? .byWordWrapping : .byTruncatingTail
			titleField.cell?.truncatesLastVisibleLine = true
		}
	}

	func apply(_ palette: ImmersivePalette) {
		kindField.textColor = palette.accent
		titleField.textColor = palette.text
		detailField.textColor = palette.secondaryText
		let subtitle = model?.subtitle ?? ""
		let linked = model?.subtitleTarget != nil
		subtitleButton.attributedTitle = NSAttributedString(string: subtitle, attributes: [
			.font: ImmersiveFont.rounded(17, .semibold),
			.foregroundColor: linked ? palette.accent : palette.secondaryText
		])
		artworkView.apply(palette)
		artContainer.layer?.shadowOpacity = palette.isDark ? 0.45 : 0.18
		playButton.apply(palette)
		shuffleButton.apply(palette)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		artworkView.reset()
		onPlay = nil
		onSubtitle = nil
		view.layer?.removeAnimation(forKey: "entrance")
	}

	@objc private func playClicked(_ sender: Any?) {
		onPlay?(false)
	}

	@objc private func shuffleClicked(_ sender: Any?) {
		onPlay?(true)
	}

	@objc private func subtitleClicked(_ sender: Any?) {
		onSubtitle?()
	}
}

// MARK: - Tile

/// A cover with its name below: an album, folder, artist (round), or a genre
/// or year (a mosaic of its albums). It lifts under the mouse and offers ▶.
/// A tile's view. While the play button is hidden, a click where it would
/// be is the tile's, so it opens the tile rather than playing it.
final class ImmersiveTileRootView: NSView {
	/// The play button, while it is showing.
	weak var clickableView: NSView?

	override func hitTest(_ point: NSPoint) -> NSView? {
		guard let hit = super.hitTest(point) else { return nil }
		if let clickableView, hit === clickableView || hit.isDescendant(of: clickableView) {
			return hit
		}
		return self
	}
}

final class ImmersiveTileItem: NSCollectionViewItem, ImmersiveThemable, PointerHoverable {
	static let identifier = NSUserInterfaceItemIdentifier("ImmersiveTileItem")
	static let labelHeight: CGFloat = 46
	static let singleLabelHeight: CGFloat = 30

	var onPlay: (() -> Void)?
	/// How wide the cover is shown, for the size it is decoded at.
	var artworkPoints: CGFloat = 176

	private let artContainer = NSView()
	private let artworkView = ImmersiveArtworkView()
	/// The collage of a genre or year, with its name over a shade: made the
	/// first time this tile shows one, as most tiles never do.
	private var mosaic: (view: ImmersiveMosaicView, scrim: ImmersiveGradientView, label: NSTextField)?
	private let titleField = NSTextField(labelWithString: "")
	private let subtitleField = NSTextField(labelWithString: "")
	private let playButton = ImmersiveIconButton(symbol: "play.fill", pointSize: 14, weight: .bold,
	                                             toolTip: NSLocalizedString("Play", comment: "Immersive tile play button"))
	private var hovering = false

	override func loadView() {
		let root = ImmersiveTileRootView()
		root.wantsLayer = true
		view = root

		for subview in [artContainer, titleField, subtitleField] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}
		artContainer.wantsLayer = true
		artContainer.layer?.shadowColor = NSColor.black.cgColor
		artContainer.layer?.shadowOpacity = 0
		artContainer.layer?.shadowRadius = 14
		artContainer.layer?.shadowOffset = CGSize(width: 0, height: -6)
		for subview in [artworkView, playButton] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			artContainer.addSubview(subview)
		}

		titleField.font = ImmersiveFont.rounded(13, .semibold)
		titleField.lineBreakMode = .byTruncatingTail
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		subtitleField.font = ImmersiveFont.rounded(12, .medium)
		subtitleField.lineBreakMode = .byTruncatingTail
		subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		playButton.isFilled = true
		playButton.wantsLayer = true
		playButton.alphaValue = 0
		playButton.target = self
		playButton.action = #selector(playClicked(_:))
		playButton.shadow = {
			let shadow = NSShadow()
			shadow.shadowBlurRadius = 8
			shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
			return shadow
		}()

		NSLayoutConstraint.activate([
			artContainer.topAnchor.constraint(equalTo: root.topAnchor),
			artContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			artContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			artContainer.heightAnchor.constraint(equalTo: artContainer.widthAnchor),

			artworkView.topAnchor.constraint(equalTo: artContainer.topAnchor),
			artworkView.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor),
			artworkView.leadingAnchor.constraint(equalTo: artContainer.leadingAnchor),
			artworkView.trailingAnchor.constraint(equalTo: artContainer.trailingAnchor),

			playButton.trailingAnchor.constraint(equalTo: artContainer.trailingAnchor, constant: -10),
			playButton.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor, constant: -10),
			playButton.widthAnchor.constraint(equalToConstant: 40),
			playButton.heightAnchor.constraint(equalToConstant: 40),

			titleField.topAnchor.constraint(equalTo: artContainer.bottomAnchor, constant: 9),
			subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1)
		])
		// The labels are as wide as their text, up to the tile's width: a
		// label draws into a bitmap as wide as itself, and the tiles and
		// rows kept for scrolling each held theirs.
		for field in [titleField, subtitleField] {
			NSLayoutConstraint.activate([
				field.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 2),
				field.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -2)
			])
			leftAligned.append(field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2))
			centered.append(field.centerXAnchor.constraint(equalTo: root.centerXAnchor))
		}
		NSLayoutConstraint.activate(leftAligned)
	}

	/// The labels against the tile's left edge, or centered under a round
	/// cover.
	private var leftAligned: [NSLayoutConstraint] = []
	private var centered: [NSLayoutConstraint] = []

	private func makeMosaic() -> (view: ImmersiveMosaicView, scrim: ImmersiveGradientView, label: NSTextField) {
		if let mosaic { return mosaic }
		let view = ImmersiveMosaicView()
		let scrim = ImmersiveGradientView()
		let label = NSTextField(labelWithString: "")
		for subview in [view, scrim, label] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			artContainer.addSubview(subview, positioned: .below, relativeTo: playButton)
		}
		scrim.gradientLayer?.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.65).cgColor]
		scrim.gradientLayer?.startPoint = CGPoint(x: 0.5, y: 0.75)
		scrim.gradientLayer?.endPoint = CGPoint(x: 0.5, y: 0)
		scrim.wantsLayer = true
		scrim.layer?.cornerRadius = 12
		scrim.layer?.masksToBounds = true
		label.font = ImmersiveFont.rounded(20, .heavy)
		label.textColor = .white
		label.lineBreakMode = .byTruncatingTail
		label.maximumNumberOfLines = 2
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let shadow = NSShadow()
		shadow.shadowBlurRadius = 6
		shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
		label.shadow = shadow
		NSLayoutConstraint.activate([
			view.topAnchor.constraint(equalTo: artContainer.topAnchor),
			view.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor),
			view.leadingAnchor.constraint(equalTo: artContainer.leadingAnchor),
			view.trailingAnchor.constraint(equalTo: artContainer.trailingAnchor),
			scrim.topAnchor.constraint(equalTo: artContainer.topAnchor),
			scrim.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor),
			scrim.leadingAnchor.constraint(equalTo: artContainer.leadingAnchor),
			scrim.trailingAnchor.constraint(equalTo: artContainer.trailingAnchor),
			label.leadingAnchor.constraint(equalTo: artContainer.leadingAnchor, constant: 12),
			label.trailingAnchor.constraint(lessThanOrEqualTo: artContainer.trailingAnchor, constant: -12),
			label.bottomAnchor.constraint(equalTo: artContainer.bottomAnchor, constant: -10)
		])
		let made = (view: view, scrim: scrim, label: label)
		mosaic = made
		return made
	}

	func configure(with tile: ImmersiveTile, palette: ImmersivePalette) {
		titleField.stringValue = tile.title
		subtitleField.stringValue = tile.subtitle
		subtitleField.isHidden = tile.subtitle.isEmpty
		view.toolTip = tile.subtitle.isEmpty ? tile.title : "\(tile.title)\n\(tile.subtitle)"
		let isMosaic = tile.style == .mosaic
		if let mosaic {
			mosaic.view.isHidden = !isMosaic
			mosaic.scrim.isHidden = !isMosaic
			mosaic.label.isHidden = !isMosaic
		}
		artworkView.isHidden = isMosaic
		let isCentered = tile.style == .circle
		titleField.alignment = isCentered ? .center : .left
		subtitleField.alignment = titleField.alignment
		NSLayoutConstraint.deactivate(isCentered ? leftAligned : centered)
		NSLayoutConstraint.activate(isCentered ? centered : leftAligned)
		if isMosaic {
			let mosaic = makeMosaic()
			mosaic.label.stringValue = tile.title
			mosaic.view.apply(palette)
			mosaic.view.load(tile.artworkURLs, points: artworkPoints)
		} else {
			artworkView.isCircular = tile.style == .circle
			artworkView.cornerRadius = 12
			artworkView.placeholderSymbol = tile.placeholderSymbol
			artworkView.showsCovers(points: artworkPoints)
			artworkView.load(tile.artworkURLs.first)
		}
		apply(palette)
	}

	func apply(_ palette: ImmersivePalette) {
		titleField.textColor = palette.text
		subtitleField.textColor = palette.secondaryText
		artworkView.apply(palette)
		mosaic?.view.apply(palette)
		playButton.apply(palette)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		artworkView.reset()
		mosaic?.view.reset()
		onPlay = nil
		hovering = false
		(view as? ImmersiveTileRootView)?.clickableView = nil
		view.layer?.removeAnimation(forKey: "entrance")
		playButton.layer?.removeAllAnimations()
		playButton.alphaValue = 0
		artContainer.layer?.removeAllAnimations()
		artContainer.layer?.transform = CATransform3DIdentity
		artContainer.layer?.shadowOpacity = 0
	}

	/// Lifts the cover and shows the play button, or puts them back.
	func setPointerHover(_ hovering: Bool) {
		guard hovering != self.hovering, let layer = artContainer.layer else { return }
		self.hovering = hovering
		(view as? ImmersiveTileRootView)?.clickableView = hovering ? playButton : nil
		let scale: CGFloat = hovering ? 1.035 : 1
		let target = immersiveCenteredScale(scale, in: artContainer.bounds)
		let lift = CABasicAnimation(keyPath: "transform")
		lift.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
		lift.toValue = NSValue(caTransform3D: target)
		let shadow = CABasicAnimation(keyPath: "shadowOpacity")
		shadow.fromValue = layer.presentation()?.shadowOpacity ?? layer.shadowOpacity
		shadow.toValue = hovering ? 0.35 : 0
		let group = CAAnimationGroup()
		group.animations = [lift, shadow]
		group.duration = 0.22
		group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
		layer.transform = target
		layer.shadowOpacity = hovering ? 0.35 : 0
		layer.add(group, forKey: "hover")

		// The opacity is set at once and only the look is animated, so a
		// tile reused mid-fade can't be faded back in by the old animation.
		let opacity: Float = hovering ? 1 : 0
		if let buttonLayer = playButton.layer {
			let fade = CABasicAnimation(keyPath: "opacity")
			fade.fromValue = buttonLayer.presentation()?.opacity ?? buttonLayer.opacity
			fade.toValue = opacity
			fade.duration = 0.18
			buttonLayer.add(fade, forKey: "hoverFade")
		}
		playButton.alphaValue = CGFloat(opacity)
	}

	@objc private func playClicked(_ sender: Any?) {
		onPlay?()
	}
}

// MARK: - Song row

final class ImmersiveRowItem: NSCollectionViewItem, ImmersiveThemable, PointerHoverable {
	static let identifier = NSUserInterfaceItemIdentifier("ImmersiveRowItem")
	static let height: CGFloat = 46

	var isPlaying = false {
		didSet {
			if isPlaying != oldValue { apply(palette) }
		}
	}
	private(set) var path: String?

	private let background = NSView()
	private let numberField = NSTextField(labelWithString: "")
	private let playingIcon = NSImageView()
	private let titleField = NSTextField(labelWithString: "")
	private let subtitleField = NSTextField(labelWithString: "")
	private var subtitleConstraint: NSLayoutConstraint?
	private var centeredConstraint: NSLayoutConstraint?
	private var hovering = false
	private var palette = ImmersiveThemeManager.shared.palette

	override func loadView() {
		let root = NSView()
		view = root
		for subview in [background, numberField, playingIcon, titleField, subtitleField] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}
		background.wantsLayer = true
		background.layer?.cornerRadius = 10

		numberField.font = ImmersiveFont.digits(13, .medium)
		numberField.alignment = .right
		playingIcon.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: NSLocalizedString("Playing", comment: "Immersive playing indicator"))?
			.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
		playingIcon.isHidden = true
		titleField.font = ImmersiveFont.rounded(14, .medium)
		titleField.lineBreakMode = .byTruncatingTail
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		subtitleField.font = ImmersiveFont.rounded(12, .regular)
		subtitleField.lineBreakMode = .byTruncatingTail
		subtitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		let withSubtitle = titleField.topAnchor.constraint(equalTo: root.topAnchor, constant: 6)
		let centered = titleField.centerYAnchor.constraint(equalTo: root.centerYAnchor)
		subtitleConstraint = withSubtitle
		centeredConstraint = centered
		NSLayoutConstraint.activate([
			background.topAnchor.constraint(equalTo: root.topAnchor, constant: 1),
			background.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -1),
			background.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: -10),
			background.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: 10),

			numberField.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			numberField.widthAnchor.constraint(equalToConstant: 30),
			numberField.centerYAnchor.constraint(equalTo: root.centerYAnchor),
			playingIcon.trailingAnchor.constraint(equalTo: numberField.trailingAnchor),
			playingIcon.centerYAnchor.constraint(equalTo: root.centerYAnchor),

			titleField.leadingAnchor.constraint(equalTo: numberField.trailingAnchor, constant: 16),
			// As wide as the text, up to the row's: see the tiles' labels.
			titleField.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
			centered,
			subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
			subtitleField.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
			subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 0)
		])
	}

	func configure(with row: ImmersiveRow, palette: ImmersivePalette) {
		path = row.url.standardizedFileURL.path
		numberField.stringValue = row.number
		titleField.stringValue = row.title
		subtitleField.stringValue = row.subtitle
		let hasSubtitle = !row.subtitle.isEmpty
		subtitleField.isHidden = !hasSubtitle
		// Off before on: for a moment both would hold, and they conflict.
		if hasSubtitle {
			centeredConstraint?.isActive = false
			subtitleConstraint?.isActive = true
		} else {
			subtitleConstraint?.isActive = false
			centeredConstraint?.isActive = true
		}
		view.toolTip = row.url.lastPathComponent
		apply(palette)
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		numberField.textColor = palette.tertiaryText
		numberField.isHidden = isPlaying
		playingIcon.isHidden = !isPlaying
		playingIcon.contentTintColor = palette.accent
		titleField.textColor = isPlaying ? palette.accent : palette.text
		titleField.font = ImmersiveFont.rounded(14, isPlaying ? .bold : .medium)
		subtitleField.textColor = palette.secondaryText
		updateBackground()
	}

	private func updateBackground() {
		let color: NSColor
		if isSelected {
			color = palette.accentSoft
		} else if hovering {
			color = palette.hover
		} else {
			color = .clear
		}
		background.layer?.backgroundColor = color.cgColor
	}

	override var isSelected: Bool {
		didSet { updateBackground() }
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		hovering = false
		isPlaying = false
		path = nil
		view.layer?.removeAnimation(forKey: "entrance")
		updateBackground()
	}

	func setPointerHover(_ hovered: Bool) {
		guard hovered != hovering else { return }
		hovering = hovered
		updateBackground()
	}
}
