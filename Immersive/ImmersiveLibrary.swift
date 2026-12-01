//
//  ImmersiveLibrary.swift
//  Cog
//
//  The tag index behind the immersive mode's Albums, Artists, Genres, Years
//  and Songs views. It covers the file browser's music folder: every audio
//  file's tags are read once, through the same metadata reader the playlist
//  uses, and kept in a cache file so later scans only read new or changed
//  files. Nothing in the music folder is written to.
//

import AppKit
import CogAudio

// MARK: - Model

struct LibraryTrack: Codable, Sendable, Hashable {
	var path: String
	var title: String
	var artist: String
	var albumArtist: String
	var album: String
	var genre: String
	var year: Int
	var track: Int
	var disc: Int
	var modified: Double
	var size: Int64

	// isDirectory given: otherwise the disk is asked, for every song of a page.
	var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
	var folderPath: String { (path as NSString).deletingLastPathComponent }
}

struct LibraryAlbum: Sendable {
	let id: String
	let title: String
	let artist: String
	let year: Int
	let genre: String
	let tracks: [LibraryTrack]
	/// The album's folder when it has the folder to itself, otherwise its
	/// first song: what the artwork loader is asked for.
	let artworkURL: URL
	/// When the newest of its files was changed, for "Recently added".
	let added: Double
}

struct LibraryArtist: Sendable {
	let name: String
	let albums: [LibraryAlbum]
	let trackCount: Int
}

/// A genre or a year and its albums.
struct LibraryGroup: Sendable {
	let name: String
	let albums: [LibraryAlbum]
}

/// Everything the views show, worked out from the tracks in one go.
struct LibrarySnapshot: Sendable {
	/// In path order.
	var tracks: [LibraryTrack] = []
	/// In title order, for the Songs page.
	var tracksByTitle: [LibraryTrack] = []
	var tracksByPath: [String: LibraryTrack] = [:]
	var albums: [LibraryAlbum] = []
	var albumsByID: [String: LibraryAlbum] = [:]
	var albumIDByPath: [String: String] = [:]
	var artists: [LibraryArtist] = []
	var genres: [LibraryGroup] = []
	var years: [LibraryGroup] = []

	static let unknownArtist = NSLocalizedString("Unknown Artist", comment: "Immersive library: no artist tag")
	static let variousArtists = NSLocalizedString("Various Artists", comment: "Immersive library: album with several artists")
	static let unknownGenre = NSLocalizedString("Unknown Genre", comment: "Immersive library: no genre tag")
	static let unknownYear = NSLocalizedString("Unknown Year", comment: "Immersive library: no year tag")

	/// The folder an album is in: for a song in "Album/CD 2", "Album".
	static func albumFolder(_ folder: String) -> String {
		discNumber(ofFolder: folder) != nil ? (folder as NSString).deletingLastPathComponent : folder
	}

