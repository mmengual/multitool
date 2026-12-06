import AppKit

/// One shape drawn over a capture. The original image is never touched: the
/// shapes live in edits.json and are flattened into a copy.
struct Annotation: Codable, Identifiable, Equatable, Sendable {
    enum Shape: String, Codable, Sendable { case rectangle, ellipse, arrow, text }
    let id: UUID
    var shape: Shape
    /// Image points (pixels / scale), origin top-left.
    /// rectangle, ellipse: two opposite corners. arrow: tail then head. text: start = top-left, end unused.
    var start: CGPoint
    var end: CGPoint
    var color: String        // AnnotationPalette key
    var weight: Int          // 1, 2 or 3
    var text: String?

    /// The rectangle between the two points, for rectangles and ellipses.
    var frame: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> Annotation {
        var moved = self
        moved.start = CGPoint(x: start.x + dx, y: start.y + dy)
        moved.end = CGPoint(x: end.x + dx, y: end.y + dy)
        return moved
    }
}

/// The edits of one capture, as stored in edits.json.
struct CaptureEdits: Codable, Equatable, Sendable {
    var version = 1
    /// Drawing order, last on top. Shapes this version can't read stay in the
    /// file at their place, and are neither drawn nor selectable.
    var annotations: [Annotation] {
        get { entries.compactMap { if case .known(let a) = $0 { return a } else { return nil } } }
        set { entries = Self.merge(newValue, keepingForeignOf: entries) }
    }
    /// Nothing to draw nor to keep: the capture is its original.
    var isEmpty: Bool { entries.isEmpty }

    private var entries: [Entry] = []

    init(annotations: [Annotation] = []) {
        self.annotations = annotations
    }

    private enum Entry: Codable, Equatable, Sendable {
        case known(Annotation)
        case foreign(JSONValue)

        // Shape by shape, like the index entries: one unknown shape doesn't cost the others.
        init(from decoder: Decoder) throws {
            if let annotation = try? Annotation(from: decoder) {
                self = .known(annotation)
            } else {
                self = .foreign(try JSONValue(from: decoder))
            }
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .known(let annotation): try annotation.encode(to: encoder)
            case .foreign(let value): try value.encode(to: encoder)
            }
        }
    }

    /// Each foreign entry stays after the known shape it followed, or after the
    /// nearest earlier one still there.
    private static func merge(_ annotations: [Annotation], keepingForeignOf old: [Entry]) -> [Entry] {
        let kept = Set(annotations.map(\.id))
        var anchored: [UUID?: [JSONValue]] = [:]
        var anchor: UUID?
        for entry in old {
            switch entry {
            case .known(let a): if kept.contains(a.id) { anchor = a.id }
            case .foreign(let value): anchored[anchor, default: []].append(value)
            }
        }
        var result: [Entry] = (anchored[nil] ?? []).map { .foreign($0) }
        for a in annotations {
            result.append(.known(a))
            result += (anchored[a.id] ?? []).map { .foreign($0) }
        }
        return result
    }

    private enum CodingKeys: String, CodingKey { case version, annotations }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        entries = try container.decodeIfPresent([Entry].self, forKey: .annotations) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(entries, forKey: .annotations)
    }
}

/// Any JSON value, to write back what a future version wrote.
private enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let v = try? container.decode(Bool.self) { self = .bool(v) }
        else if let v = try? container.decode(Double.self) { self = .number(v) }
        else if let v = try? container.decode(String.self) { self = .string(v) }
        else if let v = try? container.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let v): try container.encode(v)
        case .number(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        }
    }
}

/// The 6 annotation colors and the 3 weights. Colors are content, not
/// interface: they are written here once, outside Orbe.
enum AnnotationPalette {
    static let keys = ["red", "yellow", "green", "blue", "white", "black"]

    /// Unknown key = red.
    static func color(_ key: String) -> NSColor {
        switch key {
        case "yellow": return NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
        case "green": return NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)
        case "blue": return NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)
        case "white": return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        case "black": return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        default: return NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        }
    }

    static func name(_ key: String) -> String {
        switch key {
        case "yellow": return "Jaune"
        case "green": return "Vert"
        case "blue": return "Bleu"
        case "white": return "Blanc"
        case "black": return "Noir"
        default: return "Rouge"
        }
    }

    static func clampedWeight(_ weight: Int) -> Int { min(max(weight, 1), 3) }

    /// Points: 3, 5, 8.
    static func lineWidth(_ weight: Int) -> CGFloat { [3, 5, 8][clampedWeight(weight) - 1] }

    /// Points: 16, 24, 36.
    static func fontSize(_ weight: Int) -> CGFloat { [16, 24, 36][clampedWeight(weight) - 1] }
}

