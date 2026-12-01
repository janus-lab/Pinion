//
//  FileTreeGridView.swift
//  Cog
//
//  A cover grid for the file browser sidebar. It shows the same folders as the
//  tree view, one folder level at a time: subfolders as artwork tiles, and,
//  in a folder with songs, a header with the folder's cover and its songs as
//  a list below.
//
//  Mouse and keyboard:
//  - Double-click a folder tile to open it.
//  - The ▶ button on a tile (shown on hover) plays the whole folder.
//  - Double-click a song to play the whole folder, starting at that song;
//    the repeat setting decides what happens after the last one.
//  - Return plays the selection, Space pauses and resumes, Delete or ⌘[ goes
//    back to the parent folder. (⌘↑ and ⌘↓ stay Cog's volume shortcuts.)
//  - The slider in the header, or pinching on the trackpad, sizes the tiles.
//  - The ⋯ menu chooses how songs are named: file name, title, or track
//    number and title.
//  - Right-click for the same menu as the tree view; drag items to the playlist.
//
//  Playing goes through FileTreeViewController.doAddToPlaylist with the
//  external origin, the same path the tree view's double-click takes, so the
//  "When opening files" preference decides whether the playlist is cleared.
//

import AppKit

/// How the grid names songs.
enum FileTreeTrackNaming: String {
	case fileName
	case title
	case numberAndTitle
}

// MARK: - Grid view

