import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/admin.dart';
import 'package:vne_client/core/profiles.dart';
import 'package:vne_client/ui/invite_dialog.dart';

const id = 'ed6ea550-6fc9-4c48-bf42-df0087598701';
void main() {
  test('admin link requires scheme, host and a long token', () {
    final token = 'a' * 43;
    final link = AdminLink.parse('vneadmin://$token@62-109-26-124.sslip.io:9443')!;
    expect(link.token, token);
    expect(link.host, '62-109-26-124.sslip.io');
    expect(link.port, 9443);
    expect(AdminLink.parse('vneadmin://short@host:9443'), isNull);
    expect(AdminLink.parse('https://$token@host'), isNull);
    expect(AdminLink.parse('не ссылка'), isNull);
  });

  test('invite names are one latin word', () {
    expect(inviteName.hasMatch('ivan_2'), isTrue);
    expect(inviteName.hasMatch('Иван'), isFalse);
    expect(inviteName.hasMatch('ivan petrov'), isFalse);
    expect(inviteName.hasMatch(''), isFalse);
  });

  test('a whole invite message imports all servers and skips the text', () {
    final message = inviteMessage(
      'Скачать VNE и ключ: https://62-109-26-124.sslip.io:9443/i/AbCdEfGhIjKl\n\n'
      'vless://$id@203.0.113.5:443?security=reality&type=tcp&flow=xtls-rprx-vision&pbk=AAAA&sni=ya.ru&vnecountry=ru#VNE-RU-1-ivan\n'
      'vless://$id@198.51.100.7:8443?security=reality&type=xhttp&path=%2Fabc&mode=auto&pbk=BBBB&sni=www.microsoft.com&vnecountry=nl#VNE-NL-2-ivan\n'
      'hysteria2://secretsecret@198.51.100.7:443?sni=198-51-100-7.sslip.io&vnecountry=nl#VNE-NL-3-ivan',
    );
    final catalog = ProfileCodec.import(message, knownCountries.first);
    expect(catalog.servers.map((s) => s.country.code).toSet(), {'ru', 'nl'});
    expect(catalog.servers.expand((s) => s.protocols).length, 3);
  });

  test('text without links is still rejected', () {
    expect(
      () => ProfileCodec.import('просто текст', knownCountries.first),
      throwsA(isA<ProfileFormatException>()),
    );
  });

  test('admin key survives settings round trip', () {
    final s = VpnSettings()..admin = 'vneadmin://x@h:1';
    expect(VpnSettings.fromJson(s.toJson()).admin, 'vneadmin://x@h:1');
    expect(VpnSettings().toJson().containsKey('admin'), isFalse);
  });

  test('a page-only invite is recognised, a full one is not', () {
    const page = 'https://62-109-26-124.sslip.io:9443/i/toabASnIQ7MyQWSn';
    expect(invitePageIn(invitePageMessage(page)), page);
    expect(invitePageIn('vless://x@h:1\n$page'), isNull);
    expect(invitePageIn('https://example.com/about'), isNull);
  });
}
