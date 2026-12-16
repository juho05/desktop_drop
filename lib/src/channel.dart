import 'dart:convert';

import 'package:desktop_drop/src/drop_item.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:universal_platform/universal_platform.dart';

import 'events.dart';
import 'web_drop_item.dart';

typedef RawDropListener = void Function(DropEvent);

class DesktopDrop {
  static const MethodChannel _channel = MethodChannel('desktop_drop');

  DesktopDrop._();

  static final instance = DesktopDrop._();

  final _listeners = <RawDropListener>{};

  var _inited = false;

  Offset? _offset;

  void init() {
    if (_inited) {
      return;
    }
    _inited = true;
    _channel.setMethodCallHandler((call) async {
      try {
        return await _handleMethodChannel(call);
      } catch (e, s) {
        debugPrint('_handleMethodChannel: $e $s');
      }
    });
  }

  /// macOS: Attempt to start security-scoped access for a bookmarked URL.
  ///
  /// Pass the [DropItem.extraAppleBookmark] bytes from a dropped file that
  /// originated outside the app container. Returns `true` if access began.
  ///
  /// If [bookmark] is empty, this function returns `false` and does not
  /// invoke the platform call. Promise files written under your container do
  /// not require security-scoped access, which is also why this is a no-op on
  /// iOS/iPadOS, where every dropped item is copied into your container.
  Future<bool> startAccessingSecurityScopedResource(
      {required Uint8List bookmark}) async {
    if (bookmark.isEmpty) return false;
    Map<String, dynamic> resultMap = {};
    resultMap["apple-bookmark"] = bookmark;
    final bool? result = await _channel.invokeMethod(
        "startAccessingSecurityScopedResource", resultMap);
    if (result == null) return false;
    return result;
  }

  /// macOS: Stop security-scoped access previously started.
  ///
  /// If [bookmark] is empty, this function returns `true` and does not
  /// invoke the platform call, acting as a no-op.
  Future<bool> stopAccessingSecurityScopedResource(
      {required Uint8List bookmark}) async {
    if (bookmark.isEmpty) return true;
    Map<String, dynamic> resultMap = {};
    resultMap["apple-bookmark"] = bookmark;
    final bool result = await _channel.invokeMethod(
        "stopAccessingSecurityScopedResource", resultMap);
    return result;
  }

  /// Delete the copies the plugin made of received content.
  ///
  /// Android, iOS/iPadOS and macOS hand part of a drop over as bytes instead
  /// of as a path the app can already read, so those items are written into a
  /// `Drops` folder below the app's cache directory (Android) or temporary
  /// directory (Apple platforms) and reported from there: they are the items
  /// with [DropItem.fromPromise] set. Nothing removes them again, because only
  /// the app knows when it is done reading them, so call this once the files
  /// are no longer in use.
  ///
  /// Only that folder is deleted. Items dropped in place — a Finder drag on
  /// macOS, a `file://` URI on Android, every drop on Linux and Windows — are
  /// the user's own files and are never touched, and on a platform without a
  /// receiving cache this is a no-op.
  ///
  /// Clear the cache while no drop is in flight: an item still being copied
  /// when the cache is cleared can be reported with a path that is already
  /// gone.
  Future<void> clearReceivingCache() async {
    // Web keeps a dropped file's bytes in memory rather than on disk, and its
    // channel answers every call with an 'Unimplemented' PlatformException.
    if (UniversalPlatform.isWeb) return;
    try {
      await _channel.invokeMethod<void>("clearReceivingCache");
    } on MissingPluginException {
      // Linux and Windows report the user's own paths and implement no method
      // calls at all. A native build older than this method lands here too.
    }
  }

