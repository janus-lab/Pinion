//
//  ImmersivePlayerLayout.swift
//  Cog
//
//  Where everything in the player goes, worked out from its size alone, so
//  that every arrangement can be checked without a window:
//
//  - card: the island beside the library. A large cover, the song, the
//    controls, and Up Next below.
//  - compact: the cover as a small square beside the song's name, which
//    leaves the room to the lyrics, or to Up Next when the window is short.
//  - stage: the player view of a wide window or full screen. The cover and
//    the controls on the left, lyrics or Up Next filling the right.
//
//  Frames are in a flipped space: y grows downwards from the top.
//

import CoreGraphics

struct ImmersivePlayerLayout: Equatable {
	enum Style: Equatable {
		case card
		case compact
		case stage
	}

	enum Panel: Equatable {
		case upNext
		case lyrics
		/// No room for one.
		case none
	}

	enum TextAlignment: Equatable {
		case center
		case left
	}

	struct Input {
		var size: CGSize
		var showsLyrics: Bool
		var showsVisualizer: Bool
		/// The player view: the window is the player's alone, and may be wide
		/// enough for the stage.
		var allowsStage: Bool
		var hasAlbumLine: Bool
		/// Forces a style while the window is being resized by an animation,
		/// so the arrangement doesn't flip back and forth on the way.
		var forcedStyle: Style?
		/// The height of the title at a width, in at most so many lines, in
		/// the style's font.
		var titleHeight: (_ width: CGFloat, _ lines: Int, _ style: Style) -> CGFloat
		/// The width the artist's name needs, in the style's font.
		var artistWidth: (_ style: Style) -> CGFloat
	}

	var style: Style = .card
	var panel: Panel = .upNext
	var alignment: TextAlignment = .center
	var titleLines = 2

	var cover: CGRect = .zero
	var coverCornerRadius: CGFloat = 18
	var title: CGRect = .zero
	var artist: CGRect = .zero
	var album: CGRect = .zero
	/// Zero high when the visualizer is off: it closes up where it was.
	var visualizer: CGRect = .zero
	var seek: CGRect = .zero
	var elapsed: CGRect = .zero
	var remaining: CGRect = .zero
	var shuffle: CGRect = .zero
	var previous: CGRect = .zero
	var play: CGRect = .zero
	var next: CGRect = .zero
	var repeatButton: CGRect = .zero
	var lyricsButton: CGRect = .zero
	var volumeLow: CGRect = .zero
	var volume: CGRect = .zero
	var volumeHigh: CGRect = .zero
	var visualizerButton: CGRect = .zero
	/// "UP NEXT" and the time left; zero high for the lyrics.
	var panelHeader: CGRect = .zero
	var panelBody: CGRect = .zero

	// MARK: Sizes

	static let artistHeight: [Style: CGFloat] = [.card: 20, .compact: 18, .stage: 24]
	static let albumHeight: [Style: CGFloat] = [.card: 17, .compact: 16, .stage: 19]
	static let visualizerHeight: [Style: CGFloat] = [.card: 30, .compact: 28, .stage: 40]
	static let seekHeight: CGFloat = 18
	static let timeHeight: CGFloat = 14
	static let controlsHeight: CGFloat = 64
	static let volumeHeight: CGFloat = 28
	static let headerHeight: CGFloat = 16
	/// Up Next is shown only with room for at least this much of it.
	static let minimumPanel: CGFloat = 44
	/// Room for three songs, kept in the card while the cover stays at least
	/// `comfortableCover`.
	static let preferredPanel: CGFloat = 130
	static let comfortableCover: CGFloat = 200
	/// Below this, the card's cover gives way to the compact arrangement.
	static let minimumCardCover: CGFloat = 132
	static let thumbnail: CGFloat = 54
	/// The stage needs this much room; it falls back to the card below it.
	static let stageMinimumWidth: CGFloat = 720
	static let stageMinimumHeight: CGFloat = 540
	static let minimumStageCover: CGFloat = 170
	/// The player is never laid out narrower than this; the window keeps
	/// it so.
	static let minimumWidth: CGFloat = 312

