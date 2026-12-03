import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/profiles.dart';
import 'package:vne_client/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vne/engine'), (
          call,
        ) async {
          if (call.method == 'status')
            return jsonEncode({'ok': true, 'status': 'stopped'});
          if (call.method == 'load') return null;
          return true;
        });
  });
  testWidgets('phone navigation and empty profile import remain usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      VneApp(
        catalog: const ServerCatalog([]),
        settings: VpnSettings()..animation = 'off',
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('VPN ОТКЛЮЧЕН'), findsOneWidget);
    await tester.tap(find.text('Серверы').last);
    await tester.pump();
    expect(find.text('Добавить профиль'), findsOneWidget);
    await tester.tap(find.text('Добавить профиль'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Добавить VPN-профиль'), findsOneWidget);
    await tester.tap(find.text('Добавить').last);
    await tester.pump();
    expect(find.text('Вставьте ссылку подключения'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Разделение').last);
    await tester.pump();
    expect(find.text('Раздельное туннелирование'), findsOneWidget);
    await tester.tap(find.text('Диагностика').last);
    await tester.pump();
    expect(find.text('Kill Switch'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
