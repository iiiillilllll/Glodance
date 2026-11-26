import AppKit
import UniformTypeIdentifiers
import ImageIO

struct DrawerImageItem: Codable, Identifiable, Equatable {
    let id: UUID
    let filename: String
    let title: String
    let addedAt: Date
    let pixelWidth: Int
    let pixelHeight: Int
}

struct DrawerImportFailure {
    let name: String
    let message: String
}

struct DrawerImportResult {
    var imported: [DrawerImageItem] = []
    var failures: [DrawerImportFailure] = []
}

enum ImageDrawerError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

/// Owns only copies in `storageURL`. Source files are never changed or removed.
final class ImageDrawerStore {
    static let maximumFileBytes = 40 * 1024 * 1024
    static let maximumPixelCount = 36_000_000
    static let maximumItemCount = 120
    let storageURL: URL
    private(set) var items: [DrawerImageItem] = []
    private let fileManager = FileManager.default
    private var manifestURL: URL { storageURL.appendingPathComponent("manifest.json") }

    init(storageURL: URL? = nil) throws {
        self.storageURL = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex/Images", isDirectory: true)
        try fileManager.createDirectory(at: self.storageURL, withIntermediateDirectories: true)
        try reload()
    }

    func reload() throws {
        guard fileManager.fileExists(atPath: manifestURL.path) else { items = []; return }
        do {
            let decoded = try JSONDecoder().decode([DrawerImageItem].self, from: Data(contentsOf: manifestURL))
            var ids = Set<UUID>()
            for item in decoded {
                guard item.filename == item.id.uuidString + ".png", ids.insert(item.id).inserted,
                      item.pixelWidth > 0, item.pixelHeight > 0 else {
                    throw ImageDrawerError.message("이미지 목록에 잘못된 항목이 있습니다.")
                }
            }
            // A missing copy cannot be displayed. Preserve the manifest until a deliberate edit.
            items = decoded.filter { fileManager.fileExists(atPath: imageURL(for: $0).path) }
        } catch {
            throw ImageDrawerError.message("이미지 서랍의 목록을 읽지 못했습니다. 기존 파일은 보관되어 있습니다.\n\(error.localizedDescription)")
        }
    }

    func imageURL(for item: DrawerImageItem) -> URL { storageURL.appendingPathComponent(item.filename) }

    @discardableResult
    func importImages(from urls: [URL]) -> DrawerImportResult {
        var result = DrawerImportResult()
        for url in urls {
            do { result.imported.append(try importImage(from: url)) }
            catch { result.failures.append(DrawerImportFailure(name: url.lastPathComponent, message: error.localizedDescription)) }
        }
        return result
    }

    @discardableResult
    func importImage(from url: URL) throws -> DrawerImageItem {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ImageDrawerError.message("이미지 파일을 선택해 주세요.") }
        guard let bytes = values.fileSize, bytes > 0, bytes <= Self.maximumFileBytes else {
            throw ImageDrawerError.message("40MB 이하의 이미지 파일을 넣을 수 있습니다.")
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageDrawerError.message("읽을 수 있는 이미지 파일이 아닙니다.")
        }
        return try importSource(source, title: String(url.deletingPathExtension().lastPathComponent.prefix(100)))
    }

    @discardableResult
    func importImage(data: Data, title: String = "붙여넣은 이미지") throws -> DrawerImageItem {
        guard !data.isEmpty, data.count <= Self.maximumFileBytes else {
            throw ImageDrawerError.message("40MB 이하의 이미지를 붙여넣을 수 있습니다.")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ImageDrawerError.message("클립보드의 이미지를 읽지 못했습니다.")
        }
        return try importSource(source, title: String(title.prefix(100)))
    }

    private func importSource(_ source: CGImageSource, title: String) throws -> DrawerImageItem {
        guard items.count < Self.maximumItemCount else {
            throw ImageDrawerError.message("서랍에는 최대 120장을 보관할 수 있습니다. 필요 없는 이미지를 지운 뒤 다시 넣어 주세요.")
        }
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 12_000, height <= 12_000,
              Int64(width) * Int64(height) <= Int64(Self.maximumPixelCount) else {
            throw ImageDrawerError.message("이미지 크기를 확인해 주세요. 가로·세로 12,000픽셀, 총 3,600만 픽셀 이하를 지원합니다.")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImageDrawerError.message("이미지가 손상되었거나 지원하지 않는 형식입니다.")
        }
        let id = UUID()
        let item = DrawerImageItem(id: id, filename: id.uuidString + ".png", title: title.isEmpty ? "이미지" : title,
                                   addedAt: Date(), pixelWidth: image.width, pixelHeight: image.height)
        let target = imageURL(for: item)
        let temporary = storageURL.appendingPathComponent(".import-\(id.uuidString).png")
        defer { try? fileManager.removeItem(at: temporary) }
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ImageDrawerError.message("이미지를 보관할 파일을 만들지 못했습니다.")
        }
        // Store a self-contained, correctly oriented still image; animation uses its first frame.
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImageDrawerError.message("이미지 복사본을 저장하지 못했습니다.") }
        try fileManager.moveItem(at: temporary, to: target)
        do {
            let updated = items + [item]
            try save(updated)
            items = updated
        } catch {
            try? fileManager.removeItem(at: target)
            throw error
        }
        return item
    }

    func delete(id: UUID) throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let target = imageURL(for: item)
        let staging = storageURL.appendingPathComponent(".delete-\(id.uuidString).png")
        let exists = fileManager.fileExists(atPath: target.path)
        if exists { try fileManager.moveItem(at: target, to: staging) }
        do {
            let updated = items.filter { $0.id != id }
            try save(updated)
            items = updated
            if exists { try? fileManager.removeItem(at: staging) }
        } catch {
            if exists { try? fileManager.moveItem(at: staging, to: target) }
            throw error
        }
    }

    private func save(_ items: [DrawerImageItem]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: manifestURL, options: .atomic)
    }
}

