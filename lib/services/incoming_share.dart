import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../models.dart';
import '../pages/chat_page.dart';
import '../widgets/avatar.dart';
import '../widgets/common.dart';
import 'api.dart';

/// Something another app shared here: text (often a link) and files.
class Shared {
  const Shared(this.text, this.files);

  final String? text;
  final List<({String path, String name, String? mime})> files;
}

/// "Share" from other apps on Android: picks a chat and sends it there.
class IncomingShare {
  IncomingShare._();

  static const _channel = MethodChannel('dardasha/incoming');
  static late GlobalKey<NavigatorState> _nav;
  static bool _busy = false;

  static void init(GlobalKey<NavigatorState> nav) {
    _nav = nav;
    if (kIsWeb || !Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shared') await check();
    });
  }

  /// Takes a waiting share, if any, and asks where it goes. Only once signed in.
  static Future<void> check() async {
    if (kIsWeb || !Platform.isAndroid || _busy || db.auth.currentUser == null) return;
    _busy = true;
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('take');
      if (m == null) return;
      final shared = Shared(m['text'] as String?, [
        for (final f in (m['files'] as List? ?? []).cast<Map>())
          (path: f['path'] as String, name: f['name'] as String, mime: f['mime'] as String?),
      ]);
      await _nav.currentState?.push(MaterialPageRoute(builder: (_) => SharePickPage(shared: shared)));
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  /// Sends [s] into a chat: text as a message, photos and videos as such, anything else as a file.
  static Future<void> send(Shared s, String conversationId) async {
    for (final f in s.files) {
      final bytes = await File(f.path).readAsBytes();
      final mime = f.mime ?? contentTypeFor(f.name);
      final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : (mime.split('/').last);
      final url = await Api.upload(bytes, ext, mime);
      if (mime.startsWith('image/')) {
        final img = await decodeImageFromList(bytes);
        await Api.send(conversationId, type: 'image', mediaUrl: url, meta: {'w': img.width, 'h': img.height});
      } else if (mime.startsWith('video/')) {
        await Api.send(conversationId, type: 'video', mediaUrl: url);
      } else {
        await Api.send(conversationId, type: 'file', content: f.name, mediaUrl: url, meta: {'size': bytes.length});
      }
      File(f.path).delete().ignore();
    }
    final text = s.text?.trim();
    if (text != null && text.isNotEmpty) await Api.sendText(conversationId, text);
  }
}

/// Which chat gets what was shared; it opens there once sent.
class SharePickPage extends StatefulWidget {
  const SharePickPage({super.key, required this.shared});

  final Shared shared;

  @override
  State<SharePickPage> createState() => _SharePickPageState();
}

class _SharePickPageState extends State<SharePickPage> {
  List<Conversation>? _convs;
  Map<String, Profile> _peers = {};
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (rows, peers) = await (
        db.from('conversations').select().order('last_message_at', ascending: false).then((r) => r),
        Api.dmPeers(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _convs = rows.where((r) => r['is_status'] != true).map(Conversation.fromMap).toList();
        _peers = peers;
      });
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _send(Conversation c) async {
    setState(() => _sending = true);
    final peer = _peers[c.id];
    try {
      await IncomingShare.send(widget.shared, c.id);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ChatPage(
            conversationId: c.id,
            isGroup: c.isGroup,
            title: c.isGroup ? (c.name ?? '') : (peer?.displayName ?? ''),
            avatarUrl: c.isGroup ? c.avatarUrl : peer?.avatarUrl,
            peer: peer,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _sending = false);
        showError(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final s = widget.shared;
    final convs = _convs;
    final what = [if (s.files.isNotEmpty) '📎 ${s.files.length}', if (s.text != null) s.text!].join('  ');
    return Scaffold(
      appBar: AppBar(title: Text(l.t('shareTo'))),
      body: convs == null || _sending
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(
                    what,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                for (final c in convs)
                  if (c.isGroup || _peers[c.id] != null)
                    ListTile(
                      leading: Avatar(
                        name: c.isGroup ? (c.name ?? '') : _peers[c.id]!.displayName,
                        url: c.isGroup ? c.avatarUrl : _peers[c.id]!.avatarUrl,
                        group: c.isGroup,
                      ),
                      title: Text(c.isGroup ? (c.name ?? '') : _peers[c.id]!.displayName),
                      trailing: const Icon(Icons.send_rounded),
                      onTap: () => _send(c),
                    ),
              ],
            ),
    );
  }
}
