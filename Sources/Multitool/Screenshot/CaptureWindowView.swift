import AppKit
import SwiftUI

/// Window dimensions of the captures window, in the manner of the monitor and
/// settings windows. Spacing, radii, colors and fonts come from Orbe.
private enum Layout {
    static let column: CGFloat = 264
    static let thumbnailHeight: CGFloat = 132
    static let caption: CGFloat = 20
    static let header: CGFloat = 32
    static let titleBar: CGFloat = 46 // under the traffic lights
    static let tool: CGFloat = 28
    static let swatch: CGFloat = 16
    static let bandMinWidth: CGFloat = 480
}

struct CaptureWindowView: View {
    @ObservedObject var model: CaptureWindowModel
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Layout.column)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Orbe.chrome)
            Rectangle().fill(Orbe.chromeFilet).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Orbe.fond)
        }
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
        .preferredColorScheme(.dark)
        .tint(Orbe.accent)
    }

    // MARK: History (chrome)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Orbe.Space.s3) {
                OrbeMark(size: 16)
                Text("Captures").orbe(.titre3, Orbe.chromeTexte)
                Spacer(minLength: 0)
                if !model.items.isEmpty {
                    Text("\(model.items.count)").orbe(.donnee, Orbe.chromeTexte2)
                }
            }
            .padding(.horizontal, Orbe.Space.s5)
            .padding(.top, Layout.titleBar)
            .padding(.bottom, Orbe.Space.s4)

            if !model.items.isEmpty {
                CaptureGrid(model: model)
            }
        }
    }

    // MARK: Selected capture

    private var detail: some View {
        VStack(spacing: 0) {
            Group {
                if model.items.isEmpty {
                    emptyState
                } else if let animation = model.selectedAnimation {
                    animationDetail(animation)
                        .padding(.horizontal, Orbe.Densite.marge)
                        .padding(.top, Layout.titleBar)
                        .padding(.bottom, Orbe.Densite.marge)
                } else if model.selection.count == 1 {
                    VStack(spacing: Orbe.Space.s4) {
                        AnnotationToolbar(editor: model.editor)
                        AnnotationCanvas(editor: model.editor, image: model.preview,
                                         imageIsFinal: model.previewIsFinal)
                    }
                    .padding(.horizontal, Orbe.Densite.marge)
                    .padding(.top, Layout.titleBar)
                    .padding(.bottom, Orbe.Densite.marge)
                } else if model.selection.count > 1 {
                    VStack(spacing: Orbe.Space.s3) {
                        Image(systemName: "square.stack")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(Orbe.accent)
                        Text(compte(model.selection.count, "capture sélectionnée", "captures sélectionnées"))
                            .orbe(.titre3)
                    }
                } else {
                    Text("Aucune capture sélectionnée").orbe(.texte, Orbe.texte2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !model.items.isEmpty {
                Rectangle().fill(Orbe.filet).frame(height: 1)
                actionBar
            }
        }
    }

    /// The player, never larger than the animation in points, in its proportions,
    /// and the montage band under it, on its width. A small player gets a band of
    /// `Layout.bandMinWidth` at least, to keep the handles apart.
    private func animationDetail(_ item: CaptureItem) -> some View {
        let width = Double(item.pixelWidth) / max(item.scale, 1)
        let height = Double(item.pixelHeight) / max(item.scale, 1)
        return GeometryReader { geo in
            let room = CGSize(width: geo.size.width,
                              height: max(0, geo.size.height - MontageBandLayout.block - Orbe.Space.s4))
            let fit = width > 0 && height > 0 ? min(1, room.width / width, room.height / height) : 0
            let shown = CGSize(width: width * fit, height: height * fit)
            let bandWidth = min(geo.size.width, max(shown.width, Layout.bandMinWidth))
            VStack(spacing: Orbe.Space.s4) {
                Group {
                    if let player = model.player, fit > 0 {
                        AnimationPlayerView(player: player)
                            .overlay { MontagePreviewImage(preview: model.montageEditor.preview) }
                            .frame(width: shown.width, height: shown.height)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                MontageBand(editor: model.montageEditor, player: model.player)
                    .frame(width: bandWidth)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Orbe.Space.s4) {
            Text("Aucune capture").orbe(.titre3)
            shortcutLine(settings.screenshotFullScreenHotKey, "capture l'écran entier")
            shortcutLine(settings.screenshotRegionHotKey, "capture une zone")
            shortcutLine(settings.screenshotRecordHotKey, "enregistre une zone")
        }
    }

    private func shortcutLine(_ combo: KeyCombo?, _ text: String) -> some View {
        HStack(spacing: Orbe.Space.s3) {
            OrbeKey(combo?.displayString ?? "aucun raccourci")
            Text(text).orbe(.texte, Orbe.texte2)
        }
    }

    private var actionBar: some View {
        let chosen = model.selectedItems
        let allPinned = !chosen.isEmpty && chosen.allSatisfy(\.pinned)
        return HStack(spacing: Orbe.Space.s3) {
            VStack(alignment: .leading, spacing: Orbe.Space.s1) {
                Text(info(chosen)).orbe(.donnee, Orbe.texte2)
                if chosen.count == 1, let item = chosen.first {
                    Text(Self.dateFormatter.string(from: item.createdAt)).orbe(.texteS, Orbe.texte2)
                }
            }
            .lineLimit(1)
            Spacer(minLength: Orbe.Space.s4)
            if let progress = model.exportProgress {
                Text("Export GIF… \(Int((progress * 100).rounded(.down))) %").orbe(.donnee, Orbe.texte2)
                    .lineLimit(1)
                    .fixedSize()
                Button("Annuler") { model.cancelExport() }
                    .buttonStyle(.orbeDiscret)
            } else if let progress = model.renderProgress {
                Text("Rendu du montage… \(Int((progress * 100).rounded(.down))) %").orbe(.donnee, Orbe.texte2)
                    .lineLimit(1)
                    .fixedSize()
            }
            Group {
                Button { model.saveSelection() } label: { action("Enregistrer", "⌘S") }
                    .buttonStyle(.orbe)
                    .disabled(model.exportProgress != nil)
                Button { model.togglePinSelection() } label: { action(allPinned ? "Désépingler" : "Épingler", "⌘P") }
                    .buttonStyle(.orbe)
                Button { model.deleteSelection() } label: { action("Supprimer", "⌘⌫") }
                    .buttonStyle(.orbeDanger)
                Button { model.copySelectionAndClose() } label: { action("Copier", "⌘C") }
                    .buttonStyle(.orbePlein)
            }
            .disabled(chosen.isEmpty)
        }
        .padding(.horizontal, Orbe.Densite.padPanneau)
        .padding(.vertical, Orbe.Space.s4)
    }

    private func action(_ title: String, _ key: String) -> some View {
        HStack(spacing: Orbe.Space.s3) {
            Text(title)
            Text(key).font(Orbe.font(.donnee)).opacity(0.6)
        }
    }

    /// 1 capture: pixels, duration of an animation, and weight, the date below.
    /// Several: their number and total weight.
    private func info(_ chosen: [CaptureItem]) -> String {
        if chosen.count == 1, let item = chosen.first, item.kind == .animation {
            let duration = (item.editedDuration ?? item.duration).map { " · " + animationDurationText($0) } ?? ""
            return "\(item.pixelWidth) × \(item.pixelHeight) px\(duration) · \(Self.weight(item.byteSize))"
        }
        if chosen.count == 1, let item = chosen.first {
            return "\(item.pixelWidth) × \(item.pixelHeight) px · \(Self.weight(item.byteSize))"
        }
        if chosen.count > 1 {
            return "\(compte(chosen.count, "capture")) · \(Self.weight(chosen.reduce(0) { $0 + $1.byteSize }))"
        }
        return compte(model.items.count, "capture")
    }

    private static func weight(_ bytes: Int64) -> String {
        Format.bytes(UInt64(max(0, bytes)))
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .long
        f.timeStyle = .medium
        return f
    }()
}

// MARK: - Grid

/// The history as an `NSCollectionView`: it brings multiple selection with
/// ⌘ and ⇧ clicks, and drags several files at once (SwiftUI's `.onDrag`
/// carries one item). Arrows and ⌘A go through the window's key router.
private struct CaptureGrid: NSViewRepresentable {
    @ObservedObject var model: CaptureWindowModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: Layout.column - 2 * Orbe.Space.s4,
                                 height: Layout.thumbnailHeight + Layout.caption)
        layout.minimumLineSpacing = Orbe.Space.s4
        layout.headerReferenceSize = NSSize(width: Layout.column, height: Layout.header)
        layout.sectionInset = NSEdgeInsets(top: 0, left: Orbe.Space.s4, bottom: Orbe.Space.s5, right: Orbe.Space.s4)

        let collection = NSCollectionView()
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(CaptureCell.self, forItemWithIdentifier: CaptureCell.identifier)
        collection.register(DayHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: DayHeader.identifier)
        // Copy only: a move to the Finder would take the file out of the gallery.
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.setDraggingSourceOperationMask(.copy, forLocal: true)
        collection.dataSource = context.coordinator
        collection.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        context.coordinator.collection = collection
        context.coordinator.update()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update()
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let model: CaptureWindowModel
        weak var collection: NSCollectionView?
        private var shown: [CaptureItem] = []
        private var days: [(title: String, items: [CaptureItem])] = []
        private var shownCursor: UUID?

        init(model: CaptureWindowModel) { self.model = model }

        /// Reloads when the captures changed, then mirrors the model's selection.
        func update() {
            guard let collection else { return }
            if shown != model.items {
                shown = model.items
                days = model.days
                collection.reloadData()
            }
            let wanted = Set(indexPaths(for: model.selection))
            if collection.selectionIndexPaths != wanted { collection.selectionIndexPaths = wanted }
            if model.cursor != shownCursor {
                shownCursor = model.cursor
                if let cursor = model.cursor, let path = indexPaths(for: [cursor]).first {
                    collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
                }
            }
        }

        private func indexPaths(for ids: Set<UUID>) -> [IndexPath] {
            var result: [IndexPath] = []
            for (section, day) in days.enumerated() {
                for (index, item) in day.items.enumerated() where ids.contains(item.id) {
                    result.append(IndexPath(item: index, section: section))
                }
            }
            return result
        }

        private func item(at path: IndexPath) -> CaptureItem? {
            guard days.indices.contains(path.section), days[path.section].items.indices.contains(path.item)
            else { return nil }
            return days[path.section].items[path.item]
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int { days.count }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            days[section].items.count
        }

        func collectionView(_ collectionView: NSCollectionView,
                            itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = collectionView.makeItem(withIdentifier: CaptureCell.identifier, for: indexPath)
            if let cell = cell as? CaptureCell, let item = item(at: indexPath) {
                cell.configure(item: item, thumbnail: model.thumbnail(for: item))
            }
            return cell
        }

        func collectionView(_ collectionView: NSCollectionView,
                            viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at indexPath: IndexPath) -> NSView {
            let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: DayHeader.identifier, for: indexPath)
            (view as? DayHeader)?.configure(title: days[indexPath.section].title)
            return view
        }

        // MARK: Selection

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(clicked: indexPaths.first)
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            selectionChanged(clicked: nil)
        }

        private func selectionChanged(clicked: IndexPath?) {
            guard let collection else { return }
            let ids = Set(collection.selectionIndexPaths.compactMap { item(at: $0)?.id })
            let clickedID = clicked.flatMap { item(at: $0)?.id }
            // The cursor moved by a click: no scroll back to it.
            if let clickedID { shownCursor = clickedID }
            model.select(ids, clicked: clickedID)
        }

        // MARK: Drag

        /// Refused when an edited animation among them has no rendered movie yet.
        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>,
                            with event: NSEvent) -> Bool {
            indexPaths.allSatisfy { path in item(at: path).map { model.dragURL(for: $0) != nil } ?? true }
        }

        /// One dragging item per file URL; a selected thumbnail drags the whole selection.
        /// The annotated file when there is one, rendered here if it is not written yet.
        func collectionView(_ collectionView: NSCollectionView,
                            pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            item(at: indexPath).flatMap { model.dragURL(for: $0) as NSURL? }
        }
    }
}