private final class DrawerDropView: NativeWindowSurface {
    var onFiles: (([URL]) -> Void)?
    private var highlighted = false { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return highlighted ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { highlighted }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if highlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.07).setFill()
            bounds.fill()
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 7, dy: 7), xRadius: 12, yRadius: 12)
            path.lineWidth = 3
            path.stroke()
        }
    }
}

private final class DrawerPreviewView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var imageFrame: NSRect = .zero { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        if let image {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: imageFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

private final class DrawerRowView: NSTableCellView {
    let thumbnail = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 6
        thumbnail.layer?.masksToBounds = true
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 5
        [thumbnail, labels].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 60), thumbnail.heightAnchor.constraint(equalToConstant: 60),
            labels.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class DrawerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let onReturn: () -> Void
    private var store: ImageDrawerStore?
    private var startupError: String?
    private let table = NSTableView()
    private let preview = DrawerPreviewView()
    private let previewScroll = NSScrollView()
    private let emptyTitle = NSTextField(labelWithString: "필요한 이미지를 한곳에")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "이미지를 추가하거나 이 창으로 끌어 놓으세요.\n원본이 이동해도 서랍에서 다시 볼 수 있습니다.")
    private let countLabel = NSTextField(labelWithString: "0장")
    private let nameLabel = NSTextField(labelWithString: "이미지 서랍")
    private let detailLabel = NSTextField(labelWithString: "작업에 필요한 참고 이미지")
    private let pageLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "맞춤")
    private let zoomSlider = NSSlider(value: 1, minValue: 0.5, maxValue: 4, target: nil, action: nil)
    private var previousButton: NSButton!
    private var nextButton: NSButton!
    private var deleteButton: NSButton!
    private var addButton: NSButton!
    private var pasteButton: NSButton!
    private var zoomFactor: CGFloat = 1
    private var thumbnailCache: [UUID: NSImage] = [:]
    private var importInProgress = false
    private var resizeObserver: NSObjectProtocol?
    var onChanged: (() -> Void)?

    init(storageURL: URL? = nil, onReturn: @escaping () -> Void) {
        self.onReturn = onReturn
        do { store = try ImageDrawerStore(storageURL: storageURL) }
        catch { startupError = error.localizedDescription }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 710),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "이미지 서랍 · 글로댄스"
        window.minSize = NSSize(width: 780, height: 540)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
        buildInterface()
        reloadInterface(selecting: store?.items.first?.id)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) } }

    func showDrawer() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        // The initial selection can be loaded before Auto Layout sizes the scroll view.
        window?.contentView?.layoutSubtreeIfNeeded()
        updatePreviewGeometry()
        if let error = startupError {
            startupError = nil
            showError(error)
        }
    }

    func windowWillClose(_ notification: Notification) { onReturn() }

    func windowDidResize(_ notification: Notification) {
        window?.contentView?.layoutSubtreeIfNeeded()
        updatePreviewGeometry()
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 12, weight: .medium)
        return button
    }

    private func buildInterface() {
        guard let window else { return }
        let root = DrawerDropView(frame: .zero)
        root.onFiles = { [weak self] in self?.importURLs($0) }
        window.contentView = root
        let returnButton = button("작업으로 돌아가기", #selector(returnToWork))
        returnButton.identifier = NSUserInterfaceItemIdentifier("drawer.return")
        addButton = button("이미지 추가…", #selector(chooseImages))
        addButton.identifier = NSUserInterfaceItemIdentifier("drawer.add")
        pasteButton = button("붙여넣기", #selector(pasteImage))
        pasteButton.identifier = NSUserInterfaceItemIdentifier("drawer.paste")
        deleteButton = button("삭제", #selector(deleteSelected))
        deleteButton.identifier = NSUserInterfaceItemIdentifier("drawer.delete")
        let title = NSTextField(labelWithString: "이미지 서랍")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [title, countLabel])
        heading.spacing = 10
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [heading, spacer, pasteButton, addButton, returnButton])
        header.spacing = 9
        let line = NSBox()
        line.boxType = .separator

        table.headerView = nil
        table.rowHeight = 80
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.style = .sourceList
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        table.identifier = NSUserInterfaceItemIdentifier("drawer.images")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("image"))
        column.width = 235
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.drawsBackground = false
        let sidebarFooter = NSTextField(wrappingLabelWithString: "이 Mac에 복사하여 보관합니다.\n최대 120장 · 파일당 40MB")
        sidebarFooter.font = .systemFont(ofSize: 10)
        sidebarFooter.textColor = .tertiaryLabelColor
        let sidebar = NSView()
        [listScroll, deleteButton, sidebarFooter].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; sidebar.addSubview($0) }
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: sidebar.topAnchor), listScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor), listScroll.bottomAnchor.constraint(equalTo: deleteButton.topAnchor, constant: -12),
            deleteButton.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            deleteButton.bottomAnchor.constraint(equalTo: sidebarFooter.topAnchor, constant: -12),
            sidebarFooter.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            sidebarFooter.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            sidebarFooter.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -7)
        ])
        let verticalLine = NSBox()
        verticalLine.boxType = .separator
        let main = NSView()
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        let imageHeading = NSStackView(views: [nameLabel, detailLabel])
        imageHeading.orientation = .vertical
        imageHeading.alignment = .leading
        imageHeading.spacing = 5
        previewScroll.documentView = preview
        previewScroll.hasHorizontalScroller = true
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.borderType = .noBorder
        previewScroll.wantsLayer = true
        previewScroll.layer?.cornerRadius = 10
        previewScroll.layer?.masksToBounds = true
        previewScroll.contentView.postsBoundsChangedNotifications = true
        resizeObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: previewScroll.contentView, queue: .main) { [weak self] _ in self?.updatePreviewGeometry() }
        emptyTitle.font = .systemFont(ofSize: 21, weight: .medium)
        emptyTitle.alignment = .center
        emptyDetail.font = .systemFont(ofSize: 13)
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.alignment = .center
        previousButton = button("이전", #selector(previousImage))
        nextButton = button("다음", #selector(nextImage))
        previousButton.identifier = NSUserInterfaceItemIdentifier("drawer.previous")
        nextButton.identifier = NSUserInterfaceItemIdentifier("drawer.next")
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pageLabel.alignment = .center
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor
        zoomLabel.alignment = .right
        zoomSlider.target = self
        zoomSlider.action = #selector(zoomChanged)
        zoomSlider.isContinuous = true
        zoomSlider.toolTip = "창에 맞춘 크기를 기준으로 확대·축소합니다."
        zoomSlider.identifier = NSUserInterfaceItemIdentifier("drawer.zoom")
        let fit = button("맞춤", #selector(fitImage))
        let bottomSpacer = NSView()
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [previousButton, pageLabel, nextButton, bottomSpacer, zoomLabel, zoomSlider, fit])
        controls.spacing = 8
        [imageHeading, previewScroll, controls, emptyTitle, emptyDetail].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; main.addSubview($0) }
        NSLayoutConstraint.activate([
            imageHeading.topAnchor.constraint(equalTo: main.topAnchor, constant: 5),
            imageHeading.leadingAnchor.constraint(equalTo: main.leadingAnchor), imageHeading.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            previewScroll.topAnchor.constraint(equalTo: imageHeading.bottomAnchor, constant: 16), previewScroll.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: main.trailingAnchor), previewScroll.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -14),
            controls.leadingAnchor.constraint(equalTo: main.leadingAnchor), controls.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            controls.bottomAnchor.constraint(equalTo: main.bottomAnchor, constant: -6),
            pageLabel.widthAnchor.constraint(equalToConstant: 50), zoomSlider.widthAnchor.constraint(equalToConstant: 110),
            zoomLabel.widthAnchor.constraint(equalToConstant: 40),
            emptyTitle.centerXAnchor.constraint(equalTo: previewScroll.centerXAnchor), emptyTitle.centerYAnchor.constraint(equalTo: previewScroll.centerYAnchor, constant: -20),
            emptyDetail.topAnchor.constraint(equalTo: emptyTitle.bottomAnchor, constant: 12), emptyDetail.centerXAnchor.constraint(equalTo: previewScroll.centerXAnchor),
            emptyDetail.widthAnchor.constraint(lessThanOrEqualTo: previewScroll.widthAnchor, constant: -30)
        ])
        [header, line, sidebar, verticalLine, main].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; root.addSubview($0) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            line.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 19), line.leadingAnchor.constraint(equalTo: root.leadingAnchor), line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 16), sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -15), sidebar.widthAnchor.constraint(equalToConstant: 232),
            verticalLine.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 10), verticalLine.topAnchor.constraint(equalTo: line.bottomAnchor),
            verticalLine.bottomAnchor.constraint(equalTo: root.bottomAnchor), verticalLine.widthAnchor.constraint(equalToConstant: 1),
            main.leadingAnchor.constraint(equalTo: verticalLine.trailingAnchor, constant: 22), main.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 16),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22), main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -15)
        ])
    }

    private var selectedItem: DrawerImageItem? {
        guard let store, store.items.indices.contains(table.selectedRow) else { return nil }
        return store.items[table.selectedRow]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { store?.items.count ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let store, store.items.indices.contains(row) else { return nil }
        let item = store.items[row]
        let identifier = NSUserInterfaceItemIdentifier("drawer.row")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? DrawerRowView ?? DrawerRowView(frame: .zero)
        cell.identifier = identifier
        cell.titleLabel.stringValue = item.title
        cell.detailLabel.stringValue = "\(item.pixelWidth) × \(item.pixelHeight)"
        if thumbnailCache[item.id] == nil,
           let source = CGImageSourceCreateWithURL(store.imageURL(for: item) as CFURL, nil),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary) {
            thumbnailCache[item.id] = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        cell.thumbnail.image = thumbnailCache[item.id]
        cell.toolTip = item.title
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showSelectedImage() }

    private func reloadInterface(selecting id: UUID? = nil) {
        table.reloadData()
        if let items = store?.items, !items.isEmpty {
            let index = id.flatMap { wanted in items.firstIndex(where: { $0.id == wanted }) } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else { table.deselectAll(nil) }
        countLabel.stringValue = "\(store?.items.count ?? 0)장"
        addButton.isEnabled = store != nil && !importInProgress
        pasteButton.isEnabled = store != nil && !importInProgress
        showSelectedImage()
    }

    private func showSelectedImage() {
        let item = selectedItem
        let available = item != nil
        emptyTitle.isHidden = available
        emptyDetail.isHidden = available
        deleteButton.isEnabled = available && !importInProgress
        zoomSlider.isEnabled = available
        previousButton.isEnabled = available && table.selectedRow > 0
        nextButton.isEnabled = available && table.selectedRow < (store?.items.count ?? 0) - 1
        zoomFactor = 1
        zoomSlider.doubleValue = 1
        zoomLabel.stringValue = "맞춤"
        if let item, let store {
            preview.image = NSImage(contentsOf: store.imageURL(for: item))
            nameLabel.stringValue = item.title
            detailLabel.stringValue = "\(item.pixelWidth) × \(item.pixelHeight) px"
            pageLabel.stringValue = "\(table.selectedRow + 1) / \(store.items.count)"
            preview.setAccessibilityLabel(item.title)
            if preview.image == nil {
                emptyTitle.stringValue = "이미지를 읽을 수 없습니다"
                emptyDetail.stringValue = "저장된 복사본을 확인하거나 이미지를 다시 추가해 주세요."
                emptyTitle.isHidden = false
                emptyDetail.isHidden = false
            }
        } else {
            preview.image = nil
            nameLabel.stringValue = "참고 이미지"
            detailLabel.stringValue = "필요할 때 바로 꺼내 보기"
            pageLabel.stringValue = ""
            emptyTitle.stringValue = "필요한 이미지를 한곳에"
            emptyDetail.stringValue = "이미지를 추가하거나 이 창으로 끌어 놓으세요.\n원본이 이동해도 서랍에서 다시 볼 수 있습니다."
        }
        updatePreviewGeometry()
        previewScroll.contentView.scroll(to: .zero)
    }

    private func updatePreviewGeometry() {
        let viewport = previewScroll.contentView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        var imageSize = NSSize.zero
        if let item = selectedItem {
            let fit = min(max(1, viewport.width - 40) / CGFloat(item.pixelWidth), max(1, viewport.height - 40) / CGFloat(item.pixelHeight))
            imageSize = NSSize(width: CGFloat(item.pixelWidth) * fit * zoomFactor, height: CGFloat(item.pixelHeight) * fit * zoomFactor)
        }
        let size = NSSize(width: max(viewport.width, imageSize.width + 40), height: max(viewport.height, imageSize.height + 40))
        if preview.frame.size != size { preview.setFrameSize(size) }
        preview.imageFrame = NSRect(x: (size.width - imageSize.width) / 2, y: (size.height - imageSize.height) / 2, width: imageSize.width, height: imageSize.height)
    }

    @objc private func returnToWork() { window?.orderOut(nil); onReturn() }
    @objc private func chooseImages() {
        guard !importInProgress, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "서랍에 넣을 이미지 선택"
        panel.prompt = "추가"
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.importURLs(panel.urls) }
        }
    }

    private func importURLs(_ urls: [URL]) {
        guard let store, !importInProgress, !urls.isEmpty else { return }
        importInProgress = true
        reloadInterface(selecting: selectedItem?.id)
        addButton.title = "추가하는 중…"
        // Use a separate store while normalizing, so the UI never reads a mutating items array.
        let folder = store.storageURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: DrawerImportResult
            do { result = try ImageDrawerStore(storageURL: folder).importImages(from: urls) }
            catch { result = DrawerImportResult(imported: [], failures: [DrawerImportFailure(name: "이미지 서랍", message: error.localizedDescription)]) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.importInProgress = false
                self.addButton.title = "이미지 추가…"
                do { try self.store?.reload() }
                catch { self.showError(error.localizedDescription) }
                self.reloadInterface(selecting: result.imported.last?.id ?? self.selectedItem?.id)
                if !result.imported.isEmpty { self.onChanged?() }
                if !result.failures.isEmpty {
                    let detail = result.failures.prefix(6).map { "\($0.name): \($0.message)" }.joined(separator: "\n\n")
                    let extra = result.failures.count > 6 ? "\n\n그 외 \(result.failures.count - 6)개를 추가하지 못했습니다." : ""
                    self.showError(detail + extra, title: "일부 이미지를 추가하지 못했습니다")
                }
            }
        }
    }

    @objc private func pasteImage() {
        guard let store, !importInProgress else { return }
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            importURLs(urls)
            return
        }
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else {
            showError("먼저 이미지를 복사해 주세요. 이미지 파일이나 이미지 자체를 붙여넣을 수 있습니다.", title: "붙여넣을 이미지가 없습니다")
            return
        }
        do {
            let item = try store.importImage(data: data)
            reloadInterface(selecting: item.id)
            onChanged?()
        } catch { showError(error.localizedDescription) }
    }

    @objc private func deleteSelected() {
        guard let item = selectedItem, let store, !importInProgress, let window else { return }
        let alert = NSAlert()
        alert.messageText = "이 이미지를 서랍에서 삭제할까요?"
        alert.informativeText = "‘\(item.title)’의 서랍 복사본을 삭제합니다. 가져온 원본 파일은 그대로 남습니다."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "삭제")
        alert.addButton(withTitle: "취소")
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let index = self.table.selectedRow
            do {
                try store.delete(id: item.id)
                self.thumbnailCache.removeValue(forKey: item.id)
                let next = store.items.isEmpty ? nil : store.items[min(index, store.items.count - 1)].id
                self.reloadInterface(selecting: next)
                self.onChanged?()
            } catch { self.showError(error.localizedDescription) }
        }
    }

    @objc private func previousImage() { selectRelative(-1) }
    @objc private func nextImage() { selectRelative(1) }
    private func selectRelative(_ offset: Int) {
        let row = table.selectedRow + offset
        guard let store, store.items.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
    @objc private func zoomChanged() {
        zoomFactor = CGFloat(zoomSlider.doubleValue)
        zoomLabel.stringValue = "\(Int(zoomFactor * 100))%"
        updatePreviewGeometry()
    }
    @objc private func fitImage() {
        zoomFactor = 1
        zoomSlider.doubleValue = 1
        zoomLabel.stringValue = "맞춤"
        updatePreviewGeometry()
        previewScroll.contentView.scroll(to: .zero)
    }
    private func showError(_ message: String, title: String = "이미지 서랍") {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "확인")
        alert.beginSheetModal(for: window)
    }
}