	/// The cover, the song and the controls in the player view of a wide
	/// window are at most this wide.
	static let stageColumnMaximum: CGFloat = 520
	/// The controls and sliders of a wide card are no wider than this.
	static let cardContentMaximum: CGFloat = 440

	// MARK: Working it out

	static func make(_ input: Input) -> ImmersivePlayerLayout {
		let size = CGSize(width: max(input.size.width, minimumWidth), height: max(input.size.height, 0))
		var style = input.forcedStyle ?? preferredStyle(input, size: size)
		// The card has no room for lyrics.
		if style == .card, input.showsLyrics {
			style = .compact
		}
		var layout: ImmersivePlayerLayout
		switch style {
		case .stage:
			layout = stage(input, size: size) ?? compact(input, size: size)
		case .card:
			layout = card(input, size: size) ?? compact(input, size: size)
		case .compact:
			layout = compact(input, size: size)
		}
		layout.round()
		return layout
	}

	private static func preferredStyle(_ input: Input, size: CGSize) -> Style {
		if input.allowsStage, size.width >= stageMinimumWidth, size.height >= stageMinimumHeight {
			return .stage
		}
		return input.showsLyrics ? .compact : .card
	}

	/// Nil if the cover would be too small for this arrangement.
	private static func card(_ input: Input, size: CGSize) -> ImmersivePlayerLayout? {
		let style = Style.card
		let width = size.width
		let height = size.height
		let textWidth = width - 48
		let titleHeight = input.titleHeight(textWidth, 2, style)
		let artistHeight = artistHeight[style]!
		let albumHeight = input.hasAlbumLine ? albumHeight[style]! : 0
		let visualizerHeight = input.showsVisualizer ? visualizerHeight[style]! : 0

		let top: CGFloat = 24
		let afterCover: CGFloat = 20
		let infoHeight = titleHeight + 3 + artistHeight + (input.hasAlbumLine ? 1 + albumHeight : 0)
		let beforeVisualizer: CGFloat = 14
		let visualizerBlock = input.showsVisualizer ? visualizerHeight + 10 : 0
		let transportHeight = seekHeight + 2 + timeHeight + 8 + controlsHeight + 12 + volumeHeight
		let panelTop: CGFloat = 18
		let bottom: CGFloat = 12
		let panelChrome = headerHeight + 4
		let fixed = top + afterCover + infoHeight + beforeVisualizer + visualizerBlock + transportHeight + panelTop + panelChrome + bottom

		// Up Next keeps room for three songs while the cover can stay a good
		// size; below that, the cover gives way down to two and a bit.
		let roomy = height - fixed - preferredPanel
		let tight = height - fixed - minimumPanel
		let cover = floor(min(width - 56, height * 0.44, max(roomy, min(tight, comfortableCover))))
		guard cover >= minimumCardCover else { return nil }

		var layout = ImmersivePlayerLayout()
		layout.style = style
		layout.panel = .upNext
		layout.alignment = .center
		layout.titleLines = 2
		layout.coverCornerRadius = 18
		let centerX = width / 2
		var y = top
		layout.cover = CGRect(x: centerX - cover / 2, y: y, width: cover, height: cover)
		y += cover + afterCover
		y = layout.placeInfo(x: 24, y: y, width: textWidth, titleHeight: titleHeight, input: input, style: style, centerX: centerX)
		y += beforeVisualizer

		let contentWidth = min(width, cardContentMaximum)
		let contentX = centerX - contentWidth / 2
		y = layout.placeTransport(x: contentX, y: y, width: contentWidth, centerX: centerX,
		                          visualizerHeight: visualizerHeight, showsVisualizer: input.showsVisualizer,
		                          controlsGap: 8)
		y += panelTop
		layout.panelHeader = CGRect(x: 26, y: y, width: width - 52, height: headerHeight)
		y += panelChrome
		layout.panelBody = CGRect(x: 12, y: y, width: width - 24, height: max(0, height - bottom - y))
		return layout
	}