/// An AppKit host for a SwiftUI view that takes the clicks itself instead of the
/// SwiftUI view, and hands them up to the collection view, which handles selection
/// and drags. It must not let them through: the collection view finds the clicked
/// item by hit-testing the item views, and a click on no view selects nothing.
private final class PassThroughHost<Content: View>: NSView {
    let host: NSHostingView<Content>

    init(_ content: Content) {
        host = NSHostingView(rootView: content)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

private final class CaptureCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("CaptureCell")
    private var content = CaptureCellView()

    override func loadView() {
        view = PassThroughHost(content)
    }

    override var isSelected: Bool {
        didSet { content.selected = isSelected; render() }
    }

    func configure(item: CaptureItem, thumbnail: NSImage?) {
        content.thumbnail = thumbnail
        content.caption = "\(item.pixelWidth) × \(item.pixelHeight) · "
            + item.createdAt.formatted(date: .omitted, time: .shortened)
        content.pinned = item.pinned
        content.duration = item.kind == .animation
            ? (item.editedDuration ?? item.duration).map(animationDurationText) ?? "" : nil
        content.selected = isSelected
        render()
    }

    private func render() {
        (view as? PassThroughHost<CaptureCellView>)?.host.rootView = content
    }
}

private struct CaptureCellView: View {
    var thumbnail: NSImage?
    var caption = ""
    var pinned = false
    /// Animations only: "0:12", empty while unknown.
    var duration: String?
    var selected = false

