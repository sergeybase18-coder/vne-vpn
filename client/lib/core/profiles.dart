import 'dart:convert';
import 'dart:io';

import 'models.dart';

const knownCountries = [
  Country(code: 'de', name: 'Германия', region: Region.europe),
  Country(code: 'nl', name: 'Нидерланды', region: Region.europe),
  Country(code: 'fi', name: 'Финляндия', region: Region.europe),
  Country(code: 'fr', name: 'Франция', region: Region.europe),
  Country(code: 'pl', name: 'Польша', region: Region.europe),
  Country(code: 'bg', name: 'Болгария', region: Region.europe),
  Country(code: 'ru', name: 'Россия', region: Region.russia),
];

class ProfileFormatException implements Exception {
  const ProfileFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const ProfileFormatException('Некорректный формат профиля');
  }
  return value;
}

class ProfileCodec {
  static ServerCatalog import(String text, Country country) {
    if (text.length > 1024 * 1024) {
      throw const ProfileFormatException('Профиль слишком большой');
    }
    try {
      if (text.trimLeft().startsWith('{')) return decode(jsonDecode(text));
      final nodes = <ServerNode>[];
      for (final line in const LineSplitter().convert(text.trim())) {
        // Текст приглашения и веб-ссылки (страница скачивания) пропускаем:
        // берём только ссылки подключения.
        final l = line.trim();
        if (!RegExp(r'^[a-z0-9+.-]+://', caseSensitive: false).hasMatch(l) ||
            RegExp(r'^https?://', caseSensitive: false).hasMatch(l)) {
          continue;
        }
        nodes.add(_uri(Uri.parse(line.trim()), country));
      }
      if (nodes.isEmpty)
        throw const ProfileFormatException('Вставьте ссылку подключения');
      return merge(const ServerCatalog([]), ServerCatalog(nodes));
    } on ProfileFormatException {
      rethrow;
    } catch (_) {
      throw const ProfileFormatException(
        'Не удалось прочитать профиль. Проверьте ссылку или JSON.',
      );
    }
  }