/// Draws the shapes. The same code draws the canvas and the flattened file.
enum AnnotationRenderer {
    /// Draws in a context whose user space is image points, origin top-left.
    static func draw(_ annotations: [Annotation], in context: CGContext) {
        for annotation in annotations { draw(annotation, in: context) }
    }

    /// For hit tests and handles: the frame of a rectangle or an ellipse, the
    /// box of an arrow's 2 ends, the laid out text.
    static func bounds(of annotation: Annotation) -> CGRect {
        switch annotation.shape {
        case .rectangle, .ellipse, .arrow:
            return annotation.frame
        case .text:
            return CGRect(origin: annotation.start, size: textSize(annotation))
        }
    }

    /// Original pixels with the annotations on top.
    static func flatten(_ image: CGImage, scale: Double, edits: CaptureEdits) -> CGImage? {
        let width = image.width, height = image.height
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let context = own.flatMap({
                  CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: $0, bitmapInfo: info)
              }) ?? CGColorSpace(name: CGColorSpace.sRGB).flatMap({
                  CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: $0, bitmapInfo: info)
              })
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // To image points, origin top-left, like the canvas.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        draw(edits.annotations, in: context)
        return context.makeImage()
    }

    /// Font and color of a text, for the renderer and the canvas's text field alike.
    static func textAttributes(color: String, weight: Int) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: AnnotationPalette.fontSize(weight), weight: .semibold),
         .foregroundColor: AnnotationPalette.color(color)]
    }

    // MARK: Shapes

    private static func draw(_ annotation: Annotation, in context: CGContext) {
        let color = AnnotationPalette.color(annotation.color).cgColor
        let width = AnnotationPalette.lineWidth(annotation.weight)
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(width)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        switch annotation.shape {
        case .rectangle:
            context.stroke(annotation.frame)
        case .ellipse:
            context.strokeEllipse(in: annotation.frame)
        case .arrow:
            drawArrow(annotation, width: width, in: context)
        case .text:
            drawText(annotation, in: context)
        }
    }

    /// Head length and half width, proportional to the line.
    static func arrowHead(width: CGFloat) -> (length: CGFloat, halfWidth: CGFloat) {
        (width * 4.5, width * 2.2)
    }

    private static func drawArrow(_ a: Annotation, width: CGFloat, in context: CGContext) {
        let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let ux = dx / length, uy = dy / length
        let head = arrowHead(width: width)
        let headLength = min(head.length, length)
        // The shaft stops at the base of the head: its round cap hides under it.
        let base = CGPoint(x: a.end.x - ux * headLength, y: a.end.y - uy * headLength)
        if headLength < length {
            context.move(to: a.start)
            context.addLine(to: base)
            context.strokePath()
        }
        let nx = -uy * head.halfWidth, ny = ux * head.halfWidth
        context.move(to: a.end)
        context.addLine(to: CGPoint(x: base.x + nx, y: base.y + ny))
        context.addLine(to: CGPoint(x: base.x - nx, y: base.y - ny))
        context.closePath()
        context.fillPath()
    }

    // MARK: Text

    /// TextKit 1, like the canvas's text field, so a validated text stays where it was typed.
    /// The storage is returned too: the layout manager only holds it weakly.
    private static func layout(_ a: Annotation) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(string: a.text ?? "", attributes: textAttributes(color: a.color, weight: a.weight))
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        return (storage, manager, container)
    }

    private static func textSize(_ a: Annotation) -> CGSize {
        let (storage, manager, container) = layout(a)
        defer { withExtendedLifetime(storage) {} }
        let used = manager.usedRect(for: container)
        let font = NSFont.systemFont(ofSize: AnnotationPalette.fontSize(a.weight), weight: .semibold)
        return CGSize(width: ceil(used.maxX), height: ceil(max(used.maxY, manager.defaultLineHeight(for: font))))
    }

    private static func drawText(_ a: Annotation, in context: CGContext) {
        let (storage, manager, container) = layout(a)
        defer { withExtendedLifetime(storage) {} }
        let range = manager.glyphRange(for: container)
        guard range.length > 0 else { return }
        // A flipped graphics context, or the glyphs come out upside down.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        manager.drawGlyphs(forGlyphRange: range, at: a.start)
        NSGraphicsContext.restoreGraphicsState()
    }
}
