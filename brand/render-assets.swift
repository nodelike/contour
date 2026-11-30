#!/usr/bin/env swift
// Renders every ContourEQ brand asset into this directory from one description of the mark.
//
//   swift brand/render-assets.swift                 AppIcon.icns, icon-*.png, logo-mark.svg, dmg-background*.png
//   swift brand/render-assets.swift --preview DIR   also writes review sheets (icon sizes, installer window) to DIR

import AppKit

// MARK: - Palette

/// One Aura Noir colour, mirrored from `Sources/EQApp/Theme.swift`.
struct Tone {
    let hex: UInt32

    func cg(_ alpha: Double = 1) -> CGColor {
        CGColor(
            srgbRed: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    var css: String { String(format: "#%06x", hex) }

    /// The tone `fraction` of the way from this one to `other`.
    func mixed(with other: Tone, _ fraction: Double) -> Tone {
        let channels = [16, 8, 0].map { shift -> UInt32 in
            let from = Double(hex >> shift & 0xFF)
            let to = Double(other.hex >> shift & 0xFF)
            return UInt32((from + (to - from) * fraction).rounded()) << shift
        }
        return Tone(hex: channels.reduce(0, |))
    }
}

enum Palette {
    static let bg = Tone(hex: 0x0F0F13)
    static let bgDim = Tone(hex: 0x09090B)
    static let line = Tone(hex: 0x24242B)
    static let ink = Tone(hex: 0xE7E5EF)
    static let inkDim = Tone(hex: 0x8B8898)
    static let acc = Tone(hex: 0xA277FF)
    /// Specular violet for the contour's lit core, and the near-white at its centre.
    static let accBright = Tone(hex: 0xC8AEFF)
    static let accCore = Tone(hex: 0xEFE8FF)
    /// Top-lit end of the icon chassis; it falls to `bg` at the bottom.
    static let chassisLit = Tone(hex: 0x18181F)
    static let white = Tone(hex: 0xFFFFFF)
    static let black = Tone(hex: 0x000000)
}

/// A gradient stop shared by the Core Graphics and SVG renderers.
struct Stop {
    let at: Double
    let tone: Tone
    let alpha: Double

    init(_ at: Double, _ tone: Tone, _ alpha: Double = 1) {
        self.at = at
        self.tone = tone
        self.alpha = alpha
    }
}

// MARK: - Shapes

/// A path described once and emitted both to Core Graphics and as SVG path data.
struct Shape {
    private enum Step {
        case move(CGPoint)
        case line(CGPoint)
        case curve(to: CGPoint, CGPoint, CGPoint)
        case close
    }

    private var steps: [Step] = []

    mutating func move(_ x: Double, _ y: Double) { steps.append(.move(CGPoint(x: x, y: y))) }
    mutating func line(_ x: Double, _ y: Double) { steps.append(.line(CGPoint(x: x, y: y))) }
    mutating func curve(to end: CGPoint, _ control1: CGPoint, _ control2: CGPoint) {
        steps.append(.curve(to: end, control1, control2))
    }
    mutating func close() { steps.append(.close) }

    var cgPath: CGPath {
        let path = CGMutablePath()
        for step in steps {
            switch step {
            case .move(let point): path.move(to: point)
            case .line(let point): path.addLine(to: point)
            case .curve(let end, let control1, let control2): path.addCurve(to: end, control1: control1, control2: control2)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    var svgData: String {
        func xy(_ point: CGPoint) -> String { "\(svgNumber(point.x)) \(svgNumber(point.y))" }
        return steps.map { step in
            switch step {
            case .move(let point): "M\(xy(point))"
            case .line(let point): "L\(xy(point))"
            case .curve(let end, let control1, let control2): "C\(xy(control1)) \(xy(control2)) \(xy(end))"
            case .close: "Z"
            }
        }.joined()
    }

    /// Apple's continuous-corner rounded rectangle, the outline of every macOS app icon.
    static func squircle(_ rect: CGRect, radius: Double) -> Shape {
        // Each corner is three cubics; `a` runs back along the edge arriving at the corner, `b` along the edge leaving it.
        let corners: [(corner: CGPoint, arriving: CGVector, leaving: CGVector)] = [
            (CGPoint(x: rect.maxX, y: rect.minY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1)),
            (CGPoint(x: rect.minX, y: rect.minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0)),
        ]
        var shape = Shape()
        shape.move(rect.minX + 1.528665 * radius, rect.minY)
        for (corner, arriving, leaving) in corners {
            func point(_ a: Double, _ b: Double) -> CGPoint {
                CGPoint(
                    x: corner.x + (arriving.dx * a + leaving.dx * b) * radius,
                    y: corner.y + (arriving.dy * a + leaving.dy * b) * radius
                )
            }
            let start = point(1.528665, 0)
            shape.line(start.x, start.y)
            shape.curve(to: point(0.631494, 0.074911), point(1.088493, 0), point(0.868407, 0))
            shape.curve(to: point(0.074911, 0.631494), point(0.372824, 0.169060), point(0.169060, 0.372824))
            shape.curve(to: point(0, 1.528665), point(0, 0.868407), point(0, 1.088493))
        }
        shape.close()
        return shape
    }

    /// The graph of `y` from `x0` to `x1` as a cubic Hermite spline that keeps the function's own slope at every knot.
    static func graph(from x0: Double, to x1: Double, segments: Int, _ y: (Double) -> Double) -> Shape {
        let step = (x1 - x0) / Double(segments)
        func slope(_ x: Double) -> Double { y(x + 0.5) - y(x - 0.5) }
        var shape = Shape()
        shape.move(x0, y(x0))
        for index in 0..<segments {
            let a = x0 + step * Double(index)
            let b = a + step
            shape.curve(
                to: CGPoint(x: b, y: y(b)),
                CGPoint(x: a + step / 3, y: y(a) + slope(a) * step / 3),
                CGPoint(x: b - step / 3, y: y(b) - slope(b) * step / 3)
            )
        }
        return shape
    }

    /// This open shape closed along the horizontal line `floor`: the area under a graph.
    func closed(downTo floor: Double, from x0: Double, to x1: Double) -> Shape {
        var shape = self
        shape.line(x1, floor)
        shape.line(x0, floor)
        shape.close()
        return shape
    }
}

/// A number for SVG: rounded to `places` decimals (a tenth of a unit suits coordinates), without a trailing `.0`.
func svgNumber(_ value: Double, places: Int = 1) -> String {
    let scale = pow(10, Double(places))
    let rounded = (value * scale).rounded() / scale
    return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
}

// MARK: - The mark

/// One peaking EQ section. Its centre is measured in octaves above the first band, the spacing of ContourEQ's ten bands.
struct Bell {
    let octave: Double
    let gainDB: Double
    let q: Double

    /// Magnitude response of the analog peaking prototype, in dB.
    func gainDB(atOctave octave: Double) -> Double {
        let a = pow(10, gainDB / 40)
        let w = pow(2, octave - self.octave)
        let reactive = (1 - w * w) * (1 - w * w)
        return 10 * log10((reactive + pow(a * w / q, 2)) / (reactive + pow(w / (a * q), 2)))
    }
}

/// The icon on Apple's 1024 grid: an 824 tile inside a 100 margin.
enum Mark {
    static let canvas = 1024.0
    static let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let outline = Shape.squircle(tile, radius: 185.4)
    /// The Dock shadow, measured from the icons macOS ships: black at 20%, dropped 10, Gaussian deviation 14.
    static let shadowAlpha = 0.2
    static let shadowBlur = 28.0
    static let shadowDrop = 10.0

    static let chassis = [Stop(0, Palette.chassisLit), Stop(1, Palette.bg)]
    static let sheen = [Stop(0, Palette.white, 0.07), Stop(1, Palette.white, 0)]
    static let sheenCenter = CGPoint(x: 512, y: 40)
    static let sheenRadius = 620.0
    static let rim = [Stop(0, Palette.white, 0.36), Stop(0.3, Palette.white, 0.10), Stop(1, Palette.white, 0.08)]
    static let rimWidth = 1.5

    /// Ten fader tracks, one per band, an octave apart.
    static let bandCount = 10
    static let firstTrackX = 218.0
    static let trackPitch = (806.0 - firstTrackX) / Double(bandCount - 1)
    static let trackTop = 272.0
    static let trackBottom = 752.0
    static let trackWidth = 6.0
    /// A hairline lip around each groove, so it reads as cut into the chassis.
    static let trackLip = 1.0
    static let trackLipAlpha = 0.55

    /// The hero contour: a broad bass lift on band 2 answered by a gentler presence cut on band 7.
    static let bells = [Bell(octave: 2, gainDB: 9, q: 0.25), Bell(octave: 7, gainDB: -5.2, q: 0.27)]
    static let zeroDBY = 546.0
    static let unitsPerDB = 25.0
    static let strokeWidth = 36.0
    /// Cross-section of the contour: violet at its edge, rising smoothly to a near-white core.
    static let filament: [(width: Double, tone: Tone)] = (0...6).map { step in
        let depth = Double(step) / 6
        let tone = depth < 0.5
            ? Palette.acc.mixed(with: Palette.accBright, depth * 2)
            : Palette.accBright.mixed(with: Palette.accCore, depth * 2 - 1)
        return (1 - 0.86 * pow(depth, 0.75), tone)
    }
    static let haloBlur = 90.0
    static let haloAlpha = 0.55
    static let glowBlur = 26.0
    static let glowAlpha = 0.9
    /// The contour dissolves into the chassis toward both edges of the tile.
    static let edgeFade = [Stop(0, Palette.white, 0), Stop(0.1, Palette.white, 1), Stop(0.9, Palette.white, 1), Stop(1, Palette.white, 0)]
    /// The lit core gathers toward the middle, so the ends cool to plain violet instead of greying out.
    static let coreFade = [Stop(0.04, Palette.white, 0), Stop(0.27, Palette.white, 1), Stop(0.73, Palette.white, 1), Stop(0.96, Palette.white, 0)]
    static let washFill = [Stop(0, Palette.acc, 0.40), Stop(0.5, Palette.acc, 0.11), Stop(1, Palette.acc, 0)]
    static let washTop = 300.0
    static let washBottom = 900.0

    static func trackX(_ band: Double) -> Double { firstTrackX + band * trackPitch }

    static func contourY(_ x: Double) -> Double {
        let octave = (x - firstTrackX) / trackPitch
        return zeroDBY - unitsPerDB * bells.reduce(0) { $0 + $1.gainDB(atOctave: octave) }
    }

    static let contour = Shape.graph(from: tile.minX, to: tile.maxX, segments: 24, contourY)
    static let wash = contour.closed(downTo: tile.maxY, from: tile.minX, to: tile.maxX)
    static let tracks: Shape = {
        var shape = Shape()
        for band in 0..<bandCount {
            shape.move(trackX(Double(band)), trackTop)
            shape.line(trackX(Double(band)), trackBottom)
        }
        return shape
    }()

    /// Control nodes ride the tracks of the two bands that shape the contour.
    static let nodes = bells.map { CGPoint(x: trackX($0.octave), y: contourY(trackX($0.octave))) }
    static let nodeRadius = 21.0
    /// Each node is a top-lit pearl: the highlight sits this fraction of the radius up and left of centre.
    static let nodeFill = [Stop(0, Palette.white), Stop(0.55, Palette.accCore), Stop(1, Palette.accBright)]
    static let nodeHighlight = 0.3
    /// Soft contact shadow that lifts each node off the contour.
    static let nodeShadowAlpha = 0.6
    static let nodeShadowBlur = 14.0
    static let nodeShadowDrop = 4.0
}

/// How one rendition adapts the mark: small sizes get a heavier contour and lose the detail that would turn to mud.
struct Optics {
    let strokeBoost: Double
    let showsDetail: Bool

    init(pixels: Int) {
        switch pixels {
        case ..<24: (strokeBoost, showsDetail) = (2.5, false)
        case ..<48: (strokeBoost, showsDetail) = (2, false)
        case ..<96: (strokeBoost, showsDetail) = (1.5, false)
        case ..<192: (strokeBoost, showsDetail) = (1.15, true)
        default: (strokeBoost, showsDetail) = (1, true)
        }
    }
}

// MARK: - Core Graphics rendering

enum Raster {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Draws with a top-left origin in design units and returns an 8-bit sRGB image.
    /// The drawing happens at 16 bits per channel and is dithered down, so the dark gradients never band.
    static func render(width: Int, height: Int, pixelsPerUnit: Double, opaque: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
        guard let deep = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ), let deepPixels = deep.data else { fail("cannot create a \(width)x\(height) drawing context") }
        deep.translateBy(x: 0, y: Double(height))
        deep.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
        draw(deep)

        let source = deepPixels.bindMemory(to: UInt16.self, capacity: width * height * 4)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBufferPointer { target in
            for y in 0..<height {
                for x in 0..<width {
                    let threshold = ditherThreshold(x, y)
                    let pixel = (y * width + x) * 4
                    for channel in 0..<4 {
                        target[pixel + channel] = UInt8(min(255, Int(Double(source[pixel + channel]) / 257 + threshold)))
                    }
                }
            }
        }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent
        ) else { fail("cannot build a \(width)x\(height) image") }
        return image
    }

    /// 8x8 ordered-dither threshold in 0..<1. One threshold serves all four channels, and flat colours pass through exactly.
    private static func ditherThreshold(_ x: Int, _ y: Int) -> Double {
        var rank = 0
        for bit in 0..<3 {
            rank = rank << 2 | ((x ^ y) >> bit & 1) << 1 | (y >> bit & 1)
        }
        return (Double(rank) + 0.5) / 64
    }

    static func writePNG(_ image: CGImage, to url: URL, pixelsPerPoint: Int = 1) {
        let dpi = 72 * pixelsPerPoint
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            fail("cannot write \(url.path)")
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.path)") }
    }
}

extension CGContext {
    /// Core Graphics measures shadows in device pixels with y up, whatever the CTM, so design units are converted here.
    /// `blur` is twice the Gaussian deviation.
    func setGlow(_ color: CGColor, blur: Double, dropBy drop: Double = 0) {
        setShadow(offset: CGSize(width: 0, height: -drop * ctm.a), blur: blur * ctm.a, color: color)
    }

    func fill(_ path: CGPath, with color: CGColor) {
        addPath(path)
        setFillColor(color)
        fillPath()
    }

    func stroke(_ path: CGPath, with color: CGColor, width: Double) {
        addPath(path)
        setStrokeColor(color)
        setLineWidth(width)
        setLineCap(.round)
        setLineJoin(.round)
        strokePath()
    }

    func drawLinear(_ stops: [Stop], from start: CGPoint, to end: CGPoint) {
        drawLinearGradient(gradient(stops), start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// A radial gradient that starts at `focus` (the centre unless given) and ends on the circle around `center`.
    func drawRadial(_ stops: [Stop], focus: CGPoint? = nil, center: CGPoint, radius: Double) {
        drawRadialGradient(gradient(stops), startCenter: focus ?? center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    private func gradient(_ stops: [Stop]) -> CGGradient {
        CGGradient(colorsSpace: Raster.sRGB, colors: stops.map { $0.tone.cg($0.alpha) } as CFArray, locations: stops.map { CGFloat($0.at) })!
    }

    /// Draws `content`, then multiplies it by a horizontal alpha ramp across `span`.
    func drawFaded(_ fade: [Stop], across span: ClosedRange<CGFloat>, _ content: () -> Void) {
        beginTransparencyLayer(auxiliaryInfo: nil)
        content()
        setBlendMode(.destinationIn)
        drawLinear(fade, from: CGPoint(x: span.lowerBound, y: 0), to: CGPoint(x: span.upperBound, y: 0))
        endTransparencyLayer()
    }

    /// Draws an image upright in this top-left-origin space.
    func drawUpright(_ image: CGImage, in rect: CGRect) {
        saveGState()
        translateBy(x: rect.minX, y: rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(origin: .zero, size: rect.size))
        restoreGState()
    }
}

/// Draws the app icon on the 1024 grid.
func drawIcon(_ ctx: CGContext, optics: Optics) {
    let outline = Mark.outline.cgPath
    let tile = Mark.tile

    ctx.saveGState()
    ctx.setGlow(Palette.black.cg(Mark.shadowAlpha), blur: Mark.shadowBlur, dropBy: Mark.shadowDrop)
    ctx.fill(outline, with: Palette.bg.cg())
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(outline)
    ctx.clip()
    ctx.drawLinear(Mark.chassis, from: CGPoint(x: 0, y: tile.minY), to: CGPoint(x: 0, y: tile.maxY))
    ctx.drawRadial(Mark.sheen, center: Mark.sheenCenter, radius: Mark.sheenRadius)

    if optics.showsDetail {
        ctx.stroke(Mark.tracks.cgPath, with: Palette.line.cg(Mark.trackLipAlpha), width: Mark.trackWidth + 2 * Mark.trackLip)
        ctx.stroke(Mark.tracks.cgPath, with: Palette.bgDim.cg(), width: Mark.trackWidth)
    }

    let contour = Mark.contour.cgPath
    let strokeWidth = Mark.strokeWidth * optics.strokeBoost
    let span = tile.minX...tile.maxX
    ctx.drawFaded(Mark.edgeFade, across: span) {
        ctx.saveGState()
        ctx.addPath(Mark.wash.cgPath)
        ctx.clip()
        ctx.drawLinear(Mark.washFill, from: CGPoint(x: 0, y: Mark.washTop), to: CGPoint(x: 0, y: Mark.washBottom))
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setGlow(Palette.acc.cg(Mark.haloAlpha), blur: Mark.haloBlur)
        ctx.stroke(contour, with: Palette.acc.cg(), width: strokeWidth)
        ctx.setGlow(Palette.acc.cg(Mark.glowAlpha), blur: Mark.glowBlur)
        ctx.stroke(contour, with: Palette.acc.cg(), width: strokeWidth)
        ctx.restoreGState()
    }
    ctx.drawFaded(Mark.coreFade, across: span) {
        for layer in Mark.filament.dropFirst() {
            ctx.stroke(contour, with: layer.tone.cg(), width: strokeWidth * layer.width)
        }
    }

    if optics.showsDetail {
        for node in Mark.nodes {
            let pearl = CGPath(ellipseIn: CGRect(x: node.x - Mark.nodeRadius, y: node.y - Mark.nodeRadius, width: Mark.nodeRadius * 2, height: Mark.nodeRadius * 2), transform: nil)
            let highlight = CGPoint(x: node.x - Mark.nodeHighlight * Mark.nodeRadius, y: node.y - Mark.nodeHighlight * Mark.nodeRadius)
            ctx.saveGState()
            ctx.setGlow(Palette.black.cg(Mark.nodeShadowAlpha), blur: Mark.nodeShadowBlur, dropBy: Mark.nodeShadowDrop)
            ctx.fill(pearl, with: Palette.accBright.cg())
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(pearl)
            ctx.clip()
            ctx.drawRadial(Mark.nodeFill, focus: highlight, center: node, radius: Mark.nodeRadius)
            ctx.restoreGState()
        }
    }

    // The rim is an inner stroke: the clip keeps only the half of the line that falls inside the tile.
    // Below about 400 pixels it is held at 0.6 of a pixel so the top edge still catches the light.
    let rimWidth = max(Mark.rimWidth, 0.6 / ctx.ctm.a)
    ctx.addPath(outline)
    ctx.setLineWidth(rimWidth * 2)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinear(Mark.rim, from: CGPoint(x: 0, y: tile.minY), to: CGPoint(x: 0, y: tile.maxY))
    ctx.restoreGState()
}

/// Renders the icon at one pixel size, with the tile snapped to whole pixels so its edges stay crisp.
func iconImage(pixels: Int) -> CGImage {
    let margin = (Double(pixels) * Mark.tile.minX / Mark.canvas).rounded()
    let pixelsPerUnit = (Double(pixels) - 2 * margin) / Mark.tile.width
    return Raster.render(width: pixels, height: pixels, pixelsPerUnit: pixelsPerUnit) { ctx in
        ctx.translateBy(x: margin / pixelsPerUnit - Mark.tile.minX, y: margin / pixelsPerUnit - Mark.tile.minY)
        drawIcon(ctx, optics: Optics(pixels: pixels))
    }
}

// MARK: - Logo SVG

/// The icon tile as an SVG: the full-detail rendition, cropped to the tile and without the Dock shadow.
func logoSVG() -> String {
    let tile = Mark.tile
    let box = "x=\"\(svgNumber(tile.minX))\" y=\"\(svgNumber(tile.minY))\" width=\"\(svgNumber(tile.width))\" height=\"\(svgNumber(tile.height))\""
    let downTile = "gradientUnits=\"userSpaceOnUse\" x1=\"0\" x2=\"0\" y1=\"\(svgNumber(tile.minY))\" y2=\"\(svgNumber(tile.maxY))\""
    let acrossTile = "gradientUnits=\"userSpaceOnUse\" x1=\"\(svgNumber(tile.minX))\" x2=\"\(svgNumber(tile.maxX))\" y1=\"0\" y2=\"0\""
    func stops(_ stops: [Stop]) -> String {
        stops.map { "<stop offset=\"\(svgNumber($0.at * 100))%\" stop-color=\"\($0.tone.css)\"\($0.alpha < 1 ? " stop-opacity=\"\(svgNumber($0.alpha, places: 2))\"" : "")/>" }.joined()
    }
    /// A mask that applies one of the mark's horizontal fades.
    func mask(_ id: String, _ fade: [Stop]) -> String {
        "<linearGradient id=\"\(id)-ramp\" \(acrossTile)>\(stops(fade))</linearGradient>\n"
            + "    <mask id=\"\(id)\" maskUnits=\"userSpaceOnUse\" \(box)><rect \(box) fill=\"url(#\(id)-ramp)\"/></mask>"
    }
    /// A Gaussian blur; Core Graphics' shadow blur is twice the deviation SVG asks for.
    func blur(_ id: String, _ shadowBlur: Double) -> String {
        "<filter id=\"\(id)\" filterUnits=\"userSpaceOnUse\" \(box)><feGaussianBlur stdDeviation=\"\(svgNumber(shadowBlur / 2))\"/></filter>"
    }
    let core = Mark.filament.dropFirst().map {
        "<use href=\"#contour\" stroke=\"\($0.tone.css)\" stroke-width=\"\(svgNumber(Mark.strokeWidth * $0.width))\"/>"
    }.joined(separator: "\n        ")
    let pearls = Mark.nodes.map {
        "<circle cx=\"\(svgNumber($0.x))\" cy=\"\(svgNumber($0.y))\" r=\"\(svgNumber(Mark.nodeRadius))\"/>"
    }.joined()
    // Two WebKit behaviours shape the faded groups. It masks each child of a group on its own unless the
    // children sit in one isolated group, and overlapping layers faded one by one come out brighter than
    // their composite faded once. It also clips a blur to the bounds of the masked group around it, so the
    // glowing group opens with an unpainted rectangle spanning the tile.
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(svgNumber(tile.minX)) \(svgNumber(tile.minY)) \(svgNumber(tile.width)) \(svgNumber(tile.height))" width="512" height="512" role="img" aria-label="ContourEQ">
      <!-- Generated by brand/render-assets.swift on the 1024 macOS icon grid; edit the script, not this file. -->
      <defs>
        <path id="outline" d="\(Mark.outline.svgData)"/>
        <path id="tracks" d="\(Mark.tracks.svgData)"/>
        <path id="contour" d="\(Mark.contour.svgData)"/>
        <clipPath id="tile"><use href="#outline"/></clipPath>
        <linearGradient id="chassis" \(downTile)>\(stops(Mark.chassis))</linearGradient>
        <radialGradient id="sheen" gradientUnits="userSpaceOnUse" cx="\(svgNumber(Mark.sheenCenter.x))" cy="\(svgNumber(Mark.sheenCenter.y))" r="\(svgNumber(Mark.sheenRadius))">\(stops(Mark.sheen))</radialGradient>
        <linearGradient id="rim" \(downTile)>\(stops(Mark.rim))</linearGradient>
        <linearGradient id="wash" gradientUnits="userSpaceOnUse" x1="0" x2="0" y1="\(svgNumber(Mark.washTop))" y2="\(svgNumber(Mark.washBottom))">\(stops(Mark.washFill))</linearGradient>
        <radialGradient id="pearl" fx="\(svgNumber(0.5 - Mark.nodeHighlight / 2, places: 2))" fy="\(svgNumber(0.5 - Mark.nodeHighlight / 2, places: 2))">\(stops(Mark.nodeFill))</radialGradient>
        \(mask("edge-fade", Mark.edgeFade))
        \(mask("core-fade", Mark.coreFade))
        \(blur("halo", Mark.haloBlur))
        \(blur("glow", Mark.glowBlur))
        \(blur("contact", Mark.nodeShadowBlur))
      </defs>
      <g clip-path="url(#tile)">
        <use href="#outline" fill="url(#chassis)"/>
        <use href="#outline" fill="url(#sheen)"/>
        <g fill="none" stroke-linecap="round">
          <use href="#tracks" stroke="\(Palette.line.css)" stroke-opacity="\(svgNumber(Mark.trackLipAlpha, places: 2))" stroke-width="\(svgNumber(Mark.trackWidth + 2 * Mark.trackLip))"/>
          <use href="#tracks" stroke="\(Palette.bgDim.css)" stroke-width="\(svgNumber(Mark.trackWidth))"/>
        </g>
        <g mask="url(#edge-fade)">
          <g fill="none" stroke="\(Palette.acc.css)" stroke-width="\(svgNumber(Mark.strokeWidth))" stroke-linecap="round" style="isolation:isolate">
            <rect \(box) stroke="none"/>
            <path d="\(Mark.wash.svgData)" fill="url(#wash)" stroke="none"/>
            <use href="#contour" opacity="\(svgNumber(Mark.haloAlpha, places: 2))" filter="url(#halo)"/>
            <use href="#contour" opacity="\(svgNumber(Mark.glowAlpha, places: 2))" filter="url(#glow)"/>
            <use href="#contour"/>
          </g>
        </g>
        <g mask="url(#core-fade)">
          <g fill="none" stroke-linecap="round" style="isolation:isolate">
            \(core)
          </g>
        </g>
        <g transform="translate(0 \(svgNumber(Mark.nodeShadowDrop)))" opacity="\(svgNumber(Mark.nodeShadowAlpha, places: 2))" filter="url(#contact)">\(pearls)</g>
        <g fill="url(#pearl)">\(pearls)</g>
        <use href="#outline" fill="none" stroke="url(#rim)" stroke-width="\(svgNumber(Mark.rimWidth * 2))"/>
      </g>
    </svg>

    """
}

// MARK: - Installer background

/// The DMG window in Finder's top-left-origin points. `scripts/package-dmg.sh` places the icons on these centres.
enum Installer {
    static let window = CGSize(width: 660, height: 400)
    static let appIcon = CGPoint(x: 180, y: 210)
    static let applicationsIcon = CGPoint(x: 480, y: 210)
    static let iconSize = 128.0
    static let subtitle = "Drag to Applications to install"
}

func text(_ string: String, size: Double, weight: NSFont.Weight, tone: Tone, tracking: Double = 0) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .kern: tracking,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): tone.cg(),
    ])
}

/// Draws one line of text with its ink centred on `centerX`, sitting on `baseline`.
func drawText(_ text: NSAttributedString, centerX: Double, baseline: Double, in ctx: CGContext) {
    let line = CTLineCreateWithAttributedString(text)
    ctx.saveGState()
    ctx.setShouldSmoothFonts(false)
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = .zero
    let ink = CTLineGetImageBounds(line, ctx)
    ctx.textPosition = CGPoint(x: centerX - ink.midX, y: baseline)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawInstallerBackground(_ ctx: CGContext) {
    let window = CGRect(origin: .zero, size: Installer.window)
    let middle = CGPoint(x: (Installer.appIcon.x + Installer.applicationsIcon.x) / 2, y: Installer.appIcon.y)

    // Obsidian ground under a violet glow from above, sinking to the dimmer tone at the foot.
    ctx.setFillColor(Palette.bg.cg())
    ctx.fill(window)
    ctx.drawRadial(
        [Stop(0, Palette.acc, 0.22), Stop(0.35, Palette.acc, 0.10), Stop(0.7, Palette.acc, 0.025), Stop(1, Palette.acc, 0)],
        center: CGPoint(x: middle.x, y: -70), radius: 470
    )
    ctx.drawLinear([Stop(0, Palette.bgDim, 0), Stop(1, Palette.bgDim, 0.85)], from: CGPoint(x: 0, y: 250), to: CGPoint(x: 0, y: window.maxY))

    // A hairline echo of the icon's contour along the foot of the window, clear of the icon labels above it.
    let foot = Shape.graph(from: 0, to: window.maxX, segments: 24) { x in
        let octave = -1.6 + 12.2 * x / window.maxX
        return 352 - 2.6 * Mark.bells.reduce(0) { $0 + $1.gainDB(atOctave: octave) }
    }
    ctx.drawFaded(Mark.edgeFade, across: 0...window.maxX) {
        ctx.saveGState()
        ctx.addPath(foot.closed(downTo: window.maxY, from: 0, to: window.maxX).cgPath)
        ctx.clip()
        ctx.drawLinear([Stop(0, Palette.acc, 0.10), Stop(1, Palette.acc, 0)], from: CGPoint(x: 0, y: 325), to: CGPoint(x: 0, y: window.maxY))
        ctx.restoreGState()
        ctx.stroke(foot.cgPath, with: Palette.acc.cg(0.42), width: 1.25)
    }

    let wordmark = NSMutableAttributedString()
    wordmark.append(text("Contour", size: 27, weight: .semibold, tone: Palette.ink, tracking: -0.2))
    wordmark.append(text("EQ", size: 27, weight: .semibold, tone: Palette.acc, tracking: -0.2))
    drawText(wordmark, centerX: middle.x, baseline: 59, in: ctx)
    drawText(text(Installer.subtitle, size: 12.5, weight: .regular, tone: Palette.inkDim, tracking: 0.25), centerX: middle.x, baseline: 83, in: ctx)

    // Corner brackets frame each icon together with its Finder label, and touch neither.
    let halfWidth = Installer.iconSize / 2 + 24
    let top = -Installer.iconSize / 2 - 22
    let bottom = Installer.iconSize / 2 + 40
    let arm = 15.0
    let brackets = CGMutablePath()
    for center in [Installer.appIcon, Installer.applicationsIcon] {
        for (sideX, edgeY, inwardY) in [(-1.0, top, 1.0), (1.0, top, 1.0), (1.0, bottom, -1.0), (-1.0, bottom, -1.0)] {
            let corner = CGPoint(x: center.x + sideX * halfWidth, y: center.y + edgeY)
            let armEnd = CGPoint(x: corner.x - sideX * arm, y: corner.y)
            brackets.move(to: CGPoint(x: corner.x, y: corner.y + inwardY * arm))
            brackets.addArc(tangent1End: corner, tangent2End: armEnd, radius: 7)
            brackets.addLine(to: armEnd)
        }
    }
    ctx.stroke(brackets, with: Palette.ink.cg(0.16), width: 1)

    // The arrow between them: a shaft that gathers out of the dark and a crisp chevron head.
    let tail = middle.x - 34
    let tip = middle.x + 34
    let headSize = 10.0
    let shaft = CGMutablePath()
    shaft.move(to: CGPoint(x: tail, y: middle.y))
    shaft.addLine(to: CGPoint(x: tip - 1, y: middle.y))
    let head = CGMutablePath()
    head.move(to: CGPoint(x: tip - headSize, y: middle.y - headSize))
    head.addLine(to: CGPoint(x: tip, y: middle.y))
    head.addLine(to: CGPoint(x: tip - headSize, y: middle.y + headSize))
    ctx.saveGState()
    ctx.setGlow(Palette.acc.cg(0.7), blur: 12)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.drawFaded([Stop(0, Palette.white, 0), Stop(1, Palette.white, 1)], across: tail...(tip - headSize)) {
        ctx.stroke(shaft, with: Palette.acc.cg(), width: 2.25)
    }
    ctx.stroke(head, with: Palette.acc.cg(), width: 2.25)
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func installerImage(pixelsPerPoint: Int) -> CGImage {
    Raster.render(
        width: Int(Installer.window.width) * pixelsPerPoint, height: Int(Installer.window.height) * pixelsPerPoint,
        pixelsPerUnit: Double(pixelsPerPoint), opaque: true, drawInstallerBackground
    )
}

// MARK: - Review sheets

/// The renditions on a near-black and a light backdrop: 1:1, then the small ones magnified to judge them pixel by pixel.
func iconSheet() -> CGImage {
    let backdrops = [Tone(hex: 0x121214), Tone(hex: 0xF4F4F6)]
    let band = CGSize(width: 1000, height: 560)
    let placements: [(pixels: Int, zoom: Double, x: Double, y: Double)] = [
        (512, 1, 24, 24),
        (128, 1, 560, 24), (64, 1, 712, 88), (32, 1, 800, 120), (16, 1, 856, 136),
        (64, 2, 560, 216), (32, 4, 704, 216), (16, 8, 848, 216),
    ]
    return Raster.render(width: Int(band.width), height: Int(band.height) * backdrops.count, pixelsPerUnit: 1, opaque: true) { ctx in
        ctx.interpolationQuality = .none
        for (index, backdrop) in backdrops.enumerated() {
            let top = Double(index) * band.height
            ctx.setFillColor(backdrop.cg())
            ctx.fill(CGRect(x: 0, y: top, width: band.width, height: band.height))
            for placement in placements {
                let side = Double(placement.pixels) * placement.zoom
                ctx.drawUpright(iconImage(pixels: placement.pixels), in: CGRect(x: placement.x, y: top + placement.y, width: side, height: side))
            }
        }
    }
}

/// The 2x installer background with both icons and their Finder labels where the DMG will put them.
func installerSheet() -> CGImage {
    var retina = CGRect(x: 0, y: 0, width: Installer.iconSize * 2, height: Installer.iconSize * 2)
    let applications = NSWorkspace.shared.icon(forFile: "/Applications").cgImage(forProposedRect: &retina, context: nil, hints: nil)
    let items = [(iconImage(pixels: Int(retina.width)), Installer.appIcon, "ContourEQ"), (applications, Installer.applicationsIcon, "Applications")]
    let half = Installer.iconSize / 2
    return Raster.render(width: Int(Installer.window.width) * 2, height: Int(Installer.window.height) * 2, pixelsPerUnit: 2, opaque: true) { ctx in
        ctx.drawUpright(installerImage(pixelsPerPoint: 2), in: CGRect(origin: .zero, size: Installer.window))
        for (icon, center, label) in items {
            if let icon {
                ctx.drawUpright(icon, in: CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2))
            }
            drawText(text(label, size: 13, weight: .regular, tone: Palette.white), centerX: center.x, baseline: center.y + half + 18, in: ctx)
        }
    }
}

// MARK: - Main

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render-assets: \(message)\n".utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let preview: URL?
switch arguments.count {
case 0: preview = nil
case 2 where arguments[0] == "--preview": preview = URL(fileURLWithPath: arguments[1])
default: fail("usage: swift brand/render-assets.swift [--preview DIR]")
}

let brand = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("ContourEQ-\(ProcessInfo.processInfo.processIdentifier).iconset")
do {
    Raster.writePNG(iconImage(pixels: 1024), to: brand.appendingPathComponent("icon-1024.png"))
    Raster.writePNG(iconImage(pixels: 512), to: brand.appendingPathComponent("icon-512.png"))

    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        Raster.writePNG(iconImage(pixels: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        Raster.writePNG(iconImage(pixels: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"), pixelsPerPoint: 2)
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["--convert", "icns", "--output", brand.appendingPathComponent("AppIcon.icns").path, iconset.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    try FileManager.default.removeItem(at: iconset)
    guard iconutil.terminationStatus == 0 else { fail("iconutil exited with status \(iconutil.terminationStatus)") }

    try logoSVG().write(to: brand.appendingPathComponent("logo-mark.svg"), atomically: true, encoding: .utf8)
    Raster.writePNG(installerImage(pixelsPerPoint: 1), to: brand.appendingPathComponent("dmg-background.png"))
    Raster.writePNG(installerImage(pixelsPerPoint: 2), to: brand.appendingPathComponent("dmg-background@2x.png"), pixelsPerPoint: 2)

    if let preview {
        try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
        Raster.writePNG(iconSheet(), to: preview.appendingPathComponent("icon-sizes.png"))
        Raster.writePNG(installerSheet(), to: preview.appendingPathComponent("dmg-installed.png"))
    }
} catch {
    fail(error.localizedDescription)
}
