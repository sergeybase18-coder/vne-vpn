/// Выбор страны и сервера (ARCHITECTURE.md §5А, D-018).
/// Правило: резервное переключение только внутри выбранной страны.
library;

import 'models.dart';

/// Режим выбора страны.
sealed class CountryChoice {
  const CountryChoice();
}

/// Автоматически по местоположению устройства.
class AutoCountry extends CountryChoice {
  const AutoCountry();
}

/// Пользователь выбрал страну вручную.
class ManualCountry extends CountryChoice {
  const ManualCountry(this.country);
  final Country country;
}

class CountrySelector {
  const CountrySelector();

  /// Страна для подключения.
  /// [deviceCountryCode] — страна, где сейчас находится устройство (SIM/сеть/регион ОС), может быть null.
  /// [latencyByCountry] — лучшая измеренная задержка по стране (мс), может быть неполной.
  /// [lastCountry] — последняя использованная страна (если местоположение неизвестно).
  Country? resolve({
    required CountryChoice choice,
    required ServerCatalog catalog,
    String? deviceCountryCode,
    Map<String, int> latencyByCountry = const {},
    Country? lastCountry,
  }) {
    final countries = catalog.countries;
    if (countries.isEmpty) return null;

    if (choice is ManualCountry) {
      return countries.contains(choice.country) ? choice.country : null;
    }

    // Авто: местоположение неизвестно — последний выбор пользователя.
    if (deviceCountryCode == null) {
      if (lastCountry != null && countries.contains(lastCountry))
        return lastCountry;
      return _bestOf(
            countries.where((c) => c.region == Region.europe),
            latencyByCountry,
          ) ??
          countries.first;
    }

    final inRussia = deviceCountryCode.toLowerCase() == 'ru';
    final target = inRussia ? Region.europe : Region.russia;
    // Нет серверов нужного региона — «Авто» берёт лучший из имеющихся, а не ошибку.
    return _bestOf(
          countries.where((c) => c.region == target),
          latencyByCountry,
        ) ??
        _bestOf(countries, latencyByCountry);
  }

  Country? _bestOf(Iterable<Country> list, Map<String, int> lat) {
    Country? best;
    var bestLat = 1 << 30;
    for (final c in list) {
      final l =
          lat[c.code] ??
          (1 << 29); // без замера — после замеренных, порядок каталога
      if (best == null || l < bestLat) {
        best = c;
        bestLat = l;
      }
    }
    return best;
  }
}

/// Упорядоченный список кандидатов ТОЛЬКО внутри одной страны:
/// серверы по задержке, внутри — протоколы по приоритету.
/// Кандидаты в back-off ставятся в конец (повторная проверка позже, §5.6).
List<Candidate> candidatesInCountry({
  required Country country,
  required ServerCatalog catalog,
  Map<String, int> latencyByServer = const {},
  List<VpnProtocol> protocolOrder = VpnProtocol.values,
  Set<String> backoff = const {},
  String? rememberedForNetwork,
}) {
  final servers = [...catalog.inCountry(country)]
    ..sort(
      (a, b) => (latencyByServer[a.id] ?? 1 << 29).compareTo(
        latencyByServer[b.id] ?? 1 << 29,
      ),
    );
  final out = <Candidate>[];
  for (final s in servers) {
    for (final p in protocolOrder) {
      if (s.protocols.contains(p)) out.add(Candidate(s, p));
    }
  }
  // «Память по сети» (§5.5): рабочий вариант для этой сети — первым.
  if (rememberedForNetwork != null) {
    final i = out.indexWhere((c) => c.toString() == rememberedForNetwork);
    if (i > 0) out.insert(0, out.removeAt(i));
  }
  final fresh = out.where((c) => !backoff.contains(c.toString()));
  final delayed = out.where((c) => backoff.contains(c.toString()));
  // Гарантия правила D-018: в списке нет серверов другой страны.
  assert(out.every((c) => c.server.country == country));
  return [...fresh, ...delayed];
}