@objc(FileTreeGridView)
final class FileTreeGridView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
	private enum Section: Int, CaseIterable {
		case albumHeader
		case folders
		case files
	}

	static let tileSizeDefaultsKey = "fileTreeGridTileSize"
	static let trackNamingDefaultsKey = "fileTreeGridTrackNaming"
	static let defaultTileSize: Double = 120
	private static let tileSizeRange: ClosedRange<Double> = 72...280

	weak var controller: FileTreeViewController?
	weak var dataSource: FileTreeDataSource?

	let itemsView = FileTreeCollectionView()
	private let scrollView = NSScrollView()
	private let headerView = NSView()
	private let backButton = NSButton()
	private let titleField = NSTextField(labelWithString: "")
	private let sizeSlider = NSSlider()
	private let optionsButton = NSButton()

	/// Folders opened from the root down; the last one is on screen.
	private var stack: [PathNode] = []
	private var folders: [PathNode] = []
	private var files: [PathNode] = []
	private(set) var isShowingSearchResults = false
	/// Set when something changed while the grid was hidden.
	private var needsReload = true
	private var lastLayoutWidth: CGFloat = 0
	/// Lights the tile or row under the pointer.
	private var hoverTracker: PointerHoverTracker?

	private static let headerHeight: CGFloat = 26
	private static let tileSpacing: CGFloat = 6
	/// A tile is its width minus 8 points of padding for the square artwork,
	/// plus padding and two lines of title below it.
	private static let tileLabelHeight: CGFloat = 34
	private static let rowHeight: CGFloat = 22

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setUp()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setUp()
	}

	private func setUp() {
		// Header: back button, the open folder's name, tile size, options.
		for subview in [headerView, backButton, titleField, sizeSlider, optionsButton, scrollView] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
		}
		addSubview(headerView)
		headerView.addSubview(backButton)
		headerView.addSubview(titleField)
		headerView.addSubview(sizeSlider)
		headerView.addSubview(optionsButton)

		backButton.isBordered = false
		backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: NSLocalizedString("Back", comment: "File tree grid back button"))
		backButton.imagePosition = .imageOnly
		backButton.toolTip = NSLocalizedString("Back to the parent folder (⌘[)", comment: "File tree grid back button tooltip")
		backButton.target = self
		backButton.action = #selector(goBack(_:))

		titleField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
		titleField.textColor = .secondaryLabelColor
		titleField.lineBreakMode = .byTruncatingMiddle
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)

		sizeSlider.controlSize = .mini
		sizeSlider.minValue = Self.tileSizeRange.lowerBound
		sizeSlider.maxValue = Self.tileSizeRange.upperBound
		sizeSlider.doubleValue = tileSize
		sizeSlider.isContinuous = true
		sizeSlider.toolTip = NSLocalizedString("Tile size (or pinch on the trackpad)", comment: "File tree grid size slider tooltip")
		sizeSlider.target = self
		sizeSlider.action = #selector(sizeSliderChanged(_:))

		optionsButton.isBordered = false
		optionsButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: NSLocalizedString("Grid Options", comment: "File tree grid options button"))
		optionsButton.imagePosition = .imageOnly
		optionsButton.toolTip = NSLocalizedString("How songs are named", comment: "File tree grid options button tooltip")
		optionsButton.target = self
		optionsButton.action = #selector(showOptionsMenu(_:))

		// Grid
		let layout = NSCollectionViewFlowLayout()
		layout.minimumInteritemSpacing = Self.tileSpacing
		layout.minimumLineSpacing = Self.tileSpacing

		itemsView.collectionViewLayout = layout
		itemsView.gridView = self
		itemsView.dataSource = self
		itemsView.delegate = self
		itemsView.isSelectable = true
		itemsView.allowsMultipleSelection = true
		itemsView.backgroundColors = [.clear]
		itemsView.register(FileTreeAlbumHeader.self, forItemWithIdentifier: FileTreeAlbumHeader.identifier)
		itemsView.register(FileTreeFolderTile.self, forItemWithIdentifier: FileTreeFolderTile.identifier)
		itemsView.register(FileTreeTrackRow.self, forItemWithIdentifier: FileTreeTrackRow.identifier)
		itemsView.setDraggingSourceOperationMask(.copy, forLocal: false)
		itemsView.setDraggingSourceOperationMask(.copy, forLocal: true)

		scrollView.documentView = itemsView
		scrollView.drawsBackground = false
		scrollView.hasVerticalScroller = true
		scrollView.autohidesScrollers = true
		scrollView.borderType = .noBorder
		addSubview(scrollView)
		// The clip view narrows when a scroll bar appears ("Show scroll bars:
		// Always", or a mouse connected) without this view changing size.
		scrollView.contentView.postsFrameChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(clipViewFrameDidChange(_:)),
		                                       name: NSView.frameDidChangeNotification, object: scrollView.contentView)
		hoverTracker = PointerHoverTracker(scrollView: scrollView, itemAt: { [weak self] point in
			guard let self else { return nil }
			let place = self.itemsView.convert(point, from: nil)
			guard let indexPath = self.itemsView.indexPathForItem(at: place) else { return nil }
			return self.itemsView.item(at: indexPath) as? PointerHoverable
		}, visibleItems: { [weak self] in
			self?.itemsView.visibleItems().compactMap { $0 as? PointerHoverable } ?? []
		})

		NSLayoutConstraint.activate([
			headerView.topAnchor.constraint(equalTo: topAnchor),
			headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
			headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
			headerView.heightAnchor.constraint(equalToConstant: Self.headerHeight),

			backButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 6),
			backButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
			backButton.widthAnchor.constraint(equalToConstant: 20),
			backButton.heightAnchor.constraint(equalToConstant: 20),

			titleField.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
			titleField.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
			titleField.trailingAnchor.constraint(lessThanOrEqualTo: sizeSlider.leadingAnchor, constant: -8),

			sizeSlider.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
			sizeSlider.widthAnchor.constraint(equalToConstant: 64),
			sizeSlider.trailingAnchor.constraint(equalTo: optionsButton.leadingAnchor, constant: -6),

			optionsButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -8),
			optionsButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
			optionsButton.widthAnchor.constraint(equalToConstant: 18),
			optionsButton.heightAnchor.constraint(equalToConstant: 18),

			scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
			scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
			scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
			scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
		])
	}

	// Re-fit the columns whenever the room for them changes: the sidebar is
	// resized, or a scroll bar appears or goes. Item sizes are only asked
	// for when the layout is invalidated, so without this the tiles keep the
	// size they had when the folder was opened and the flow layout spreads
	// them apart. A scroll bar appears just after a long folder is opened,
	// once its contents are known, so the tiles were sized for the width
	// without it, one column too many fit no more, and the gap opened.
	override func layout() {
		super.layout()
		refitColumns()
	}

	@objc private func clipViewFrameDidChange(_ notification: Notification) {
		refitColumns()
	}

	private func refitColumns() {
		let width = scrollView.contentView.bounds.width
		if abs(width - lastLayoutWidth) > 0.5 {
			lastLayoutWidth = width
			itemsView.collectionViewLayout?.invalidateLayout()
			hoverTracker?.itemsDidMove()
			sharpenCoversIfNeeded()
		}
	}

	// MARK: Settings

	/// Kept here, not read from the defaults each time: the layout asks for
	/// it once per tile.
	private lazy var tileSize: Double = {
		let value = UserDefaults.standard.double(forKey: Self.tileSizeDefaultsKey)
		return value > 0 ? min(max(value, Self.tileSizeRange.lowerBound), Self.tileSizeRange.upperBound) : Self.defaultTileSize
	}()

	private func setTileSize(_ value: Double) {
		let clamped = min(max(value, Self.tileSizeRange.lowerBound), Self.tileSizeRange.upperBound)
		tileSize = clamped
		UserDefaults.standard.set(clamped, forKey: Self.tileSizeDefaultsKey)
		sizeSlider.doubleValue = clamped
		itemsView.collectionViewLayout?.invalidateLayout()
		hoverTracker?.itemsDidMove()
		sharpenCoversIfNeeded()
	}

	@objc private func sizeSliderChanged(_ sender: NSSlider) {
		setTileSize(sender.doubleValue)
	}

	/// Trackpad pinch.
	func zoom(by magnification: CGFloat) {
		setTileSize(tileSize * Double(1 + magnification))
	}

	private var trackNaming: FileTreeTrackNaming {
		UserDefaults.standard.string(forKey: Self.trackNamingDefaultsKey).flatMap(FileTreeTrackNaming.init(rawValue:)) ?? .fileName
	}

	@objc private func showOptionsMenu(_ sender: NSButton) {
		let menu = NSMenu()
		let heading = NSMenuItem(title: NSLocalizedString("Show Songs As", comment: "File tree grid options menu heading"), action: nil, keyEquivalent: "")
		heading.isEnabled = false
		menu.addItem(heading)
		let choices: [(FileTreeTrackNaming, String)] = [
			(.fileName, NSLocalizedString("File Name", comment: "File tree grid song naming")),
			(.title, NSLocalizedString("Title", comment: "File tree grid song naming")),
			(.numberAndTitle, NSLocalizedString("Track Number and Title", comment: "File tree grid song naming"))
		]
		for (naming, title) in choices {
			let item = NSMenuItem(title: title, action: #selector(chooseTrackNaming(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = naming.rawValue
			item.state = naming == trackNaming ? .on : .off
			item.indentationLevel = 1
			menu.addItem(item)
		}
		menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
	}

	@objc private func chooseTrackNaming(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String else { return }
		UserDefaults.standard.set(raw, forKey: Self.trackNamingDefaultsKey)
		let rows = (0..<files.count).map { IndexPath(item: $0, section: Section.files.rawValue) }
		itemsView.reloadItems(at: Set(rows))
		hoverTracker?.itemsDidMove()
	}

	// MARK: Contents

	private var currentNode: PathNode? {
		stack.last
	}

	/// The folders from the root down to the one on screen.
	var location: [PathNode] {
		stack
	}

	/// Shows the root folder of the file browser again. Called when the root
	/// folder changes.
	func rootDidChange() {
		stack = dataSource?.rootPathNode.map { [$0] } ?? []
		reloadContents()
		scrollToTop()
	}

	/// Opens the start folder chosen with "Open Here at Startup", with the
	/// folders above it behind Back. Returns false if there is none inside
	/// the root folder.
	@discardableResult
	func showStartFolder() -> Bool {
		guard let root = dataSource?.rootPathNode,
		      let components = FileTreeStartFolder.components(inside: root.URL) else { return false }
		var location = [root]
		for component in components {
			guard let parent = location.last else { break }
			_ = parent.subpaths // reads the folder if it hasn't been read yet
			guard let child = parent.subpathsLookup?[component], Self.isFolder(child) else { break }
			location.append(child)
		}
		guard location.count > 1 else { return false }
		stack = location
		reloadContents()
		scrollToTop()
		return true
	}

	/// Called when the search field's results change, or the search ends.
	func searchDidChange() {
		reloadContents()
		scrollToTop()
	}

	/// Shows `folders` (root first) and selects `selection` in it. Used to
	/// match what the tree view showed.
	func show(location newStack: [PathNode], selecting selection: PathNode?) {
		// Asked of the data source: the grid's own note of it is from the
		// last time the grid was on screen.
		if dataSource?.searchResults == nil, !newStack.isEmpty {
			stack = newStack
		}
		reloadContents()
		guard let selection, let indexPath = indexPath(of: selection) else {
			itemsView.selectionIndexPaths = []
			scrollToTop()
			return
		}
		itemsView.selectionIndexPaths = [indexPath]
		reveal(indexPath)
	}

	/// Called after the data source re-read `node` from disk.
	func nodeDidReload(_ node: PathNode) {
		guard let changedPath = node.URL?.standardizedFileURL.path else { return }
		if let url = node.URL {
			FolderArtworkLoader.shared.forget(url)
		}

		// A reload hands out new node objects below `node`, so look up the
		// open folders again.
		let affected = stack.contains {
			let path = $0.URL?.standardizedFileURL.path ?? ""
			return path == changedPath || path.hasPrefix(changedPath + "/")
		}
		guard affected else {
			// The folder on screen may still show a tile for `node`.
			if folders.contains(where: { $0.URL?.standardizedFileURL.path == changedPath }) {
				reloadContents()
			}
			return
		}
		// Copying an album in reports each of its files: one reload for all.
		guard !stackRefreshPending else { return }
		stackRefreshPending = true
		DispatchQueue.main.async { [weak self] in
			guard let self else { return }
			self.stackRefreshPending = false
			self.refreshStack()
			self.reloadContents()
		}
	}

	private var stackRefreshPending = false

	/// Finds the open folders again in the tree as it is now, by name from
	/// the root down, stopping at one that is gone. The nodes held from
	/// before a reload are no longer the tree's, so the tree view could not
	/// be opened to them.
	private func refreshStack() {
		guard let root = dataSource?.rootPathNode else {
			stack = []
			return
		}
		var refreshed = [root]
		if stack.first?.URL?.standardizedFileURL.path == root.URL?.standardizedFileURL.path {
			for old in stack.dropFirst() {
				guard let name = old.lastPathComponent, let parent = refreshed.last else { break }
				_ = parent.subpaths // reads the folder if it hasn't been read yet
				guard let live = parent.subpathsLookup?[name], Self.isFolder(live),
				      let path = live.URL?.path, FileManager.default.fileExists(atPath: path) else { break }
				refreshed.append(live)
			}
		}
		stack = refreshed
	}

	/// Reloads now if the grid is on screen; otherwise when it is next shown.
	func reloadContents() {
		if isHidden {
			needsReload = true
			return
		}
		needsReload = false
		// What was selected stays selected through a reload.
		let selected = Set(selectedURLs)
		let nodes: [PathNode]
		if let results = dataSource?.searchResults {
			isShowingSearchResults = true
			nodes = results
		} else {
			isShowingSearchResults = false
			if stack.isEmpty, let root = dataSource?.rootPathNode {
				stack = [root]
			}
			nodes = (currentNode?.subpaths ?? []).compactMap { $0 as? PathNode }
		}

		folders = nodes.filter(Self.isFolder)
		files = nodes.filter { !Self.isFolder($0) }

		updateHeader()
		itemsView.reloadData()
		if !selected.isEmpty {
			// By position, in one pass: looking each one up was quadratic, a
			// long wait with thousands of files selected.
			var paths = Set<IndexPath>()
			for (section, nodes) in [(Section.folders, folders), (.files, files)] {
				for (item, node) in nodes.enumerated() {
					if let url = node.URL, selected.contains(url) {
						paths.insert(IndexPath(item: item, section: section.rawValue))
					}
				}
			}
			itemsView.selectionIndexPaths = paths
		}
		hoverTracker?.itemsDidMove()
	}

	/// Called by the view controller after switching to the grid.
	func didBecomeVisible() {
		if needsReload {
			reloadContents()
		}
	}

	static func isFolder(_ node: PathNode) -> Bool {
		node is DirectoryNode || node is SmartFolderNode
	}

	/// A cue sheet or playlist file, as opposed to a song. (Cog makes most
	/// audio files ContainerNodes too, so the node class doesn't tell.)
	static func isPlaylistFile(_ node: PathNode) -> Bool {
		guard let ext = node.URL?.pathExtension.lowercased() else { return false }
		return FolderArtworkLoader.playlistExtensions.contains(ext)
	}

	/// The album header shows when the open folder has songs of its own.
	private var showsAlbumHeader: Bool {
		!isShowingSearchResults && !files.isEmpty && stack.count > 1
	}

	private func updateHeader() {
		if isShowingSearchResults {
			titleField.stringValue = NSLocalizedString("Search Results", comment: "File tree grid header while searching")
			backButton.isEnabled = false
		} else {
			titleField.stringValue = currentNode?.display ?? ""
			backButton.isEnabled = stack.count > 1
		}
	}

	private func scrollToTop() {
		itemsView.scroll(.zero)
	}

	private func reveal(_ indexPath: IndexPath) {
		itemsView.layoutSubtreeIfNeeded()
		itemsView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
	}

	private func node(at indexPath: IndexPath) -> PathNode? {
		switch Section(rawValue: indexPath.section) {
		case .folders: return folders.indices.contains(indexPath.item) ? folders[indexPath.item] : nil
		case .files: return files.indices.contains(indexPath.item) ? files[indexPath.item] : nil
		case .albumHeader, nil: return nil
		}
	}

	private func indexPath(of node: PathNode) -> IndexPath? {
		if let index = folders.firstIndex(where: { $0 === node || $0.URL == node.URL }) {
			return IndexPath(item: index, section: Section.folders.rawValue)
		}
		if let index = files.firstIndex(where: { $0 === node || $0.URL == node.URL }) {
			return IndexPath(item: index, section: Section.files.rawValue)
		}
		return nil
	}

	// MARK: Selection, for the contextual menu and FileTreeController

	var selectedNodes: [PathNode] {
		itemsView.selectionIndexPaths.sorted().compactMap { node(at: $0) }
	}

	var selectedURLs: [URL] {
		selectedNodes.compactMap { $0.URL }
	}

	// MARK: Navigation

	func open(_ folder: PathNode) {
		guard Self.isFolder(folder) else { return }
		if isShowingSearchResults {
			// Opening a search result leaves the search and shows that folder
			// in its place in the hierarchy.
			dataSource?.endSearch()
			stack = stackLeading(to: folder)
		} else {
			stack.append(folder)
		}
		reloadContents()
		scrollToTop()
	}

	/// The folders from the root down to `folder`, so that Back works after
	/// opening a search result.
	private func stackLeading(to folder: PathNode) -> [PathNode] {
		guard let root = dataSource?.rootPathNode, let rootPath = root.URL?.standardizedFileURL.path,
		      let folderPath = folder.URL?.standardizedFileURL.path, folderPath.hasPrefix(rootPath + "/") else {
			return [folder]
		}
		var result = [root]
		let relative = folderPath.dropFirst(rootPath.count + 1).split(separator: "/")
		for component in relative {
			guard let parent = result.last else { break }
			_ = parent.subpaths // reads the folder if it hasn't been read yet
			guard let child = parent.subpathsLookup?[String(component)] else {
				return result + [folder]
			}
			result.append(child)
		}
		return result
	}

	@objc func goBack(_ sender: Any?) {
		guard !isShowingSearchResults, stack.count > 1 else { return }
		let left = stack.removeLast()
		reloadContents()

		// Select and reveal the folder we came out of.
		if let indexPath = indexPath(of: left) {
			itemsView.selectionIndexPaths = [indexPath]
			reveal(indexPath)
		} else {
			scrollToTop()
		}
	}

	// MARK: Playback

	/// Double-click: opens a folder, or plays its folder from that song.
	func activateItem(at indexPath: IndexPath) {
		guard let node = node(at: indexPath) else { return }
		if Self.isFolder(node) {
			open(node)
		} else {
			play(fromTrackAt: indexPath.item)
		}
	}

	/// Return key: plays what is selected.
	func playSelection() {
		let paths = itemsView.selectionIndexPaths.sorted()
		if paths.count == 1, paths[0].section == Section.files.rawValue {
			play(fromTrackAt: paths[0].item)
		} else {
			play(selectedURLs)
		}
	}

	func play(folder: PathNode) {
		if let url = folder.URL {
			play([url])
		}
	}

	/// Adds every song in the open folder and starts at the one at `index`,
	/// so the whole album is queued whichever song was picked. In search
	/// results, or for a cue sheet or playlist file, only that one item.
	private func play(fromTrackAt index: Int) {
		guard files.indices.contains(index), let clickedURL = files[index].URL else { return }
		if isShowingSearchResults || Self.isPlaylistFile(files[index]) {
			play([clickedURL])
			return
		}
		let songs = files.filter { !Self.isPlaylistFile($0) }.compactMap { $0.URL }
		controller?.doAddToPlaylist(songs, origin: .external, startingAt: clickedURL)
	}

	private func play(_ urls: [URL]) {
		guard !urls.isEmpty else { return }
		controller?.doAddToPlaylist(urls, origin: .external)
	}

	func playPauseResume() {
		controller?.playPauseResume(nil)
	}

	// MARK: NSCollectionViewDataSource

	func numberOfSections(in collectionView: NSCollectionView) -> Int {
		Section.allCases.count
	}

	func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
		switch Section(rawValue: section) {
		case .albumHeader: return showsAlbumHeader ? 1 : 0
		case .folders: return folders.count
		case .files: return files.count
		case nil: return 0
		}
	}

	func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
		switch Section(rawValue: indexPath.section) {
		case .albumHeader:
			let item = collectionView.makeItem(withIdentifier: FileTreeAlbumHeader.identifier, for: indexPath)
			if let header = item as? FileTreeAlbumHeader, let folder = currentNode {
				headerCoverSize = FolderArtworkLoader.pixelSize(points: albumArtworkSize, in: self)
				let parent = stack.count > 2 ? stack[stack.count - 2].display : nil
				let songCount = files.filter { !Self.isPlaylistFile($0) }.count
				header.configure(with: folder, parentName: parent, songCount: songCount,
				                 artworkSize: albumArtworkSize, width: availableWidth - 16) { [weak self] folder in
					self?.play(folder: folder)
				}
			}
			return item
		case .folders:
			let item = collectionView.makeItem(withIdentifier: FileTreeFolderTile.identifier, for: indexPath)
			if let tile = item as? FileTreeFolderTile, let node = node(at: indexPath) {
				let points = folderTileWidth(in: folderSectionWidth)
				tileCoverSize = FolderArtworkLoader.pixelSize(points: points, in: self)
				tile.configure(with: node, points: points) { [weak self] folder in
					self?.play(folder: folder)
				}
			}
			return item
		default:
			let item = collectionView.makeItem(withIdentifier: FileTreeTrackRow.identifier, for: indexPath)
			if let row = item as? FileTreeTrackRow, let node = node(at: indexPath) {
				row.configure(with: node, naming: trackNaming)
			}
			return item
		}
	}

	// MARK: NSCollectionViewDelegate

	// The album header can't be selected or dragged; its Play button plays.
	func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
		indexPaths.filter { $0.section != Section.albumHeader.rawValue }
	}

	func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
		!indexPaths.contains { $0.section == Section.albumHeader.rawValue }
	}

	func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
		guard let url = node(at: indexPath)?.URL else { return nil }
		// Same pasteboard contents as the tree view's drags.
		let item = NSPasteboardItem()
		item.setData(url.dataRepresentation, forType: .fileURL)
		return item
	}

	// MARK: NSCollectionViewDelegateFlowLayout

	// MARK: Covers of a window put away

	/// The tiles let go of their covers while the window is put away
	/// (ordered out for the immersive window or the mini player, or
	/// minimized), and show them again when it comes back. A window that is
	/// only covered by another keeps them.
	private var coversReleased = false

	override func viewWillMove(toWindow newWindow: NSWindow?) {
		super.viewWillMove(toWindow: newWindow)
		if let window {
			NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
		}
		if let newWindow {
			NotificationCenter.default.addObserver(self, selector: #selector(windowDidChangeOcclusionState(_:)),
			                                       name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
		}
	}

	@objc private func windowDidChangeOcclusionState(_ notification: Notification) {
		guard let window else { return }
		if !window.isVisible, !coversReleased {
			coversReleased = true
			for item in itemsView.visibleItems() {
				(item as? FileTreeFolderTile)?.releaseCover()
				(item as? FileTreeAlbumHeader)?.releaseCover()
			}
		} else if window.isVisible {
			restoreCovers()
		}
	}

	/// The covers let go of while the window was put away, again. Also
	/// called just before the window is brought back, so that it doesn't
	/// show empty tiles while it fades in.
	func restoreCovers() {
		guard coversReleased else { return }
		coversReleased = false
		reloadCoverItems()
	}

	/// A tile scrolled away waits to be used again without its cover.
	func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
		(item as? FileTreeFolderTile)?.releaseCover()
		(item as? FileTreeAlbumHeader)?.releaseCover()
	}

	/// The sizes the covers on screen were decoded at, to tell when the
	/// tiles or the header have grown past them.
	private var tileCoverSize = 0
	private var headerCoverSize = 0

	/// Grown tiles or a grown header (the size slider, a pinch, a wider
	/// window) get their covers again, sharper.
	private func sharpenCoversIfNeeded() {
		guard !coversReleased else { return }
		let tile = FolderArtworkLoader.pixelSize(points: folderTileWidth(in: folderSectionWidth), in: self)
		let header = FolderArtworkLoader.pixelSize(points: albumArtworkSize, in: self)
		if tile > tileCoverSize || (showsAlbumHeader && header > headerCoverSize) {
			reloadCoverItems()
		}
	}

	private func reloadCoverItems() {
		let shown = itemsView.indexPathsForVisibleItems().filter { $0.section != Section.files.rawValue }
		if !shown.isEmpty {
			itemsView.reloadItems(at: shown)
			hoverTracker?.itemsDidMove()
		}
	}

	override func viewDidChangeBackingProperties() {
		super.viewDidChangeBackingProperties()
		sharpenCoversIfNeeded()
	}

	/// The width the items are laid out in: the same whether or not a
	/// scroll bar is showing (see GridLayoutWidth).
	private var availableWidth: CGFloat {
		GridLayoutWidth.stable(for: scrollView)
	}

	/// The width a section's items are laid out in.
	private func sectionWidth(_ section: Int) -> CGFloat {
		let inset = sectionInset(for: section, slack: 0)
		return max(1, availableWidth - inset.left - inset.right)
	}

	private var folderSectionWidth: CGFloat {
		sectionWidth(Section.folders.rawValue)
	}

	/// As many columns as fit at the chosen size, then stretched to fill the
	/// row so the gaps stay even.
	private func folderTileWidth(in width: CGFloat) -> CGFloat {
		let spacing = Self.tileSpacing
		let target = CGFloat(tileSize)
		let columns = max(1, Int((width + spacing) / (target + spacing)))
		return floor((width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
	}

	private var albumArtworkSize: CGFloat {
		let width = availableWidth - 16
		return max(80, min(floor(width * 0.4), 220))
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
		let width = sectionWidth(indexPath.section)
		switch Section(rawValue: indexPath.section) {
		case .albumHeader:
			return NSSize(width: width, height: albumArtworkSize + 16)
		case .folders:
			// As many columns as fit at the chosen size, then stretched to
			// fill the row so the gaps stay even.
			let tileWidth = folderTileWidth(in: width)
			return NSSize(width: tileWidth, height: tileWidth + Self.tileLabelHeight)
		default:
			return NSSize(width: width, height: Self.rowHeight)
		}
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
		// The room kept for the scroll bar goes to the right margin while
		// the bar is not showing.
		sectionInset(for: section, slack: GridLayoutWidth.slack(for: scrollView))
	}

	private func sectionInset(for section: Int, slack: CGFloat) -> NSEdgeInsets {
		switch Section(rawValue: section) {
		case .albumHeader:
			return showsAlbumHeader ? NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8 + slack) : NSEdgeInsets()
		case .folders:
			return folders.isEmpty ? NSEdgeInsets() : NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8 + slack)
		default:
			return files.isEmpty ? NSEdgeInsets() : NSEdgeInsets(top: 2, left: 6, bottom: 8, right: 6 + slack)
		}
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat {
		section == Section.folders.rawValue ? Self.tileSpacing : 0
	}

	func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
		section == Section.folders.rawValue ? Self.tileSpacing : 0
	}
}

