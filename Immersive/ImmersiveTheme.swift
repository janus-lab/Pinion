//
//  ImmersiveTheme.swift
//  Cog
//
//  Colors for the immersive mode: day or night (or the system's choice), and
//  either one of a set of fixed palettes or colors taken from the playing
//  track's artwork.
//

import AppKit
import CoreImage

// MARK: - Color values

/// An sRGB color as plain numbers, so it can be computed off the main thread.
struct ImmersiveRGB: Sendable, Equatable {
	var r: Double
	var g: Double
	var b: Double

	init(_ r: Double, _ g: Double, _ b: Double) {
		self.r = min(max(r, 0), 1)
		self.g = min(max(g, 0), 1)
		self.b = min(max(b, 0), 1)
	}

	init(hex: UInt32) {
		self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
	}

	init(hue: Double, saturation: Double, brightness: Double) {
		let h = (hue - floor(hue)) * 6
		let s = min(max(saturation, 0), 1)
		let v = min(max(brightness, 0), 1)
		let i = Int(h) % 6
		let f = h - floor(h)
		let p = v * (1 - s)
		let q = v * (1 - s * f)
		let t = v * (1 - s * (1 - f))
		switch i {
		case 0: self.init(v, t, p)
		case 1: self.init(q, v, p)
		case 2: self.init(p, v, t)
		case 3: self.init(p, q, v)
		case 4: self.init(t, p, v)
		default: self.init(v, p, q)
		}
	}

	var hsb: (h: Double, s: Double, v: Double) {
		let maxC = max(r, g, b)
		let minC = min(r, g, b)
		let delta = maxC - minC
		var h = 0.0
		if delta > 0 {
			if maxC == r {
				h = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
			} else if maxC == g {
				h = (b - r) / delta + 2
			} else {
				h = (r - g) / delta + 4
			}
			h /= 6
			if h < 0 { h += 1 }
		}
		let s = maxC == 0 ? 0 : delta / maxC
		return (h, s, maxC)
	}

	/// Relative luminance, as WCAG defines it.
	var luminance: Double {
		func channel(_ c: Double) -> Double {
			c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
		}
		return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
	}

	func contrast(with other: ImmersiveRGB) -> Double {
		let a = luminance + 0.05
		let b = other.luminance + 0.05
		return max(a, b) / min(a, b)
	}

	func color(alpha: Double = 1) -> NSColor {
		NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
	}

	init?(_ color: NSColor) {
		guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
		self.init(Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent))
	}
}

/// The colors picked out of a cover.
struct ArtworkColors: Sendable, Equatable {
	/// The most common color, which tints the backgrounds.
	var dominant: ImmersiveRGB
	/// A lively color that is common enough to stand for the cover: the accent.
	var vibrant: ImmersiveRGB
}

// MARK: - Artwork analysis

/// Picks colors out of a cover and blurs it for the backdrop. Both run on
/// any thread; Core Image contexts are thread safe.
enum ImmersiveArtworkAnalysis {
	// On the processor: the blur is of a 96-pixel image, and a context on
	// the graphics processor kept its own Metal state for good.
	nonisolated(unsafe) private static let ciContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

	static func colors(of image: CGImage) -> ArtworkColors? {
		let side = 40
		guard let space = CGColorSpace(name: CGColorSpace.sRGB),
		      let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
		                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
			return nil
		}
		context.interpolationQuality = .medium
		context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
		guard let data = context.data else { return nil }
		let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)

		// Buckets of 3 bits per channel, each with a count and the sum of its pixels.
		var counts = [Int](repeating: 0, count: 512)
		var sums = [ImmersiveRGB](repeating: ImmersiveRGB(0, 0, 0), count: 512)
		var counted = 0
		for i in 0..<(side * side) {
			// See-through parts of a cover are not black: they are left
			// out, and the rest taken back from premultiplied alpha.
			let alpha = Int(pixels[i * 4 + 3])
			guard alpha >= 128 else { continue }
			counted += 1
			let r = min(255, Int(pixels[i * 4]) * 255 / alpha)
			let g = min(255, Int(pixels[i * 4 + 1]) * 255 / alpha)
			let b = min(255, Int(pixels[i * 4 + 2]) * 255 / alpha)
			let key = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5)
			counts[key] += 1
			sums[key].r += Double(r) / 255
			sums[key].g += Double(g) / 255
			sums[key].b += Double(b) / 255
		}

		var dominant: ImmersiveRGB?
		var dominantCount = 0
		var vibrant: ImmersiveRGB?
		var vibrantScore = 0.0
		guard counted > 0 else { return nil }
		let total = Double(counted)
		for key in 0..<512 where counts[key] > 0 {
			let n = Double(counts[key])
			let average = ImmersiveRGB(sums[key].r / n, sums[key].g / n, sums[key].b / n)
			if counts[key] > dominantCount {
				dominantCount = counts[key]
				dominant = average
			}
			let hsb = average.hsb
			guard hsb.s > 0.22, hsb.v > 0.22 else { continue }
			let share = n / total
			let score = sqrt(share) * hsb.s * hsb.s * (1.15 - abs(hsb.v - 0.7))
			if score > vibrantScore {
				vibrantScore = score
				vibrant = average
			}
		}
		guard let dominant else { return nil }
		return ArtworkColors(dominant: dominant, vibrant: vibrant ?? dominant)
	}

	/// A small, heavily blurred copy of the cover; the layer showing it scales
	/// it up, which softens it further.
	static func backdrop(of image: CGImage) -> CGImage? {
		let longest = Double(max(image.width, image.height))
		guard longest > 0 else { return nil }
		let scale = 96 / longest
		let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
		let blurred = small.clampedToExtent()
			.applyingGaussianBlur(sigma: 7)
			.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25])
			.cropped(to: small.extent)
		return ciContext.createCGImage(blurred, from: small.extent)
	}
}

