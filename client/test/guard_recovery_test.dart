import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/connection_controller.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/profiles.dart';
import 'package:vne_client/core/vpn_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('a recovered service guard offers an explicit disconnect', (
    tester,
  ) async {
    var guarded = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodChannelVpnEngine.channel, (
      call,
    ) async {
      if (call.method == 'stop') guarded = false;
      return jsonEncode({
        'ok': true,
        'status': guarded ? 'failed' : 'stopped',
        'killSwitch': guarded,
      });
    });
    const catalog = ServerCatalog([]);
    final engine = MethodChannelVpnEngine(
      catalog: catalog,
      settings: VpnSettings(),
    );
    final controller = ConnectionController(engine: engine, catalog: catalog);
    try {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(controller.state, ConnState.error);
      expect(controller.errorText, contains('Kill Switch'));
      await controller.disconnect();
      expect(controller.state, ConnState.off);
      expect(guarded, isFalse);
    } finally {
      controller.dispose();
      // Widget-test timer invariants run before addTearDown callbacks. Flush
      // asynchronous stream cancellation before returning from the test body.
      await tester.pump();
      messenger.setMockMethodCallHandler(MethodChannelVpnEngine.channel, null);
    }
  });
}
