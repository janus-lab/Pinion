//
//  FileTreeController.swift
//  Cog
//
//  Created by Vincent Spader on 2/17/08.
//  Copyright 2008 Vincent Spader. All rights reserved.
//

import AppKit

/// The folder the file browser opens in at launch, chosen with "Open Here at
/// Startup". Unlike Set as Root, the folders above it stay reachable with Back.
/// The classic grid and tree open in it at launch; immersive mode's Folders
/// page opens in it whenever it is shown.
enum FileTreeStartFolder {
	static let defaultsKey = "fileTreeStartFolder"

	/// The chosen folder's path, or nil for none.
	static var path: String? {
		get {
			let value = UserDefaults.standard.string(forKey: defaultsKey)
			return value?.isEmpty == false ? value : nil
		}
		set {
			if let newValue {
				UserDefaults.standard.set(newValue, forKey: defaultsKey)
			} else {
				UserDefaults.standard.removeObject(forKey: defaultsKey)
			}
		}
	}

	static func isStartFolder(_ url: URL) -> Bool {
		path == url.standardizedFileURL.path
	}

	/// The names of the folders from `root` (not included) down to the start
	/// folder, or nil when there is none, it is gone, or it isn't inside `root`.
	static func components(inside root: URL?) -> [String]? {
		guard let root, let path else { return nil }
		let rootPath = root.standardizedFileURL.path
		let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
		guard path.hasPrefix(prefix) else { return nil }
		var isDirectory: ObjCBool = false
		guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
		let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
		return parts.isEmpty ? nil : parts
	}
}

@objc(FileTreeController)
@MainActor
class FileTreeController: NSObject, NSMenuItemValidation {
	@IBOutlet var controller: FileTreeViewController?
	@IBOutlet var outlineView: NSOutlineView?
	@IBOutlet var dataSource: FileTreeDataSource?

	@IBAction func addToPlaylist(_ sender: Any?) {
		doAddToPlaylist(sender, origin: .internal)
	}

	/// The selected items of whichever view is showing: the grid or the tree.
	private var selectedURLs: [URL] {
		if let gridView = controller?.activeGridView {
			return gridView.selectedURLs
		}
		guard let outlineView else { return [] }
		let selectedIndexes = outlineView.selectedRowIndexes
		var urls: [URL] = []

		var index = selectedIndexes.first
		while let i = index {
			if let node = outlineView.item(atRow: i) as? PathNode, let url = node.URL {
				urls.append(url)
			}
			index = selectedIndexes.integerGreaterThan(i)
		}
		return urls
	}

	private func doAddToPlaylist(_ sender: Any?, origin: URLOrigin) {
		controller?.doAddToPlaylist(selectedURLs, origin: origin)
	}

	@IBAction func addToPlaylistExternal(_ sender: Any?) {
		doAddToPlaylist(sender, origin: .external)
	}

	@IBAction func setAsPlaylist(_ sender: Any?) {
		controller?.clear(sender)
		addToPlaylist(sender)
	}

	@IBAction func playPauseResume(_ id: NSObject?) {
		controller?.playPauseResume(id)
	}

	@IBAction func showEntryInFinder(_ sender: Any?) {
		let ws = NSWorkspace.shared
		for url in selectedURLs {
			ws.selectFile(url.path, inFileViewerRootedAtPath: url.path)
		}
	}

	@IBAction func setAsRoot(_ sender: Any?) {
		if let url = selectedURLs.first {
			dataSource?.changeURL(url)
		}
	}

	/// Opens the browser in the selected folder at launch; chosen again, stops.
	@IBAction func setAsStartFolder(_ sender: Any?) {
		guard let url = selectedURLs.first else { return }
		FileTreeStartFolder.path = FileTreeStartFolder.isStartFolder(url) ? nil : url.standardizedFileURL.path
	}

	func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
		let action = menuItem.action
		guard outlineView != nil else { return false }

		let urls = selectedURLs
		if action == #selector(setAsStartFolder(_:)) {
			menuItem.state = urls.count == 1 && FileTreeStartFolder.isStartFolder(urls[0]) ? .on : .off
			guard urls.count == 1 else { return false }
			var isDir: ObjCBool = false
			FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDir)
			return isDir.boolValue
		}
		if urls.isEmpty {
			return false
		}

		if action == #selector(setAsRoot(_:)) {
			if urls.count > 1 {
				return false
			}

			// Only let directories be Set as Root
			var isDir: ObjCBool = false
			FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDir)
			return isDir.boolValue
		}

		return true
	}
}