  static ServerNode _uri(Uri uri, Country selected) {
    final q = uri.queryParameters;
    // Ссылка может сама указывать страну выхода: vnecountry=xx. Ядро всё равно
    // сверяет её с фактической страной выхода при подключении (H3).
    final cc = q['vnecountry']?.toLowerCase();
    if (cc != null && !RegExp(r'^[a-z]{2}$').hasMatch(cc)) {
      throw const ProfileFormatException('Некорректный код страны в ссылке');
    }
    final country = cc == null
        ? selected
        : knownCountries.where((c) => c.code == cc).firstOrNull ??
            Country(
              code: cc,
              name: cc.toUpperCase(),
              region: cc == 'ru' ? Region.russia : Region.europe,
            );
    final port = uri.hasPort ? uri.port : 443;
    if (uri.host.isEmpty || port < 1 || port > 65535) {
      throw const ProfileFormatException(
        'В профиле нужен корректный адрес сервера и порт',
      );
    }
    if (q['insecure'] == '1' || q['allowInsecure'] == '1') {
      throw const ProfileFormatException(
        'Профили без проверки TLS не поддерживаются',
      );
    }
    final Map<String, dynamic> outbound;
    final VpnProtocol protocol;
    if (uri.scheme == 'vless') {
      final id = Uri.decodeComponent(uri.userInfo);
      if (!RegExp(
        r'^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
      ).hasMatch(id)) {
        throw const ProfileFormatException('Некорректный идентификатор VLESS');
      }
      final type = q['type'] ?? 'tcp';
      final security = q['security'] ?? '';
      if ((type != 'tcp' && type != 'raw' && type != 'xhttp') ||
          (security != 'reality' && security != 'tls')) {
        throw const ProfileFormatException(
          'Поддерживаются VLESS TCP/XHTTP с REALITY или TLS',
        );
      }
      protocol = type == 'xhttp'
          ? VpnProtocol.xhttpReality
          : VpnProtocol.realityVision;
      final stream = <String, dynamic>{
        'network': type == 'raw' ? 'tcp' : type,
        'security': security,
      };
      if (security == 'reality') {
        if ((q['pbk'] ?? '').isEmpty || (q['sni'] ?? '').isEmpty) {
          throw const ProfileFormatException(
            'В REALITY нужны публичный ключ и SNI',
          );
        }
        stream['realitySettings'] = {
          'serverName': q['sni'],
          'publicKey': q['pbk'],
          'shortId': q['sid'] ?? '',
          'fingerprint': q['fp'] ?? 'chrome',
        };
      } else {
        stream['tlsSettings'] = {
          'serverName': q['sni'] ?? uri.host,
          'fingerprint': q['fp'] ?? 'chrome',
          'allowInsecure': false,
        };
      }
      if (type == 'xhttp') {
        final mode = q['mode'] ?? 'auto';
        if (!['auto', 'packet-up', 'stream-up', 'stream-one'].contains(mode)) {
          throw const ProfileFormatException('Неизвестный режим XHTTP');
        }
        stream['xhttpSettings'] = {
          'path': q['path'] ?? '/',
          'mode': mode,
          if (q['host'] != null) 'host': q['host'],
        };
      }
      outbound = {
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': uri.host,
              'port': port,
              'users': [
                {
                  'id': id,
                  'encryption': 'none',
                  if (type != 'xhttp') 'flow': q['flow'] ?? '',
                },
              ],
            },
          ],
        },
        'streamSettings': stream,
      };
    } else if (uri.scheme == 'hysteria2' || uri.scheme == 'hy2') {
      if (uri.userInfo.isEmpty)
        throw const ProfileFormatException('В Hysteria 2 нужен пароль');
      if (q.containsKey('obfs')) {
        throw const ProfileFormatException(
          'Для Hysteria с обфускацией импортируйте профиль VNE JSON',
        );
      }
      protocol = VpnProtocol.hysteria2;
      outbound = {
        'protocol': 'hysteria',
        'settings': {'version': 2, 'address': uri.host, 'port': port},
        'streamSettings': {
          'network': 'hysteria',
          'security': 'tls',
          'tlsSettings': {
            'serverName': q['sni'] ?? uri.host,
            'alpn': ['h3'],
            'allowInsecure': false,
          },
          'hysteriaSettings': {
            'version': 2,
            'auth': Uri.decodeComponent(uri.userInfo),
          },
        },
      };
    } else {
      throw const ProfileFormatException(
        'Поддерживаются ссылки vless:// и hysteria2://',
      );
    }
    return ServerNode(
      id: '${country.code}-${uri.host}-$port',
      country: country,
      host: uri.host,
      protocols: [protocol],
      configurations: {protocol: outbound},
    );
  }

  static ServerCatalog decode(Object? value) {
    final doc = _map(value);
    if (doc['version'] != 1 || doc['servers'] is! List) {
      throw const ProfileFormatException('Нужен профиль VNE версии 1');
    }
    final servers = <ServerNode>[];
    for (final raw in doc['servers'] as List) {
      final item = _map(raw);
      final code = item['country'] as String;
      if (!RegExp(r'^[a-z]{2}$').hasMatch(code))
        throw const ProfileFormatException('Некорректный код страны');
      final country =
          knownCountries.where((c) => c.code == code).firstOrNull ??
          Country(
            code: code,
            name: item['countryName'] as String? ?? code.toUpperCase(),
            region: code == 'ru' ? Region.russia : Region.europe,
          );
      final profiles = <VpnProtocol, Map<String, dynamic>>{};
      for (final entry in _map(item['profiles']).entries) {
        final p = VpnProtocol.values
            .where((p) => p.name == entry.key)
            .firstOrNull;
        if (p == null || p == VpnProtocol.amneziaWg || p == VpnProtocol.naive) {
          throw const ProfileFormatException(
            'Протокол этого профиля пока не поддерживается ядром',
          );
        }
        profiles[p] = _map(entry.value);
      }
      if (profiles.isEmpty ||
          item['id'] is! String ||
          item['host'] is! String) {
        throw const ProfileFormatException(
          'В профиле не хватает адреса или протоколов',
        );
      }
      servers.add(
        ServerNode(
          id: item['id'] as String,
          country: country,
          host: item['host'] as String,
          protocols: profiles.keys.toList(),
          configurations: profiles,
        ),
      );
    }
    if (servers.length > 100)
      throw const ProfileFormatException('Максимум 100 серверов');
    return ServerCatalog(servers);
  }

  static Map<String, dynamic> encode(ServerCatalog catalog) => {
    'version': 1,
    'servers': [
      for (final s in catalog.servers)
        {
          'id': s.id,
          'host': s.host,
          'country': s.country.code,
          'countryName': s.country.name,
          'profiles': {
            for (final e in s.configurations.entries) e.key.name: e.value,
          },
        },
    ],
  };
  static ServerCatalog merge(ServerCatalog old, ServerCatalog added) {
    final nodes = {for (final s in old.servers) s.id: s};
    for (final s in added.servers) {
      final previous = nodes[s.id];
      final configs = {...?previous?.configurations, ...s.configurations};
      nodes[s.id] = ServerNode(
        id: s.id,
        country: s.country,
        host: s.host,
        protocols: configs.keys.toList(),
        configurations: configs,
      );
    }
    if (nodes.length > 100)
      throw const ProfileFormatException('Максимум 100 серверов');
    return ServerCatalog(nodes.values.toList());
  }
}

