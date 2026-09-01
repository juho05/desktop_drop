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

  test('darwin drop reports copied files as promise items', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    await _invokePlatformMethod(
        const MethodCall('entered', <double>[1.0, 2.0]));
    await _invokePlatformMethod(const MethodCall('performOperation_darwin', [
      {
        'path': '/tmp/Drops/20260901_120000_000Z/0/note.txt',
        'apple-bookmark': null,
        'isDirectory': false,
        'fromPromise': true,
      },
      {
        'path': '/tmp/Drops/20260901_120000_000Z/1/album',
        'apple-bookmark': null,
        'isDirectory': true,
        'fromPromise': true,
      },
    ]));

    expect(events.first, isA<DropEnterEvent>());
    final event = events.last as DropDoneEvent;
    expect(event.location, const Offset(1, 2));
    expect(event.files, hasLength(2));

    final file = event.files.first;
    expect(file, isA<DropItemFile>());
    expect(file.path, '/tmp/Drops/20260901_120000_000Z/0/note.txt');
    expect(file.fromPromise, isTrue);
    expect(file.extraAppleBookmark, isNull);

    final directory = event.files.last;
    expect(directory, isA<DropItemDirectory>());
    expect(directory.path, '/tmp/Drops/20260901_120000_000Z/1/album');
  });

  test('the legacy macOS operation name is still accepted', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    // Emitted by native builds from before the shared darwin implementation.
    await _invokePlatformMethod(const MethodCall('performOperation_macos', [
      {
        'path': '/Users/someone/Documents/report.pdf',
        'apple-bookmark': null,
        'isDirectory': false,
        'fromPromise': false,
      },
    ]));

    final event = events.single as DropDoneEvent;
    expect(event.files.single.path, '/Users/someone/Documents/report.pdf');
    expect(event.files.single.fromPromise, isFalse);
  });

  test('a drop that resolved no items reports an empty done event', () async {
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(
        () => DesktopDrop.instance.removeRawDropEventListener(listener));

    await _invokePlatformMethod(const MethodCall('performOperation_darwin', []));

    final event = events.single as DropDoneEvent;
    expect(event.files, isEmpty);
  });
}
