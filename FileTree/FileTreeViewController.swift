//
//  FileTreeViewController.swift
//  Cog
//
//  Created by Vincent Spader on 6/21/08.
//  Copyright 2008 Vincent Spader. All rights reserved.
//

import AppKit

@objc(FileTreeViewController)
class FileTreeViewController: NSViewController, NSMenuItemValidation {
	@IBOutlet var playlistLoader: PlaylistLoader?
	@IBOutlet var playbackController: PlaybackController?
	@IBOutlet var fileTreeOutlineView: FileTreeOutlineView?

	private var appliedSafeAreaTopInset: CGFloat = 0

	/// The cover grid, shown instead of the tree when the user picks it.
	private(set) var gridView: FileTreeGridView?
	private var viewModeButton: NSButton?
	/// The folder last opened in the tree, for when nothing is selected there.
	private weak var lastExpandedNode: PathNode?
	private static let gridModeDefaultsKey = "fileTreeShowsGrid"

	var isGridMode: Bool {
		UserDefaults.standard.bool(forKey: Self.gridModeDefaultsKey)
	}

	/// The grid view while it is the one on screen, otherwise nil.
	var activeGridView: FileTreeGridView? {
		isGridMode ? gridView : nil
	}

	override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
		super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
	}

	convenience init() {
		self.init(nibName: "FileTree", bundle: Bundle.main)
		UserDefaults.standard.register(defaults: ["FileTreeShowSideView": false,
		                                          Self.gridModeDefaultsKey: false])
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		fileTreeOutlineView?.style = .sourceList
		setUpGridView()
		applyViewMode()

		if let outlineView = fileTreeOutlineView {
			NotificationCenter.default.addObserver(self, selector: #selector(outlineItemDidExpand(_:)),
			                                       name: NSOutlineView.itemDidExpandNotification, object: outlineView)
			NotificationCenter.default.addObserver(self, selector: #selector(outlineItemDidCollapse(_:)),
			                                       name: NSOutlineView.itemDidCollapseNotification, object: outlineView)
		}
	}

	@objc private func outlineItemDidExpand(_ notification: Notification) {
		lastExpandedNode = notification.userInfo?["NSObject"] as? PathNode
	}

	@objc private func outlineItemDidCollapse(_ notification: Notification) {
		if let node = notification.userInfo?["NSObject"] as? PathNode, node === lastExpandedNode {
			lastExpandedNode = fileTreeOutlineView?.parent(forItem: node) as? PathNode
		}
	}

	override func viewDidAppear() {
		super.viewDidAppear()
		// AppController points the sidebar's focus at the tree on launch;
		// point it at the grid instead while the grid is showing. The split
		// view is the parent only from here on.
		updateSidebarForViewMode()
	}

	// MARK: Grid view

	// The grid takes the tree's place: same frame, below the search field.
	// The view uses autoresizing masks, so the grid and the button are placed
	// by frame here, before the first layout, like the search field.
	private func setUpGridView() {
		guard let outlineView = fileTreeOutlineView,
		      let scrollView = outlineView.enclosingScrollView,
		      let container = scrollView.superview else { return }

		let grid = FileTreeGridView(frame: scrollView.frame)
		grid.autoresizingMask = [.width, .height]
		grid.controller = self
		grid.isHidden = true
		let dataSource = outlineView.dataSource as? FileTreeDataSource
		grid.dataSource = dataSource
		dataSource?.gridView = grid
		grid.itemsView.menu = outlineView.menu
		container.addSubview(grid, positioned: .above, relativeTo: scrollView)
		gridView = grid
		grid.rootDidChange()
		installStartFolderMenuItem()

		// Open in the start folder at launch, in whichever view is showing.
		if grid.showStartFolder() {
			DispatchQueue.main.async { [weak self] in
				guard let self, !self.isGridMode else { return }
				self.showGridLocationInTree()
			}
		}

		// The switch sits at the right end of the top bar; the folder
		// pop-up gives up the room for it.
		if let pathControl = container.subviews.first(where: { $0 is NSPathControl }) {
			let size: CGFloat = 24
			var pathFrame = pathControl.frame
			pathFrame.size.width -= size + 4
			pathControl.frame = pathFrame

			let button = NSButton(frame: NSRect(x: pathFrame.maxX + 2,
			                                    y: round(pathFrame.midY - size / 2),
			                                    width: size, height: size))
			button.isBordered = false
			button.imagePosition = .imageOnly
			button.imageScaling = .scaleProportionallyDown
			button.autoresizingMask = [.minXMargin, .minYMargin]
			button.target = self
			button.action = #selector(toggleGridView(_:))
			container.addSubview(button)
			viewModeButton = button
		}
	}

	/// "Open Here at Startup", after Set as Root in the menu the tree and grid share.
	private func installStartFolderMenuItem() {
		guard let menu = fileTreeOutlineView?.menu,
		      let rootIndex = menu.items.firstIndex(where: { $0.action == NSSelectorFromString("setAsRoot:") }) else { return }
		let item = NSMenuItem(title: NSLocalizedString("Open Here at Startup", comment: "File tree menu item"),
		                      action: NSSelectorFromString("setAsStartFolder:"), keyEquivalent: "")
		item.target = menu.items[rootIndex].target
		item.toolTip = NSLocalizedString("The file browser opens inside this folder when Pinion starts. Choose it again to stop.", comment: "File tree menu item tooltip")
		menu.insertItem(item, at: rootIndex + 1)
	}

	@IBAction func toggleGridView(_ sender: Any?) {
		let showGrid = !isGridMode
		UserDefaults.standard.set(showGrid, forKey: Self.gridModeDefaultsKey)
		applyViewMode()
		// Both views stay at the same place in the folders.
		if showGrid {
			showTreeLocationInGrid()
		} else {
			showGridLocationInTree()
		}
		let focus: NSView? = isGridMode ? gridView?.itemsView : fileTreeOutlineView
		if let focus {
			view.window?.makeFirstResponder(focus)
		}
	}

	private func applyViewMode() {
		let showGrid = isGridMode && gridView != nil
		fileTreeOutlineView?.enclosingScrollView?.isHidden = showGrid
		gridView?.isHidden = !showGrid
		if showGrid {
			gridView?.didBecomeVisible()
		}

		let symbol = showGrid ? "list.bullet.indent" : "square.grid.2x2"
		let label = showGrid
			? NSLocalizedString("Show as List", comment: "File tree view mode button")
			: NSLocalizedString("Show as Grid", comment: "File tree view mode button")
		viewModeButton?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
		viewModeButton?.toolTip = label
		updateSidebarForViewMode()
	}

	/// Opens the tree down to the grid's folder and selects what the grid
	/// has selected, or else that folder.
	private func showGridLocationInTree() {
		guard let outlineView = fileTreeOutlineView, let gridView else { return }
		let location = gridView.location
		if !gridView.isShowingSearchResults {
			outlineView.collapseItem(nil, collapseChildren: true)
			for folder in location.dropFirst() {
				outlineView.expandItem(folder)
			}
		}

		let target = gridView.selectedNodes.first ?? (location.count > 1 ? location.last : nil)
		if let target {
			let row = outlineView.row(forItem: target)
			if row >= 0 {
				outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
				outlineView.scrollRowToVisible(row)
				return
			}
		}
		outlineView.deselectAll(nil)
		outlineView.scrollRowToVisible(0)
	}

	/// Opens the grid at the tree's place: inside the selected folder if it
	/// is expanded, otherwise in the folder that holds the selection, with
	/// the selection selected. With nothing selected, at the folder last
	/// expanded.
	private func showTreeLocationInGrid() {
		guard let outlineView = fileTreeOutlineView, let gridView,
		      let root = (outlineView.dataSource as? FileTreeDataSource)?.rootPathNode else { return }

		var openFolder: PathNode?
		var selection: PathNode?
		if outlineView.selectedRow >= 0, let item = outlineView.item(atRow: outlineView.selectedRow) as? PathNode {
			if FileTreeGridView.isFolder(item) && outlineView.isItemExpanded(item) {
				openFolder = item
			} else {
				selection = item
				openFolder = outlineView.parent(forItem: item) as? PathNode
			}
		} else if let last = lastExpandedNode, outlineView.row(forItem: last) >= 0, outlineView.isItemExpanded(last) {
			openFolder = last
		}

		// A track inside an expanded cue sheet: show the cue sheet in its folder.
		while let folder = openFolder, !FileTreeGridView.isFolder(folder) {
			selection = folder
			openFolder = outlineView.parent(forItem: folder) as? PathNode
		}

		var location: [PathNode] = []
		var node = openFolder
		while let folder = node {
			location.insert(folder, at: 0)
			node = outlineView.parent(forItem: folder) as? PathNode
		}
		location.insert(root, at: 0)
		gridView.show(location: location, selecting: selection)
	}

	private func updateSidebarForViewMode() {
		guard let splitViewController = parent as? MainSplitViewController else { return }
		splitViewController.sidebarFirstResponder = isGridMode ? gridView?.itemsView : fileTreeOutlineView
		// The grid may be widened for several columns of tiles; the tree keeps
		// the sidebar's own limit (MainSplitViewController sets 400).
		let gridMaximumWidth: CGFloat = 1200
		let treeMaximumWidth: CGFloat = 400
		splitViewController.sidebarItem?.maximumThickness = isGridMode && gridView != nil ? gridMaximumWidth : treeMaximumWidth
	}

	// The view is laid out with autoresizing masks, so when the sidebar extends
	// into the titlebar (full-height layout) the top controls must be shifted
	// down below the titlebar and toolbar manually. The inset changes when the
	// toolbar style is toggled at runtime, hence the delta-based adjustment.
	//
	// Derive the inset from the window's content layout rect, not the view's
	// safe-area top inset: in the expanded toolbar style the safe area reports
	// only the titlebar and omits the toolbar row beneath it, which would leave
	// the controls inside the window's drag region (clicking them moves the
	// window). The content layout rect spans both rows in either toolbar style.
	override func viewWillLayout() {
		super.viewWillLayout()

		let topInset = view.window.map { $0.frame.height - $0.contentLayoutRect.height } ?? view.safeAreaInsets.top
		let delta = topInset - appliedSafeAreaTopInset
		if delta != 0 {
			for subview in view.subviews {
				var frame = subview.frame
				if subview.autoresizingMask.contains(.height) {
					frame.size.height -= delta
				} else {
					frame.origin.y -= delta
				}
				subview.frame = frame
			}
			appliedSafeAreaTopInset = topInset
		}
	}

	private var sidebarItem: NSSplitViewItem? {
		if let parent = parent as? NSSplitViewController {
			return parent.splitViewItem(for: self)
		}
		return nil
	}

	@IBAction func toggleSideView(_ sender: Any?) {
		if let parent = parent as? NSSplitViewController {
			parent.toggleSidebar(sender)
		}
	}

	@IBAction func collapseAll(_ sender: Any?) {
		fileTreeOutlineView?.collapseItem(nil, collapseChildren: true)
	}

	func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
		if menuItem.action == #selector(toggleSideView(_:)) {
			menuItem.state = (sidebarItem != nil && !(sidebarItem!.isCollapsed)) ? .on : .off
		}
		return true
	}

	@objc func doAddToPlaylist(_ urls: [Any], origin: URLOrigin) {
		doAddToPlaylist(urls, origin: origin, startingAt: nil)
	}

	/// Adds `urls`; if that starts playback, it starts at `startURL`.
	func doAddToPlaylist(_ urls: [Any], origin: URLOrigin, startingAt startURL: URL?) {
		var loadEntryData: [String: Any] = ["entries": urls,
		                                    "sort": true,
		                                    "origin": origin.rawValue]
		if let startURL {
			loadEntryData["startURL"] = startURL
		}
		playlistLoader?.addURLs(inBackground: loadEntryData)
	}

	@objc func clear(_ sender: Any?) {
		playlistLoader?.clear(sender)
	}

	@objc func playPauseResume(_ id: NSObject?) {
		playbackController?.playPauseResume(id)
	}

	@objc var outlineView: FileTreeOutlineView? {
		fileTreeOutlineView
	}

	@IBAction func chooseRootFolder(_ sender: Any?) {
		let path = UserDefaults.standard.string(forKey: "fileTreeRootURL")

		let panel = NSOpenPanel()
		panel.allowsMultipleSelection = false
		panel.canChooseDirectories = true
		panel.canChooseFiles = false
		panel.isFloatingPanel = true
		if let path {
			panel.directoryURL = URL(fileURLWithPath: path)
		}
		let result = panel.runModal()
		if result == .OK, let url = panel.url {
			SandboxBroker.shared().addFolderIfMissing(url)
			UserDefaults.standard.setValue(url.absoluteString, forKey: "fileTreeRootURL")
		}
	}
}