	/// 2 for a folder named "CD 2", "Disc 2" and the like; nil for others.
	static func discNumber(ofFolder folder: String) -> Int? {
		let name = (folder as NSString).lastPathComponent
		guard name.range(of: #"^(cd|disc|disk|dvd)[ ._-]*[0-9]{1,2}$"#, options: [.regularExpression, .caseInsensitive]) != nil,
		      let digits = name.range(of: #"[0-9]{1,2}$"#, options: .regularExpression) else { return nil }
		return Int(name[digits])
	}

	static func build(from tracks: [LibraryTrack]) -> LibrarySnapshot {
		var snapshot = LibrarySnapshot()
		// A song with no disc tag in a "CD 2" folder is on disc 2: the
		// discs of an album would otherwise interleave, track by track.
		var folderDiscs: [String: Int?] = [:]
		let tracks = tracks.map { track -> LibraryTrack in
			guard track.disc <= 0 else { return track }
			let folder = track.folderPath
			let disc: Int?
			if let known = folderDiscs[folder] {
				disc = known
			} else {
				disc = Self.discNumber(ofFolder: folder)
				folderDiscs[folder] = disc
			}
			guard let disc else { return track }
			var numbered = track
			numbered.disc = disc
			return numbered
		}
		// Plain order: it only has to be the same every time.
		snapshot.tracks = tracks.sorted { $0.path < $1.path }
		snapshot.tracksByTitle = snapshot.tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
		for track in snapshot.tracks {
			snapshot.tracksByPath[track.path] = track
		}

		// The folder each song's album is in, worked out once per folder.
		var albumFolders: [String: String] = [:]
		func albumFolder(of track: LibraryTrack) -> String {
			let folder = track.folderPath
			if let known = albumFolders[folder] { return known }
			let result = Self.albumFolder(folder)
			albumFolders[folder] = result
			return result
		}
		func albumName(_ track: LibraryTrack) -> String {
			track.album.isEmpty ? (albumFolder(of: track) as NSString).lastPathComponent : track.album
		}

		// An album whose album artist is tagged on only some of its songs
		// is still one album: the others in the folder take the same one.
		var folderAlbumArtist: [String: String] = [:]
		for track in snapshot.tracks where !track.albumArtist.isEmpty {
			let key = albumName(track).lowercased() + "\u{1}" + albumFolder(of: track)
			if folderAlbumArtist[key] == nil {
				folderAlbumArtist[key] = track.albumArtist.lowercased()
			}
		}

		// Albums: the album tag and the album artist. Without an album
		// artist, the folder, so an untagged compilation stays one album and
		// two artists' "Greatest Hits" stay two.
		struct Part {
			var folder: String
			var tracks: [LibraryTrack]
		}
		var parts: [String: [Part]] = [:]
		var order: [String] = []
		for track in snapshot.tracks {
			let name = albumName(track)
			let folder = albumFolder(of: track)
			let owner: String
			if !track.albumArtist.isEmpty {
				owner = track.albumArtist.lowercased()
			} else {
				owner = folderAlbumArtist[name.lowercased() + "\u{1}" + folder] ?? folder
			}
			let key = name.lowercased() + "\u{1}" + owner
			if parts[key] == nil {
				order.append(key)
			}
			if let index = parts[key]?.firstIndex(where: { $0.folder == folder }) {
				parts[key]![index].tracks.append(track)
			} else {
				parts[key, default: []].append(Part(folder: folder, tracks: [track]))
			}
		}

		// An album in several folders is one album (its discs side by side)
		// unless the folders hold the same track numbers: then they are
		// copies, such as a FLAC and an MP3 one, and stay apart.
		func numbers(_ tracks: [LibraryTrack]) -> Set<Int> {
			Set(tracks.filter { $0.track > 0 }.map { max($0.disc, 1) * 10_000 + $0.track })
		}
		var grouped: [(id: String, tracks: [LibraryTrack])] = []
		for key in order {
			var merged: [(id: String, tracks: [LibraryTrack], numbers: Set<Int>)] = []
			for part in parts[key] ?? [] {
				let partNumbers = numbers(part.tracks)
				if let index = merged.firstIndex(where: { $0.numbers.isDisjoint(with: partNumbers) }) {
					merged[index].tracks += part.tracks
					merged[index].numbers.formUnion(partNumbers)
				} else {
					// The first keeps the plain id; a copy adds its folder.
					merged.append((merged.isEmpty ? key : key + "\u{1}" + part.folder, part.tracks, partNumbers))
				}
			}
			grouped += merged.map { ($0.id, $0.tracks) }
		}

		var albumsPerFolder: [String: Int] = [:]
		for group in grouped {
			for folder in Set(group.tracks.map(\.folderPath)) {
				albumsPerFolder[folder, default: 0] += 1
			}
		}

		var albums: [LibraryAlbum] = []
		for group in grouped {
			let albumTracks = group.tracks.sorted { a, b in
				// A song without a disc number is on the first disc.
				let discA = max(a.disc, 1), discB = max(b.disc, 1)
				if discA != discB { return discA < discB }
				if a.track != b.track { return a.track < b.track }
				return a.path.localizedStandardCompare(b.path) == .orderedAscending
			}
			let first = albumTracks[0]
			let title = albumName(first)
			let artist: String
			if let tagged = albumTracks.first(where: { !$0.albumArtist.isEmpty })?.albumArtist {
				artist = tagged
			} else {
				// The artist of most of the songs, so that one guest
				// appearance doesn't make it "Various Artists".
				var counts: [String: Int] = [:]
				var names: [String: String] = [:]
				for name in albumTracks.map(\.artist) where !name.isEmpty {
					let key = name.lowercased()
					counts[key, default: 0] += 1
					names[key] = names[key] ?? name
				}
				if let top = counts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) {
					artist = top.value * 2 > albumTracks.count || counts.count == 1 ? (names[top.key] ?? top.key) : variousArtists
				} else {
					artist = unknownArtist
				}
			}
			let year = albumTracks.map(\.year).filter { $0 > 0 }.min() ?? 0
			let genre = albumTracks.first(where: { !$0.genre.isEmpty })?.genre ?? ""
			// The cover is looked for in the album's folder if no other album
			// shares it, otherwise in its first song.
			let folders = Set(albumTracks.map(\.folderPath))
			let ownsFolders = folders.allSatisfy { albumsPerFolder[$0] == 1 }
			let artworkFolder = folders.count > 1 ? albumFolder(of: first) : first.folderPath
			let artworkURL = ownsFolders ? URL(fileURLWithPath: artworkFolder, isDirectory: true) : first.url
			let added = albumTracks.map(\.modified).max() ?? 0
			let album = LibraryAlbum(id: group.id, title: title, artist: artist, year: year, genre: genre,
			                         tracks: albumTracks, artworkURL: artworkURL, added: added)
			albums.append(album)
			snapshot.albumsByID[group.id] = album
			for track in albumTracks {
				snapshot.albumIDByPath[track.path] = group.id
			}
		}
		albums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
		snapshot.albums = albums

		// On an artist's page: oldest first, albums without a year last.
		let byYearThenTitle: (LibraryAlbum, LibraryAlbum) -> Bool = { a, b in
			if a.year != b.year {
				if a.year == 0 { return false }
				if b.year == 0 { return true }
				return a.year < b.year
			}
			return a.title.localizedStandardCompare(b.title) == .orderedAscending
		}

		var artistAlbums: [String: [LibraryAlbum]] = [:]
		var artistNames: [String: String] = [:]
		for album in albums {
			let key = album.artist.lowercased()
			artistNames[key] = artistNames[key] ?? album.artist
			artistAlbums[key, default: []].append(album)
		}
		snapshot.artists = artistAlbums.map { key, list in
			LibraryArtist(name: artistNames[key] ?? key,
			              albums: list.sorted(by: byYearThenTitle),
			              trackCount: list.reduce(0) { $0 + $1.tracks.count })
		}.sorted { sortName($0.name).localizedStandardCompare(sortName($1.name)) == .orderedAscending }

		var genreAlbums: [String: [LibraryAlbum]] = [:]
		var genreNames: [String: String] = [:]
		for album in albums {
			let name = album.genre.isEmpty ? unknownGenre : album.genre
			let key = name.lowercased()
			genreNames[key] = genreNames[key] ?? name
			genreAlbums[key, default: []].append(album)
		}
		snapshot.genres = genreAlbums.map { key, list in
			LibraryGroup(name: genreNames[key] ?? key, albums: list.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending })
		}.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

		var yearAlbums: [Int: [LibraryAlbum]] = [:]
		for album in albums {
			yearAlbums[album.year, default: []].append(album)
		}
		snapshot.years = yearAlbums.keys.sorted { a, b in
			// Newest first; albums without a year last.
			if a == 0 { return false }
			if b == 0 { return true }
			return a > b
		}.map { year in
			LibraryGroup(name: year == 0 ? unknownYear : String(year),
			             albums: (yearAlbums[year] ?? []).sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending })
		}
		return snapshot
	}

	/// "The Beatles" sorts as "Beatles".
	static func sortName(_ name: String) -> String {
		let lower = name.lowercased()
		if lower.hasPrefix("the ") {
			return String(name.dropFirst(4))
		}
		return name
	}
}

