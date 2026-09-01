import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _invokePlatformMethod(MethodCall call) async {
  final codec = const StandardMethodCodec();
  final completer = Completer<ByteData?>();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
    'desktop_drop',
    codec.encodeMethodCall(call),
    completer.complete,
  );
  await completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    DesktopDrop.instance.init();
  });

  test('android drop reports copied content as promise items', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    await _invokePlatformMethod(
        const MethodCall('entered', <double>[1.0, 2.0]));
    await _invokePlatformMethod(const MethodCall('performOperation_android', [
      {
        'path': '/data/user/0/app/cache/Drops/20260901_120000_000Z/0/note.txt',
        'isDirectory': false,
        'fromPromise': true,
      },
      {
        'path': '/storage/emulated/0/Download/report.pdf',
        'isDirectory': false,
        'fromPromise': false,
      },
    ]));

    expect(events.first, isA<DropEnterEvent>());
    final event = events.last as DropDoneEvent;
    expect(event.location, const Offset(1, 2));
    expect(event.files, hasLength(2));

    // A content:// URI was copied into the cache directory.
    final copied = event.files.first;
    expect(copied, isA<DropItemFile>());
    expect(copied.path,
        '/data/user/0/app/cache/Drops/20260901_120000_000Z/0/note.txt');
    expect(copied.fromPromise, isTrue);
    expect(copied.extraAppleBookmark, isNull);

    // A file:// URI was passed through in place.
    final inPlace = event.files.last;
    expect(inPlace, isA<DropItemFile>());
    expect(inPlace.path, '/storage/emulated/0/Download/report.pdf');
    expect(inPlace.fromPromise, isFalse);
  });

  test('android reports a dropped directory as a directory item', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    await _invokePlatformMethod(const MethodCall('performOperation_android', [
      {
        'path': '/storage/emulated/0/Download/album',
        'isDirectory': true,
        'fromPromise': false,
      },
    ]));

    final event = events.single as DropDoneEvent;
    expect(event.files.single, isA<DropItemDirectory>());
    expect(event.files.single.path, '/storage/emulated/0/Download/album');
  });

  test('a drop whose items could not be read reports an empty done event',
      () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    await _invokePlatformMethod(
        const MethodCall('performOperation_android', []));

    final event = events.single as DropDoneEvent;
    expect(event.files, isEmpty);
  });

  test('the legacy android operation name is still accepted', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    // Emitted by native builds from before dropped content was copied, and by
    // Windows, which reports real paths.
    await _invokePlatformMethod(const MethodCall('performOperation', [
      r'C:\Users\someone\Documents\report.pdf',
    ]));

    final event = events.single as DropDoneEvent;
    expect(event.files.single.path, r'C:\Users\someone\Documents\report.pdf');
    expect(event.files.single.fromPromise, isFalse);
  });
}
