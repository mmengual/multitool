import AppKit
import SwiftUI

enum AnnotationTool: String, CaseIterable {
    case pointer, rectangle, ellipse, arrow, text

    /// The shape a drag draws, nil for the pointer and the text.
    var shape: Annotation.Shape? {
        switch self {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pointer, .text: return nil
        }
    }

    var title: String {
        switch self {
        case .pointer: return "Pointeur"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Flèche"
        case .text: return "Texte"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        }
    }

    /// The key that picks it, without modifier.
    var key: String {
        switch self {
        case .pointer: return "v"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .arrow: return "a"
        case .text: return "t"
        }
    }

    init?(key: String) {
        guard let tool = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = tool
    }
}

/// The annotations of the selected capture, and their undo history. The
/// history is kept in memory for one capture: it starts over when another
/// capture is selected or the window closes, and survives `hide()`.
@MainActor
final class AnnotationEditor: ObservableObject {
    @Published var tool: AnnotationTool {
        didSet {
            guard tool != oldValue else { return }
            commitText()
            Settings.shared.screenshotTool = tool.rawValue
        }
    }
    /// Also recolors the selected shape, or the text being typed.
    @Published var color: String {
        didSet {
            guard color != oldValue else { return }
            Settings.shared.screenshotAnnotationColor = color
            restyle { $0.color = self.color }
        }
    }
    /// 1 to 3: the palette bounds anything else.
    @Published var weight: Int {
        didSet {
            guard weight != oldValue else { return }
            Settings.shared.screenshotAnnotationWeight = weight
            restyle { $0.weight = self.weight }
        }
    }
    @Published private(set) var annotations: [Annotation] = []
    @Published var selectedID: UUID?
    @Published private(set) var isEditingText = false
    /// The text being typed: its place, color and weight. Its characters live
    /// in the canvas's text field, and come back through `updateDraftText`.
    @Published private(set) var draft: Annotation? {
        didSet { isEditingText = draft != nil }
    }
    @Published private var undoStack: [CaptureEdits] = []
    @Published private var redoStack: [CaptureEdits] = []

    private(set) var item: CaptureItem?
    /// Changes when a drag in progress must be dropped: another capture, an
    /// undo or redo, the window hidden or closed.
    private(set) var gestureEpoch = 0
    private(set) var draftText = ""
    private var draftIsNew = false
    private var edits = CaptureEdits() {
        didSet { annotations = edits.annotations }
    }
    private let store = CaptureStore.shared
    private static let historyLimit = 200