	private static func compact(_ input: Input, size: CGSize) -> ImmersivePlayerLayout {
		let style = Style.compact
		let width = size.width
		let height = size.height
		var layout = ImmersivePlayerLayout()
		layout.style = style
		layout.alignment = .left
		layout.titleLines = 1
		layout.coverCornerRadius = 8

		// The song: a small cover, and the names beside it.
		let top: CGFloat = 18
		let side: CGFloat = 20
		let thumb = thumbnail
		layout.cover = CGRect(x: side, y: top, width: thumb, height: thumb)
		let textX = side + thumb + 12
		let textWidth = max(40, width - textX - side)
		let titleHeight = input.titleHeight(textWidth, 1, style)
		let artistHeight = artistHeight[style]!
		let albumHeight = input.hasAlbumLine ? albumHeight[style]! : 0
		let infoHeight = titleHeight + 1 + artistHeight + (input.hasAlbumLine ? albumHeight : 0)
		let infoY = top + max(0, (thumb - infoHeight) / 2)
		var y = infoY
		layout.title = CGRect(x: textX, y: y, width: textWidth, height: titleHeight)
		y += titleHeight + 1
		layout.artist = CGRect(x: textX, y: y, width: min(textWidth, ceil(input.artistWidth(style)) + 8), height: artistHeight)
		y += artistHeight
		layout.album = CGRect(x: textX, y: y, width: textWidth, height: albumHeight)
		let songBottom = max(top + thumb, infoY + infoHeight)

		// The controls, from the bottom up.
		let visualizerHeight = input.showsVisualizer ? visualizerHeight[style]! : 0
		let contentWidth = min(width, cardContentMaximum)
		let centerX = width / 2
		let bottom: CGFloat = 14
		let transportHeight = (input.showsVisualizer ? visualizerHeight + 10 : 0)
			+ seekHeight + 2 + timeHeight + 6 + controlsHeight + 12 + volumeHeight
		let transportTop = max(songBottom + 12, height - bottom - transportHeight)
		_ = layout.placeTransport(x: centerX - contentWidth / 2, y: transportTop, width: contentWidth, centerX: centerX,
		                          visualizerHeight: visualizerHeight, showsVisualizer: input.showsVisualizer,
		                          controlsGap: 6)

		// Lyrics or Up Next in between.
		let panelTop = songBottom + 14
		let panelBottom = transportTop - 12
		if input.showsLyrics {
			layout.panel = panelBottom - panelTop >= minimumPanel ? .lyrics : .none
			layout.panelHeader = CGRect(x: 26, y: panelTop, width: width - 52, height: 0)
			layout.panelBody = CGRect(x: 0, y: panelTop - 6, width: width, height: max(0, panelBottom - panelTop + 6))
		} else {
			let bodyTop = panelTop + headerHeight + 4
			layout.panel = panelBottom - bodyTop >= minimumPanel ? .upNext : .none
			layout.panelHeader = CGRect(x: 26, y: panelTop, width: width - 52, height: headerHeight)
			layout.panelBody = CGRect(x: 12, y: bodyTop, width: width - 24, height: max(0, panelBottom - bodyTop))
		}
		return layout
	}

