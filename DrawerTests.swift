#if DRAWER_TESTS
import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
struct DrawerTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ImageDrawerError.message("TEST FAILED: \(message)") }
    }
    static func makeImage(at url: URL, width: Int = 32, height: Int = 24, orientation: Int? = nil) throws {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ImageDrawerError.message("Cannot create fixture")
        }
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        let properties: CFDictionary? = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        try check(CGImageDestinationFinalize(destination), "Fixture should encode")
    }

    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("WorkMode-Drawer-QA-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("원본 이미지.png")
        try makeImage(at: source)
        let storage = root.appendingPathComponent("Store", isDirectory: true)
        let store = try ImageDrawerStore(storageURL: storage)
        try check(store.items.isEmpty, "New drawer should be empty")
        let item = try store.importImage(from: source)
        try check(item.pixelWidth == 32 && item.pixelHeight == 24, "Pixel dimensions should survive normalization")
        try check(item.title == "원본 이미지", "Source title should be retained")
        try check(manager.fileExists(atPath: source.path), "Import must preserve source")
        let savedURL = store.imageURL(for: item)
        try check(savedURL.deletingLastPathComponent() == storage, "Stored file should live only in injected root")
        try manager.removeItem(at: source)
        let restored = try ImageDrawerStore(storageURL: storage)
        try check(restored.items == [item], "A new store should restore manifest contents")
        try check(CGImageSourceCreateWithURL(savedURL as CFURL, nil) != nil, "Stored copy should remain readable after source removal")
        let clipboardItem = try restored.importImage(data: Data(contentsOf: savedURL), title: "붙여넣기 시험")
        try check(restored.items.count == 2 && clipboardItem.title == "붙여넣기 시험", "Data import should persist a second item")
        let bad = root.appendingPathComponent("손상된 파일.png")
        try Data("not an image".utf8).write(to: bad)
        let batch = restored.importImages(from: [bad, savedURL])
        try check(batch.failures.count == 1 && batch.imported.count == 1, "A bad file should not prevent other imports")
        let oversized = root.appendingPathComponent("너무 큰 파일.png")
        manager.createFile(atPath: oversized.path, contents: Data())
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(ImageDrawerStore.maximumFileBytes + 1))
        try handle.close()
        try check(restored.importImages(from: [oversized]).failures.count == 1, "Oversized bytes should be rejected before decoding")
        let wide = root.appendingPathComponent("너무 넓은 이미지.png")
        try makeImage(at: wide, width: 12_001, height: 1)
        try check(restored.importImages(from: [wide]).failures.count == 1, "Oversized dimensions should be rejected")
        let oriented = root.appendingPathComponent("회전 이미지.png")
        try makeImage(at: oriented, width: 30, height: 20, orientation: 6)
        let rotated = try restored.importImage(from: oriented)
        try check(rotated.pixelWidth == 20 && rotated.pixelHeight == 30, "Orientation should be normalized")
        try restored.delete(id: item.id)
        try check(!manager.fileExists(atPath: savedURL.path), "Deleting should remove stored copy")
        try check(!restored.items.contains(where: { $0.id == item.id }), "Deleting should update memory")
        let afterDeletion = try ImageDrawerStore(storageURL: storage)
        try check(afterDeletion.items == restored.items, "Deleting should persist across reopening")
        try restored.delete(id: UUID())
        let filenames = try manager.contentsOfDirectory(atPath: storage.path)
        try check(!filenames.contains(where: { $0.hasPrefix(".") }), "Successful transactions should leave no staging files")
        let manifest = storage.appendingPathComponent("manifest.json")
        let originalManifest = try Data(contentsOf: manifest)
        try Data("invalid manifest".utf8).write(to: manifest)
        var corruptRejected = false
        do { _ = try ImageDrawerStore(storageURL: storage) } catch { corruptRejected = true }
        try check(corruptRejected, "Corrupt manifest should not silently erase stored data")
        try check(manager.fileExists(atPath: restored.imageURL(for: clipboardItem).path), "Corrupt manifest should not remove image copies")
        try originalManifest.write(to: manifest)
        print("PASS: isolated disk import, copy independence, reload, clipboard data, partial failure, byte and pixel limits, orientation, deletion, staging cleanup, corrupt manifest preservation")
        print("QA root removed on exit; user Application Support was not accessed.")
    }
}
#endif