    init() {
        let s = Settings.shared
        tool = AnnotationTool(rawValue: s.screenshotTool) ?? .arrow
        color = AnnotationPalette.keys.contains(s.screenshotAnnotationColor) ? s.screenshotAnnotationColor : "red"
        weight = AnnotationPalette.clampedWeight(s.screenshotAnnotationWeight)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// Something to revert: drawn shapes, or shapes of a newer version.
    var hasEdits: Bool { !edits.isEmpty }
    var selected: Annotation? { annotations.first { $0.id == selectedID } }

    /// The capture's size in points, the unit of the shapes.
    var imageSize: CGSize {
        guard let item, item.scale > 0 else { return .zero }
        return CGSize(width: Double(item.pixelWidth) / item.scale, height: Double(item.pixelHeight) / item.scale)
    }

    // MARK: Capture

    /// nil = no single selection. The same capture keeps its history.
    func load(_ item: CaptureItem?) {
        if let item, item.id == self.item?.id {
            self.item = item
            return
        }
        commitText()
        abandonGestures()
        self.item = item
        undoStack = []
        redoStack = []
        selectedID = nil
        edits = item.map { store.edits(for: $0) } ?? CaptureEdits()
    }

    /// On close: the text is validated, the history forgotten.
    func reset() {
        load(nil)
    }

    /// The drag in progress, if any, ends without writing anything.
    func abandonGestures() {
        gestureEpoch += 1
        objectWillChange.send()
    }

    // MARK: History

    func undo() {
        commitText()
        abandonGestures()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(edits)
        restore(previous)
    }

    func redo() {
        commitText()
        abandonGestures()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(edits)
        restore(next)
    }

    private func restore(_ restored: CaptureEdits) {
        edits = restored
        if let selectedID, !annotations.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        if let item { store.setEdits(edits, for: item) }
    }

    /// One finished gesture: one undo step, one write.
    private func apply(_ newEdits: CaptureEdits) {
        guard let item, newEdits != edits else { return }
        undoStack.append(edits)
        if undoStack.count > Self.historyLimit { undoStack.removeFirst() }
        redoStack = []
        edits = newEdits
        store.setEdits(edits, for: item)
    }

    // MARK: Shapes

    func add(_ annotation: Annotation) {
        var next = edits
        next.annotations.append(annotation)
        apply(next)
        selectedID = annotation.id
    }

    func update(_ annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }),
              annotations[index] != annotation else { return }
        var next = edits
        next.annotations[index] = annotation
        apply(next)
    }

    func deleteSelected() {
        guard draft == nil, let selectedID else { return }
        remove(selectedID)
    }

    private func remove(_ id: UUID) {
        var next = edits
        next.annotations.removeAll { $0.id == id }
        apply(next)
        if selectedID == id { selectedID = nil }
    }

    /// Back to the original, undoable.
    func clearAll() {
        commitText()
        guard !edits.isEmpty else { return }
        apply(CaptureEdits())
        selectedID = nil
    }

    private func restyle(_ change: (inout Annotation) -> Void) {
        if var draft {
            change(&draft)
            self.draft = draft
            return
        }
        guard var annotation = selected else { return }
        change(&annotation)
        update(keepInside(annotation))
    }

    /// Moves a shape back inside the image, whole.
    func keepInside(_ annotation: Annotation) -> Annotation {
        let size = imageSize
        guard size.width > 0, size.height > 0 else { return annotation }
        let box = AnnotationRenderer.bounds(of: annotation)
        var dx: CGFloat = 0, dy: CGFloat = 0
        if box.maxX > size.width { dx = size.width - box.maxX }
        if box.minX + dx < 0 { dx = -box.minX }
        if box.maxY > size.height { dy = size.height - box.maxY }
        if box.minY + dy < 0 { dy = -box.minY }
        return dx == 0 && dy == 0 ? annotation : annotation.offsetBy(dx: dx, dy: dy)
    }

    // MARK: Text

    func beginText(at point: CGPoint) {
        commitText()
        guard item != nil else { return }
        selectedID = nil
        draftIsNew = true
        draftText = ""
        draft = Annotation(id: UUID(), shape: .text, start: point, end: point,
                           color: color, weight: weight, text: "")
    }

    func beginEditing(_ id: UUID) {
        commitText()
        guard let annotation = annotations.first(where: { $0.id == id && $0.shape == .text }) else { return }
        selectedID = id
        draftIsNew = false
        draftText = annotation.text ?? ""
        draft = annotation
    }

    func updateDraftText(_ text: String) {
        draftText = text
    }

    /// Keeps the text being typed, if any. An empty text is not kept.
    func commitText() {
        guard var annotation = draft else { return }
        draft = nil
        annotation.text = draftText
        draftText = ""
        let empty = (annotation.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if draftIsNew {
            if !empty { add(keepInside(annotation)) }
        } else if empty {
            remove(annotation.id)
        } else {
            update(keepInside(annotation))
            selectedID = annotation.id
        }
    }

    func cancelText() {
        draft = nil
        draftText = ""
    }
}

// MARK: - Canvas

/// The selected capture, fitted to the space and never enlarged past its size
/// in points, with its annotations on top.
struct AnnotationCanvas: NSViewRepresentable {
    @ObservedObject var editor: AnnotationEditor
    let image: NSImage?
    /// false while the thumbnail stands in: it already carries the shapes.
    let imageIsFinal: Bool

