/// Модели стран, серверов и протоколов (ARCHITECTURE.md §2, §5, §5А).
library;

/// Протоколы в порядке приоритета по умолчанию (ARCHITECTURE.md §5.1).
enum VpnProtocol {
  xhttpReality('XHTTP + REALITY'),
  realityVision('VLESS + REALITY + Vision'),
  hysteria2('Hysteria 2'),
  amneziaWg('AmneziaWG 2.0'),
  naive('NaiveProxy');

  const VpnProtocol(this.title);
  final String title;
}

/// Группа выходов: Европа — обход блокировок из РФ; Россия — российский IP из-за границы.
enum Region { europe, russia }

class Country {
  const Country({required this.code, required this.name, required this.region});

  /// ISO 3166-1 alpha-2, нижний регистр (de, nl, ru …).
  final String code;
  final String name;
  final Region region;

  @override
  bool operator ==(Object other) => other is Country && other.code == code;
  @override
  int get hashCode => code.hashCode;
  @override
  String toString() => code;
}

class ServerNode {
  const ServerNode({
    required this.id,
    required this.country,
    required this.host,
    required this.protocols,
    this.configurations = const {},
  });

  final String id;
  final Country country;
  final String host;

  /// Протоколы, поднятые на этом сервере.
  final List<VpnProtocol> protocols;
  final Map<VpnProtocol, Map<String, dynamic>> configurations;
}

/// Результат проверки сервера по протоколу (настоящая проверка — загрузка ≥100 КБ, §5.3).
class ProbeResult {
  const ProbeResult({required this.ok, this.latencyMs, this.error});
  final bool ok;
  final int? latencyMs;
  final String? error;
}

/// Кандидат на подключение: сервер + протокол.
class Candidate {
  const Candidate(this.server, this.protocol);
  final ServerNode server;
  final VpnProtocol protocol;
  @override
  String toString() => '${server.id}/${protocol.name}';
}

/// Каталог серверов (позже — из подписанной подписки, D-007).
class ServerCatalog {
  const ServerCatalog(this.servers);
  final List<ServerNode> servers;

  List<Country> get countries {
    final seen = <String, Country>{};
    for (final s in servers) {
      seen.putIfAbsent(s.country.code, () => s.country);
    }
    return seen.values.toList(growable: false);
  }

  List<ServerNode> inCountry(Country c) =>
      servers.where((s) => s.country == c).toList(growable: false);
}