// MARK: - Scanning

/// Lets the main thread stop a scan running on another.
private final class ImmersiveScanToken: @unchecked Sendable {
	private let lock = NSLock()
	private var cancelled = false

	var isCancelled: Bool {
		lock.lock()
		defer { lock.unlock() }
		return cancelled
	}

	func cancel() {
		lock.lock()
		cancelled = true
		lock.unlock()
	}
}

/// Collects the scan's results from several threads.
private final class ImmersiveScanResults: @unchecked Sendable {
	private let lock = NSLock()
	private var tracks: [LibraryTrack] = []
	private var done = 0

	func add(_ track: LibraryTrack?) -> Int {
		lock.lock()
		defer { lock.unlock() }
		if let track {
			tracks.append(track)
		}
		done += 1
		return done
	}

	func all() -> [LibraryTrack] {
		lock.lock()
		defer { lock.unlock() }
		return tracks
	}
}

private struct ScanCandidate: Sendable {
	let url: URL
	let modified: Double
	let size: Int64
}

/// How a scan ended.
enum ImmersiveScanOutcome: Sendable {
	case cancelled
	/// The music folder can't be read, as when its disk is not connected.
	/// The index is left as it is.
	case unavailable
	/// The songs found, and how many of them are listed by name alone.
	case finished([LibraryTrack], skipped: Int)
}

/// Where the index keeps its files, in Application Support/Cog.
enum ImmersiveLibraryFiles {
	static var folder: URL? {
		guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
		let folder = support.appendingPathComponent("Cog", isDirectory: true)
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		return folder
	}

	static var cache: URL? { folder?.appendingPathComponent("ImmersiveLibrary.json", isDirectory: false) }
	static var skipped: URL? { folder?.appendingPathComponent("ImmersiveLibrarySkipped.txt", isDirectory: false) }
	static var journal: URL? { folder?.appendingPathComponent("ImmersiveLibraryReading.txt", isDirectory: false) }
}