// MARK: - Settings

enum ImmersiveAppearanceMode: String, CaseIterable {
	case system
	case day
	case night

	var title: String {
		switch self {
		case .system: return NSLocalizedString("Match System", comment: "Immersive theme: follow the system appearance")
		case .day: return NSLocalizedString("Day", comment: "Immersive theme: light")
		case .night: return NSLocalizedString("Night", comment: "Immersive theme: dark")
		}
	}
}

/// Where the accent and the background tint come from.
enum ImmersiveColorScheme: String, CaseIterable {
	case dynamic
	case ember
	case lagoon
	case aurora
	case sakura
	case citrus
	case forest
	case glacier
	case graphite

	var title: String {
		switch self {
		case .dynamic: return NSLocalizedString("Dynamic (from artwork)", comment: "Immersive colors taken from the cover")
		case .ember: return NSLocalizedString("Ember", comment: "Immersive palette name")
		case .lagoon: return NSLocalizedString("Lagoon", comment: "Immersive palette name")
		case .aurora: return NSLocalizedString("Aurora", comment: "Immersive palette name")
		case .sakura: return NSLocalizedString("Sakura", comment: "Immersive palette name")
		case .citrus: return NSLocalizedString("Citrus", comment: "Immersive palette name")
		case .forest: return NSLocalizedString("Forest", comment: "Immersive palette name")
		case .glacier: return NSLocalizedString("Glacier", comment: "Immersive palette name")
		case .graphite: return NSLocalizedString("Graphite", comment: "Immersive palette name")
		}
	}

	/// The accent by night and by day; nil for the dynamic scheme.
	var accents: (night: ImmersiveRGB, day: ImmersiveRGB)? {
		switch self {
		case .dynamic: return nil
		case .ember: return (ImmersiveRGB(hex: 0xFF7A45), ImmersiveRGB(hex: 0xD9501C))
		case .lagoon: return (ImmersiveRGB(hex: 0x3DD6C6), ImmersiveRGB(hex: 0x0E8F82))
		case .aurora: return (ImmersiveRGB(hex: 0xAE92FF), ImmersiveRGB(hex: 0x7445D9))
		case .sakura: return (ImmersiveRGB(hex: 0xFF8FB8), ImmersiveRGB(hex: 0xCF3F74))
		case .citrus: return (ImmersiveRGB(hex: 0xFFC940), ImmersiveRGB(hex: 0xA86B00))
		case .forest: return (ImmersiveRGB(hex: 0x62D98F), ImmersiveRGB(hex: 0x1F8048))
		case .glacier: return (ImmersiveRGB(hex: 0x72B7FF), ImmersiveRGB(hex: 0x2563EB))
		case .graphite: return (ImmersiveRGB(hex: 0xECECEE), ImmersiveRGB(hex: 0x2C2C30))
		}
	}

	/// The color of the dot beside the scheme in the menu.
	var swatch: NSColor {
		accents?.night.color() ?? .controlAccentColor
	}
}

// MARK: - Palette

/// Every color the immersive views draw with, worked out for one theme.
struct ImmersivePalette {
	let isDark: Bool
	let background: NSColor
	let backdropOpacity: Float
	let scrimTop: NSColor
	let scrimBottom: NSColor
	let glow: NSColor
	let surface: NSColor
	let hover: NSColor
	let separator: NSColor
	let text: NSColor
	let secondaryText: NSColor
	let tertiaryText: NSColor
	let accent: NSColor
	let onAccent: NSColor
	let accentSoft: NSColor
	let placeholder: NSColor