// MARK: - Collection view

/// Adds double-click, pinch, the file browser's keys and its contextual menu.
final class FileTreeCollectionView: NSCollectionView {
	weak var gridView: FileTreeGridView?

	override var acceptsFirstResponder: Bool {
		true
	}

	override func mouseDown(with event: NSEvent) {
		window?.makeFirstResponder(self)
		super.mouseDown(with: event)
		// Every second click: two double-clicks in quick succession arrive
		// as clicks 2 and 4.
		if event.clickCount > 0, event.clickCount % 2 == 0 {
			let point = convert(event.locationInWindow, from: nil)
			if let indexPath = indexPathForItem(at: point) {
				gridView?.activateItem(at: indexPath)
			}
		}
	}

	override func magnify(with event: NSEvent) {
		gridView?.zoom(by: event.magnification)
	}

	override func keyDown(with event: NSEvent) {
		let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
		let characters = event.charactersIgnoringModifiers ?? ""

		if characters.count == 1, let c = characters.utf16.first {
			let returnKeys = [UInt16(NSEnterCharacter), UInt16(NSCarriageReturnCharacter)]
			if modifiers.isEmpty && returnKeys.contains(c) {
				gridView?.playSelection()
				return
			}
			if modifiers.isEmpty && c == UInt16(UnicodeScalar(" ").value) {
				gridView?.playPauseResume()
				return
			}
			if (modifiers.isEmpty && c == UInt16(NSDeleteCharacter)) ||
			   (modifiers == [.command] && characters == "[") {
				gridView?.goBack(self)
				return
			}
		}
		super.keyDown(with: event)
	}