	/// Nil if the cover would be too small for this arrangement.
	private static func stage(_ input: Input, size: CGSize) -> ImmersivePlayerLayout? {
		let style = Style.stage
		let width = size.width
		let height = size.height
		let margin: CGFloat = 36
		let columnWidth = floor(min(stageColumnMaximum, max(300, (width - 3 * margin) * 0.46)))
		let titleHeight = input.titleHeight(columnWidth, 2, style)
		let artistHeight = artistHeight[style]!
		let albumHeight = input.hasAlbumLine ? albumHeight[style]! : 0
		let visualizerHeight = input.showsVisualizer ? visualizerHeight[style]! : 0

		let afterCover: CGFloat = 26
		let infoHeight = titleHeight + 4 + artistHeight + (input.hasAlbumLine ? 2 + albumHeight : 0)
		let beforeTransport: CGFloat = 18
		let transportHeight = (input.showsVisualizer ? visualizerHeight + 12 : 0)
			+ seekHeight + 2 + timeHeight + 10 + controlsHeight + 14 + volumeHeight
		let fixed = afterCover + infoHeight + beforeTransport + transportHeight
		let cover = floor(min(columnWidth, height - 2 * margin - fixed))
		guard cover >= minimumStageCover else { return nil }

		var layout = ImmersivePlayerLayout()
		layout.style = style
		layout.alignment = .center
		layout.titleLines = 2
		layout.coverCornerRadius = 22
		layout.panel = input.showsLyrics ? .lyrics : .upNext

		let columnX = margin
		let centerX = columnX + columnWidth / 2
		var y = floor((height - (cover + fixed)) / 2)
		layout.cover = CGRect(x: centerX - cover / 2, y: y, width: cover, height: cover)
		y += cover + afterCover
		y = layout.placeInfo(x: columnX, y: y, width: columnWidth, titleHeight: titleHeight, input: input, style: style,
		                     centerX: centerX, artistGap: 4, albumGap: 2)
		y += beforeTransport
		_ = layout.placeTransport(x: columnX, y: y, width: columnWidth, centerX: centerX,
		                          visualizerHeight: visualizerHeight, showsVisualizer: input.showsVisualizer,
		                          controlsGap: 10, visualizerGap: 12, volumeGap: 14)

		let panelX = columnX + columnWidth + margin
		let panelWidth = width - panelX - margin * 0.6
		if input.showsLyrics {
			layout.panelHeader = CGRect(x: panelX, y: margin, width: panelWidth, height: 0)
			layout.panelBody = CGRect(x: panelX, y: margin * 0.5, width: panelWidth, height: height - margin * 1.25)
		} else {
			layout.panelHeader = CGRect(x: panelX + 14, y: margin, width: panelWidth - 28, height: headerHeight)
			let bodyTop = margin + headerHeight + 8
			layout.panelBody = CGRect(x: panelX, y: bodyTop, width: panelWidth, height: height - bodyTop - margin * 0.6)
		}
		return layout
	}

	// MARK: Pieces

	/// The title, artist and album, centered; returns the y below them.
	private mutating func placeInfo(x: CGFloat, y: CGFloat, width: CGFloat, titleHeight: CGFloat, input: Input, style: Style,
	                                centerX: CGFloat, artistGap: CGFloat = 3, albumGap: CGFloat = 1) -> CGFloat {
		var y = y
		title = CGRect(x: x, y: y, width: width, height: titleHeight)
		y += titleHeight + artistGap
		let artistHeight = Self.artistHeight[style]!
		let artistWidth = min(width, ceil(input.artistWidth(style)) + 8)
		artist = CGRect(x: centerX - artistWidth / 2, y: y, width: artistWidth, height: artistHeight)
		y += artistHeight
		if input.hasAlbumLine {
			y += albumGap
			let albumHeight = Self.albumHeight[style]!
			album = CGRect(x: x, y: y, width: width, height: albumHeight)
			y += albumHeight
		} else {
			album = CGRect(x: x, y: y, width: width, height: 0)
		}
		return y
	}

