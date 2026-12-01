//
//  FolderArtworkLoader.swift
//  Cog
//
//  Finds and caches the thumbnails shown in the file browser's grid view.
//

import AppKit
import CogAudio
import ImageIO

// Thumbnails are decoded on a background queue and handed to the main thread
// as CGImages; the box carries one across that hop.
private struct ThumbnailBox: @unchecked Sendable {
	let image: CGImage?
}

/// Looks up artwork for folders and audio files, downscales it to thumbnail
/// size and keeps the result in memory.
///
/// For a folder it tries, in order:
/// 1. an image file inside it (jpg, png, webp and other common types) named
///    like cover, folder, front, album or artist, but not like a back cover,
///    booklet page or disc label,
/// 2. the artwork of the first of its first three audio files that has any,
///    which Cog's metadata reader returns from the file's tags,
/// 3. the artwork of its first few subfolders, two levels deep at most, so
///    that an artist folder shows one of its albums.
///
/// Nothing is written to disk and no file is changed.
final class FolderArtworkLoader: @unchecked Sendable {
	static let shared = FolderArtworkLoader()

	/// Longest edge of the decoded thumbnails, in pixels. Large enough for
	/// the biggest grid tile or the album header on a Retina screen.
	static let fullPixelSize = 512
	/// The sizes covers are decoded at: the smallest that fills the place
	/// they are shown in. A 120-point tile on a Retina screen needs a
	/// quarter of the pixels of a full-size cover.
	static let pixelSizes = [128, 256, 384, fullPixelSize]

	/// The size to decode a cover shown `points` wide at, on `view`'s screen.
	@MainActor
	static func pixelSize(points: CGFloat, in view: NSView?) -> Int {
		let scale = view?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
		let pixels = Int((points * scale).rounded(.up))
		return pixelSizes.first { $0 >= pixels } ?? fullPixelSize
	}

	/// How deep and how wide to look below a folder without audio files.
	private let maxSearchDepth = 2
	private let maxSubfoldersPerLevel = 4

	/// Files that list other files rather than hold audio. Cog's own
	/// "container" types can't tell these apart: the FFmpeg plugin registers
	/// every format it decodes (mp3, m4a, flac, …) as a container, for chapters.
	static let playlistExtensions: Set<String> = ["cue", "m3u", "m3u8", "pls", "xspf"]