	static func make(isDark: Bool, accent rawAccent: ImmersiveRGB, tint: ImmersiveRGB, backdropOpacity: Float) -> ImmersivePalette {
		let tintHSB = tint.hsb
		let base: ImmersiveRGB
		if isDark {
			base = ImmersiveRGB(hue: tintHSB.h, saturation: min(tintHSB.s, 0.55) * 0.55, brightness: 0.085)
		} else {
			base = ImmersiveRGB(hue: tintHSB.h, saturation: min(tintHSB.s, 0.5) * 0.16, brightness: 0.972)
		}
		let surfaceTint = isDark
			? ImmersiveRGB(hue: tintHSB.h, saturation: min(tintHSB.s, 0.5) * 0.5, brightness: 0.17)
			: ImmersiveRGB(hue: tintHSB.h, saturation: min(tintHSB.s, 0.5) * 0.08, brightness: 1.0)

		let accent = readableAccent(rawAccent, on: base, isDark: isDark)
		let onAccent: NSColor = accent.luminance > 0.42 ? NSColor(white: 0.06, alpha: 1) : .white

		if isDark {
			return ImmersivePalette(isDark: true,
			                        background: base.color(),
			                        backdropOpacity: backdropOpacity,
			                        scrimTop: base.color(alpha: 0.40),
			                        scrimBottom: base.color(alpha: 0.88),
			                        glow: accent.color(alpha: 0.16),
			                        surface: surfaceTint.color(alpha: 0.42),
			                        hover: NSColor(white: 1, alpha: 0.07),
			                        separator: NSColor(white: 1, alpha: 0.08),
			                        text: NSColor(white: 1, alpha: 0.95),
			                        secondaryText: NSColor(white: 1, alpha: 0.62),
			                        tertiaryText: NSColor(white: 1, alpha: 0.38),
			                        accent: accent.color(),
			                        onAccent: onAccent,
			                        accentSoft: accent.color(alpha: 0.22),
			                        placeholder: NSColor(white: 1, alpha: 0.06))
		}
		return ImmersivePalette(isDark: false,
		                        background: base.color(),
		                        backdropOpacity: backdropOpacity * 0.7,
		                        scrimTop: base.color(alpha: 0.50),
		                        scrimBottom: base.color(alpha: 0.92),
		                        glow: accent.color(alpha: 0.10),
		                        surface: surfaceTint.color(alpha: 0.55),
		                        hover: NSColor(white: 0, alpha: 0.05),
		                        separator: NSColor(white: 0, alpha: 0.08),
		                        text: NSColor(white: 0, alpha: 0.88),
		                        secondaryText: NSColor(white: 0, alpha: 0.56),
		                        tertiaryText: NSColor(white: 0, alpha: 0.36),
		                        accent: accent.color(),
		                        onAccent: onAccent,
		                        accentSoft: accent.color(alpha: 0.15),
		                        placeholder: NSColor(white: 0, alpha: 0.05))
	}

	/// The accent made bright enough at night and dark enough by day to read
	/// against the background (a contrast of at least 3:1).
	private static func readableAccent(_ color: ImmersiveRGB, on background: ImmersiveRGB, isDark: Bool) -> ImmersiveRGB {
		var hsb = color.hsb
		let isGray = hsb.s < 0.12
		if isDark {
			if !isGray { hsb.s = min(hsb.s, 0.78) }
			hsb.v = max(hsb.v, 0.8)
		} else {
			if !isGray { hsb.s = max(hsb.s, 0.5) }
			hsb.v = min(hsb.v, 0.7)
		}
		var result = ImmersiveRGB(hue: hsb.h, saturation: hsb.s, brightness: hsb.v)
		var steps = 0
		while result.contrast(with: background) < 3, steps < 12 {
			if isDark {
				hsb.s = max(0, hsb.s - 0.06)
				hsb.v = min(1, hsb.v + 0.04)
			} else {
				hsb.v = max(0, hsb.v - 0.06)
			}
			result = ImmersiveRGB(hue: hsb.h, saturation: hsb.s, brightness: hsb.v)
			steps += 1
		}
		return result
	}
}

// MARK: - Manager

/// Keeps the immersive theme settings and the palette worked out from them,
/// and says when it changes.
@MainActor
final class ImmersiveThemeManager: NSObject {
	static let shared = ImmersiveThemeManager(defaults: .standard)
	static let didChangeNotification = Notification.Name("ImmersiveThemeDidChange")

	private static let appearanceKey = "immersiveAppearance"
	private static let schemeKey = "immersiveColorScheme"
	private static let backdropKey = "immersiveArtworkBackdrop"

