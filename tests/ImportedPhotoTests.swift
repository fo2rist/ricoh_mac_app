import Cocoa

@MainActor func runImportedPhotoTests() {
    var index = ImportedPhotoIndex()
    index.insert(filename: "one.JPG", size: 10)
    index.insert(filename: "one.JPG", size: 20)
    index.insert(filename: "unknown.JPG", size: nil)
    check(index.contains(CameraPhoto(dir: "DCIM", file: "one.JPG", size: 20)), "Duplicate filenames retain every known size")
    check(!index.contains(CameraPhoto(dir: "DCIM", file: "one.JPG", size: 30)), "Known size mismatch is camera only")
    check(index.contains(CameraPhoto(dir: "OTHER", file: "one.JPG")), "Missing camera size falls back to filename")
    check(index.contains(CameraPhoto(dir: "DCIM", file: "unknown.JPG", size: 30)), "Missing local size falls back to filename")
    check(!index.contains(CameraPhoto(dir: "DCIM", file: "missing.JPG")), "Unknown filenames are camera only")
    check(CameraPhoto(dir: "DCIM", file: "one.JPG", size: 20) == CameraPhoto(dir: "DCIM", file: "one.JPG"),
          "Size metadata preserves photo identity")
    let nested = Data(#"{"dirs":[{"name":"DCIM","files":[{"name":"one.JPG","size":20},{"name":"bad.JPG","size":-1},"legacy.JPG"]}]}"#.utf8)
    let parsed = try! HTTPCameraVerification.photos(from: nested)
    check(parsed.first { $0.file == "one.JPG" }?.size == 20 && parsed.first { $0.file == "bad.JPG" }?.size == nil,
          "Nested API file objects retain valid sizes and ignore invalid metadata")
    let flat = Data(#"[{"dir":"DCIM","file":"one.JPG","fileSize":"20"},{"name":"bad.JPG","size":true},{"name":"fraction.JPG","size":1.5}]"#.utf8)
    let flatParsed = try! HTTPCameraVerification.photos(from: flat)
    check(flatParsed.first { $0.file == "one.JPG" }?.size == 20 && flatParsed.filter { $0.file != "one.JPG" }.allSatisfy { $0.size == nil },
          "Flat API records retain sizes without interpreting booleans or fractional sizes")

    let root = testRoot.appendingPathComponent("import-index")
    let nestedFolder = root.appendingPathComponent("year/month")
    let other = testRoot.appendingPathComponent("import-index-other")
    try! fm.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
    try! fm.createDirectory(at: other, withIntermediateDirectories: true)
    try! Data(repeating: 1, count: 20).write(to: nestedFolder.appendingPathComponent("one.JPG"))
    try! fm.createDirectory(at: root.appendingPathComponent("directory.JPG"), withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: root.appendingPathComponent("link.JPG"), withDestinationURL: nestedFolder.appendingPathComponent("one.JPG"))
    let photo = CameraPhoto(dir: "DCIM", file: "one.JPG", size: 20)
    let scanned = ImportedPhotoIndex.scan(folder: root, cancellation: Progress(totalUnitCount: 1))
    check(scanned.contains(photo) && !scanned.contains(CameraPhoto(dir: "DCIM", file: "directory.JPG"))
          && !scanned.contains(CameraPhoto(dir: "DCIM", file: "link.JPG")), "Recursive index includes files and skips directories and links")
    let cancelled = Progress(totalUnitCount: 1); cancelled.cancel()
    check(!ImportedPhotoIndex.scan(folder: root, cancellation: cancelled).contains(photo), "Cancelled scans do not enumerate")
    check(!ImportedPhotoIndex.scan(folder: nil, cancellation: Progress()).contains(photo), "Unconfigured folders have no matches")
    check(!ImportedPhotoIndex.scan(folder: root.appendingPathComponent("missing"), cancellation: Progress()).contains(photo), "Unavailable folders have no matches")

    let rig = BluetoothRig()
    try! rig.prefs.setFolder(root)
    let download = DownloadService(preferences: rig.prefs, cameraBase: fixtureURL, temporaryDirectory: testRoot)
    let model = BrowserModel(connection: rig.connection, download: download)
    waitFor("initial background import index") { model.isImported(photo) }
    rig.camera.result = .success([photo, CameraPhoto(dir: "DCIM", file: "new.JPG")])
    model.selectTarget(.bluetooth(rig.id)); model.primaryAction()
    waitFor("import test library") { model.photos.count == 2 && model.connection.isConnected }
    model.toggle(photo)
    try! fm.removeItem(at: nestedFolder.appendingPathComponent("one.JPG"))
    // An ordinary settings/status refresh must reuse the existing index.
    model.refresh()
    check(model.isImported(photo), "Unrelated refreshes and selection reuse the folder index")
    model.refresh(refreshImportedFiles: true)
    waitFor("explicit library refresh removes missing files") { !model.isImported(photo) }
    check(model.selected.contains(photo), "Index refresh preserves selection")
    try! Data(repeating: 1, count: 20).write(to: nestedFolder.appendingPathComponent("one.JPG"))
    // A verified new library forces a rescan even with the same folder.
    model.primaryAction(); model.primaryAction()
    waitFor("library reload rescans configured folder") { model.connection.isConnected && model.isImported(photo) }
    try! rig.prefs.setFolder(other)
    check(!model.isImported(photo), "Folder changes immediately clear previous-folder status")
    try! rig.prefs.setFolder(root); try! rig.prefs.setFolder(other)
    model.refresh(refreshImportedFiles: true)
    let settled = Date().addingTimeInterval(0.15)
    waitFor("superseded folder scans settle") { Date() >= settled }
    check(!model.isImported(photo), "Superseded scans cannot overwrite the current folder")
    rig.prefs.setFormat(.separate)
    model.requestDownload(["DCIM/new.JPG"])
    waitFor("separate import completes and refreshes status") {
        !download.isDownloading && model.isImported(CameraPhoto(dir: "DCIM", file: "new.JPG"))
    }
    check(model.importStatusHint(photo) == "On camera only" && model.importStatusHint(CameraPhoto(dir: "DCIM", file: "new.JPG")) == "Already downloaded",
          "Shared status hints describe both states")
    model.primaryAction()
    runNativeImportedPhotoTests()
    print("PASS: import index matching, recursive scan, metadata identity, refresh triggers, stale scans and post-import status")
}

@MainActor func runNativeImportedPhotoTests() {
    let rig = BluetoothRig()
    let loader = CameraImageLoader(transport: FakeImageTransport())
    let output = testRoot.appendingPathComponent("native-import-status")
    try! fm.createDirectory(at: output, withIntermediateDirectories: true)
    try! Data([1]).write(to: output.appendingPathComponent("one.JPG"))
    try! rig.prefs.setFolder(output)
    let download = DownloadService(preferences: rig.prefs, cameraBase: fixtureURL, temporaryDirectory: testRoot)
    let model = BrowserModel(connection: rig.connection, download: download, images: loader)
    let photos = [CameraPhoto(dir: "DCIM", file: "one.JPG", size: 1), CameraPhoto(dir: "DCIM", file: "two.JPG", size: 2)]
    rig.camera.result = .success(photos)
    model.selectTarget(.bluetooth(rig.id)); model.primaryAction()
    waitFor("native status library") { model.photos == photos && model.isImported(photos[0]) }
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 450),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NativeBrowserHostingView(model: model, images: loader, showSettings: {})
    window.contentView = host; window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    func items() -> [GalleryItemResponder] { descendants(host, of: GalleryItemResponder.self) }
    for list in [false, true] {
        model.listView = list
        waitFor("native status layout") {
            items().count == 2 && items().allSatisfy { $0.list == list && $0.importStatus.frame.width == 20
                && abs($0.importStatus.frame.midY - (list ? $0.bounds.midY : $0.checkbox.frame.midY)) < 1 }
        }
        for item in items() {
            let hint = model.importStatusHint(item.photo!)
            check(item.importStatus.image != nil, "Both status symbols exist")
            check(item.importStatus.accessibilityLabel() == hint && item.importStatus.accessibilityHelp() == hint,
                  "Both statuses expose accessible labels and hints")
            check(item.previewButton.toolTip == nil && item.importStatus.toolTip == nil,
                  "Child controls do not register overlapping tooltips")
            func hover(_ point: NSPoint) {
                let event = NSEvent.mouseEvent(with: .mouseMoved, location: item.convert(point, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0)!
                item.mouseMoved(with: event)
            }
            let icon = NSPoint(x: item.importStatus.frame.midX, y: item.importStatus.frame.midY)
            let name = NSPoint(x: list ? 130 : 50, y: list ? 30 : 130)
            let image = NSPoint(x: list ? 60 : 50, y: 30)
            // No pauses: switching regions must replace the hint immediately in both directions.
            for _ in 0..<3 {
                hover(icon); check(item.toolTip == hint, "Icon region shows only download status")
                hover(name); check(item.toolTip == item.photo?.path, "Name region shows only the filename/path")
                hover(icon); check(item.toolTip == hint, "Returning to the icon restores only its hint")
                hover(image); check(item.toolTip == nil, "Photo preview has no tooltip")
                hover(NSPoint(x: 2, y: 2)); check(item.toolTip == item.photo?.path, "Non-preview padding belongs to the name region")
                hover(NSPoint(x: -1, y: -1)); check(item.toolTip == nil, "Leaving the item clears its tooltip")
            }
            check(item.importStatus.frame.maxX <= item.bounds.maxX && item.importStatus.frame.minX > item.checkbox.frame.maxX,
                  "Import indicator stays at right edge without overlapping selection")
            let point = item.convert(NSPoint(x: item.importStatus.frame.midX, y: item.importStatus.frame.midY), to: item.superview)
            check(item.hitTest(point) === item.previewButton, "Status icon preserves the photo's pointer routing")
            item.previewButton.click(.command)
        }
        check(model.selected == Set(photos) && model.preview == nil, "Modified status-region clicks retain ordinary selection behavior")
        let labels = accessibleElements(host).compactMap { accessibilityText($0, "accessibilityLabel") }
        check(labels.contains("Already downloaded") && labels.contains("On camera only"), "Both status states appear in the accessibility tree")
        model.clearSelection()
    }
    model.primaryAction()
    print("PASS: native import icons, grid/list placement, both hints, accessibility and unchanged pointer selection")
}
