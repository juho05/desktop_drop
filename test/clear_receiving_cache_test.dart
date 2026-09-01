import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('desktop_drop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    DesktopDrop.instance.init();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('clearing the cache asks the platform to delete its copies', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });

    await DesktopDrop.instance.clearReceivingCache();

    expect(calls.single.method, 'clearReceivingCache');
  });

  test('clearing the cache is a no-op where no plugin implements it', () async {
    // Linux and Windows answer every call with `notImplemented`, which reaches
    // Dart as a MissingPluginException; a stale native build does the same.
    messenger.setMockMethodCallHandler(channel, null);

    await expectLater(DesktopDrop.instance.clearReceivingCache(), completes);
  });

  test('a platform failure to delete is reported to the caller', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'error', message: 'permission denied');
    });

    await expectLater(
      DesktopDrop.instance.clearReceivingCache(),
      throwsA(isA<PlatformException>()),
    );
  });
}
