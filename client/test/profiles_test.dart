import 'package:flutter_test/flutter_test.dart';
import 'package:vne_client/core/models.dart';
import 'package:vne_client/core/profiles.dart';

const id = 'ed6ea550-6fc9-4c48-bf42-df0087598701';
void main() {
  final country = knownCountries.first;
  test('VLESS links preserve XHTTP, SNI, path and explicit flow', () {
    final catalog = ProfileCodec.import(
      'vless://$id@vpn.example.org:443?security=reality&type=xhttp&pbk=public&sni=example.org&path=%2Fvne&mode=packet-up',
      country,
    );
    final config =
        catalog.servers.single.configurations[VpnProtocol.xhttpReality]!;
    expect(config['streamSettings']['xhttpSettings']['path'], '/vne');
    expect(
      config['streamSettings']['realitySettings']['serverName'],
      'example.org',
    );
    expect(
      config['settings']['vnext'][0]['users'][0].containsKey('flow'),
      false,
    );
  });
  test(
    'multiple transports are merged and survive encrypted storage roundtrip',
    () {
      final catalog = ProfileCodec.import(
        'vless://$id@vpn.example.org:443?security=tls&type=tcp\nhy2://secret@vpn.example.org:443?sni=example.org',
        country,
      );
      expect(catalog.servers.length, 1);
      expect(catalog.servers.single.protocols.length, 2);
      expect(
        ProfileCodec.decode(
          ProfileCodec.encode(catalog),
        ).servers.single.configurations.length,
        2,
      );
    },
  );
  test('Hysteria links without an explicit port use TLS port 443', () {
    final catalog = ProfileCodec.import(
      'hy2://secret@vpn.example.org?sni=example.org',
      country,
    );
    expect(
      catalog.servers.single.configurations[VpnProtocol
          .hysteria2]!['settings']['port'],
      443,
    );
  });
  test('unsupported transports and insecure TLS are refused', () {
    for (final suffix in [
      'security=none',
      'security=tls&type=ws',
      'security=tls&allowInsecure=1',
    ]) {
      expect(
        () => ProfileCodec.import(
          'vless://$id@vpn.example.org:443?$suffix',
          country,
        ),
        throwsA(isA<ProfileFormatException>()),
      );
    }
  });
  test(
    'routing input accepts exact networks and rejects URLs and bad masks',
    () {
      expect(VpnSettings.parseDomains('Example.ru, example.ru'), [
        'domain:example.ru',
      ]);
      expect(VpnSettings.parseIPs('192.168.1.0/24 ::1'), [
        '192.168.1.0/24',
        '::1/128',
      ]);
      expect(
        () => VpnSettings.parseDomains('https://example.ru'),
        throwsA(isA<ProfileFormatException>()),
      );
      expect(
        () => VpnSettings.parseIPs('192.168.1.1/90'),
        throwsA(isA<ProfileFormatException>()),
      );
    },
  );

  test('vnecountry in the link sets the exit country', () {
    const de = Country(code: 'de', name: 'Германия', region: Region.europe);
    final c = ProfileCodec.import(
      'vless://ed6ea550-6fc9-4c48-bf42-df0087598701@203.0.113.5:443?security=reality&type=tcp&pbk=AAAA&sni=example.com&vnecountry=US',
      de,
    );
    expect(c.servers.single.country.code, 'us');
    expect(
      () => ProfileCodec.import(
        'vless://ed6ea550-6fc9-4c48-bf42-df0087598701@203.0.113.5:443?security=reality&type=tcp&pbk=AAAA&sni=example.com&vnecountry=usa',
        de,
      ),
      throwsA(isA<ProfileFormatException>()),
    );
  });
}
