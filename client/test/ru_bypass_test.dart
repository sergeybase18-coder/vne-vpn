import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/ru_bypass.dart';

void main() {
  test('обход только для зарубежного выхода', () {
    expect(ruBypassActive(true, 'FI'), isTrue);
    expect(ruBypassActive(true, 'ru'), isFalse);
    expect(ruBypassActive(false, 'fi'), isFalse);
  });
  test('xmux только для XHTTP и не перетирает свой', () {
    final x = withSingleXmux({
      'protocol': 'vless',
      'streamSettings': {'network': 'xhttp', 'xhttpSettings': {'path': '/vne'}},
    });
    expect(x['streamSettings']['xhttpSettings']['xmux'], {'maxConnections': 1});
    expect(x['streamSettings']['xhttpSettings']['path'], '/vne');
    final t = {'streamSettings': {'network': 'tcp'}};
    expect(withSingleXmux(t), same(t));
  });
  test('слияние без дублей', () {
    expect(mergeUnique(['a', 'b'], ['b', 'c']), ['a', 'b', 'c']);
  });
}