  Future<void> _handleMethodChannel(MethodCall call) async {
    switch (call.method) {
      case "entered":
        final position = (call.arguments as List).cast<double>();
        _offset = Offset(position[0], position[1]);
        _notifyEvent(DropEnterEvent(location: _offset!));
        break;
      case "updated":
        if (_offset == null && UniversalPlatform.isLinux) {
          final position = (call.arguments as List).cast<double>();
          _offset = Offset(position[0], position[1]);
          _notifyEvent(DropEnterEvent(location: _offset!));
          return;
        }
        final position = (call.arguments as List).cast<double>();
        _offset = Offset(position[0], position[1]);
        _notifyEvent(DropUpdateEvent(location: _offset!));
        break;
      case "exited":
        _notifyEvent(DropExitEvent(location: _offset ?? Offset.zero));
        _offset = null;
        break;
      // Windows, and Android builds from before dropped content was copied
      // into the cache directory.
      case "performOperation":
        final paths = (call.arguments as List).cast<String>();
        _notifyEvent(
          DropDoneEvent(
            location: _offset ?? Offset.zero,
            files: paths.map((e) => DropItemFile(e)).toList(),
          ),
        );
        _offset = null;
        break;
      case "performOperation_android":
        final items = (call.arguments as List).cast<Map>();
        _notifyEvent(
          DropDoneEvent(
            location: _offset ?? Offset.zero,
            files: items.map((raw) {
              final path = raw["path"] as String;
              final isDir = (raw["isDirectory"] as bool?) ?? false;
              final fromPromise = (raw["fromPromise"] as bool?) ?? false;
              if (isDir) {
                return DropItemDirectory(
                  path,
                  const [],
                  fromPromise: fromPromise,
                );
              }
              return DropItemFile(path, fromPromise: fromPromise);
            }).toList(),
          ),
        );
        _offset = null;
        break;
      // iOS and macOS share one native implementation. The macOS-only name it
      // replaced is still accepted, so a stale native build keeps working.
      case "performOperation_darwin":
      case "performOperation_macos":
        final items = (call.arguments as List).cast<Map>();
        _notifyEvent(
          DropDoneEvent(
            location: _offset ?? Offset.zero,
            files: items.map((raw) {
              final path = raw["path"] as String;
              final bookmark = raw["apple-bookmark"] as Uint8List?;
              final isDir = (raw["isDirectory"] as bool?) ?? false;
              final fromPromise = (raw["fromPromise"] as bool?) ?? false;
              if (isDir) {
                return DropItemDirectory(
                  path,
                  const [],
                  extraAppleBookmark: bookmark,
                  fromPromise: fromPromise,
                );
              }
              return DropItemFile(
                path,
                extraAppleBookmark: bookmark,
                fromPromise: fromPromise,
              );
            }).toList(),
          ),
        );
        _offset = null;
        break;

      case "performOperation_linux":
        // gtk notify 'exit' before 'performOperation'.
        final text = (call.arguments as List<dynamic>)[0] as String;
        final offset = ((call.arguments as List<dynamic>)[1] as List<dynamic>)
            .cast<double>();
        final paths = const LineSplitter()
            .convert(text)
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .map((e) {
          try {
            // KDE sends bare absolute paths instead of file:// URIs.
            if (e.startsWith('/')) {
              return e;
            }
            final uri = Uri.tryParse(e);
            if (uri == null || !uri.hasScheme) {
              return '';
            }
            if (uri.scheme == 'file') {
              return uri.toFilePath();
            }
            // smb://, http://, etc. keep as-is
            return e;
          } catch (error, stacktrace) {
            debugPrint('failed to parse linux path: $error $stacktrace');
          }
          return '';
        }).where((e) => e.isNotEmpty);
        _notifyEvent(DropDoneEvent(
          location: Offset(offset[0], offset[1]),
          files: paths.map((e) => DropItemFile(e)).toList(),
          rawText: text,
        ));
        _offset = null;
        break;
      case "performOperation_portal":
        // The transfer key is resolved natively, before the drop handler
        // returns, because the drag source stops the transfer right after.
        final portalArgs = call.arguments as List<dynamic>;
        final portalPaths = (portalArgs[0] as List<dynamic>).cast<String>();
        final portalOffset = (portalArgs[1] as List<dynamic>).cast<double>();
        _notifyEvent(DropDoneEvent(
          location: Offset(portalOffset[0], portalOffset[1]),
          files: portalPaths.map((e) => DropItemFile(e)).toList(),
          rawText: portalArgs.length > 2 ? portalArgs[2] as String? : null,
        ));
        _offset = null;
        break;
      case "performOperation_web":
        final results = (call.arguments as List)
            .cast<Map>()
            .map((e) => WebDropItem.fromJson(e.cast<String, dynamic>()))
            .map((e) => e.toDropItem())
            .toList();
        _notifyEvent(
          DropDoneEvent(location: _offset ?? Offset.zero, files: results),
        );
        _offset = null;
        break;
      default:
        throw UnimplementedError('${call.method} not implement.');
    }
  }

  // One failing listener must not keep the event from the others.
  void _notifyEvent(DropEvent event) {
    for (final listener in _listeners.toList()) {
      if (!_listeners.contains(listener)) continue;
      try {
        listener(event);
      } catch (e, s) {
        FlutterError.reportError(FlutterErrorDetails(
          exception: e,
          stack: s,
          library: 'desktop_drop',
          context: ErrorDescription('while notifying a drop event listener'),
        ));
      }
    }
  }

  void addRawDropEventListener(RawDropListener listener) {
    assert(!_listeners.contains(listener));
    _listeners.add(listener);
  }

  void removeRawDropEventListener(RawDropListener listener) {
    assert(_listeners.contains(listener));
    _listeners.remove(listener);
  }
}