/// The cache file: the songs, the folder they were found under, and the
/// format's version.
enum ImmersiveLibraryCache {
	private struct File: Codable {
		var version: Int
		var root: String
		var tracks: [LibraryTrack]
	}

	private static let version = 2

	/// The songs cached for `root`, or nil if there is no cache for it.
	static func read(from url: URL, root: String) -> [LibraryTrack]? {
		guard let data = try? Data(contentsOf: url) else { return nil }
		if let file = try? JSONDecoder().decode(File.self, from: data) {
			return file.version == version && file.root == root ? file.tracks : nil
		}
		// The first format: the songs alone, with no note of their folder.
		guard let tracks = try? JSONDecoder().decode([LibraryTrack].self, from: data) else { return nil }
		let prefix = root.hasSuffix("/") ? root : root + "/"
		return tracks.filter { $0.path.hasPrefix(prefix) }
	}

	static func write(_ tracks: [LibraryTrack], root: String, to url: URL) {
		do {
			let data = try JSONEncoder().encode(File(version: version, root: root, tracks: tracks))
			try data.write(to: url, options: .atomic)
		} catch {
			NSLog("%@", "Immersive library: could not save the index: \(error)")
		}
	}
}

/// The files listed by name without reading their tags, because Cog stopped
/// while reading them.
///
/// A file that was being read when Cog stopped is only a suspect: four are
/// read at once, and Cog may have been quit, or have crashed for another
/// reason. Suspects are read again one at a time at the end of the next
/// scan. One that stops Cog again is then known to be the cause, and is
/// skipped from then on, until the file changes or is removed.
///
/// The file has one entry per line: "!", modified, size and path for a file
/// known to crash; "?" and path for a suspect, separated by tabs.
final class ImmersiveSkipList: @unchecked Sendable {
	static let shared = ImmersiveSkipList()

	struct Stamp: Equatable, Sendable {
		var modified: Double
		var size: Int64
		/// For a file confirmed before its modification date and size were looked up.
		static let unknown = Stamp(modified: -1, size: -1)
	}

	struct Entries: Equatable, Sendable {
		var confirmed: [String: Stamp] = [:]
		var suspects = Set<String>()
	}

	private let lock = NSLock()
	private var entries = Entries()
	private var loaded = false

	/// True for a file that is not to be read: one known to crash, or a suspect.
	func contains(_ path: String) -> Bool {
		lock.lock()
		defer { lock.unlock() }
		loadIfNeeded()
		return entries.confirmed[path] != nil || entries.suspects.contains(path)
	}

	var current: Entries {
		lock.lock()
		defer { lock.unlock() }
		loadIfNeeded()
		return entries
	}

	/// Replaces the entries and saves them.
	func replace(with newEntries: Entries) {
		lock.lock()
		defer { lock.unlock() }
		loadIfNeeded()
		guard newEntries != entries else { return }
		entries = newEntries
		save()
	}

	private func loadIfNeeded() {
		guard !loaded else { return }
		loaded = true
		guard let url = ImmersiveLibraryFiles.skipped, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
		for line in text.split(separator: "\n") {
			let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
			if parts.count == 4, parts[0] == "!", let modified = Double(parts[1]), let size = Int64(parts[2]) {
				entries.confirmed[String(parts[3])] = Stamp(modified: modified, size: size)
			} else if parts.count >= 2, parts[0] == "?" {
				entries.suspects.insert(String(line.dropFirst(2)))
			} else if !line.isEmpty {
				// The first format, a path alone: not known to be the cause.
				entries.suspects.insert(String(line))
			}
		}
	}

	private func save() {
		guard let url = ImmersiveLibraryFiles.skipped else { return }
		if entries.confirmed.isEmpty && entries.suspects.isEmpty {
			try? FileManager.default.removeItem(at: url)
			return
		}
		var lines = entries.confirmed.sorted { $0.key < $1.key }.map { "!\t\($0.value.modified)\t\($0.value.size)\t\($0.key)" }
		lines += entries.suspects.sorted().map { "?\t\($0)" }
		try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
	}
}

/// Notes which file each reader is on, so that if a plugin crashes the app
/// on one, the next scan knows which files were being read. A plugin's crash
/// can't be caught in the app, only avoided the next time.
///
/// One short line is added to the file per song read: the reader's number
/// and the path, or the number alone once it has finished. Each reader's
/// last line is what it was reading.
final class ImmersiveScanJournal: @unchecked Sendable {
	/// The reader that reads suspects again, one at a time.
	static let confirmingReader = 9