	private static let coverNames = ["cover", "folder", "front", "album", "artist"]
	private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "tif", "tiff", "heic", "avif"]

	private let cache = NSCache<NSString, AnyObject>()
	private let queue: OperationQueue

	/// Full-size covers under the path itself; others under the path and
	/// their size.
	private static func key(for url: URL, size: Int) -> NSString {
		let path = url.standardizedFileURL.path
		return (size == fullPixelSize ? path : path + "\u{0}\(size)") as NSString
	}

	private init() {
		// Covers are decoded at the size they are shown, mostly a quarter
		// or less of a megabyte: this keeps a hundred or more, the covers of
		// a screen of tiles and of those just scrolled past. The ones on
		// screen cost nothing more here: their tiles hold the same image.
		// Folders without artwork cost nothing, so their count is limited
		// as well.
		cache.totalCostLimit = 32 * 1024 * 1024
		cache.countLimit = 5000
		queue = OperationQueue()
		queue.name = "org.cogx.cog.file-tree-artwork"
		queue.maxConcurrentOperationCount = 4
		queue.qualityOfService = .userInitiated
		// When the system runs short of memory, the covers not on screen go.
		let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
		source.setEventHandler { [weak self] in
			self?.cache.removeAllObjects()
		}
		source.activate()
		memoryPressureSource = source
	}

	private var memoryPressureSource: (any DispatchSourceMemoryPressure)?

	/// The cached thumbnail for `url`, if it has been loaded already.
	/// Returns `.some(nil)` when the lookup ran and found no artwork.
	func cachedThumbnail(for url: URL, size: Int = fullPixelSize) -> CGImage?? {
		// A cover already loaded at this size or larger is used as it is,
		// not decoded a second time.
		var found: AnyObject?
		// Not much larger, though: a layer showing a cover keeps a copy of
		// it at the cover's own size.
		for bucket in Self.pixelSizes where bucket >= size && Double(bucket) <= Double(size) * 1.5 {
			// Read once: another thread may take it out of the cache.
			if let object = cache.object(forKey: Self.key(for: url, size: bucket)) {
				found = object
				break
			}
		}
		guard let entry = found else { return nil }
		if entry is NSNull { return .some(nil) }
		return .some((entry as! CGImage))
	}

	/// Loads the thumbnail for `url` in the background and calls `completion`
	/// on the main thread. The returned operation can be cancelled when the
	/// grid tile that asked for it scrolls out of view.
	@discardableResult
	@MainActor
	func loadThumbnail(for url: URL, size: Int = fullPixelSize, completion: @escaping @MainActor @Sendable (CGImage?) -> Void) -> Operation? {
		if let cached = cachedThumbnail(for: url, size: size) {
			completion(cached)
			return nil
		}

		let operation = BlockOperation()
		operation.addExecutionBlock { [weak operation, self] in
			guard let operation, !operation.isCancelled else { return }
			// Another view may have asked for the same cover in the meantime.
			if let cached = self.cachedThumbnail(for: url, size: size) {
				let box = ThumbnailBox(image: cached)
				DispatchQueue.main.async {
					MainActor.assumeIsolated {
						completion(box.image)
					}
				}
				return
			}
			let image = self.findThumbnail(for: url, size: size)
			if let image {
				self.cache.setObject(image, forKey: Self.key(for: url, size: size), cost: image.bytesPerRow * image.height)
			} else {
				self.cache.setObject(NSNull(), forKey: Self.key(for: url, size: size))
			}
			if operation.isCancelled { return }
			let box = ThumbnailBox(image: image)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					completion(box.image)
				}
			}
		}
		queue.addOperation(operation)
		return operation
	}

	/// Forgets the thumbnails of `url` and of the folders above it, whose
	/// artwork may have come from it. Called after a folder changed on disk.
	func forget(_ url: URL) {
		var path = url.standardizedFileURL.path
		while path.count > 1 {
			let folder = URL(fileURLWithPath: path)
			for size in Self.pixelSizes {
				cache.removeObject(forKey: Self.key(for: folder, size: size))
				cache.removeObject(forKey: Self.folderImageKey(path, size: size))
			}
			path = (path as NSString).deletingLastPathComponent
		}
	}

	/// The key of a folder's own cover image, which its songs without one
	/// of their own share.
	private static func folderImageKey(_ path: String, size: Int) -> NSString {
		(path + "\u{0}cover\(size)") as NSString
	}

	/// Forgets every cached thumbnail, for example after the music folder
	/// changed on disk or a new root folder was chosen.
	func invalidate() {
		cache.removeAllObjects()
	}

	// MARK: - Lookup

	private func findThumbnail(for url: URL, size: Int) -> CGImage? {
		var isDirectory: ObjCBool = false
		guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }

		if isDirectory.boolValue {
			return folderThumbnail(url, depth: 0, size: size)
		}
		// A song without a cover of its own shows its folder's cover image,
		// as in Cog's playlist.
		return embeddedArtwork(of: url, size: size) ?? folderImage(url.deletingLastPathComponent(), size: size)
	}

	/// The likeliest cover image file in `folder`, without looking further.
	/// Read once for all the folder's songs, which then share it.
	private func folderImage(_ folder: URL, size: Int) -> CGImage? {
		let key = Self.folderImageKey(folder.standardizedFileURL.path, size: size)
		if let entry = cache.object(forKey: key) {
			return entry is NSNull ? nil : (entry as! CGImage)
		}
		let contents = (try? FileManager.default.contentsOfDirectory(at: folder,
		                                                             includingPropertiesForKeys: nil,
		                                                             options: [.skipsHiddenFiles])) ?? []
		var coverImages: [(url: URL, rank: Int)] = []
		for item in contents where Self.imageExtensions.contains(item.pathExtension.lowercased()) {
			if let rank = Self.coverRank(item.deletingPathExtension().lastPathComponent.lowercased()) {
				coverImages.append((item, rank))
			}
		}
		// The likeliest name first; the Finder's order among equals.
		coverImages.sort { a, b in
			a.rank != b.rank ? a.rank < b.rank : (a.url.lastPathComponent as NSString).finderCompare(b.url.lastPathComponent) == .orderedAscending
		}
		var found: CGImage?
		for image in coverImages {
			if let thumbnail = thumbnail(fromFile: image.url, size: size) {
				found = thumbnail
				break
			}
		}
		if let found {
			cache.setObject(found, forKey: key, cost: found.bytesPerRow * found.height)
		} else {
			cache.setObject(NSNull(), forKey: key)
		}
		return found
	}

	private func folderThumbnail(_ folder: URL, depth: Int, size: Int) -> CGImage? {
		let contents = (try? FileManager.default.contentsOfDirectory(at: folder,
		                                                             includingPropertiesForKeys: [.isDirectoryKey],
		                                                             options: [.skipsHiddenFiles])) ?? []
		let sorted = contents.sorted { ($0.lastPathComponent as NSString).finderCompare($1.lastPathComponent) == .orderedAscending }

		var subfolders: [URL] = []
		var audioFiles: [URL] = []
		var coverImages: [(url: URL, rank: Int)] = []
		let audioTypes = Self.audioTypes

		for item in sorted {
			let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
			let ext = item.pathExtension.lowercased()
			if isDir {
				subfolders.append(item)
			} else if Self.imageExtensions.contains(ext) {
				if let rank = Self.coverRank(item.deletingPathExtension().lastPathComponent.lowercased()) {
					coverImages.append((item, rank))
				}
			} else if audioTypes.contains(ext) && !Self.playlistExtensions.contains(ext) {
				audioFiles.append(item)
			}
		}

		// 1. A cover image in the folder, the likeliest name first. The
		//    sort keeps the Finder's order among equals.
		let preferred = coverImages.enumerated().sorted { a, b in
			a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset
		}
		for image in preferred {
			if let thumbnail = thumbnail(fromFile: image.element.url, size: size) {
				return thumbnail
			}
		}

		// 2. The first audio file that has artwork. Checking a few covers albums
		//    whose first track is an untagged intro.
		for file in audioFiles.prefix(3) {
			if let thumbnail = embeddedArtwork(of: file, size: size) {
				return thumbnail
			}
		}

		// 3. Borrow from a subfolder (an artist folder shows one of its albums).
		guard depth < maxSearchDepth else { return nil }
		for subfolder in subfolders.prefix(maxSubfoldersPerLevel) {
			if let thumbnail = folderThumbnail(subfolder, depth: depth + 1, size: size) {
				return thumbnail
			}
		}
		return nil
	}

	/// How likely the image named `name` (lower case, no extension) is the
	/// front cover: 0 is likeliest, nil is not a cover. "cover" itself comes
	/// before "front cover"; a back cover, a booklet page, a disc label and
	/// a small copy are not covers.
	static func coverRank(_ name: String) -> Int? {
		if let index = coverNames.firstIndex(of: name) {
			return index
		}
		if notCoverWords.contains(where: { name.contains($0) }) {
			return nil
		}
		if let index = coverNames.firstIndex(where: { name.hasPrefix($0) || name.hasSuffix($0) }) {
			return coverNames.count + index
		}
		return nil
	}

	private static let notCoverWords = ["back", "inlay", "tray", "disc", "booklet", "inside", "small", "spine", "obi"]

	/// The extensions Cog plays, worked out once.
	private static let audioTypes = Set(((AudioPlayer.fileTypes() as? [String]) ?? []).map { $0.lowercased() })

	private func embeddedArtwork(of file: URL, size: Int) -> CGImage? {
		// A file that stops Cog when its tags are read is left alone here too.
		guard !ImmersiveSkipList.shared.contains(file.standardizedFileURL.path) else { return nil }
		guard let data = CogTagReader.metadata(of: file)["albumArt"] as? Data, !data.isEmpty else {
			return nil
		}
		return thumbnail(fromData: data, size: size)
	}

	private func thumbnail(fromFile url: URL, size: Int) -> CGImage? {
		guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
		return thumbnail(from: source, size: size)
	}

	private func thumbnail(fromData data: Data, size: Int) -> CGImage? {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
		return thumbnail(from: source, size: size)
	}

	private func thumbnail(from source: CGImageSource, size: Int) -> CGImage? {
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: size
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
	}
}