    var body: some View {
        VStack(spacing: Orbe.Space.s2) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "photo").foregroundStyle(Orbe.texte2)
                    }
                }
                .padding(Orbe.Space.s3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected ? Orbe.accent.opacity(Orbe.Etat.actif) : Orbe.surface,
                            in: RoundedRectangle(cornerRadius: Orbe.Rayon.s))
                .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.s)
                    .strokeBorder(selected ? Orbe.accent : Orbe.filet, lineWidth: selected ? 2 : 1))
                .overlay(alignment: .bottomLeading) {
                    if let duration { durationBadge(duration) }
                }

                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Orbe.surAccent)
                        .padding(Orbe.Space.s2)
                        .background(Orbe.accent, in: Circle())
                        .padding(Orbe.Space.s2)
                }
            }
            .frame(height: Layout.thumbnailHeight)

            Text(caption).orbe(.texteS, selected ? Orbe.chromeTexte : Orbe.chromeTexte2)
                .lineLimit(1)
                .frame(height: Layout.caption - Orbe.Space.s2)
        }
    }

    /// The mark of an animation: play symbol and duration.
    private func durationBadge(_ text: String) -> some View {
        HStack(spacing: Orbe.Space.s2) {
            Image(systemName: "play.fill").font(.system(size: 8, weight: .semibold))
            if !text.isEmpty { Text(text).font(Orbe.font(.label)) }
        }
        .foregroundStyle(Orbe.chromeTexte)
        .padding(.horizontal, Orbe.Space.s3)
        .padding(.vertical, Orbe.Space.s1)
        .background(Orbe.chrome.opacity(0.8), in: Capsule())
        .padding(Orbe.Space.s3)
    }
}