	private let descriptor: Int32
	private let url: URL

	/// Starts a new, empty journal.
	init?(url: URL) {
		self.url = url
		descriptor = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0o644)
		if descriptor < 0 {
			return nil
		}
	}

	deinit {
		close(descriptor)
	}

	/// `path` is what `reader` reads now; nil when it has finished.
	func mark(_ reader: Int, _ path: String?) {
		var line = "\(reader)\t\(path ?? "")\n"
		line.withUTF8 { buffer in
			_ = write(descriptor, buffer.baseAddress, buffer.count)
		}
	}

	/// The scan ended in good order: nothing is left to find.
	func remove() {
		try? FileManager.default.removeItem(at: url)
	}

	/// What each reader was reading when the app last stopped mid-scan.
	static func leftOver(at url: URL) -> [(reader: Int, path: String)] {
		guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
		var last: [Int: String] = [:]
		for line in text.split(separator: "\n") {
			let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
			if parts.count == 2, let reader = Int(parts[0]) {
				last[reader] = String(parts[1])
			}
		}
		return last.filter { !$0.value.isEmpty }.map { (reader: $0.key, path: $0.value) }.sorted { $0.reader < $1.reader }
	}
}

enum ImmersiveLibraryScanner {
	/// Files that list other files, archives and images: not songs.
	private static let excludedExtensions: Set<String> = [
		"cue", "m3u", "m3u8", "pls", "xspf", "zip", "rar", "7z", "lha", "lzh",
		"jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff", "heic", "avif", "txt", "log", "nfo", "pdf"
	]

	/// Songs read between two saves of the index, so that a long first scan
	/// that is cut short is not started again from nothing.
	private static let checkpointInterval = 1500
	private static let readerCount = 4

	static func audioExtensions() -> Set<String> {
		let types = ((AudioPlayer.fileTypes() as? [String]) ?? []).map { $0.lowercased() }
		return Set(types).subtracting(excludedExtensions)
	}

	/// Collects, during one listing on one thread, what couldn't be read.
	private final class ImmersiveUnreadablePaths {
		/// Folders, each ending in "/".
		var folders: [String] = []
		var files = Set<String>()

		func contains(_ path: String) -> Bool {
			files.contains(path) || folders.contains { path.hasPrefix($0) }
		}
	}

	/// Lists the audio files under `root` and reads the tags of those not in
	/// `previous` as they are now.
	fileprivate static func scan(root: URL,
	                             previous: [String: LibraryTrack],
	                             lastKnown: [String: LibraryTrack],
	                             skipList: ImmersiveSkipList,
	                             journalURL: URL?,
	                             cacheURL: URL?,
	                             token: ImmersiveScanToken,
	                             progress: @escaping @Sendable (Int, Int) -> Void) -> ImmersiveScanOutcome {
		let rootPath = root.standardizedFileURL.path
		// A folder that can't be listed is not an empty library.
		guard (try? FileManager.default.contentsOfDirectory(atPath: rootPath)) != nil else {
			return .unavailable
		}

		// What the last scan was reading if the app stopped during it.
		var skips = skipList.current
		if let journalURL {
			for left in ImmersiveScanJournal.leftOver(at: journalURL) {
				if left.reader == ImmersiveScanJournal.confirmingReader {
					// Read alone, and the app stopped again: this is the one.
					skips.suspects.remove(left.path)
					skips.confirmed[left.path] = .unknown
					NSLog("%@", "Immersive library: not reading a file that stops Cog: \(left.path)")
				} else if skips.confirmed[left.path] == nil {
					skips.suspects.insert(left.path)
				}
			}
			skipList.replace(with: skips)
		}
		let journal = journalURL.flatMap { ImmersiveScanJournal(url: $0) }
		defer { journal?.remove() }

		let extensions = audioExtensions()
		let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
		// What couldn't be read this time (a folder whose permissions
		// changed, say) is not gone: its songs keep their last known tags.
		let unreadable = ImmersiveUnreadablePaths()
		guard let enumerator = FileManager.default.enumerator(at: root,
		                                                      includingPropertiesForKeys: keys,
		                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants],
		                                                      errorHandler: { url, _ in
		                                                      	unreadable.folders.append(url.standardizedFileURL.path + "/")
		                                                      	return true
		                                                      }) else {
			return .unavailable
		}