/// The tags of a file, from the tag readers themselves rather than through
/// AudioMetadataReader. That goes through PluginController's tag cache,
/// which keeps one copy of every cover it has seen until nothing has been
/// read for ten seconds, so browsing and playing kept the covers of every
/// song looked at. It also adds the folder's cover to songs without one;
/// the artwork loader looks for that itself.
///
/// As with skipCue, the cue sheet reader is left out: it opens every file's
/// decoder to look for an embedded cue sheet, which is slow.
enum CogTagReader {
	static func metadata(of url: URL) -> [AnyHashable: Any] {
		autoreleasepool {
			let names = PluginController.shared().metadataReaders()[url.pathExtension.lowercased()] as? [String] ?? []
			let readers = names.filter { $0 != "CueSheetMetadataReader" }
			if readers.count > 1 {
				return CogMetadataReaderMulti.metadata(forURL: url, readers: readers)
			}
			guard let name = readers.first, let reader = NSClassFromString(name) as? CogMetadataReader.Type else { return [:] }
			return reader.metadata(for: url) ?? [:]
		}
	}
}

// MARK: - Track tags

/// The tags the grid's song list can show instead of file names.
struct TrackTags: Sendable {
	let title: String?
	let track: Int
	let disc: Int
}

private final class TrackTagsBox {
	let tags: TrackTags
	/// The file as it was read: tags of a file changed since are not its own.
	let stamp: TrackTagLoader.Stamp?
	init(_ tags: TrackTags, stamp: TrackTagLoader.Stamp?) {
		self.tags = tags
		self.stamp = stamp
	}
}

