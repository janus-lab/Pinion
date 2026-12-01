//
//  ImmersiveVisualizer.swift
//  Cog
//
//  A slim visualizer above the seek bar, in the theme's accent color, with
//  five quiet styles: bars, mirrored bars, dots, a curve and the waveform.
//  It reads the audio being heard from Cog's VisualizationController (the
//  same audio the spectrum window shows) and runs only while it can be seen
//  and something plays; paused, it settles and stops.
//

import AppKit
#if canImport(Accelerate)
import Accelerate
#endif
#if canImport(CogAudio)
import CogAudio
#endif

// MARK: - Presets

enum ImmersiveVisualizerPreset: String, CaseIterable {
	case bars
	case mirror
	case dots
	case curve
	case wave

	var title: String {
		switch self {
		case .bars: return NSLocalizedString("Bars", comment: "Immersive visualizer style")
		case .mirror: return NSLocalizedString("Mirror", comment: "Immersive visualizer style")
		case .dots: return NSLocalizedString("Dots", comment: "Immersive visualizer style")
		case .curve: return NSLocalizedString("Curve", comment: "Immersive visualizer style")
		case .wave: return NSLocalizedString("Wave", comment: "Immersive visualizer style")
		}
	}

	var symbol: String {
		switch self {
		case .bars: return "chart.bar.fill"
		case .mirror: return "waveform"
		case .dots: return "circle.grid.3x3.fill"
		case .curve: return "chart.xyaxis.line"
		case .wave: return "waveform.path"
		}
	}

	/// Points per band across the strip.
	var bandPitch: CGFloat {
		switch self {
		case .bars: return 7
		case .mirror: return 5
		case .dots: return 6
		case .curve: return 10
		case .wave: return 10
		}
	}

	var next: ImmersiveVisualizerPreset {
		let all = Self.allCases
		return all[(all.firstIndex(of: self)! + 1) % all.count]
	}
}

/// Whether the visualizer shows, and how.
@MainActor
enum ImmersiveVisualizerSettings {
	static let enabledKey = "immersiveVisualizer"
	static let presetKey = "immersiveVisualizerPreset"

	static var isEnabled: Bool {
		get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
	}

	static var preset: ImmersiveVisualizerPreset {
		get { UserDefaults.standard.string(forKey: presetKey).flatMap(ImmersiveVisualizerPreset.init(rawValue:)) ?? .bars }
		set { UserDefaults.standard.set(newValue.rawValue, forKey: presetKey) }
	}

	/// Cog's own setting for its visualizers (Settings ▸ Visualizations).
	static var frameRate: Double {
		let rate = UserDefaults.standard.integer(forKey: "visualizerFrameRate")
		return Double(rate > 0 ? min(max(rate, 15), 60) : 30)
	}
}

// MARK: - Analysis

/// Turns 2048 samples of mono audio into band levels from 0 to 1, spaced by
/// octave from 50 Hz to 16 kHz, smoothed from one frame to the next: they
/// rise quickly and fall gently.
final class ImmersiveSpectrumAnalyzer {
	static let size = 2048
	static let sampleRate = 44100.0
	/// Levels from here (silent) to `ceiling` (full).
	static let floorDB: Float = -64
	static let ceilingDB: Float = -10

	private(set) var levels: [Float] = []
	/// The highest each band has been lately, falling slowly: the caps of
	/// the bars.
	private(set) var peaks: [Float] = []
	private var peakHold: [Double] = []
	private var raw: [Float] = []
	/// For each band, the FFT bins it adds up.
	private var bandBins: [Range<Int>] = []
	private let window: [Float]
	private var power: [Float]
	private let fft = ImmersiveFFT(size: ImmersiveSpectrumAnalyzer.size)

	init() {
		let n = Self.size
		// Hann.
		window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
		power = [Float](repeating: 0, count: n / 2)
	}

