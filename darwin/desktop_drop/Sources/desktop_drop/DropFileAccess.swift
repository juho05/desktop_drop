import Foundation

/// Diagnostics for the parts of a drop that cannot be reported to Dart.
///
/// An item that fails to load or copy is left out of `performOperation`, so
/// the drop looks smaller than it was; `NSLog` puts the reason in the device
/// console where it can be found after the fact.
enum DropLog {
  static func warn(_ message: String) {
    NSLog("desktop_drop: %@", message)
  }
}

/// Where items handed over as bytes are written: macOS file promises, and
/// every item dropped on iOS.
enum DropDestination {
  /// Create a per-drop destination directory, so that separate drops of the
  /// same file name cannot collide.
  static func makeUnique() -> URL {
    let fileManager = FileManager.default
    let base = fileManager.temporaryDirectory
      .appendingPathComponent("Drops", isDirectory: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd_HHmmss_SSS'Z'"
    let stamp = formatter.string(from: Date())
    try? fileManager.createDirectory(at: base, withIntermediateDirectories: true)

    // The stamp is only millisecond-precise, so two drops can land on the same
    // one. Each directory is created exclusively and uniquified until it is
    // ours: sharing one would let the second drop's items overwrite the
    // first's, which then get reported as missing.
    for attempt in 0..<32 {
      let name = attempt == 0 ? stamp : "\(stamp)_\(attempt)"
      let destination = base.appendingPathComponent(name, isDirectory: true)
      if (try? fileManager.createDirectory(
        at: destination, withIntermediateDirectories: false, attributes: nil)) != nil
      {
        return destination
      }
    }

    let fallback = base.appendingPathComponent("\(stamp)_\(UUID().uuidString)", isDirectory: true)
    try? fileManager.createDirectory(at: fallback, withIntermediateDirectories: true, attributes: nil)
    return fallback
  }
}

/// Resolution of the bookmarks handed to Dart in `DroppedItem.bookmark`.
enum SecurityScopedBookmark {
  /// Resolve bookmark [data] previously created for a dropped item.
  ///
  /// Returns `nil` for data that is not a valid bookmark, which is what a
  /// non-macOS caller always sees: iOS never issues one.
  static func resolve(_ data: Data) -> URL? {
    var isStale = false
    // `.withSecurityScope` is a macOS-only option; on iOS a bookmark created
    // from a security-scoped URL already resolves as one.
    #if os(macOS)
      let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
      let options: URL.BookmarkResolutionOptions = []
    #endif
    return try? URL(
      resolvingBookmarkData: data, options: options, relativeTo: nil,
      bookmarkDataIsStale: &isStale)
  }
}