	// Select the item under the mouse before showing the menu, as the tree view does.
	override func menu(for event: NSEvent) -> NSMenu? {
		window?.makeFirstResponder(self)
		let point = convert(event.locationInWindow, from: nil)
		if let indexPath = indexPathForItem(at: point), indexPath.section != 0 {
			if !selectionIndexPaths.contains(indexPath) {
				selectionIndexPaths = [indexPath]
			}
		} else {
			selectionIndexPaths = []
		}
		return menu
	}
}

// MARK: - Items

/// Rounded highlight behind a tile or row: tinted when selected, faint on hover.
final class FileTreeItemBackgroundView: NSView {
	var isSelected = false {
		didSet { needsDisplay = true }
	}
	var isHovered = false {
		didSet { needsDisplay = true }
	}

	override var wantsUpdateLayer: Bool {
		true
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layer?.cornerRadius = 6
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		wantsLayer = true
		layer?.cornerRadius = 6
	}

	override func updateLayer() {
		let color: NSColor
		if isSelected {
			color = NSColor.controlAccentColor.withAlphaComponent(0.28)
		} else if isHovered {
			color = NSColor.labelColor.withAlphaComponent(0.06)
		} else {
			color = .clear
		}
		layer?.backgroundColor = color.cgColor
	}
}

