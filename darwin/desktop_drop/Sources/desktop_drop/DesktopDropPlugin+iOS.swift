// iOS/iPadOS half of the shared darwin source tree: drags arrive through a
// `UIDropInteraction` installed on the Flutter view.
#if os(iOS)

import Flutter
import UIKit
import UniformTypeIdentifiers

extension DesktopDropPlugin {
  func attach(to registrar: FlutterPluginRegistrar) {
    let coordinator = DropInteractionCoordinator(channel: channel, registrar: registrar)
    attachment = coordinator
    coordinator.start()
  }
}

/// Reports the drag sessions of a `UIDropInteraction` on the Flutter view.
///
/// iOS never hands out the source document, so every dropped item is
/// materialized into a per-drop folder inside the app's temporary directory,
/// which is why items are reported with `fromPromise: true` and without a
/// security-scoped bookmark.
final class DropInteractionCoordinator: NSObject {
  private let channel: DropChannel

  /// The registrar this plugin was registered with, asked for its view
  /// controller on every attach attempt so that an app running several engines
  /// attaches each plugin instance to its own Flutter view.
  ///
  /// Held weakly: the engine owns the registrar, which owns the plugin, which
  /// owns this coordinator.
  private weak var registrar: (any FlutterPluginRegistrar)?

  private var interaction: UIDropInteraction?
  private weak var attachedView: UIView?
  private var attachRetryCount = 0
  private var isRetryScheduled = false

  /// Whether the running drag session is currently over the Flutter view.
  private var isInside = false
  /// Whether the running drag session was concluded by a drop we handled.
  private var didPerformDrop = false

  init(channel: DropChannel, registrar: FlutterPluginRegistrar) {
    self.channel = channel
    self.registrar = registrar
    super.init()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - Attaching to the Flutter view

  /// Plugins are registered before the window scene exists, so the drop
  /// interaction is installed as soon as the engine has a view, and moved
  /// along if Flutter is later hosted by a different one.
  func start() {
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(reattach),
      name: UIWindow.didBecomeVisibleNotification, object: nil)
    center.addObserver(
      self, selector: #selector(reattach),
      name: UIScene.didActivateNotification, object: nil)
    center.addObserver(
      self, selector: #selector(reattach),
      name: UIApplication.didBecomeActiveNotification, object: nil)

    if Thread.isMainThread {
      reattach()
    } else {
      DispatchQueue.main.async { self.reattach() }
    }
  }

  /// Each notification is a fresh chance for the view to show up, so it also
  /// restores the retry budget an earlier attempt may have spent.
  @objc private func reattach() {
    attachRetryCount = 0
    attachIfNeeded()
  }

  @objc private func attachIfNeeded() {
    guard let view = flutterView() else {
      scheduleAttachRetry()
      return
    }
    attachRetryCount = 0
    if attachedView === view, interaction != nil {
      return
    }
    if let previous = interaction {
      attachedView?.removeInteraction(previous)
    }
    let dropInteraction = UIDropInteraction(delegate: self)
    view.addInteraction(dropInteraction)
    interaction = dropInteraction
    attachedView = view
  }

  private func scheduleAttachRetry() {
    // The view controller is normally up within a frame or two; give it a
    // second before leaving it to the notifications above, and keep at most
    // one retry in flight so repeated notifications cannot pile them up.
    guard !isRetryScheduled, attachRetryCount < 20 else { return }
    attachRetryCount += 1
    isRetryScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
      self.isRetryScheduled = false
      self.attachIfNeeded()
    }
  }

  /// The view showing this plugin's engine, or `nil` while there is none —
  /// before the view controller is up, or in a headless engine.
  private func flutterView() -> UIView? {
    return registrar?.viewController?.viewIfLoaded
  }
}

// MARK: - UIDropInteractionDelegate