    func makeNSView(context: Context) -> AnnotationCanvasView {
        let view = AnnotationCanvasView(editor: editor)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: AnnotationCanvasView, context: Context) {
        view.update(image: image, isFinal: imageIsFinal)
    }
}

private enum CanvasMetrics {
    /// Screen points within which a click touches a line.
    static let hitTolerance: CGFloat = 6
    /// A shape smaller than this, in screen points, is a stray click.
    static let minimumShape: CGFloat = 4
    static let handle: CGFloat = Orbe.Space.s3
    static let dragImage: CGFloat = 160
}

final class AnnotationCanvasView: NSView, NSDraggingSource, NSTextViewDelegate, NSMenuItemValidation {
    private enum Gesture {
        case create(Annotation, down: CGPoint)
        case move(original: Annotation, from: CGPoint, current: Annotation)
        case resize(original: Annotation, handle: Int, current: Annotation)
        case fileDrag(NSEvent)
    }

    private let editor: AnnotationEditor
    private var image: NSImage?
    private var imageIsFinal = false
    private var gesture: Gesture?
    /// The editor's epoch when the gesture began: a newer one drops the gesture.
    private var gestureEpoch = 0
    private var textView: NSTextView?
    private var textUndo = UndoManager()
    /// The click that took the focus from the text field, which validated it.
    private var validatingClick: TimeInterval?
    private var shownTool: AnnotationTool?

    init(editor: AnnotationEditor) {
        self.editor = editor
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// No intrinsic size: the image follows the window, not the other way round.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func update(image: NSImage?, isFinal: Bool) {
        dropAbandonedGesture()
        if self.image !== image || imageIsFinal != isFinal {
            self.image = image
            imageIsFinal = isFinal
        }
        if editor.tool != shownTool {
            shownTool = editor.tool
            window?.invalidateCursorRects(for: self)
        }
        syncTextView()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTextView()
    }

    // MARK: Geometry

    private var imageSize: CGSize {
        let size = editor.imageSize
        return size.width > 0 ? size : (image?.size ?? .zero)
    }