	private(set) var palette: ImmersivePalette
	private(set) var artworkColors: ArtworkColors?

	var appearanceMode: ImmersiveAppearanceMode {
		get { ImmersiveAppearanceMode(rawValue: UserDefaults.standard.string(forKey: Self.appearanceKey) ?? "") ?? .system }
		set {
			UserDefaults.standard.set(newValue.rawValue, forKey: Self.appearanceKey)
			update()
		}
	}

	var colorScheme: ImmersiveColorScheme {
		get { ImmersiveColorScheme(rawValue: UserDefaults.standard.string(forKey: Self.schemeKey) ?? "") ?? .dynamic }
		set {
			UserDefaults.standard.set(newValue.rawValue, forKey: Self.schemeKey)
			update()
		}
	}

	var showsArtworkBackdrop: Bool {
		get { UserDefaults.standard.bool(forKey: Self.backdropKey) }
		set {
			UserDefaults.standard.set(newValue, forKey: Self.backdropKey)
			update()
		}
	}

	var isDark: Bool {
		switch appearanceMode {
		case .day: return false
		case .night: return true
		case .system: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
		}
	}

	// Not an override of NSObject's init: that one is not the main actor's,
	// and this one works out the palette.
	private init(defaults: UserDefaults) {
		defaults.register(defaults: [Self.backdropKey: true])
		palette = ImmersivePalette.make(isDark: true, accent: ImmersiveRGB(hex: 0xFF7A45), tint: ImmersiveRGB(hex: 0xFF7A45), backdropOpacity: 0.6)
		super.init()
		palette = computePalette()
		DistributedNotificationCenter.default().addObserver(self,
		                                                    selector: #selector(systemAppearanceChanged(_:)),
		                                                    name: Notification.Name("AppleInterfaceThemeChangedNotification"),
		                                                    object: nil)
	}

	func setArtworkColors(_ colors: ArtworkColors?) {
		guard colors != artworkColors else { return }
		artworkColors = colors
		if colorScheme == .dynamic {
			update()
		}
	}

	@objc private func systemAppearanceChanged(_ notification: Notification) {
		// The app's appearance follows a moment later.
		perform(#selector(appearanceSettled), with: nil, afterDelay: 0.25)
	}

	@objc private func appearanceSettled() {
		if appearanceMode == .system {
			update()
		}
	}

	private func update() {
		palette = computePalette()
		NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
	}

	private func computePalette() -> ImmersivePalette {
		let dark = isDark
		let backdrop: Float = showsArtworkBackdrop ? (colorScheme == .dynamic ? 0.62 : 0.26) : 0
		if let accents = colorScheme.accents {
			let accent = dark ? accents.night : accents.day
			let tint = colorScheme == .graphite ? ImmersiveRGB(0.5, 0.5, 0.5) : accents.night
			return ImmersivePalette.make(isDark: dark, accent: accent, tint: tint, backdropOpacity: backdrop)
		}
		if let artworkColors {
			return ImmersivePalette.make(isDark: dark, accent: artworkColors.vibrant, tint: artworkColors.dominant, backdropOpacity: backdrop)
		}
		let system = ImmersiveRGB(NSColor.controlAccentColor) ?? ImmersiveRGB(hex: 0x72B7FF)
		return ImmersivePalette.make(isDark: dark, accent: system, tint: system, backdropOpacity: backdrop)
	}
}

// MARK: - Fonts and helpers

enum ImmersiveFont {
	/// The system font, in its rounded design where there is one.
	static func rounded(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
		let font = NSFont.systemFont(ofSize: size, weight: weight)
		if let descriptor = font.fontDescriptor.withDesign(.rounded), let rounded = NSFont(descriptor: descriptor, size: size) {
			return rounded
		}
		return font
	}

	static func plain(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
		NSFont.systemFont(ofSize: size, weight: weight)
	}

	static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
		NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
	}
}

/// A transform that scales a view's backing layer about its center (AppKit
/// anchors backing layers at their corner).
func immersiveCenteredScale(_ scale: CGFloat, in bounds: CGRect) -> CATransform3D {
	let x = bounds.midX
	let y = bounds.midY
	var transform = CATransform3DMakeTranslation(x, y, 0)
	transform = CATransform3DScale(transform, scale, scale, 1)
	transform = CATransform3DTranslate(transform, -x, -y, 0)
	return transform
}

/// Carries a value the compiler can't prove Sendable across threads, where
/// the code hands it over and doesn't share it.
struct ImmersiveUncheckedBox<Value>: @unchecked Sendable {
	let value: Value
	init(_ value: Value) {
		self.value = value
	}
}