/// Album art scaled to fill a square with rounded corners, or a folder icon
/// when there is none.
final class FileTreeArtworkView: NSView {
	private let placeholderView = NSImageView()

	static let folderIcon: NSImage = {
		let icon = (NSImage(named: NSImage.folderName)?.copy() as? NSImage) ?? NSImage()
		icon.size = NSSize(width: 128, height: 128)
		return icon
	}()

	override var wantsUpdateLayer: Bool {
		true
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setUp()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setUp()
	}

	private func setUp() {
		wantsLayer = true
		layer?.cornerRadius = 6
		layer?.masksToBounds = true
		layer?.contentsGravity = .resizeAspectFill

		placeholderView.translatesAutoresizingMaskIntoConstraints = false
		placeholderView.imageScaling = .scaleProportionallyUpOrDown
		addSubview(placeholderView)
		NSLayoutConstraint.activate([
			placeholderView.centerXAnchor.constraint(equalTo: centerXAnchor),
			placeholderView.centerYAnchor.constraint(equalTo: centerYAnchor),
			placeholderView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.55),
			placeholderView.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.55)
		])
	}

	func show(artwork: CGImage?, placeholder: NSImage?) {
		layer?.contents = artwork
		placeholderView.image = artwork == nil ? placeholder : nil
		placeholderView.isHidden = artwork != nil
		needsDisplay = true
	}

	/// Shows the artwork for `url`, loading it if needed. Returns the load
	/// so the caller can cancel it when reused; `isCurrent` is checked before
	/// a late result is shown.
	/// `points` is how wide the cover is shown: it is decoded for that.
	func load(_ url: URL, points: CGFloat, isCurrent: @escaping @MainActor () -> Bool) -> Operation? {
		let size = FolderArtworkLoader.pixelSize(points: points, in: self)
		if let cached = FolderArtworkLoader.shared.cachedThumbnail(for: url, size: size) {
			show(artwork: cached, placeholder: Self.folderIcon)
			return nil
		}
		show(artwork: nil, placeholder: nil)
		let isCurrentBox = MainActorBox(isCurrent)
		return FolderArtworkLoader.shared.loadThumbnail(for: url, size: size) { [weak self] image in
			guard let self, isCurrentBox.value() else { return }
			self.show(artwork: image, placeholder: Self.folderIcon)
		}
	}

	override func updateLayer() {
		layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor
	}
}