		var unchanged: [LibraryTrack] = []
		var untagged: [LibraryTrack] = []
		var toRead: [ScanCandidate] = []
		var suspects: [ScanCandidate] = []
		var seenSkips = Set<String>()
		var listed = 0
		var listing = true
		var cancelled = false
		while listing {
			// A pool for each file: the enumerator's URLs and their resource
			// values are autoreleased, and would otherwise all be kept until the
			// scan has ended, reading the tags included.
			autoreleasepool {
				guard let item = enumerator.nextObject() else {
					listing = false
					return
				}
				guard let url = item as? URL else { return }
				listed += 1
				if listed % 500 == 0 && token.isCancelled {
					cancelled = true
					listing = false
					return
				}
				guard extensions.contains(url.pathExtension.lowercased()) else { return }
				guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
					unreadable.files.insert(url.standardizedFileURL.path)
					return
				}
				guard values.isRegularFile == true else { return }
				let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
				let size = Int64(values.fileSize ?? 0)
				let path = url.standardizedFileURL.path
				let candidate = ScanCandidate(url: URL(fileURLWithPath: path, isDirectory: false), modified: modified, size: size)

				if let stamp = skips.confirmed[path] {
					seenSkips.insert(path)
					let now = ImmersiveSkipList.Stamp(modified: modified, size: size)
					if stamp == .unknown || stamp == now {
						skips.confirmed[path] = now
						untagged.append(untaggedTrack(candidate))
						return
					}
					// The file was changed since: try it again, alone.
					skips.confirmed[path] = nil
					skips.suspects.insert(path)
				}
				if skips.suspects.contains(path) {
					seenSkips.insert(path)
					suspects.append(candidate)
				} else if let known = previous[path], known.modified == modified, known.size == size {
					unchanged.append(known)
				} else {
					toRead.append(candidate)
				}
			}
		}
		if cancelled { return .cancelled }
		if !unreadable.folders.isEmpty || !unreadable.files.isEmpty {
			for (path, track) in lastKnown where unreadable.contains(path) {
				unchanged.append(track)
				if skips.confirmed[path] != nil || skips.suspects.contains(path) {
					seenSkips.insert(path)
				}
			}
			NSLog("%@", "Immersive library: kept the last known tags of \(unreadable.folders.count) folders and \(unreadable.files.count) files that couldn't be read")
		}
		// Files that are gone are forgotten.
		skips.confirmed = skips.confirmed.filter { seenSkips.contains($0.key) }
		skips.suspects = skips.suspects.filter { seenSkips.contains($0) }
		skipList.replace(with: skips)

		let base = unchanged.count + untagged.count
		let total = base + toRead.count + suspects.count
		progress(base, total)

		let results = ImmersiveScanResults()
		let candidates = toRead
		let kept = unchanged + untagged
		let readers = readerCount
		let interval = checkpointInterval
		// What a partial save holds: what was read, and for the files not read
		// yet (a full rescan re-reads them all) their tags as last known, so a
		// scan stopped halfway doesn't leave the cache short of songs.
		let waiting = candidates + suspects
		@Sendable func tracksToSave(_ read: [LibraryTrack]) -> [LibraryTrack] {
			guard !lastKnown.isEmpty else { return kept + read }
			let readPaths = Set(read.map(\.path))
			let unread = waiting.compactMap { readPaths.contains($0.url.path) ? nil : lastKnown[$0.url.path] }
			return kept + read + unread
		}
		DispatchQueue.concurrentPerform(iterations: readers) { reader in
			// Idle on every way out, so nothing is left in the journal.
			defer { journal?.mark(reader, nil) }
			var index = reader
			while index < candidates.count {
				if token.isCancelled { return }
				let candidate = candidates[index]
				journal?.mark(reader, candidate.url.path)
				let done = results.add(readTrack(candidate))
				if done % 40 == 0 {
					progress(base + done, total)
				}
				if done % interval == 0, let cacheURL {
					ImmersiveLibraryCache.write(tracksToSave(results.all()), root: rootPath, to: cacheURL)
				}
				index += readers
			}
		}

		var tracks = kept + results.all()
		if token.isCancelled {
			// What was read is kept for the scan that comes next.
			if let cacheURL, !candidates.isEmpty {
				ImmersiveLibraryCache.write(tracksToSave(results.all()), root: rootPath, to: cacheURL)
			}
			return .cancelled
		}

		if !suspects.isEmpty {
			// Saved first: if a suspect stops the app, the scan is not lost.
			if let cacheURL {
				ImmersiveLibraryCache.write(tracksToSave(results.all()), root: rootPath, to: cacheURL)
			}
			for (offset, candidate) in suspects.enumerated() {
				if token.isCancelled { return .cancelled }
				let path = candidate.url.path
				journal?.mark(ImmersiveScanJournal.confirmingReader, path)
				let track = readTrack(candidate)
				journal?.mark(ImmersiveScanJournal.confirmingReader, nil)
				// It was read, so it was not the cause.
				skips.suspects.remove(path)
				skipList.replace(with: skips)
				tracks.append(track)
				progress(base + candidates.count + offset + 1, total)
			}
		}
		return .finished(tracks, skipped: untagged.count)
	}

	/// A file listed by its name alone.
	private static func untaggedTrack(_ candidate: ScanCandidate) -> LibraryTrack {
		LibraryTrack(path: candidate.url.path, title: candidate.url.deletingPathExtension().lastPathComponent,
		             artist: "", albumArtist: "", album: "", genre: "", year: 0, track: 0, disc: 0,
		             modified: candidate.modified, size: candidate.size)
	}

	private static func readTrack(_ candidate: ScanCandidate) -> LibraryTrack {
		let url = candidate.url
		let metadata = tags(of: url)
		let fileTitle = url.deletingPathExtension().lastPathComponent
		let date = firstValue(metadata, "date", "recording_date", "year") ?? ""
		var year = Int((date as NSString).intValue)
		if year < 1000 || year > 2200 { year = 0 }
		return LibraryTrack(path: url.path,
		                    title: firstValue(metadata, "title") ?? fileTitle,
		                    artist: firstValue(metadata, "artist") ?? "",
		                    albumArtist: firstValue(metadata, "albumartist", "album artist", "album_artist") ?? "",
		                    album: firstValue(metadata, "album") ?? "",
		                    genre: firstValue(metadata, "genre") ?? "",
		                    year: year,
		                    track: number(firstValue(metadata, "tracknumber", "tracknum", "track")),
		                    disc: number(firstValue(metadata, "discnumber", "discnum", "disc")),
		                    modified: candidate.modified,
		                    size: candidate.size)
	}

	/// The file's tags, from the tag readers themselves: see CogTagReader.
	/// Through Cog's tag cache, a first scan held the covers of the whole
	/// library at once. The index has no use for covers.
	private static func tags(of url: URL) -> [AnyHashable: Any] {
		CogTagReader.metadata(of: url)
	}

	/// The number at the start of a tag such as "3" or "3/12"; 0 for none.
	private static func number(_ text: String?) -> Int {
		guard let text else { return 0 }
		return max(0, Int((text as NSString).intValue))
	}

	/// Tag values are arrays of strings; a few readers give a plain string or number.
	private static func firstValue(_ metadata: [AnyHashable: Any], _ keys: String...) -> String? {
		for key in keys {
			let value = metadata[key]
			var string: String?
			if let array = value as? [Any], let first = array.first {
				string = "\(first)"
			} else if let plain = value as? String {
				string = plain
			} else if let number = value as? NSNumber {
				string = number.stringValue
			}
			if let string {
				let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
				if !trimmed.isEmpty { return trimmed }
			}
		}
		return nil
	}
}