extension DropInteractionCoordinator: UIDropInteractionDelegate {
  func dropInteraction(
    _ interaction: UIDropInteraction, canHandle session: UIDropSession
  ) -> Bool {
    return session.items.contains {
      $0.itemProvider.hasItemConformingToTypeIdentifier(UTType.item.identifier)
    }
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession
  ) {
    isInside = true
    didPerformDrop = false
    channel.entered(at: location(of: session))
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    channel.updated(at: location(of: session))
    return UIDropProposal(operation: .copy)
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidExit session: UIDropSession
  ) {
    isInside = false
    channel.exited()
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession
  ) {
    // A cancelled drag never reports a drop, so the Dart side is told the
    // pointer left. After a drop, `performOperation` clears the state instead.
    if isInside && !didPerformDrop {
      channel.exited()
    }
    isInside = false
    didPerformDrop = false
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, performDrop session: UIDropSession
  ) {
    didPerformDrop = true

    let destination = DropDestination.makeUnique()
    let group = DispatchGroup()
    let lock = NSLock()
    // Items load concurrently; the index restores the drop order afterwards.
    var items: [(index: Int, item: DroppedItem)] = []
    var requested = 0

    for (index, dropItem) in session.items.enumerated() {
      let provider = dropItem.itemProvider
      guard provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) else {
        continue
      }
      requested += 1
      group.enter()
      provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.item.identifier) {
        url, isInPlace, error in
        defer { group.leave() }
        if let error = error {
          DropLog.warn("failed to load dropped item \(index): \(error)")
          return
        }
        guard let url = url else {
          DropLog.warn("dropped item \(index) provided no file representation")
          return
        }

        // In-place URLs point at the source document and need to be unlocked;
        // the alternative is a temporary copy which the system deletes as soon
        // as this handler returns. Either way, copy before returning.
        let scoped = isInPlace && url.startAccessingSecurityScopedResource()
        defer {
          if scoped { url.stopAccessingSecurityScopedResource() }
        }

        guard
          let copied = Self.copy(
            url, isInPlace: isInPlace, into: destination, index: index,
            suggestedName: provider.suggestedName)
        else { return }

        let values = try? copied.resourceValues(forKeys: [.isDirectoryKey])
        let item = DroppedItem(
          path: copied.path,
          isDirectory: values?.isDirectory ?? false,
          bookmark: nil,
          fromPromise: true
        )
        lock.lock()
        items.append((index: index, item: item))
        lock.unlock()
      }
    }

    let requestedCount = requested
    group.notify(queue: .main) {
      lock.lock()
      let resolved = items.sorted { $0.index < $1.index }.map { $0.item }
      lock.unlock()
      if resolved.count < requestedCount {
        DropLog.warn(
          "reporting \(resolved.count) of \(requestedCount) dropped item(s); "
            + "the rest could not be read")
      }
      self.channel.performOperation(resolved)
    }
  }

  /// Location of the drag in Flutter's logical coordinate space.
  private func location(of session: UIDropSession) -> CGPoint {
    guard let view = attachedView else { return .zero }
    return session.location(in: view)
  }

  /// Copy a dropped item into its own numbered folder below [destination], so
  /// that items sharing a filename don't overwrite each other.
  private static func copy(
    _ source: URL, isInPlace: Bool, into destination: URL, index: Int, suggestedName: String?
  ) -> URL? {
    let fileManager = FileManager.default
    let folder = destination.appendingPathComponent("\(index)", isDirectory: true)
    let target = folder.appendingPathComponent(
      name(for: source, isInPlace: isInPlace, suggestedName: suggestedName))
    do {
      try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
      try fileManager.copyItem(at: source, to: target)
      return target
    } catch {
      DropLog.warn("failed to copy dropped item \(index): \(error)")
      return nil
    }
  }

  /// The name to report a dropped item under.
  ///
  /// An in-place URL is the source document itself, so its own name is the one
  /// the user knows it by. A copy is not: `NSItemProvider` writes it to a
  /// scratch file named `.com.apple.Foundation.NSItemProvider.XXXXXX.txt`, so
  /// the provider's suggested name is preferred there and only the extension
  /// is taken from the scratch file.
  private static func name(for source: URL, isInPlace: Bool, suggestedName: String?) -> String {
    if !isInPlace, let suggested = suggestedName.map(sanitized), !suggested.isEmpty {
      let representationExtension = source.pathExtension
      let suggestedExtension = (suggested as NSString).pathExtension
      if !representationExtension.isEmpty,
        suggestedExtension.caseInsensitiveCompare(representationExtension) != .orderedSame
      {
        return "\(suggested).\(representationExtension)"
      }
      return suggested
    }
    let name = sanitized(source.lastPathComponent)
    return name.isEmpty ? UUID().uuidString : name
  }

  /// Reduce a name chosen by another app to a single visible path component.
  ///
  /// The name is untrusted: separators would let it escape the drop folder,
  /// and a leading dot would hide the file from the app that receives it.
  private static func sanitized(_ name: String) -> String {
    var name = name.replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    while name.hasPrefix(".") {
      name.removeFirst()
    }
    return name
  }
}

#endif