/// Carries a main-actor closure into a @Sendable one.
private struct MainActorBox: @unchecked Sendable {
	let value: @MainActor () -> Bool
	init(_ value: @escaping @MainActor () -> Bool) {
		self.value = value
	}
}

/// The width a vertically scrolling grid lays its items out in.
///
/// Where scroll bars are always shown (System Settings, or a mouse
/// connected), a scroll bar takes room when it appears. Sizing the tiles by
/// the room there is at the moment made them change size as the bar came and
/// went; narrower tiles are shorter, so on a page about one screen long that
/// could send the bar away again, and bring it back. The room for the bar is
/// set aside all the time instead, and given to the right margin while the
/// bar is not showing, so the tiles never move.
@MainActor
enum GridLayoutWidth {
	/// The scroll view's width less a scroll bar's, where bars take room.
	static func stable(for scrollView: NSScrollView) -> CGFloat {
		var width = scrollView.frame.width
		if scrollView.scrollerStyle == .legacy, scrollView.hasVerticalScroller {
			width -= NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
		}
		return max(1, width)
	}

	/// What the visible part has over that: added to the right margin.
	static func slack(for scrollView: NSScrollView) -> CGFloat {
		max(0, scrollView.contentView.bounds.width - stable(for: scrollView))
	}
}

/// An item of a grid or list that lights up under the pointer.
@MainActor
protocol PointerHoverable: AnyObject {
	/// Told the same thing again at times; does nothing then.
	func setPointerHover(_ hovered: Bool)
}

/// Lights up the one item of a scroll view that is under the pointer.
///
/// The items don't track the mouse themselves. An item scrolled out from
/// under a still pointer is not told that the mouse has left it, and items
/// are reused as they scroll, so when each kept a highlight of its own,
/// several stayed lit. Here the pointer's place is looked up instead, when
/// the mouse moves and when scrolling stops, and only the item found there
/// is lit: two can't be lit at once, and anything missed is put right the
/// next time. Nothing is lit while the items are moving.
@MainActor
final class PointerHoverTracker: NSObject {
	private static let settleTime: TimeInterval = 0.15

	private weak var scrollView: NSScrollView?
	private let itemAt: (NSPoint) -> PointerHoverable?
	private let visibleItems: () -> [PointerHoverable]
	private weak var hovered: PointerHoverable?
	private var isSettling = false
	private var settleTimer: Timer?

	/// `itemAt` is given the pointer's place in window coordinates.
	init(scrollView: NSScrollView,
	     itemAt: @escaping (NSPoint) -> PointerHoverable?,
	     visibleItems: @escaping () -> [PointerHoverable]) {
		self.scrollView = scrollView
		self.itemAt = itemAt
		self.visibleItems = visibleItems
		super.init()
		// One area for the whole scroll view, made once; it keeps to the
		// visible part by itself. The events only say "look again".
		scrollView.addTrackingArea(NSTrackingArea(rect: .zero,
		                                          options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
		                                          owner: self, userInfo: nil))
		scrollView.contentView.postsBoundsChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(clipViewDidScroll(_:)),
		                                       name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
		NotificationCenter.default.addObserver(self, selector: #selector(applicationDidResignActive(_:)),
		                                       name: NSApplication.didResignActiveNotification, object: nil)
		// Times the pointer may be somewhere new without having moved over
		// the list: the app comes forward, or a menu closes.
		for name in [NSApplication.didBecomeActiveNotification, NSMenu.didEndTrackingNotification] {
			NotificationCenter.default.addObserver(self, selector: #selector(pointerMayHaveMoved(_:)), name: name, object: nil)
		}
	}

	@objc private func pointerMayHaveMoved(_ notification: Notification) {
		itemsDidMove()
	}

	@objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
		update(sweep: false)
	}

