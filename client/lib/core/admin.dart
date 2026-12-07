import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Ключ управления сервером владельца: vneadmin://ТОКЕН@хост:порт.
/// Хранится только внутри зашифрованных настроек (Keystore / DPAPI).
class AdminLink {
  const AdminLink(this.token, this.host, this.port);
  final String token;
  final String host;
  final int port;

  static AdminLink? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != 'vneadmin') return null;
    final token = Uri.decodeComponent(uri.userInfo);
    if (token.length < 32 || uri.host.isEmpty) return null;
    return AdminLink(token, uri.host, uri.hasPort ? uri.port : 9443);
  }
}

class AdminException implements Exception {
  const AdminException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Имя приглашённого: латиница, цифры, «-» и «_», до 32 символов.
final inviteName = RegExp(r'^[A-Za-z0-9_-]{1,32}$');

class AdminClient {
  AdminClient(this.link);
  final AdminLink link;

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client
          .postUrl(Uri(scheme: 'https', host: link.host, port: link.port, path: path))
          .timeout(const Duration(seconds: 15));
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer ${link.token}')
        ..contentType = ContentType.json;
      final bytes = utf8.encode(jsonEncode(body));
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(const Duration(seconds: 60));
      final text = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      final data = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        throw AdminException(data['error'] as String? ?? 'Сервер ответил ошибкой ${res.statusCode}');
      }
      return data;
    } on AdminException {
      rethrow;
    } on TimeoutException {
      throw const AdminException('Сервер управления не отвечает');
    } catch (_) {
      throw const AdminException('Нет связи с сервером управления');
    } finally {
      client.close(force: true);
    }
  }

  Future<String> invite(String name) async =>
      (await _post('/invite', {'name': name}))['links'] as String? ?? '';
  Future<void> remove(String name) => _post('/remove', {'name': name});
  Future<List<String>> users() async =>
      List<String>.from((await _post('/users', {}))['users'] as List? ?? []);
}
