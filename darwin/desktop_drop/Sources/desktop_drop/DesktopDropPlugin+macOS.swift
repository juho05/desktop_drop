// macOS half of the shared darwin source tree: drags arrive through an
// `NSView` registered as an `NSDraggingDestination`.
#if os(macOS)

import Cocoa
import FlutterMacOS

extension DesktopDropPlugin {
  func attach(to registrar: FlutterPluginRegistrar) {
    guard let flutterView = registrar.view,
      let flutterWindow = flutterView.window,
      let viewController = findFlutterViewController(flutterWindow.contentViewController)
    else { return }

    let target = DropTarget(frame: viewController.view.bounds, channel: channel)
    target.autoresizingMask = [.width, .height]

    // Register for all relevant types (promises, URLs, and legacy filename arrays)
    var types = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    types.append(.fileURL)  // public.file-url
    types.append(NSPasteboard.PasteboardType("NSFilenamesPboardType"))  // legacy multi-file array
    target.registerForDraggedTypes(types)

    viewController.view.addSubview(target)
    attachment = target
  }
}

private func findFlutterViewController(_ viewController: NSViewController?) -> FlutterViewController? {
  guard let vc = viewController else {
    return nil
  }
  if let fvc = vc as? FlutterViewController {
    return fvc
  }
  for child in vc.children {
    let fvc = findFlutterViewController(child)
    if fvc != nil {
      return fvc
    }
  }
  return nil
}

class DropTarget: NSView {
  private let channel: DropChannel
  private let itemsLock = NSLock()

  init(frame frameRect: NSRect, channel: DropChannel) {
    self.channel = channel
    super.init(frame: frameRect)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    channel.entered(at: convertPoint(sender.draggingLocation))
    return .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    channel.updated(at: convertPoint(sender.draggingLocation))
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    channel.exited()
  }

  /// Queue used for reading and writing file promises.
  private lazy var workQueue: OperationQueue = {
    let providerQueue = OperationQueue()
    providerQueue.qualityOfService = .userInitiated
    return providerQueue
  }()

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let pb = sender.draggingPasteboard
    let dest = DropDestination.makeUnique()
    var items: [DroppedItem] = []
    var seen = Set<String>()
    var promised = 0
    let group = DispatchGroup()

    func push(url: URL, fromPromise: Bool) {
      let path = url.path
      itemsLock.lock(); defer { itemsLock.unlock() }

      // de-dupe safely under lock
      if !seen.insert(path).inserted { return }

      let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
      let isDirectory: Bool = values?.isDirectory ?? false

      // Only create a security-scoped bookmark for items outside our container.
      let bundleID = Bundle.main.bundleIdentifier ?? ""
      let containerRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/\(bundleID)", isDirectory: true)
        .path
      let tmpPath = FileManager.default.temporaryDirectory.path
      let isInsideContainer = path.hasPrefix(containerRoot) || path.hasPrefix(tmpPath)

      let bookmark: Data?
      if isInsideContainer {
        bookmark = nil
      } else {
        bookmark = try? url.bookmarkData(
          options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
      }
      items.append(
        DroppedItem(
          path: path,
          isDirectory: isDirectory,
          bookmark: bookmark,
          fromPromise: fromPromise
        ))
    }

    // Prefer real file URLs if they exist; only fall back to promises
    let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    let legacyList = (pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String]) ?? []

    if !urls.isEmpty || !legacyList.isEmpty {
      // 1) Modern file URLs
      urls.forEach { push(url: $0, fromPromise: false) }
      // 2) Legacy filename array used by some apps
      legacyList.forEach { push(url: URL(fileURLWithPath: $0), fromPromise: false) }
    } else {
      // 3) Handle file promises (e.g., VS Code, browsers, Mail)
      if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
         !receivers.isEmpty {
        // One receiver can carry several promised files, and its completion
        // handler runs once per file.
        promised = receivers.reduce(0) { $0 + $1.fileNames.count }
        for (index, r) in receivers.enumerated() {
          group.enter()
          r.receivePromisedFiles(atDestination: dest, options: [:], operationQueue: self.workQueue) { url, error in
            defer { group.leave() }
            if let error = error {
              DropLog.warn("failed to receive promised item \(index): \(error)")
              return
            }
            push(url: url, fromPromise: true)
          }
        }
      }
    }

    let promisedCount = promised
    group.notify(queue: .main) {
      self.itemsLock.lock()
      let resolved = items
      self.itemsLock.unlock()
      if resolved.count < promisedCount {
        DropLog.warn(
          "reporting \(resolved.count) of \(promisedCount) promised item(s); "
            + "the rest could not be received")
      }
      self.channel.performOperation(resolved)
    }
    return true
  }

  /// Flip the AppKit location into Flutter's top-left origin.
  func convertPoint(_ location: NSPoint) -> CGPoint {
    return CGPoint(x: location.x, y: bounds.height - location.y)
  }
}

#endif