	@objc(mouseMoved:) func mouseMoved(with event: NSEvent) {
		update(sweep: false)
	}

	@objc(mouseExited:) func mouseExited(with event: NSEvent) {
		update(sweep: false)
	}

	@objc private func clipViewDidScroll(_ notification: Notification) {
		itemsDidMove()
	}

	@objc private func applicationDidResignActive(_ notification: Notification) {
		update(sweep: true)
	}

	/// The items scrolled, or were replaced: nothing is lit until they have
	/// been still for a moment.
	func itemsDidMove() {
		if !isSettling {
			isSettling = true
			update(sweep: true)
		}
		if let settleTimer, settleTimer.isValid {
			settleTimer.fireDate = Date(timeIntervalSinceNow: Self.settleTime)
		} else {
			// Common modes, so that it also fires while the mouse is tracked.
			let timer = Timer(timeInterval: Self.settleTime, target: self, selector: #selector(itemsDidSettle(_:)), userInfo: nil, repeats: false)
			// Leeway for the system to fire it with other work.
			timer.tolerance = 0.03
			RunLoop.main.add(timer, forMode: .common)
			settleTimer = timer
		}
	}

	@objc private func itemsDidSettle(_ timer: Timer) {
		settleTimer = nil
		isSettling = false
		update(sweep: true)
	}

	/// Lights the item under the pointer and no other. With `sweep`, every
	/// other item on screen is told so, not only the one lit before.
	private func update(sweep: Bool) {
		var target: PointerHoverable?
		if !isSettling, NSApp.isActive, let scrollView, let window = scrollView.window, window.isVisible,
		   !scrollView.isHiddenOrHasHiddenAncestor {
			let point = window.mouseLocationOutsideOfEventStream
			let clipView = scrollView.contentView
			if clipView.bounds.contains(clipView.convert(point, from: nil)) {
				target = itemAt(point)
			}
		}
		let changed = hovered !== target
		if changed {
			hovered?.setPointerHover(false)
		}
		hovered = target
		// Every time: a reused item has forgotten that it was lit.
		target?.setPointerHover(true)
		if changed || sweep {
			for item in visibleItems() where item !== target {
				item.setPointerHover(false)
			}
		}
	}
}

/// The open folder's cover, name and a Play button, above its songs.
final class FileTreeAlbumHeader: NSCollectionViewItem {
	static let identifier = NSUserInterfaceItemIdentifier("FileTreeAlbumHeader")

	private let artworkView = FileTreeArtworkView()
	private let titleField = NSTextField(wrappingLabelWithString: "")
	private let subtitleField = NSTextField(labelWithString: "")
	private let countField = NSTextField(labelWithString: "")
	private let playButton = NSButton()

	private var node: PathNode?
	private var onPlay: ((PathNode) -> Void)?
	private var loadOperation: Operation?

	override func viewDidLayout() {
		super.viewDidLayout()
		let width = max(40, view.bounds.width - max(0, view.bounds.height - 16) - 12)
		if titleField.preferredMaxLayoutWidth != width {
			titleField.preferredMaxLayoutWidth = width
		}
	}

	override func loadView() {
		let root = NSView()
		view = root
		for subview in [artworkView, titleField, subtitleField, countField, playButton] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}

		titleField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)
		titleField.maximumNumberOfLines = 3
		titleField.lineBreakMode = .byTruncatingTail
		titleField.cell?.truncatesLastVisibleLine = true
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		for field in [subtitleField, countField] {
			field.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
			field.textColor = .secondaryLabelColor
			field.lineBreakMode = .byTruncatingTail
			field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		}

		playButton.bezelStyle = .rounded
		playButton.title = NSLocalizedString("Play", comment: "File tree grid album header play button")
		playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
		playButton.imagePosition = .imageLeading
		playButton.target = self
		playButton.action = #selector(playClicked(_:))

		// The cover fills the item's height, which the layout sets and sets
		// again when the sidebar is resized; a width set once, when the
		// header was made, left the cover too big or too small after that.
		NSLayoutConstraint.activate([
			artworkView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			artworkView.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
			artworkView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
			artworkView.widthAnchor.constraint(equalTo: artworkView.heightAnchor),

			titleField.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 12),
			titleField.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			titleField.topAnchor.constraint(equalTo: artworkView.topAnchor, constant: 2),

			subtitleField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
			subtitleField.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			subtitleField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 2),

			countField.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
			countField.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			countField.topAnchor.constraint(equalTo: subtitleField.bottomAnchor, constant: 2),

			playButton.leadingAnchor.constraint(equalTo: titleField.leadingAnchor, constant: -6),
			playButton.bottomAnchor.constraint(equalTo: artworkView.bottomAnchor)
		])
	}

	func configure(with folder: PathNode, parentName: String?, songCount: Int, artworkSize: CGFloat, width: CGFloat, onPlay: @escaping (PathNode) -> Void) {
		node = folder
		self.onPlay = onPlay
		titleField.preferredMaxLayoutWidth = max(40, width - artworkSize - 12)
		titleField.stringValue = folder.display ?? ""
		subtitleField.stringValue = parentName ?? ""
		subtitleField.isHidden = parentName == nil
		countField.stringValue = String.localizedStringWithFormat(
			NSLocalizedString("%ld songs", comment: "Number of songs (immersive mode, file browser grid)"), songCount)

		loadOperation?.cancel()
		loadOperation = nil
		guard let url = folder.URL else {
			artworkView.show(artwork: nil, placeholder: FileTreeArtworkView.folderIcon)
			return
		}
		loadOperation = artworkView.load(url, points: artworkSize) { [weak self] in
			self?.node?.URL == url
		}
	}

	/// Lets go of the cover while the window is put away.
	func releaseCover() {
		loadOperation?.cancel()
		loadOperation = nil
		artworkView.show(artwork: nil, placeholder: nil)
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		loadOperation?.cancel()
		loadOperation = nil
		node = nil
	}

	@objc private func playClicked(_ sender: Any?) {
		if let node {
			onPlay?(node)
		}
	}
}

/// A folder in the grid: its artwork, its name, and a play button on hover.
final class FileTreeFolderTile: NSCollectionViewItem, PointerHoverable {
	static let identifier = NSUserInterfaceItemIdentifier("FileTreeFolderTile")

	private let backgroundView = FileTreeItemBackgroundView()
	private let artworkView = FileTreeArtworkView()
	private let titleField = NSTextField(labelWithString: "")
	private let playButton = NSButton()