class VpnSettings {
  List<String> directDomains = [];
  List<String> directIPs = [];
  List<String> excludedApps = [];
  bool ruBypass = true;
  String animation = 'fps60';
  String country = 'auto';
  String admin = '';
  String lastGood = '';
  Map<String, dynamic> toJson() => {
    'directDomains': directDomains,
    'directIPs': directIPs,
    'excludedApps': excludedApps,
    'ruBypass': ruBypass,
    'animation': animation,
    'country': country,
    if (admin.isNotEmpty) 'admin': admin,
    if (lastGood.isNotEmpty) 'lastGood': lastGood,
  };
  static VpnSettings fromJson(Map<String, dynamic> value) => VpnSettings()
    ..directDomains = List<String>.from(value['directDomains'] as List? ?? [])
    ..directIPs = List<String>.from(value['directIPs'] as List? ?? [])
    ..excludedApps = List<String>.from(value['excludedApps'] as List? ?? [])
    ..ruBypass = value['ruBypass'] as bool? ?? true
    ..animation = value['animation'] as String? ?? 'fps60'
    ..country = value['country'] as String? ?? 'auto'
    ..admin = value['admin'] as String? ?? ''
    ..lastGood = value['lastGood'] as String? ?? '';

  static List<String> parseDomains(String text) => text
      .split(RegExp(r'[\s,;]+'))
      .where((s) => s.isNotEmpty)
      .map((s) {
        final domain = s.toLowerCase();
        if (domain.length > 253 ||
            !RegExp(
              r'^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$',
            ).hasMatch(domain)) {
          throw const ProfileFormatException(
            'Укажите домены без https:// и путей',
          );
        }
        return 'domain:$domain';
      })
      .toSet()
      .toList();
  static List<String> parseIPs(String text) => text
      .split(RegExp(r'[\s,;]+'))
      .where((s) => s.isNotEmpty)
      .map((s) {
        final parts = s.split('/');
        final ip = InternetAddress.tryParse(parts.first);
        final max = ip?.type == InternetAddressType.IPv6 ? 128 : 32;
        final prefix = parts.length == 1 ? max : int.tryParse(parts.last);
        if (ip == null ||
            parts.length > 2 ||
            prefix == null ||
            prefix < 0 ||
            prefix > max) {
          throw const ProfileFormatException(
            'Некорректный IP-адрес или подсеть',
          );
        }
        return '${ip.address}/$prefix';
      })
      .toSet()
      .toList();
}