	/// Spreads `count` bands from 50 Hz to 16 kHz, each at least one bin.
	func setBandCount(_ count: Int) {
		let count = max(4, min(count, 160))
		guard count != bandBins.count else { return }
		bandBins = Self.bands(count: count, size: Self.size, sampleRate: Self.sampleRate)
		// What was shown is spread over the new bands, so a change of width
		// doesn't drop everything to nothing.
		levels = Self.resampled(levels, to: count)
		peaks = Self.resampled(peaks, to: count)
		raw = Self.resampled(raw, to: count)
		peakHold = [Double](repeating: 0, count: count)
	}

	static func resampled(_ values: [Float], to count: Int) -> [Float] {
		guard values.count > 1 else { return [Float](repeating: values.first ?? 0, count: count) }
		guard count > 1 else { return [values[0]] }
		return (0..<count).map { index in
			let position = Float(index) * Float(values.count - 1) / Float(count - 1)
			let low = Int(position)
			let high = min(low + 1, values.count - 1)
			let fraction = position - Float(low)
			return values[low] + (values[high] - values[low]) * fraction
		}
	}

	static func bands(count: Int, size: Int, sampleRate: Double) -> [Range<Int>] {
		let binWidth = sampleRate / Double(size)
		let low = 50.0
		let high = 16000.0
		let maxBin = size / 2
		var result: [Range<Int>] = []
		var start = max(1, Int((low / binWidth).rounded(.down)))
		for index in 0..<count {
			let edge = low * pow(high / low, Double(index + 1) / Double(count))
			var end = Int((edge / binWidth).rounded())
			end = max(end, start + 1)
			end = min(end, maxBin)
			if start >= end {
				// Out of bins at the top: repeat the last one.
				start = max(1, end - 1)
			}
			result.append(start..<end)
			start = end
		}
		return result
	}

	/// The level of each band in `samples` (the newest `size`), before
	/// smoothing.
	func measure(_ samples: UnsafePointer<Float>) {
		fft.power(of: samples, window: window, into: &power)
		// A full-scale sine fills its bin with a power of (n/4)^2 through
		// the Hann window: that is 0 dB.
		let reference = Float(Self.size) / 4
		let scale = 1 / (reference * reference)
		for (index, bins) in bandBins.enumerated() {
			var sum: Float = 0
			for bin in bins {
				sum += power[bin]
			}
			let db = 10 * log10(max(sum * scale, 1e-12))
			raw[index] = min(1, max(0, (db - Self.floorDB) / (Self.ceilingDB - Self.floorDB)))
		}
	}

	/// Moves the shown levels toward the measured ones over `elapsed`
	/// seconds, or toward silence.
	func advance(by elapsed: Double, silent: Bool, now: Double) {
		let frames = Float(max(0, min(elapsed, 0.25)) * 60)
		let rise = 1 - pow(1 - 0.55, frames)
		let fall = 1 - pow(1 - 0.16, frames)
		let peakFall = Float(max(0, min(elapsed, 0.25))) * 0.9
		for index in levels.indices {
			let target = silent ? 0 : raw[index]
			let level = levels[index]
			levels[index] = level + (target - level) * (target > level ? rise : fall)
			if levels[index] >= peaks[index] {
				peaks[index] = levels[index]
				peakHold[index] = now + 0.35
			} else if now > peakHold[index] {
				peaks[index] = max(levels[index], peaks[index] - peakFall)
			}
		}
	}

	/// Whether everything has settled to nothing.
	var isQuiet: Bool {
		levels.allSatisfy { $0 < 0.002 } && peaks.allSatisfy { $0 < 0.002 }
	}
}

/// The power in each bin of a real FFT.
final class ImmersiveFFT {
	let size: Int
	private var input: [Float]
	#if canImport(Accelerate)
	private let log2n: vDSP_Length
	private let setup: FFTSetup?
	private var real: [Float]
	private var imaginary: [Float]
	#endif