	/// The visualizer, the seek bar and times, the buttons and the volume,
	/// from `y` down; returns the y below them.
	private mutating func placeTransport(x: CGFloat, y: CGFloat, width: CGFloat, centerX: CGFloat,
	                                     visualizerHeight: CGFloat, showsVisualizer: Bool,
	                                     controlsGap: CGFloat, visualizerGap: CGFloat = 10, volumeGap: CGFloat = 12) -> CGFloat {
		var y = y
		let inset: CGFloat = 26
		if showsVisualizer {
			visualizer = CGRect(x: x + inset, y: y, width: width - 2 * inset, height: visualizerHeight)
			y += visualizerHeight + visualizerGap
		} else {
			// Closed up at the top of the seek bar, so it opens from there.
			visualizer = CGRect(x: x + inset, y: y, width: width - 2 * inset, height: 0)
		}
		seek = CGRect(x: x + inset, y: y, width: width - 2 * inset, height: Self.seekHeight)
		y += Self.seekHeight + 2
		elapsed = CGRect(x: x + inset, y: y, width: 80, height: Self.timeHeight)
		remaining = CGRect(x: x + width - inset - 80, y: y, width: 80, height: Self.timeHeight)
		y += Self.timeHeight + controlsGap

		// Shuffle, previous, play, next, repeat: 284 points with the gaps.
		let sizes: [CGFloat] = [36, 46, 64, 46, 36]
		let gap: CGFloat = 14
		let total = sizes.reduce(0, +) + gap * CGFloat(sizes.count - 1)
		var buttonX = centerX - total / 2
		var frames: [CGRect] = []
		for side in sizes {
			frames.append(CGRect(x: buttonX, y: y + (Self.controlsHeight - side) / 2, width: side, height: side))
			buttonX += side + gap
		}
		shuffle = frames[0]
		previous = frames[1]
		play = frames[2]
		next = frames[3]
		repeatButton = frames[4]
		y += Self.controlsHeight + volumeGap

		// Lyrics, the volume, the visualizer.
		let rowInset: CGFloat = 22
		let button: CGFloat = 28
		let left = x + rowInset
		let right = x + width - rowInset
		lyricsButton = CGRect(x: left, y: y, width: button, height: button)
		visualizerButton = CGRect(x: right - button, y: y, width: button, height: button)
		let iconY = y + (Self.volumeHeight - 14) / 2
		volumeLow = CGRect(x: left + button + 12, y: iconY, width: 14, height: 14)
		volumeHigh = CGRect(x: right - button - 12 - 20, y: iconY, width: 20, height: 14)
		let sliderX = volumeLow.maxX + 8
		volume = CGRect(x: sliderX, y: y + (Self.volumeHeight - 18) / 2, width: max(0, volumeHigh.minX - 8 - sliderX), height: 18)
		y += Self.volumeHeight
		return y
	}

	/// Whole points, so text and edges stay sharp.
	private mutating func round() {
		func r(_ rect: CGRect) -> CGRect {
			CGRect(x: rect.origin.x.rounded(), y: rect.origin.y.rounded(),
			       width: rect.width.rounded(), height: rect.height.rounded())
		}
		cover = r(cover)
		title = r(title)
		artist = r(artist)
		album = r(album)
		visualizer = r(visualizer)
		seek = r(seek)
		elapsed = r(elapsed)
		remaining = r(remaining)
		shuffle = r(shuffle)
		previous = r(previous)
		play = r(play)
		next = r(next)
		repeatButton = r(repeatButton)
		lyricsButton = r(lyricsButton)
		volumeLow = r(volumeLow)
		volume = r(volume)
		volumeHigh = r(volumeHigh)
		visualizerButton = r(visualizerButton)
		panelHeader = r(panelHeader)
		panelBody = r(panelBody)
	}

	/// The frames that are drawn, for checks.
	var visibleFrames: [(String, CGRect)] {
		var frames: [(String, CGRect)] = [
			("cover", cover), ("title", title), ("artist", artist), ("seek", seek), ("elapsed", elapsed),
			("remaining", remaining), ("shuffle", shuffle), ("previous", previous), ("play", play), ("next", next),
			("repeat", repeatButton), ("lyricsButton", lyricsButton), ("volumeLow", volumeLow), ("volume", volume),
			("volumeHigh", volumeHigh), ("visualizerButton", visualizerButton)
		]
		if album.height > 0 { frames.append(("album", album)) }
		if visualizer.height > 0 { frames.append(("visualizer", visualizer)) }
		if panel != .none {
			if panelHeader.height > 0 { frames.append(("panelHeader", panelHeader)) }
			frames.append(("panelBody", panelBody))
		}
		return frames
	}

	static func == (lhs: ImmersivePlayerLayout, rhs: ImmersivePlayerLayout) -> Bool {
		lhs.style == rhs.style && lhs.panel == rhs.panel && lhs.alignment == rhs.alignment && lhs.titleLines == rhs.titleLines
			&& lhs.visibleFrames.map(\.1) == rhs.visibleFrames.map(\.1) && lhs.visualizer == rhs.visualizer
			&& lhs.panelBody == rhs.panelBody && lhs.panelHeader == rhs.panelHeader && lhs.album == rhs.album
	}
}
