// Shared by the iOS and macOS implementations: only the Flutter module import
// differs between the two platforms.
#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif

import Foundation

/// Plugin entry point for both Apple platforms.
///
/// Everything that talks to Dart lives here and in `DropChannel`. The drag
/// APIs themselves have nothing in common — macOS receives drags through an
/// `NSView` acting as an `NSDraggingDestination`, iOS through a
/// `UIDropInteraction` — so each platform contributes its own `attach(to:)`
/// in `DesktopDropPlugin+macOS.swift` / `DesktopDropPlugin+iOS.swift`.
public class DesktopDropPlugin: NSObject, FlutterPlugin {
  let channel: DropChannel

  /// Keeps the platform drop handler alive: UIKit holds an interaction's
  /// delegate weakly, and the plugin is the only owner of it.
  var attachment: AnyObject?

  init(channel: DropChannel) {
    self.channel = channel
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    // The registrar's messenger is a method on iOS and a property on macOS.
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif

    let methodChannel = FlutterMethodChannel(name: DropChannel.name, binaryMessenger: messenger)
    let instance = DesktopDropPlugin(channel: DropChannel(methodChannel))
    registrar.addMethodCallDelegate(instance, channel: methodChannel)
    instance.attach(to: registrar)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startAccessingSecurityScopedResource":
      // Items copied into the app container — macOS file promises, and every
      // iOS drop — carry no bookmark and need no unlocking. Dart skips the
      // call for those, and an unresolvable bookmark reports no access here.
      guard let url = Self.bookmarkedURL(from: call.arguments) else {
        result(false)
        return
      }
      result(url.startAccessingSecurityScopedResource())
    case "stopAccessingSecurityScopedResource":
      Self.bookmarkedURL(from: call.arguments)?.stopAccessingSecurityScopedResource()
      result(true)
    case "clearReceivingCache":
      // Drops the app is done with: the copies of promised items, and on iOS
      // of every item. Items reported in place stay where the user keeps them.
      DropDestination.clear { result(nil) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func bookmarkedURL(from arguments: Any?) -> URL? {
    guard let arguments = arguments as? [String: Any],
      let bookmark = arguments["apple-bookmark"] as? FlutterStandardTypedData
    else { return nil }
    return SecurityScopedBookmark.resolve(bookmark.data)
  }
}
