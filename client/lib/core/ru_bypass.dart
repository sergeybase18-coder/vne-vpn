// D-028: российские сайты и приложения — мимо туннеля, когда выход не в России.
// Так зарубежный выход не ходит на российские ресурсы (частая причина банов),
// а российские приложения не видят VPN и не «сдают» адрес сервера.

/// Домены: .ru/.su/.рф целиком + российские сервисы на других доменах.
const ruDirectDomains = <String>[
  r'regexp:\.ru$',
  r'regexp:\.su$',
  r'regexp:\.xn--p1ai$',
  'domain:yandex.net',
  'domain:yandex.com',
  'domain:yastatic.net',
  'domain:yandex.cloud',
  'domain:yandexcloud.net',
  'domain:vk.com',
  'domain:vk.me',
  'domain:userapi.com',
  'domain:vkuser.net',
  'domain:vk-cdn.net',
  'domain:mycdn.me',
  'domain:ozonusercontent.com',
  'domain:avito.st',
  'domain:2gis.com',
];

/// Android-пакеты российских приложений. Не установленные — пропускаются.
const ruBypassApps = <String>[
  'ru.oneme.app',
  'com.vkontakte.android',
  'ru.ok.android',
  'ru.mail.mailapp',
  'ru.yandex.searchplugin',
  'com.yandex.browser',
  'ru.yandex.yandexmaps',
  'ru.yandex.yandexnavi',
  'ru.yandex.taxi',
  'ru.yandex.market',
  'ru.yandex.music',
  'ru.yandex.disk',
  'ru.kinopoisk',
  'com.yandex.bank',
  'ru.sberbankmobile',
  'com.idamob.tinkoff.android',
  'ru.vtb24.mobilebanking.android',
  'ru.alfabank.mobile.android',
  'ru.rostel',
  'ru.ozon.app.android',
  'com.wildberries.ru',
  'com.avito.android',
  'ru.dublgis.dgismobile',
  'ru.rutube.app',
  'ru.rustore.app',
  'ru.mts.mymts',
  'ru.megafon.mlk',
  'ru.beeline.services',
  'ru.tele2.mytele2',
  'ru.hh.android',
];

/// Обход действует только для зарубежного выхода: в профиле «Россия»
/// (например, из-за границы ради российского IP) всё идёт через VPN.
bool ruBypassActive(bool enabled, String country) =>
    enabled && country.toLowerCase() != 'ru';

List<String> mergeUnique(List<String> a, List<String> b) =>
    {...a, ...b}.toList();

/// Один TCP-поток на XHTTP: много параллельных TLS-рукопожатий выделяет клиента.
Map<String, dynamic> withSingleXmux(Map<String, dynamic> outbound) {
  final stream = outbound['streamSettings'];
  if (stream is! Map || stream['network'] != 'xhttp') return outbound;
  final xhttp = Map<String, dynamic>.from(
    (stream['xhttpSettings'] as Map?) ?? const {},
  );
  xhttp.putIfAbsent('xmux', () => {'maxConnections': 1});
  return {
    ...outbound,
    'streamSettings': {...stream, 'xhttpSettings': xhttp},
  };
}