	private var node: PathNode?
	private var onPlay: ((PathNode) -> Void)?
	private var loadOperation: Operation?

	override func loadView() {
		let root = NSView()
		view = root

		for subview in [backgroundView, artworkView, titleField, playButton] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}

		titleField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
		titleField.alignment = .center
		titleField.lineBreakMode = .byTruncatingTail
		titleField.maximumNumberOfLines = 2
		titleField.cell?.truncatesLastVisibleLine = true
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		playButton.isBordered = false
		playButton.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: NSLocalizedString("Play", comment: "File tree grid play button"))
		playButton.imageScaling = .scaleProportionallyUpOrDown
		playButton.contentTintColor = .white
		playButton.toolTip = NSLocalizedString("Play this folder", comment: "File tree grid play button tooltip")
		playButton.target = self
		playButton.action = #selector(playClicked(_:))
		playButton.isHidden = true
		let shadow = NSShadow()
		shadow.shadowBlurRadius = 4
		shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
		playButton.shadow = shadow

		NSLayoutConstraint.activate([
			backgroundView.topAnchor.constraint(equalTo: root.topAnchor),
			backgroundView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			backgroundView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
			backgroundView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

			artworkView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
			artworkView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
			artworkView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
			artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor),

			titleField.topAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: 4),
			titleField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
			titleField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),

			playButton.trailingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: -6),
			playButton.bottomAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: -6),
			playButton.widthAnchor.constraint(equalToConstant: 28),
			playButton.heightAnchor.constraint(equalToConstant: 28)
		])
	}

	func configure(with node: PathNode, points: CGFloat, onPlay: @escaping (PathNode) -> Void) {
		self.node = node
		self.onPlay = onPlay
		titleField.stringValue = node.display ?? ""
		view.toolTip = node.display
		backgroundView.isSelected = isSelected

		loadOperation?.cancel()
		loadOperation = nil
		guard let url = node.URL else {
			artworkView.show(artwork: nil, placeholder: FileTreeArtworkView.folderIcon)
			return
		}
		// The tile may be reused for another folder before the artwork arrives.
		loadOperation = artworkView.load(url, points: points) { [weak self] in
			self?.node?.URL == url
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		loadOperation?.cancel()
		loadOperation = nil
		node = nil
		isPointerHovered = false
		playButton.isHidden = true
		backgroundView.isHovered = false
		artworkView.show(artwork: nil, placeholder: nil)
	}

	/// Lets go of the cover while the window is put away.
	func releaseCover() {
		loadOperation?.cancel()
		loadOperation = nil
		artworkView.show(artwork: nil, placeholder: nil)
	}

	override var isSelected: Bool {
		didSet { backgroundView.isSelected = isSelected }
	}

	private var isPointerHovered = false

	func setPointerHover(_ hovered: Bool) {
		guard hovered != isPointerHovered else { return }
		isPointerHovered = hovered
		backgroundView.isHovered = hovered
		playButton.isHidden = !hovered
	}

	@objc private func playClicked(_ sender: Any?) {
		if let node {
			onPlay?(node)
		}
	}
}

/// A song in the open folder, shown as a list row.
final class FileTreeTrackRow: NSCollectionViewItem, PointerHoverable {
	static let identifier = NSUserInterfaceItemIdentifier("FileTreeTrackRow")

	private let backgroundView = FileTreeItemBackgroundView()
	private let iconView = NSImageView()
	private let titleField = NSTextField(labelWithString: "")

	private var node: PathNode?
	private var loadOperation: Operation?

	override func loadView() {
		let root = NSView()
		view = root

		for subview in [backgroundView, iconView, titleField] as [NSView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			root.addSubview(subview)
		}

		titleField.lineBreakMode = .byTruncatingTail
		titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		iconView.imageScaling = .scaleProportionallyDown

		NSLayoutConstraint.activate([
			backgroundView.topAnchor.constraint(equalTo: root.topAnchor),
			backgroundView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
			backgroundView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
			backgroundView.trailingAnchor.constraint(equalTo: root.trailingAnchor),

			iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
			iconView.centerYAnchor.constraint(equalTo: root.centerYAnchor),
			iconView.widthAnchor.constraint(equalToConstant: 16),
			iconView.heightAnchor.constraint(equalToConstant: 16),

			titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
			titleField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
			titleField.centerYAnchor.constraint(equalTo: root.centerYAnchor)
		])
	}

	func configure(with node: PathNode, naming: FileTreeTrackNaming) {
		self.node = node
		iconView.image = node.icon
		view.toolTip = node.display
		backgroundView.isSelected = isSelected

		loadOperation?.cancel()
		loadOperation = nil
		let fileName = node.display ?? ""
		// Cue sheets and playlists keep their file names.
		guard naming != .fileName, !FileTreeGridView.isPlaylistFile(node), let url = node.URL else {
			titleField.stringValue = fileName
			return
		}
		if let cached = TrackTagLoader.shared.cachedTags(for: url) {
			titleField.stringValue = Self.name(fileName: fileName, tags: cached, naming: naming)
			return
		}
		titleField.stringValue = fileName
		loadOperation = TrackTagLoader.shared.loadTags(for: url) { [weak self] tags in
			guard let self, self.node?.URL == url else { return }
			self.titleField.stringValue = Self.name(fileName: fileName, tags: tags, naming: naming)
		}
	}

	/// The song's name as chosen in the ⋯ menu, falling back to the file name
	/// when the file has no title tag.
	private static func name(fileName: String, tags: TrackTags, naming: FileTreeTrackNaming) -> String {
		guard let title = tags.title else { return fileName }
		switch naming {
		case .fileName:
			return fileName
		case .title:
			return title
		case .numberAndTitle:
			guard tags.track > 0 else { return title }
			let number = tags.disc > 1 ? String(format: "%ld-%02ld", tags.disc, tags.track) : String(format: "%02ld", tags.track)
			return "\(number)  \(title)"
		}
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		loadOperation?.cancel()
		loadOperation = nil
		node = nil
		isPointerHovered = false
		backgroundView.isHovered = false
	}

	override var isSelected: Bool {
		didSet { backgroundView.isSelected = isSelected }
	}

	private var isPointerHovered = false

	func setPointerHover(_ hovered: Bool) {
		guard hovered != isPointerHovered else { return }
		isPointerHovered = hovered
		backgroundView.isHovered = hovered
	}
}
