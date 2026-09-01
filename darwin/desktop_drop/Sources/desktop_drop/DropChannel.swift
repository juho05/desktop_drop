// Shared by the iOS and macOS implementations: only the Flutter module import
// differs between the two platforms.
#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif

import CoreGraphics
import Foundation

/// The `desktop_drop` method channel, as understood by `lib/src/channel.dart`.
///
/// Both platform implementations report through this type so the two of them
/// cannot drift apart in what they send to Dart.
final class DropChannel {
  /// Must match the channel name used by `DesktopDrop` on the Dart side.
  static let name = "desktop_drop"

  private let channel: FlutterMethodChannel

  init(_ channel: FlutterMethodChannel) {
    self.channel = channel
  }

  /// A drag entered the Flutter view, at [point] in Flutter's logical
  /// coordinate space (origin top-left).
  func entered(at point: CGPoint) {
    channel.invokeMethod("entered", arguments: [point.x, point.y])
  }

  /// A drag moved inside the Flutter view.
  func updated(at point: CGPoint) {
    channel.invokeMethod("updated", arguments: [point.x, point.y])
  }

  /// A drag left the Flutter view, or ended without dropping anything.
  func exited() {
    channel.invokeMethod("exited", arguments: nil)
  }

  /// A drop completed and its items have been resolved to paths.
  func performOperation(_ items: [DroppedItem]) {
    channel.invokeMethod("performOperation_darwin", arguments: items.map { $0.asArguments })
  }
}

/// One dropped item, in the shape `lib/src/channel.dart` decodes.
struct DroppedItem {
  let path: String

  let isDirectory: Bool

  /// Security-scoped bookmark for items that live outside the app container.
  ///
  /// macOS only: iOS copies every dropped item into the container, where no
  /// bookmark is needed.
  let bookmark: Data?

  /// True when the item's bytes were written into the app's temporary Drops
  /// folder instead of being referenced in place — macOS file promises, and
  /// every drop on iOS.
  let fromPromise: Bool

  var asArguments: [String: Any] {
    let bookmarkArgument: Any
    if let bookmark = bookmark {
      bookmarkArgument = bookmark
    } else {
      bookmarkArgument = NSNull()
    }
    return [
      "path": path,
      "apple-bookmark": bookmarkArgument,
      "isDirectory": isDirectory,
      "fromPromise": fromPromise,
    ]
  }
}
