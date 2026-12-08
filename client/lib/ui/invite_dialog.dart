import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/admin.dart';
import '../core/vpn_engine.dart';

const inviteHeader =
    'Приглашение VNE. Установите приложение VNE, откройте «Серверы» → '
    '«Добавить профиль» и вставьте это сообщение целиком.';

/// Текст приглашения: пояснение и личные ссылки (по одной в строке).
String inviteMessage(String links) => '$inviteHeader\n\n${links.trim()}\n';

/// Короткое приглашение: только ссылка на страницу скачивания.
String invitePageMessage(String page) =>
    'Вас пригласили в VNE — VPN без блокировок.\n'
    'Откройте ссылку, нажмите «Скачать» и установите приложение — ключ добавится сам:\n'
    '$page\n';

Future<void> shareText(BuildContext context, String text) async {
  if (Platform.isAndroid) {
    try {
      await MethodChannelVpnEngine.channel.invokeMethod('share', jsonEncode({'text': text}));
      return;
    } catch (_) {}
  }
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Скопировано — вставьте в мессенджер')),
    );
  }
}

class InviteDialog extends StatefulWidget {
  const InviteDialog({super.key, required this.client, required this.onForget});
  final AdminClient client;
  final Future<void> Function() onForget;
  @override
  State<InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<InviteDialog> {
  final _name = TextEditingController();
  List<String>? _users;
  String? _error, _links, _busy;
  String _message = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _run(String what, Future<void> Function() job) async {
    setState(() {
      _busy = what;
      _error = null;
    });
    try {
      await job();
    } on AdminException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _load() => _run('Загружаю список…', () async {
        final users = await widget.client.users();
        if (mounted) setState(() => _users = users);
      });

  Future<void> _create() async {
    final name = _name.text.trim();
    if (!inviteName.hasMatch(name)) {
      setState(() => _error = 'Имя: латиница или цифры, одно слово, например ivan');
      return;
    }
    await _run('Создаю ключи…', () async {
      final r = await widget.client.invite(name);
      if (r.page.isEmpty && r.links.isEmpty) throw const AdminException('Сервер не вернул приглашение');
      if (!mounted) return;
      setState(() {
        _links = r.page.isEmpty ? r.links : r.page;
        _message = r.page.isEmpty ? inviteMessage(r.links) : invitePageMessage(r.page);
        _users = {...?_users, name}.toList()..sort();
        _name.clear();
      });
    });
  }

  Future<void> _remove(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Отключить $name?'),
        content: const Text('Его ключи перестанут работать на всех серверах.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Отключить')),
        ],
      ),
    );
    if (ok != true) return;
    await _run('Отключаю…', () async {
      await widget.client.remove(name);
      if (mounted) setState(() => _users = [...?_users]..remove(name));
    });
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    return AlertDialog(
      title: const Text('Пригласить'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_links == null) ...[
                const Text('Создаёт человеку личные ключи на все серверы. Его можно будет отключить отдельно.'),
                const SizedBox(height: 12),
                TextField(
                  controller: _name,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'Имя латиницей, например ivan'),
                  onSubmitted: (_) => _create(),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: busy ? null : _create,
                  icon: const Icon(Icons.person_add_alt_1),
                  label: const Text('Создать приглашение'),
                ),
              ] else ...[
                const Text('Приглашение готово: одна ссылка — по ней скачивается VNE, ключ добавится сам.'),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => shareText(context, _message),
                  icon: const Icon(Icons.send),
                  label: const Text('Отправить'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _message));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Приглашение скопировано')),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('Копировать'),
                ),
                TextButton(
                  onPressed: () => setState(() => _links = null),
                  child: const Text('Пригласить ещё'),
                ),
              ],
              if (busy) ...[
                const SizedBox(height: 12),
                Row(children: [
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Text(_busy!),
                ]),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Color(0xffff8a9a))),
              ],
              const SizedBox(height: 20),
              const Text('Приглашённые', style: TextStyle(fontWeight: FontWeight.w600)),
              if (_users == null)
                const Padding(padding: EdgeInsets.only(top: 8), child: Text('—'))
              else if (_users!.isEmpty)
                const Padding(padding: EdgeInsets.only(top: 8), child: Text('Пока никого'))
              else
                for (final u in _users!)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person_outline),
                    title: Text(u),
                    trailing: IconButton(
                      tooltip: 'Отключить',
                      icon: const Icon(Icons.person_remove_outlined),
                      onPressed: busy ? null : () => _remove(u),
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy
              ? null
              : () async {
                  await widget.onForget();
                  if (context.mounted) Navigator.pop(context);
                },
          child: const Text('Отвязать сервер'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть')),
      ],
    );
  }
}