// MARK: - Library

/// The index, kept on the main thread; scans and the cache file are handled
/// on a background queue, one scan at a time.
@MainActor
final class ImmersiveLibrary: NSObject {
	static let shared = ImmersiveLibrary()
	static let didChangeNotification = Notification.Name("ImmersiveLibraryDidChange")
	static let progressNotification = Notification.Name("ImmersiveLibraryProgress")

	private(set) var snapshot = LibrarySnapshot()
	/// Goes up each time `snapshot` is replaced, for what is worked out from it.
	private(set) var generation = 0
	private(set) var isScanning = false
	private(set) var scanProgress: (done: Int, total: Int) = (0, 0)
	private(set) var lastScan: Date?
	/// True when the last scan could not read the music folder.
	private(set) var isRootUnavailable = false
	/// How many files are listed without their tags because reading them
	/// stops Cog.
	private(set) var skippedCount = 0

	private var loadedCache = false
	/// The folder the snapshot and the running scan are of.
	private var scannedRoot: String?
	private var token: ImmersiveScanToken?
	private let queue = DispatchQueue(label: "org.cogx.cog.immersive-library", qos: .utility)

	/// The file browser's music folder.
	static var rootURL: URL? {
		guard let string = UserDefaults.standard.string(forKey: "fileTreeRootURL") else { return nil }
		return URL(string: string)
	}

	private static var rootPath: String? {
		rootURL?.standardizedFileURL.path
	}

	/// The files that stop Cog when read, one per line.
	static var skippedURL: URL? {
		ImmersiveLibraryFiles.skipped
	}

	func album(id: String) -> LibraryAlbum? {
		snapshot.albumsByID[id]
	}

	func album(containing path: String) -> LibraryAlbum? {
		guard let id = snapshot.albumIDByPath[path] else { return nil }
		return album(id: id)
	}

	func artist(named name: String) -> LibraryArtist? {
		snapshot.artists.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
	}