private final class DayHeader: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("DayHeader")
    private let host = NSHostingView(rootView: DayHeaderView(title: ""))

    override init(frame: NSRect) {
        super.init(frame: frame)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(title: String) { host.rootView = DayHeaderView(title: title) }
}

private struct DayHeaderView: View {
    let title: String

    var body: some View {
        Text(title).orbe(.label, Orbe.chromeTexte2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, Orbe.Space.s5)
    }
}

// MARK: - Annotation toolbar

/// Tools, colors, weights, undo and revert, above the canvas. Too narrow for
/// the window, it scrolls sideways.
private struct AnnotationToolbar: View {
    @ObservedObject var editor: AnnotationEditor

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(stretched: true)
            ScrollView(.horizontal, showsIndicators: false) { bar(stretched: false) }
        }
    }

    private func bar(stretched: Bool) -> some View {
        HStack(spacing: Orbe.Space.s4) {
            group {
                ForEach(AnnotationTool.allCases, id: \.self) { tool in
                    Button { editor.tool = tool } label: {
                        Image(systemName: tool.symbol).font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(ToolStyle(active: editor.tool == tool))
                    .help("\(tool.title) (\(tool.key.uppercased()))")
                }
            }
            group {
                ForEach(AnnotationPalette.keys, id: \.self) { key in
                    Button { editor.color = key } label: {
                        Circle().fill(Color(nsColor: AnnotationPalette.color(key)))
                            .overlay(Circle().strokeBorder(Orbe.filetFort, lineWidth: 1))
                            .frame(width: Layout.swatch, height: Layout.swatch)
                    }
                    .buttonStyle(ToolStyle(active: editor.color == key))
                    .help(AnnotationPalette.name(key))
                }
            }
            group {
                ForEach(1...3, id: \.self) { weight in
                    Button { editor.weight = weight } label: {
                        Capsule().frame(width: Layout.swatch, height: AnnotationPalette.lineWidth(weight) / 2)
                    }
                    .buttonStyle(ToolStyle(active: editor.weight == weight))
                    .help(["Fin", "Moyen", "Épais"][weight - 1])
                }
            }
            group {
                Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(ToolStyle(active: false))
                    .disabled(!editor.canUndo)
                    .help("Annuler (⌘Z)")
                Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(ToolStyle(active: false))
                    .disabled(!editor.canRedo)
                    .help("Rétablir (⇧⌘Z)")
            }
            if stretched { Spacer(minLength: 0) }
            Button("Revenir à l'original") { editor.clearAll() }
                .buttonStyle(OrbeButtonStyle(variante: .discret, compact: true))
                .disabled(!editor.hasEdits)
                .fixedSize()
        }
    }

    /// A row of buttons in a thin frame, like Orbe's segmented group.
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Orbe.Space.s1) { content() }
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.s).strokeBorder(Orbe.filetFort, lineWidth: 1))
    }
}

/// A square toolbar button, veiled in accent when it is the current choice.
private struct ToolStyle: ButtonStyle {
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        ToolBody(configuration: configuration, active: active)
    }
}

private struct ToolBody: View {
    let configuration: ButtonStyle.Configuration
    let active: Bool
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .foregroundStyle(active ? Orbe.accent : (hover ? Orbe.texte : Orbe.texte2))
            .frame(width: Layout.tool, height: Layout.tool - Orbe.Space.s2)
            .background(active ? Orbe.accent.opacity(Orbe.Etat.actif) : (hover ? Orbe.surfaceHaute : .clear),
                        in: RoundedRectangle(cornerRadius: Orbe.Rayon.xs))
            .overlay(RoundedRectangle(cornerRadius: Orbe.Rayon.xs)
                .strokeBorder(active ? Orbe.accent.opacity(Orbe.Etat.haloBordure) : .clear, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: Orbe.Rayon.xs))
            .onHover { hover = $0 }
            .animation(Orbe.animation(Orbe.Duree.rapide), value: hover)
    }
}