	init(size: Int) {
		self.size = size
		input = [Float](repeating: 0, count: size)
		#if canImport(Accelerate)
		log2n = vDSP_Length(Int(log2(Double(size)).rounded()))
		setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
		real = [Float](repeating: 0, count: size / 2)
		imaginary = [Float](repeating: 0, count: size / 2)
		#endif
	}

	deinit {
		#if canImport(Accelerate)
		if let setup {
			vDSP_destroy_fftsetup(setup)
		}
		#endif
	}

	/// `output[k]` is |X[k]|² for k in 0..<size/2, of the windowed samples.
	func power(of samples: UnsafePointer<Float>, window: [Float], into output: inout [Float]) {
		let n = size
		for index in 0..<n {
			input[index] = samples[index] * window[index]
		}
		#if canImport(Accelerate)
		guard let setup else { return }
		let half = n / 2
		for index in 0..<half {
			real[index] = input[2 * index]
			imaginary[index] = input[2 * index + 1]
		}
		real.withUnsafeMutableBufferPointer { realBuffer in
			imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
				var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
				vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
			}
		}
		// vDSP's real FFT gives twice the transform, with the Nyquist term in
		// the first imaginary slot.
		output[0] = (real[0] / 2) * (real[0] / 2)
		for index in 1..<half {
			let re = real[index] / 2
			let im = imaginary[index] / 2
			output[index] = re * re + im * im
		}
		#else
		// The transform itself, slowly: for the checks run without
		// Accelerate.
		for k in 0..<(n / 2) {
			var re = 0.0
			var im = 0.0
			for t in 0..<n {
				let angle = -2 * Double.pi * Double(k) * Double(t) / Double(n)
				re += Double(input[t]) * cos(angle)
				im += Double(input[t]) * sin(angle)
			}
			output[k] = Float(re * re + im * im)
		}
		#endif
	}
}

/// The newest audio heard, as Cog's spectrum and waveform windows read it:
/// nothing at all without audio (Cog's FFT reader makes up a sine then).
@MainActor
final class ImmersiveAudioReader {
	private(set) var samples = [Float](repeating: 0, count: ImmersiveSpectrumAnalyzer.size)
	private var latencyOffset = 0.0
	private var lastPosted: UInt64 = 0
	private var lastRead: Double?

	/// After a pause: the time since the last read is not playback.
	func restart() {
		lastRead = nil
		latencyOffset = 0
	}

	/// Reads the newest samples; returns false if there were none.
	func read(now: Double) -> Bool {
		#if canImport(CogAudio)
		let controller = VisualizationController.shared()
		// The engine posts in blocks; between them the display moves on by
		// itself.
		let posted = controller.samplesPosted()
		if posted != lastPosted {
			lastPosted = posted
			latencyOffset = 0
		} else if let lastRead {
			latencyOffset -= now - lastRead
		}
		lastRead = now
		let count = samples.count
		let copied = samples.withUnsafeMutableBufferPointer { buffer in
			Int(controller.copyHeardPCM(buffer.baseAddress!, count: Int32(count), latencyOffset: latencyOffset))
		}
		if copied <= 0 {
			return false
		}
		if copied < count {
			// The copy is the oldest first; move it to the end, silence before.
			samples.withUnsafeMutableBufferPointer { buffer in
				let base = buffer.baseAddress!
				(base + (count - copied)).update(from: base, count: copied)
				base.update(repeating: 0, count: count - copied)
			}
		}
		return true
		#else
		return false
		#endif
	}
}

// MARK: - View

/// The strip itself. Click it for the next style; right-click for all of
/// them.
final class ImmersiveVisualizerView: NSView {
	var preset: ImmersiveVisualizerPreset = .bars {
		didSet {
			guard preset != oldValue else { return }
			analyzer.setBandCount(bandCount)
			needsDisplay = true
		}
	}
	/// Set by the player: playing, shown, and the window visible.
	var isRunning = false {
		didSet {
			guard isRunning != oldValue else { return }
			updateTimer()
		}
	}
	var onChoosePreset: ((ImmersiveVisualizerPreset) -> Void)?
	var onHide: (() -> Void)?