	/// Called when the immersive window is shown. Loads the cache the first
	/// time; after that, scans for changes unless a scan is running or ran
	/// in the last few minutes. A scan under way is never started again:
	/// that threw away what it had read.
	func refreshIfNeeded() {
		if !loadedCache {
			loadedCache = true
			loadCacheThenScan()
			return
		}
		if Self.rootPath != scannedRoot {
			rootDidChange()
			return
		}
		if isScanning { return }
		if let lastScan, Date().timeIntervalSince(lastScan) < 300 { return }
		startScan(full: false)
	}

	/// Looks for new, changed and removed files now. With `full`, every
	/// file's tags are read again, for tags changed by a program that keeps
	/// the file's date.
	func scan(full: Bool = false) {
		guard loadedCache else {
			refreshIfNeeded()
			return
		}
		if Self.rootPath != scannedRoot {
			rootDidChange()
			return
		}
		if isScanning && !full { return }
		startScan(full: full)
	}

	/// Another music folder was chosen: its songs replace the old folder's.
	private func rootDidChange() {
		if !snapshot.tracks.isEmpty {
			snapshot = LibrarySnapshot()
			generation += 1
			NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
		}
		FolderArtworkLoader.shared.invalidate()
		startScan(full: false)
	}

	private func startScan(full: Bool) {
		token?.cancel()
		token = nil
		guard let root = Self.rootURL else {
			scannedRoot = nil
			isScanning = false
			postProgress()
			return
		}
		let rootPath = root.standardizedFileURL.path
		scannedRoot = rootPath
		let token = ImmersiveScanToken()
		self.token = token
		isScanning = true
		scanProgress = (0, 0)
		postProgress()

		let current = snapshot.tracks
		let lastKnown = snapshot.tracksByPath
		let previous = full ? [:] : lastKnown
		let cacheURL = ImmersiveLibraryFiles.cache
		let journalURL = ImmersiveLibraryFiles.journal
		// The library lives as long as the app, so the closures hold it strongly.
		queue.async {
			let broker = SandboxBroker.shared()
			let handle = broker.beginFolderAccess(root)
			let outcome = ImmersiveLibraryScanner.scan(root: root, previous: previous, lastKnown: lastKnown, skipList: .shared,
			                                           journalURL: journalURL, cacheURL: cacheURL, token: token) { done, total in
				DispatchQueue.main.async {
					MainActor.assumeIsolated {
						guard self.token === token else { return }
						self.scanProgress = (done, total)
						self.postProgress()
					}
				}
			}
			if let handle {
				broker.endFolderAccess(handle)
			}

			let unavailable: Bool
			let skipped: Int
			var built: LibrarySnapshot?
			switch outcome {
			case .cancelled:
				return
			case .unavailable:
				unavailable = true
				skipped = 0
			case .finished(let found, let skippedFiles):
				unavailable = false
				skipped = skippedFiles
				let tracks = found.sorted { $0.path < $1.path }
				// A scan that found nothing new changes nothing: the pages
				// are not rebuilt under the user, nor the cache written again.
				let changed = tracks != current
				if changed {
					built = LibrarySnapshot.build(from: tracks)
				}
				if let cacheURL, changed || !FileManager.default.fileExists(atPath: cacheURL.path) {
					ImmersiveLibraryCache.write(tracks, root: rootPath, to: cacheURL)
				}
			}
			let box = ImmersiveUncheckedBox(built)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard self.token === token else { return }
					self.token = nil
					self.isScanning = false
					self.isRootUnavailable = unavailable
					// An unreachable folder is tried again when the window is next shown.
					self.lastScan = unavailable ? nil : Date()
					if !unavailable {
						self.skippedCount = skipped
					}
					self.postProgress()
					if let snapshot = box.value {
						self.snapshot = snapshot
						self.generation += 1
						NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
					}
				}
			}
		}
	}

	private func loadCacheThenScan() {
		guard let cacheURL = ImmersiveLibraryFiles.cache, let rootPath = Self.rootPath else {
			startScan(full: false)
			return
		}
		isScanning = true
		postProgress()
		queue.async {
			var cached: LibrarySnapshot?
			if let tracks = ImmersiveLibraryCache.read(from: cacheURL, root: rootPath), !tracks.isEmpty {
				cached = LibrarySnapshot.build(from: tracks)
			}
			let box = ImmersiveUncheckedBox(cached)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					if let snapshot = box.value {
						self.snapshot = snapshot
						self.generation += 1
						NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
					}
					self.startScan(full: false)
				}
			}
		}
	}

	private func postProgress() {
		NotificationCenter.default.post(name: Self.progressNotification, object: self)
	}
}