    /// View points per image point, at most 1.
    private var scale: CGFloat {
        let size = imageSize
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / size.width, bounds.height / size.height, 1)
    }

    private var imageRect: CGRect {
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + p.x * scale, y: imageRect.minY + p.y * scale)
    }

    private func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - imageRect.minX) / scale, y: (p.y - imageRect.minY) / scale)
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), imageSize.width), y: min(max(p.y, 0), imageSize.height))
    }

    // MARK: Drawing

    /// The editor's shapes with the gesture in progress, without the text being typed.
    private var visibleAnnotations: [Annotation] {
        var list = editor.annotations.filter { $0.id != editor.draft?.id }
        switch gesture {
        case .create(let annotation, _):
            list.append(annotation)
        case .move(_, _, let current), .resize(_, _, let current):
            if let index = list.firstIndex(where: { $0.id == current.id }) { list[index] = current }
        case .fileDrag, nil:
            break
        }
        return list
    }

    private var liveSelection: Annotation? {
        guard let id = editor.selectedID, editor.draft == nil else { return nil }
        return visibleAnnotations.first { $0.id == id }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        let rect = imageRect
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        guard imageIsFinal, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        AnnotationRenderer.draw(visibleAnnotations, in: context)
        context.restoreGState()
        drawSelection()
        if let textView {
            NSColor(Orbe.accent).withAlphaComponent(Orbe.Etat.haloBordure).setStroke()
            let outline = NSBezierPath(rect: textView.frame.insetBy(dx: -Orbe.Space.s2, dy: -Orbe.Space.s2))
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    private func drawSelection() {
        guard let selected = liveSelection else { return }
        let accent = NSColor(Orbe.accent)
        if selected.shape != .arrow {
            let box = AnnotationRenderer.bounds(of: selected)
            let origin = toView(box.origin)
            let outline = NSBezierPath(rect: CGRect(x: origin.x, y: origin.y,
                                                    width: box.width * scale, height: box.height * scale)
                .insetBy(dx: -Orbe.Space.s2, dy: -Orbe.Space.s2))
            outline.lineWidth = 1
            outline.setLineDash([Orbe.Space.s2, Orbe.Space.s2], count: 2, phase: 0)
            accent.setStroke()
            outline.stroke()
        }
        for point in handles(of: selected) {
            let center = toView(point)
            let size = CanvasMetrics.handle
            let square = NSBezierPath(roundedRect: CGRect(x: center.x - size / 2, y: center.y - size / 2,
                                                          width: size, height: size),
                                      xRadius: Orbe.Space.s1, yRadius: Orbe.Space.s1)
            accent.setFill()
            square.fill()
            NSColor(Orbe.fond).setStroke()
            square.lineWidth = 1
            square.stroke()
        }
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch editor.tool {
        case .pointer: cursor = .arrow
        case .text: cursor = .iBeam
        case .rectangle, .ellipse, .arrow: cursor = .crosshair
        }
        addCursorRect(imageRect, cursor: cursor)
    }

    // MARK: Hit tests

    /// 4 corners for rectangles and ellipses, 2 ends for arrows, none for texts.
    private func handles(of annotation: Annotation) -> [CGPoint] {
        switch annotation.shape {
        case .rectangle, .ellipse:
            let r = annotation.frame
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        case .arrow:
            return [annotation.start, annotation.end]
        case .text:
            return []
        }
    }

    private func handle(at point: CGPoint, of annotation: Annotation) -> Int? {
        handles(of: annotation).firstIndex { handle in
            let center = toView(handle)
            return hypot(center.x - point.x, center.y - point.y) <= CanvasMetrics.hitTolerance
        }
    }

    /// The topmost shape under a view point. A line is touched within
    /// max(lineWidth / 2, 6 screen points), a text anywhere in its frame.
    private func annotation(at point: CGPoint) -> Annotation? {
        let p = toImage(point)
        let screenTolerance = CanvasMetrics.hitTolerance / scale
        for annotation in editor.annotations.reversed() where annotation.id != editor.draft?.id {
            let tolerance = max(AnnotationPalette.lineWidth(annotation.weight) / 2, screenTolerance)
            if Self.touches(annotation, p, tolerance: tolerance) { return annotation }
        }
        return nil
    }

    private static func touches(_ a: Annotation, _ p: CGPoint, tolerance t: CGFloat) -> Bool {
        switch a.shape {
        case .text:
            return AnnotationRenderer.bounds(of: a).contains(p)
        case .rectangle:
            return touchesOutline(of: a.frame, p, t)
        case .ellipse:
            let r = a.frame
            let rx = r.width / 2, ry = r.height / 2
            guard rx > 1, ry > 1 else { return touchesOutline(of: r, p, t) }
            let dx = p.x - r.midX, dy = p.y - r.midY
            let k = hypot(dx / rx, dy / ry)
            // Distance to the curve along the ray from the center, close enough for a click.
            let distance = k == 0 ? min(rx, ry) : abs(1 - 1 / k) * hypot(dx, dy)
            return distance <= t
        case .arrow:
            return distance(from: p, toSegment: a.start, a.end) <= t
        }
    }

    /// On the border, not inside: a click in an empty rectangle goes through.
    private static func touchesOutline(of r: CGRect, _ p: CGPoint, _ t: CGFloat) -> Bool {
        guard r.insetBy(dx: -t, dy: -t).contains(p) else { return false }
        let inner = r.insetBy(dx: t, dy: t)
        return inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(p)
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private static func resized(_ a: Annotation, handle: Int, to p: CGPoint) -> Annotation {
        var result = a
        switch a.shape {
        case .rectangle, .ellipse:
            let r = a.frame
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                           CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            result.start = corners[(handle + 2) % 4]
            result.end = p
        case .arrow:
            if handle == 0 { result.start = p } else { result.end = p }
        case .text:
            break
        }
        return result
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click elsewhere validates the text. With the text tool, that is all it does.
        let validates = editor.isEditingText || validatingClick == event.timestamp
        validatingClick = nil
        if editor.isEditingText { finishText(commit: true) }
        if validates && editor.tool == .text { return }
        window?.makeFirstResponder(self)
        guard editor.item != nil else { return }
        gestureEpoch = editor.gestureEpoch
        // The thumbnail standing in carries the shapes: no editing until the image is there.
        guard imageIsFinal else {
            gesture = .fileDrag(event)
            return
        }
        let p = toImage(point)
        if let selected = editor.selected, let index = handle(at: point, of: selected) {
            gesture = .resize(original: selected, handle: index, current: selected)
            return
        }
        switch editor.tool {
        case .pointer:
            if let hit = annotation(at: point) {
                editor.selectedID = hit.id
                if event.clickCount == 2, hit.shape == .text {
                    editor.beginEditing(hit.id)
                    syncTextView()
                } else {
                    gesture = .move(original: hit, from: p, current: hit)
                }
            } else {
                editor.selectedID = nil
                gesture = .fileDrag(event)
            }
        case .text:
            guard imageRect.contains(point) else { return }
            editor.beginText(at: clamped(p))
            syncTextView()
        case .rectangle, .ellipse, .arrow:
            guard let shape = editor.tool.shape else { return }
            let start = clamped(p)
            editor.selectedID = nil
            gesture = .create(Annotation(id: UUID(), shape: shape, start: start, end: start,
                                         color: editor.color, weight: editor.weight, text: nil),
                              down: point)
        }
        needsDisplay = true
    }

    /// Clears a gesture the editor abandoned. true when there was one.
    @discardableResult
    private func dropAbandonedGesture() -> Bool {
        guard gesture != nil, gestureEpoch != editor.gestureEpoch else { return false }
        gesture = nil
        needsDisplay = true
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        if dropAbandonedGesture() { return }
        let point = convert(event.locationInWindow, from: nil)
        switch gesture {
        case .fileDrag(let down):
            gesture = nil
            startFileDrag(down)
        case .create(var annotation, let down):
            annotation.end = clamped(toImage(point))
            gesture = .create(annotation, down: down)
        case .move(let original, let from, _):
            let p = toImage(point)
            let moved = editor.keepInside(original.offsetBy(dx: p.x - from.x, dy: p.y - from.y))
            gesture = .move(original: original, from: from, current: moved)
        case .resize(let original, let index, _):
            let current = Self.resized(original, handle: index, to: clamped(toImage(point)))
            gesture = .resize(original: original, handle: index, current: current)
        case nil:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // Abandoned on the way (another capture, an undo): nothing is applied.
        if dropAbandonedGesture() { return }
        let finished = gesture
        gesture = nil
        switch finished {
        case .create(let annotation, _):
            let length = hypot(annotation.end.x - annotation.start.x, annotation.end.y - annotation.start.y) * scale
            if length >= CanvasMetrics.minimumShape { editor.add(annotation) }
        case .move(let original, _, let current), .resize(let original, _, let current):
            if current != original { editor.update(current) }
        case .fileDrag, nil:
            break
        }
        needsDisplay = true
    }

    // MARK: File drag

    /// From an empty spot with the pointer: the annotated file goes to another app.
    private func startFileDrag(_ down: NSEvent) {
        guard let item = editor.item else { return }
        let url = CaptureStore.shared.exportURL(for: item)
        let point = convert(down.locationInWindow, from: nil)
        let size = dragSize()
        let dragging = NSDraggingItem(pasteboardWriter: url as NSURL)
        dragging.setDraggingFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                         width: size.width, height: size.height), contents: image)
        beginDraggingSession(with: [dragging], event: down, source: self)
    }

    private func dragSize() -> NSSize {
        let limit = CanvasMetrics.dragImage
        guard let image, image.size.width > 0, image.size.height > 0 else { return NSSize(width: limit, height: limit) }
        let ratio = min(limit / image.size.width, limit / image.size.height, 1)
        return NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
    }

    /// Copy only: a move to the Finder would take the file out of the gallery.
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    // MARK: Text field

    /// Shows, places and styles the field of the text being typed, or removes it.
    private func syncTextView() {
        guard let draft = editor.draft else {
            removeTextView()
            return
        }
        let field = textView ?? makeTextView()
        let attributes = AnnotationRenderer.textAttributes(color: draft.color, weight: draft.weight)
        if let font = attributes[.font] as? NSFont, field.font != font { field.font = font }
        if let color = attributes[.foregroundColor] as? NSColor, field.textColor != color {
            field.textColor = color
            field.insertionPointColor = color
        }
        field.typingAttributes = attributes
        layoutTextView(field, draft)
    }

    private func makeTextView() -> NSTextView {
        // TextKit 1, like the renderer: the validated text stays where it was typed.
        let field = NSTextView(usingTextLayoutManager: false)
        field.delegate = self
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        field.textContainerInset = .zero
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = false
        if let container = field.textContainer {
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        field.string = editor.draftText
        textUndo = UndoManager()
        addSubview(field)
        textView = field
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        return field
    }

    /// The field lays its text out in image points, like the renderer, and is
    /// scaled to the view by its bounds: a font scaled instead would change
    /// its optical size and spacing, and the text would shift once validated.
    private func layoutTextView(_ field: NSTextView, _ draft: Annotation) {
        guard let manager = field.layoutManager, let container = field.textContainer,
              let font = field.font else { return }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let caret = max(2, font.pointSize / 8)
        let size = CGSize(width: ceil(used.maxX) + caret,
                          height: ceil(max(used.maxY, manager.defaultLineHeight(for: font))))
        let origin = toView(draft.start)
        field.frame = CGRect(x: origin.x, y: origin.y, width: size.width * scale, height: size.height * scale)
        field.bounds = CGRect(origin: .zero, size: size)
        needsDisplay = true
    }

    private func removeTextView() {
        guard let field = textView else { return }
        textView = nil
        field.delegate = nil
        let wasFocused = window?.firstResponder === field
        field.removeFromSuperview()
        if wasFocused { window?.makeFirstResponder(self) }
        needsDisplay = true
    }

    private func finishText(commit: Bool) {
        if commit { editor.commitText() } else { editor.cancelText() }
        syncTextView()
    }

    func textDidChange(_ notification: Notification) {
        guard let field = textView, let draft = editor.draft else { return }
        editor.updateDraftText(field.string)
        layoutTextView(field, draft)
    }

    /// The field lost the focus (a click in the history, say): the text is kept.
    func textDidEndEditing(_ notification: Notification) {
        guard editor.draft != nil else { return }
        if let event = NSApp.currentEvent, event.type == .leftMouseDown { validatingClick = event.timestamp }
        finishText(commit: true)
    }

    /// ↩ validates, ⇧↩ goes to the next line, esc cancels.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                finishText(commit: true)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishText(commit: false)
            return true
        default:
            return false
        }
    }

    /// The field's own history: ⌘Z while typing undoes letters, not shapes.
    func undoManager(for view: NSTextView) -> UndoManager? { textUndo }

    // MARK: Edit menu

    /// The Edit menu used with the mouse. The field sits above this view in
    /// the responder chain: while typing, its own history answers.
    @objc func undo(_ sender: Any?) {
        if editor.isEditingText { textUndo.undo() } else { editor.undo() }
    }

    @objc func redo(_ sender: Any?) {
        if editor.isEditingText { textUndo.redo() } else { editor.redo() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:)): return editor.isEditingText ? textUndo.canUndo : editor.canUndo
        case #selector(redo(_:)): return editor.isEditingText ? textUndo.canRedo : editor.canRedo
        default: return true
        }
    }
}
