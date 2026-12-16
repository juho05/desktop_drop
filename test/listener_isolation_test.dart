import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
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

  test('a throwing listener does not keep the event from later ones', () async {
    final errors = <FlutterErrorDetails>[];
    final onError = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = onError);

    void failing(DropEvent event) => throw StateError('broken listener');
    final events = <DropEvent>[];
    void listener(DropEvent event) => events.add(event);
    DesktopDrop.instance.addRawDropEventListener(failing);
    DesktopDrop.instance.addRawDropEventListener(listener);
    addTearDown(() {
      DesktopDrop.instance.removeRawDropEventListener(failing);
      DesktopDrop.instance.removeRawDropEventListener(listener);
    });

    await _invokePlatformMethod(
      const MethodCall('entered', <double>[1.0, 2.0]),
    );

    expect(events.single, isA<DropEnterEvent>());
    expect(errors.single.exception, isA<StateError>());
  });

  testWidgets('a target on a page that was never laid out is skipped', (
    tester,
  ) async {
    final entered = <String>[];
    Widget target(String name) => DropTarget(
      onDragEntered: (_) => entered.add(name),
      child: const SizedBox.expand(),
    );

    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        builder: (context, _) => Navigator(
          pages: [
            const _Page(child: SizedBox.expand()),
            _Page(child: target('hidden')),
            _Page(child: target('top')),
          ],
          onDidRemovePage: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _invokePlatformMethod(
      const MethodCall('entered', <double>[100.0, 100.0]),
    );
    await tester.pump();

    expect(entered, ['top']);
    expect(tester.takeException(), isNull);
  });
}

class _Page extends Page<void> {
  const _Page({required this.child});

  final Widget child;

  @override
  Route<void> createRoute(BuildContext context) => PageRouteBuilder<void>(
    settings: this,
    pageBuilder: (_, _, _) => child,
  );
}