	private let analyzer = ImmersiveSpectrumAnalyzer()
	private let reader = ImmersiveAudioReader()
	private var palette = ImmersiveThemeManager.shared.palette
	private var timer: Timer?
	private var lastFrame: Double?
	/// The waveform's gain, which follows the loudness slowly.
	private var waveGain: Float = 1
	private var wavePoints: [Float] = []
	private let nameField = NSTextField(labelWithString: "")

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		layerContentsRedrawPolicy = .onSetNeedsDisplay
		toolTip = NSLocalizedString("Click for the next style; right-click for all of them", comment: "Immersive visualizer tooltip")
		nameField.font = ImmersiveFont.rounded(11, .bold)
		nameField.alignment = .center
		nameField.alphaValue = 0
		nameField.wantsLayer = true
		addSubview(nameField)
		analyzer.setBandCount(bandCount)
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not used")
	}

	override var isFlipped: Bool { true }

	/// Paused there is no timer: a new size draws anew rather than stretch.
	override func setFrameSize(_ newSize: NSSize) {
		super.setFrameSize(newSize)
		needsDisplay = true
	}

	/// The style's name above the strip takes no clicks.
	override func hitTest(_ point: NSPoint) -> NSView? {
		super.hitTest(point) == nil ? nil : self
	}

	override func isAccessibilityElement() -> Bool {
		true
	}

	override func layout() {
		super.layout()
		nameField.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: bounds.width, height: 16)
		analyzer.setBandCount(bandCount)
	}

	private var bandCount: Int {
		max(8, Int(bounds.width / preset.bandPitch))
	}

	func apply(_ palette: ImmersivePalette) {
		self.palette = palette
		nameField.textColor = palette.text
		needsDisplay = true
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		updateTimer()
	}

	override func viewDidHide() {
		super.viewDidHide()
		updateTimer()
	}

	override func viewDidUnhide() {
		super.viewDidUnhide()
		updateTimer()
	}

	/// A timer runs while there is something to draw: while playing, and
	/// after, until the bars have settled.
	private func updateTimer() {
		let wanted = window != nil && !isHiddenOrHasHiddenAncestor && (isRunning || !isSettled)
		if wanted, timer == nil {
			lastFrame = nil
			reader.restart()
			// The timer holds the view until it is stopped, which happens
			// when the view leaves the window.
			let timer = Timer(timeInterval: 1 / ImmersiveVisualizerSettings.frameRate, target: self,
			                  selector: #selector(drawNextFrame(_:)), userInfo: nil, repeats: true)
			RunLoop.main.add(timer, forMode: .common)
			self.timer = timer
		} else if !wanted, let timer {
			timer.invalidate()
			self.timer = nil
		}
	}

	@objc private func drawNextFrame(_ timer: Timer?) {
		let now = CACurrentMediaTime()
		let elapsed = lastFrame.map { now - $0 } ?? (1 / ImmersiveVisualizerSettings.frameRate)
		lastFrame = now
		let heard = isRunning && reader.read(now: now)
		if heard {
			reader.samples.withUnsafeBufferPointer { analyzer.measure($0.baseAddress!) }
		}
		// The waveform settles in every style, so the timer can stop.
		if heard, preset == .wave {
			updateWave(elapsed: elapsed)
		} else {
			settleWave(elapsed: elapsed)
		}
		analyzer.advance(by: elapsed, silent: !heard, now: now)
		needsDisplay = true
		if !isRunning, isSettled {
			updateTimer()
		}
	}

	/// Nothing left moving.
	private var isSettled: Bool {
		analyzer.isQuiet && wavePoints.allSatisfy { abs($0) < 0.002 }
	}

	// MARK: Waveform

	/// The newest stretch of the waveform, starting at a rising zero
	/// crossing so it holds still, scaled to fill the strip.
	private func updateWave(elapsed: Double) {
		let samples = reader.samples
		let span = 1024
		let points = max(16, Int(bounds.width / 2))
		var start = samples.count - span
		var index = samples.count - span
		while index > samples.count - span - 900, index > 0 {
			if samples[index - 1] < 0, samples[index] >= 0 {
				start = index
				break
			}
			index -= 1
		}
		var peak: Float = 0
		var values = [Float](repeating: 0, count: points)
		for point in 0..<points {
			let from = start + point * span / points
			let to = max(from + 1, start + (point + 1) * span / points)
			var sum: Float = 0
			for sample in from..<min(to, samples.count) {
				sum += samples[sample]
			}
			let value = sum / Float(to - from)
			values[point] = value.isFinite ? value : 0
			peak = max(peak, abs(value))
		}
		// Louder at once, quieter slowly.
		let wanted = 0.85 / max(peak, 0.04)
		let frames = Float(max(0, min(elapsed, 0.25)) * 60)
		let rate: Float = wanted < waveGain ? 0.35 : 0.03
		waveGain += (wanted - waveGain) * (1 - pow(1 - rate, frames))
		if !waveGain.isFinite {
			waveGain = 1
		}
		if wavePoints.count != points {
			wavePoints = values.map { max(-1, min(1, $0 * waveGain)) }
		} else {
			for point in 0..<points {
				let target = max(-1, min(1, values[point] * waveGain))
				wavePoints[point] += (target - wavePoints[point]) * 0.6
			}
		}
	}

	private func settleWave(elapsed: Double) {
		let frames = Float(max(0, min(elapsed, 0.25)) * 60)
		let fall = pow(1 - 0.18, frames)
		for point in wavePoints.indices {
			wavePoints[point] *= fall
		}
	}

	// MARK: Drawing

	override func draw(_ dirtyRect: NSRect) {
		guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 4, bounds.height > 4 else { return }
		let accent = palette.accent
		switch preset {
		case .bars: drawBars(in: context, accent: accent)
		case .mirror: drawMirror(in: context, accent: accent)
		case .dots: drawDots(in: context, accent: accent)
		case .curve: drawCurve(in: context, accent: accent)
		case .wave: drawWave(in: context, accent: accent)
		}
	}

	/// Where band `index` of `count` sits across the strip.
	private func slot(_ index: Int, of count: Int) -> (x: CGFloat, width: CGFloat) {
		let pitch = bounds.width / CGFloat(count)
		return (CGFloat(index) * pitch, pitch)
	}

	/// Rounded bars from the bottom, with a small cap that lingers above each.
	private func drawBars(in context: CGContext, accent: NSColor) {
		let levels = analyzer.levels
		let peaks = analyzer.peaks
		let height = bounds.height
		let barWidth = max(2, preset.bandPitch - 3)
		let bars = CGMutablePath()
		let caps = CGMutablePath()
		for index in levels.indices {
			let slot = slot(index, of: levels.count)
			let x = slot.x + (slot.width - barWidth) / 2
			let barHeight = max(barWidth, CGFloat(levels[index]) * (height - 4))
			bars.addRoundedRect(in: CGRect(x: x, y: height - barHeight, width: barWidth, height: barHeight),
			                    cornerWidth: barWidth / 2, cornerHeight: barWidth / 2)
			let capY = height - max(barWidth, CGFloat(peaks[index]) * (height - 4)) - 3
			if peaks[index] > levels[index] + 0.03 {
				caps.addRoundedRect(in: CGRect(x: x, y: capY, width: barWidth, height: 2), cornerWidth: 1, cornerHeight: 1)
			}
		}
		context.addPath(bars)
		context.setFillColor(accent.withAlphaComponent(0.88).cgColor)
		context.fillPath()
		context.addPath(caps)
		context.setFillColor(accent.withAlphaComponent(0.45).cgColor)
		context.fillPath()
	}

	/// Thin bars mirrored about the middle, fainter below.
	private func drawMirror(in context: CGContext, accent: NSColor) {
		let levels = analyzer.levels
		let middle = bounds.height / 2
		let barWidth: CGFloat = 2.5
		let upper = CGMutablePath()
		let lower = CGMutablePath()
		for index in levels.indices {
			let slot = slot(index, of: levels.count)
			let x = slot.x + (slot.width - barWidth) / 2
			let reach = max(barWidth / 2, CGFloat(levels[index]) * (middle - 1))
			upper.addRoundedRect(in: CGRect(x: x, y: middle - reach, width: barWidth, height: reach),
			                     cornerWidth: barWidth / 2, cornerHeight: min(barWidth / 2, reach / 2))
			lower.addRoundedRect(in: CGRect(x: x, y: middle + 1, width: barWidth, height: reach * 0.8),
			                     cornerWidth: barWidth / 2, cornerHeight: min(barWidth / 2, reach * 0.4))
		}
		context.addPath(upper)
		context.setFillColor(accent.withAlphaComponent(0.9).cgColor)
		context.fillPath()
		context.addPath(lower)
		context.setFillColor(accent.withAlphaComponent(0.35).cgColor)
		context.fillPath()
	}

	/// A grid of dots, lit from the bottom.
	private func drawDots(in context: CGContext, accent: NSColor) {
		let levels = analyzer.levels
		let pitch: CGFloat = 5.5
		let dot: CGFloat = 3
		let rows = max(2, Int((bounds.height + pitch - dot) / pitch))
		let lit = CGMutablePath()
		let unlit = CGMutablePath()
		for index in levels.indices {
			let slot = slot(index, of: levels.count)
			let x = slot.x + (slot.width - dot) / 2
			let count = Int((CGFloat(levels[index]) * CGFloat(rows)).rounded())
			for row in 0..<rows {
				let y = bounds.height - dot - CGFloat(row) * pitch
				let rect = CGRect(x: x, y: y, width: dot, height: dot)
				if row < count {
					lit.addEllipse(in: rect)
				} else {
					unlit.addEllipse(in: rect)
				}
			}
		}
		context.addPath(unlit)
		context.setFillColor(palette.text.withAlphaComponent(palette.isDark ? 0.07 : 0.06).cgColor)
		context.fillPath()
		context.addPath(lit)
		context.setFillColor(accent.withAlphaComponent(0.9).cgColor)
		context.fillPath()
	}

	/// The spectrum as a smooth line, with a soft fill below it.
	private func drawCurve(in context: CGContext, accent: NSColor) {
		let levels = analyzer.levels
		guard levels.count > 1 else { return }
		let height = bounds.height
		let points = levels.indices.map { index -> CGPoint in
			let slot = slot(index, of: levels.count)
			return CGPoint(x: slot.x + slot.width / 2, y: height - 1.5 - CGFloat(levels[index]) * (height - 4))
		}
		let line = Self.smoothPath(through: [CGPoint(x: 0, y: points[0].y)] + points + [CGPoint(x: bounds.width, y: points[points.count - 1].y)])
		let fill = line.mutableCopy()!
		fill.addLine(to: CGPoint(x: bounds.width, y: height))
		fill.addLine(to: CGPoint(x: 0, y: height))
		fill.closeSubpath()

		context.saveGState()
		context.addPath(fill)
		context.clip()
		let colors = [accent.withAlphaComponent(0.42).cgColor, accent.withAlphaComponent(0).cgColor] as CFArray
		if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
			context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: height), options: [])
		}
		context.restoreGState()

		context.addPath(line)
		context.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
		context.setLineWidth(1.6)
		context.setLineJoin(.round)
		context.setLineCap(.round)
		context.strokePath()
	}

	/// The waveform, as a line through the middle.
	private func drawWave(in context: CGContext, accent: NSColor) {
		let middle = bounds.height / 2
		let reach = middle - 2
		let path: CGPath
		if wavePoints.count > 1 {
			let step = bounds.width / CGFloat(wavePoints.count - 1)
			let points = wavePoints.indices.map { CGPoint(x: CGFloat($0) * step, y: middle - CGFloat(wavePoints[$0]) * reach) }
			path = Self.smoothPath(through: points)
		} else {
			let flat = CGMutablePath()
			flat.move(to: CGPoint(x: 0, y: middle))
			flat.addLine(to: CGPoint(x: bounds.width, y: middle))
			path = flat
		}
		context.addPath(path)
		context.setStrokeColor(accent.withAlphaComponent(0.25).cgColor)
		context.setLineWidth(4)
		context.setLineJoin(.round)
		context.setLineCap(.round)
		context.strokePath()
		context.addPath(path)
		context.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
		context.setLineWidth(1.5)
		context.strokePath()
	}

	/// A curve through `points` (Catmull-Rom, as Bézier segments).
	static func smoothPath(through points: [CGPoint]) -> CGMutablePath {
		let path = CGMutablePath()
		guard let first = points.first else { return path }
		path.move(to: first)
		guard points.count > 2 else {
			points.dropFirst().forEach { path.addLine(to: $0) }
			return path
		}
		for index in 0..<(points.count - 1) {
			let p0 = points[max(index - 1, 0)]
			let p1 = points[index]
			let p2 = points[index + 1]
			let p3 = points[min(index + 2, points.count - 1)]
			let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
			let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
			path.addCurve(to: p2, control1: c1, control2: c2)
		}
		return path
	}

	// MARK: Clicks

	/// Taken here, so the click's mouse-up comes here too.
	override func mouseDown(with event: NSEvent) {}

	override func mouseUp(with event: NSEvent) {
		guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
		let next = preset.next
		onChoosePreset?(next)
		showName(next.title)
	}

	override func rightMouseDown(with event: NSEvent) {
		let menu = NSMenu()
		for preset in ImmersiveVisualizerPreset.allCases {
			let item = NSMenuItem(title: preset.title, action: #selector(choose(_:)), keyEquivalent: "")
			item.target = self
			item.representedObject = preset.rawValue
			item.state = preset == self.preset ? .on : .off
			item.image = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)
			menu.addItem(item)
		}
		menu.addItem(.separator())
		let hide = NSMenuItem(title: NSLocalizedString("Hide Visualizer", comment: "Immersive visualizer menu"),
		                      action: #selector(hide(_:)), keyEquivalent: "")
		hide.target = self
		menu.addItem(hide)
		NSMenu.popUpContextMenu(menu, with: event, for: self)
	}

	@objc private func choose(_ sender: NSMenuItem) {
		guard let raw = sender.representedObject as? String, let preset = ImmersiveVisualizerPreset(rawValue: raw) else { return }
		onChoosePreset?(preset)
		showName(preset.title)
	}

	@objc private func hide(_ sender: Any?) {
		onHide?()
	}

	/// The style's name, briefly, over the strip.
	private func showName(_ name: String) {
		nameField.stringValue = name
		nameField.alphaValue = 0
		nameField.layer?.removeAllAnimations()
		let fade = CAKeyframeAnimation(keyPath: "opacity")
		fade.values = [0, 1, 1, 0]
		fade.keyTimes = [0, 0.12, 0.7, 1]
		fade.duration = 1.4
		nameField.layer?.add(fade, forKey: "name")
	}

	override func accessibilityRole() -> NSAccessibility.Role? {
		.image
	}

	override func accessibilityLabel() -> String? {
		String(format: NSLocalizedString("Visualizer: %@", comment: "Immersive visualizer accessibility label"), preset.title)
	}
}