/// Reads song titles and track numbers in the background, through the same
/// metadata reader the playlist uses, and keeps them in memory.
final class TrackTagLoader: @unchecked Sendable {
	static let shared = TrackTagLoader()

	private let cache = NSCache<NSString, TrackTagsBox>()
	private let queue: OperationQueue

	private init() {
		cache.countLimit = 5000
		queue = OperationQueue()
		queue.name = "org.cogx.cog.file-tree-tags"
		queue.maxConcurrentOperationCount = 2
		queue.qualityOfService = .userInitiated
	}

	struct Stamp: Equatable {
		let modified: Date?
		let size: Int?
	}

	static func stamp(of url: URL) -> Stamp? {
		guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
		return Stamp(modified: values.contentModificationDate, size: values.fileSize)
	}

	func cachedTags(for url: URL) -> TrackTags? {
		let key = url.standardizedFileURL.path as NSString
		guard let box = cache.object(forKey: key) else { return nil }
		// A fresh URL: its values are read from the disk, not remembered.
		guard box.stamp == Self.stamp(of: URL(fileURLWithPath: key as String)) else {
			cache.removeObject(forKey: key)
			return nil
		}
		return box.tags
	}

	@discardableResult
	@MainActor
	func loadTags(for url: URL, completion: @escaping @MainActor @Sendable (TrackTags) -> Void) -> Operation? {
		if let cached = cachedTags(for: url) {
			completion(cached)
			return nil
		}

		let operation = BlockOperation()
		operation.addExecutionBlock { [weak operation, self] in
			guard let operation, !operation.isCancelled else { return }
			let stamp = Self.stamp(of: URL(fileURLWithPath: url.standardizedFileURL.path))
			let tags = Self.readTags(of: url)
			self.cache.setObject(TrackTagsBox(tags, stamp: stamp), forKey: url.standardizedFileURL.path as NSString)
			if operation.isCancelled { return }
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					completion(tags)
				}
			}
		}
		queue.addOperation(operation)
		return operation
	}

	private static func readTags(of url: URL) -> TrackTags {
		// A file that stops Cog when its tags are read is shown by its file name.
		let skipped = ImmersiveSkipList.shared.contains(url.standardizedFileURL.path)
		let metadata = skipped ? [:] : CogTagReader.metadata(of: url)
		let title = firstValue(metadata, "title")
		let track = firstValue(metadata, "tracknumber", "tracknum", "track").map { Int(($0 as NSString).intValue) } ?? 0
		let disc = firstValue(metadata, "discnumber", "discnum", "disc").map { Int(($0 as NSString).intValue) } ?? 0
		return TrackTags(title: title?.isEmpty == false ? title : nil, track: track, disc: disc)
	}

	/// Tag values are arrays of strings; a few readers give a plain string or number.
	private static func firstValue(_ metadata: [AnyHashable: Any], _ keys: String...) -> String? {
		for key in keys {
			let value = metadata[key]
			if let array = value as? [Any], let first = array.first {
				return "\(first)"
			}
			if let string = value as? String {
				return string
			}
			if let number = value as? NSNumber {
				return number.stringValue
			}
		}
		return nil
	}
}
