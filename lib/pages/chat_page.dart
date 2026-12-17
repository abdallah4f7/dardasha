import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/api.dart';
import '../services/calls.dart';
import '../services/download.dart';
import '../services/emojis.dart';
import '../services/games.dart';
import '../services/presence.dart';
import '../services/push.dart';
import '../services/settings.dart';
import '../widgets/avatar.dart';
import '../widgets/block.dart';
import '../widgets/common.dart';
import '../widgets/emoji_panel.dart';
import '../widgets/message_bubble.dart';
import '../widgets/media_send.dart';
import '../widgets/poll.dart';
import '../widgets/report_sheet.dart';
import '../widgets/share_sheet.dart';
import '../widgets/sticker_panel.dart';
import 'group_info_page.dart';
import 'user_page.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.conversationId,
    required this.isGroup,
    required this.title,
    this.avatarUrl,
    this.peer,
    this.isStatus = false,
  });

  final String conversationId;
  final bool isGroup;

  /// My status: sent like a chat, but what's sent here becomes a status.
  final bool isStatus;
  final String title;
  final String? avatarUrl;
  final Profile? peer;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final Stream<List<Message>> _messages = db
      .from('messages')
      .stream(primaryKey: ['id'])
      .eq('conversation_id', widget.conversationId)
      .order('created_at', ascending: false)
      .limit(300)
      .map((rows) => rows.map(Message.fromMap).toList());

  late final Stream<Map<String, List<Reaction>>> _reactions = db
      .from('reactions')
      .stream(primaryKey: ['message_id', 'user_id'])
      .eq('conversation_id', widget.conversationId)
      .map((rows) {
        final map = <String, List<Reaction>>{};
        for (final r in rows.map(Reaction.fromMap)) {
          (map[r.messageId] ??= []).add(r);
        }
        return map;
      });

  /// Every poll's votes in this chat, by message.
  late final Stream<Map<String, List<Vote>>> _votes = db
      .from('poll_votes')
      .stream(primaryKey: ['message_id', 'user_id', 'option'])
      .eq('conversation_id', widget.conversationId)
      .map((rows) {
        final map = <String, List<Vote>>{};
        for (final r in rows) {
          (map[r['message_id'] as String] ??= []).add((userId: r['user_id'] as String, option: r['option'] as int));
        }
        return map;
      });

  /// When each member's phone last got this chat's messages, and when they last read it.
  late final Stream<Map<String, ({DateTime? delivered, DateTime? read})>> _marks = db
      .from('conversation_members')
      .stream(primaryKey: ['conversation_id', 'user_id'])
      .eq('conversation_id', widget.conversationId)
      .map(
        (rows) => {
          for (final r in rows)
            r['user_id'] as String: (delivered: _date(r['delivered_at']), read: _date(r['read_at'])),
        },
      );

  static DateTime? _date(Object? v) => v is String ? DateTime.parse(v) : null;

  /// Newest message from someone else already marked read.
  DateTime? _readUpTo;

  /// Newest message from someone else seen on screen: a newer one makes a small sound.
  String? _newestIncoming;
  AudioPlayer? _pop;
  late final AppLifecycleListener _life;

  /// Who is typing here, until when.
  final Map<String, DateTime> _typing = {};
  RealtimeChannel? _typingChannel;
  DateTime? _typedAt;
  Timer? _typingTicker;

  LastSeen? _seen;
  Activity? _game;
  Timer? _seenTimer;

  /// In a one-to-one chat: 'me' when I blocked them, 'them' when they blocked me.
  String? _block;

  Message? _replyTo;
  Message? _editing;

  /// Messages picked to share, copy, save, report or delete together.
  final Map<String, Message> _selected = {};

  // Shown right away, before the stream catches up. Deletes never reach a
  // filtered stream, so they also come from [_deletes].
  final Set<String> _deleted = {};
  final Map<String, Message> _edited = {};
  RealtimeChannel? _deletes;

  /// Who sends in this group; kept up to date while the chat is open.
  SendRules? _rules;
  RealtimeChannel? _rulesChannel;
  bool get _canSend => _rules?.sends(myId) ?? true;

  final _text = EmojiTextController();
  final _focus = FocusNode();

  /// The emoji panel is open in place of the keyboard.
  bool _emojis = false;
  final _picker = ImagePicker();
  final _recorder = AudioRecorder();
  Map<String, Profile> _members = {};
  bool _isOwner = false; // the group's owner deletes anyone's messages
  late String _title = widget.title;
  late String? _avatarUrl = widget.avatarUrl;
  Profile? _peer;
  int _uploads = 0;

  bool _recording = false;
  bool _cancelRecording = false;

  /// Slid up onto the lock: recording goes on hands-free, with send / pause / delete buttons.
  bool _locked = false;
  bool _paused = false;
  DateTime? _recStart; // start of the current (unpaused) stretch
  Duration _recBefore = Duration.zero; // recorded before the last pause
  Timer? _recTicker;

  /// Phones stream AAC frames that can be joined back to back, so a paused
  /// recording can be played as it stands and then continued.
  final _recBytes = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _recSub;
  AudioPlayer? _preview;

  Duration get _recElapsed =>
      _recBefore + (_paused || _recStart == null ? Duration.zero : DateTime.now().difference(_recStart!));

  @override
  void initState() {
    super.initState();
    _peer = widget.peer;
    Push.openConversation = widget.conversationId;
    Push.clearConversation(widget.conversationId);
    _deletes = db
        .channel('deletes:${widget.conversationId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'messages',
          callback: (p) {
            final id = p.oldRecord['id'];
            if (id is String && mounted) setState(() => _deleted.add(id));
          },
        )
        .subscribe();
    // A real keyboard: Enter sends, Shift+Enter goes to a new line. Not while an
    // input method is still composing a word, where Enter picks the word.
    _focus.onKeyEvent = (node, event) {
      final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
      if (!enter || event is KeyUpEvent || HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
      if (_text.value.composing.isValid && !_text.value.composing.isCollapsed) return KeyEventResult.ignored;
      if (event is KeyDownEvent) _sendText();
      return KeyEventResult.handled;
    };
    // The keyboard and the emoji panel take turns.
    _focus.addListener(() {
      if (_focus.hasFocus && _emojis) setState(() => _emojis = false);
    });
    _text.addListener(() {
      setState(() {});
      _sayTyping();
    });
    // Coming back to the app with the chat open reads what arrived meanwhile.
    Peers.changed.addListener(_onPeers);
    _life = AppLifecycleListener(onResume: () => mounted ? setState(() {}) : null);
    if (!widget.isStatus) {
      _typingChannel = db
          .channel('typing:${widget.conversationId}')
          .onBroadcast(event: 'typing', callback: _onTyping)
          .subscribe();
    }
    Api.members(widget.conversationId).then((list) {
      if (!mounted) return;
      setState(() {
        _members = {for (final p in list) p.id: p};
        if (!widget.isGroup) _peer ??= list.where((p) => p.id != myId).firstOrNull;
      });
      if (!widget.isGroup && !widget.isStatus) {
        _loadSeen();
        _seenTimer = Timer.periodic(const Duration(seconds: 30), (_) => _loadSeen());
      }
    });
    if (!widget.isGroup && !widget.isStatus) {
      Peers.blockIn(widget.conversationId).then((b) {
        if (mounted) setState(() => _block = b);
      });
    }
    if (widget.isGroup) {
      Api.admins(widget.conversationId).then((owners) {
        if (mounted) setState(() => _isOwner = owners.contains(myId));
      });
      _loadRules();
      _rulesChannel = db
          .channel('rules:${widget.conversationId}')
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'conversations',
            filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: widget.conversationId),
            callback: (_) => _loadRules(),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'conversation_members',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'conversation_id',
              value: widget.conversationId,
            ),
            callback: (_) => _loadRules(),
          )
          .subscribe();
    }
  }

  @override
  void dispose() {
    if (Push.openConversation == widget.conversationId) Push.openConversation = null;
    if (_deletes != null) db.removeChannel(_deletes!);
    if (_typingChannel != null) db.removeChannel(_typingChannel!);
    if (_rulesChannel != null) db.removeChannel(_rulesChannel!);
    _typingTicker?.cancel();
    _seenTimer?.cancel();
    _life.dispose();
    _recTicker?.cancel();
    _recSub?.cancel();
    _preview?.dispose();
    _pop?.dispose();
    Peers.changed.removeListener(_onPeers);
    _recorder.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startEdit(Message m) {
    setState(() {
      _replyTo = null;
      _editing = m;
    });
    _text.encoded = m.content ?? '';
    _focus.requestFocus();
  }

  void _cancelEdit() {
    setState(() => _editing = null);
    _text.clear();
  }

  void _openProfile(Profile p) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => UserPage(user: p, fromConversationId: widget.isGroup ? null : widget.conversationId),
    ),
  );

  /// Tells the others I'm typing, at most every couple of seconds; [stop] when I sent it.
  void _sayTyping({bool stop = false}) {
    final ch = _typingChannel;
    if (ch == null || _block != null) return;
    if (!stop) {
      if (_text.text.trim().isEmpty || _editing != null) return;
      final now = DateTime.now();
      if (_typedAt != null && now.difference(_typedAt!) < const Duration(milliseconds: 2500)) return;
      _typedAt = now;
    } else {
      if (_typedAt == null) return;
      _typedAt = null;
    }
    ch.sendBroadcastMessage(event: 'typing', payload: {'user': myId, 'stop': stop}).then((_) {}, onError: (_) {});
  }

  void _onTyping(Map<String, dynamic> msg) {
    final data = msg['payload'] is Map ? Map<String, dynamic>.from(msg['payload'] as Map) : msg;
    final user = data['user'];
    if (user is! String || user == myId || Peers.blocked.contains(user) || !mounted) return;
    setState(() {
      if (data['stop'] == true) {
        _typing.remove(user);
      } else {
        // A little longer than the typist's gap between signals.
        _typing[user] = DateTime.now().add(const Duration(seconds: 4));
      }
    });
    _typingTicker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      if (!mounted) return;
      setState(() => _typing.removeWhere((_, until) => until.isBefore(now)));
      if (_typing.isEmpty) {
        _typingTicker?.cancel();
        _typingTicker = null;
      }
    });
  }

  Future<void> _loadRules() async {
    try {
      final rules = await Api.sendRules(widget.conversationId);
      if (!mounted) return;
      setState(() {
        _rules = rules;
        _isOwner = rules.members[myId]?.owner ?? _isOwner;
        if (!_canSend) {
          _emojis = false;
          _replyTo = null;
        }
      });
    } catch (_) {}
  }

  Future<void> _loadSeen() async {
    final peer = _peer;
    if (peer == null || _block != null) return;
    final (seen, games) = await (Peers.of([peer.id]), Games.of([peer.id])).wait;
    if (mounted) {
      setState(() {
        _seen = seen[peer.id];
        _game = games[peer.id];
      });
    }
  }

  Future<void> _toggleBlock() async {
    final peer = _peer;
    if (peer == null) return;
    if (!await toggleBlock(context, peer)) return;
    final b = await Peers.blockIn(widget.conversationId);
    if (!mounted) return;
    setState(() {
      _block = b;
      if (b != null) _seen = null;
    });
    if (b == null) _loadSeen();
  }

  /// Under the name: who is typing, else the members of a group, else online / last seen.
  Widget? _subtitle(L l) {
    final style = Theme.of(context).textTheme.bodySmall;
    if (_typing.isNotEmpty) {
      final text = widget.isGroup
          ? l
                .t('isTyping')
                .replaceAll(
                  '{name}',
                  _typing.keys.map((u) => _members[u]?.displayName ?? '').where((n) => n.isNotEmpty).join('، '),
                )
          : l.t('typing');
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style?.copyWith(color: Theme.of(context).colorScheme.primary),
      );
    }
    if (widget.isGroup) {
      if (_members.isEmpty) return null;
      return Text(
        _members.values.map((m) => m.id == myId ? l.t('you') : m.displayName).join('، '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    if (_block != null) return null;
    final game = _game;
    if (game != null) {
      return Text(
        playingLabel(l, game),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style?.copyWith(color: Theme.of(context).colorScheme.primary),
      );
    }
    final seen = _seen;
    if (seen == null) return null;
    if (seen.online) return Text(l.t(seen.away ? 'away' : 'online'), style: style);
    final now = DateTime.now();
    final time = formatTime(context, seen.at);
    final when = DateUtils.isSameDay(seen.at, now)
        ? '${l.t('today')} $time'
        : DateUtils.isSameDay(seen.at, now.subtract(const Duration(days: 1)))
        ? '${l.t('yesterday')} $time'
        : formatChatDate(context, seen.at);
    return Text(
      l.t('lastSeen').replaceAll('{when}', when.toLowerCase()),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  /// Reads up to the newest message from someone else, while the app is in front.
  void _markRead(List<Message> msgs) {
    if (widget.isStatus) return;
    final newest = msgs.where((m) => m.senderId != myId).firstOrNull;
    if (newest == null || (_readUpTo != null && !newest.createdAt.isAfter(_readUpTo!))) return;
    // Not while away: the chat may sit open with no one looking.
    if (!Peers.instance.active) return;
    _readUpTo = newest.createdAt;
    Peers.markRead(widget.conversationId);
  }

  /// A soft pop when someone writes in the chat I'm looking at, as notifications
  /// stay quiet for it. Not for what was already there when the chat opened.
  void _soundForNew(List<Message> msgs) {
    final newest = msgs.where((m) => m.senderId != myId && m.type != 'call').firstOrNull;
    if (newest == null || newest.id == _newestIncoming) return;
    final first = _newestIncoming == null;
    _newestIncoming = newest.id;
    if (first || widget.isStatus || !Settings.messages || !Peers.instance.active) return;
    if (DateTime.now().difference(newest.createdAt) > const Duration(seconds: 30)) return;
    final p = _pop ??= AudioPlayer();
    () async {
      try {
        if (p.audioSource == null) {
          await p.setAsset('assets/sounds/tone_pop.wav');
          await p.setVolume(0.35);
        }
        await p.seek(Duration.zero);
        await p.play();
      } catch (_) {}
    }();
  }

  /// Back from away: read what arrived meanwhile.
  void _onPeers() {
    if (mounted) setState(() {});
  }

  void _toggleEmojis() {
    if (_emojis) {
      _focus.requestFocus(); // brings the keyboard back, which closes the panel
    } else {
      _focus.unfocus();
      setState(() => _emojis = true);
    }
  }

  void _toggleSelect(Message m) {
    setState(() {
      if (_selected.remove(m.id) == null) _selected[m.id] = m;
    });
  }

  /// The picked messages, oldest first, as they read in the chat.
  List<Message> get _picked => _selected.values.toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  Future<void> _onSelection(String action) async {
    final l = L.of(context);
    final ms = _picked;
    try {
      switch (action) {
        case 'copy':
          final text = [
            for (final m in ms)
              if (m.type == 'text' || m.type == 'poll') CustomEmojis.plain(m.content ?? ''),
          ].join('\n');
          await Clipboard.setData(ClipboardData(text: text));
          if (mounted) toast(context, l.t('copied'));
        case 'share':
          await shareMessages(context, ms.where((m) => m.type != 'call').toList());
        case 'download':
          for (final m in ms.where(_isDownloadable)) {
            if (!mounted) return;
            await downloadMessage(context, m);
          }
        case 'report':
          await reportMessages(context, ms.where((m) => m.senderId != myId && m.type != 'call').toList());
        case 'delete':
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              content: Text(l.t('deleteSelected').replaceAll('{n}', '${ms.length}')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.t('cancel'))),
                TextButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(l.t('delete'), style: TextStyle(color: Theme.of(c).colorScheme.error)),
                ),
              ],
            ),
          );
          if (ok != true) return;
          for (final m in ms) {
            _delete(m);
          }
      }
      if (mounted) setState(() => _selected.clear());
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  static bool _isDownloadable(Message m) =>
      m.mediaUrl != null && const {'image', 'video', 'voice', 'sticker', 'file'}.contains(m.type);

  PreferredSizeWidget _selectionBar(L l) {
    final ms = _selected.values;
    final mineOnly = ms.every((m) => m.senderId == myId);
    return AppBar(
      leading: IconButton(
        tooltip: l.t('cancel'),
        icon: const Icon(Icons.close),
        onPressed: () => setState(() => _selected.clear()),
      ),
      title: Text('${_selected.length}'),
      actions: [
        if (ms.any((m) => m.type == 'text' || m.type == 'poll'))
          IconButton(tooltip: l.t('copy'), icon: const Icon(Icons.copy), onPressed: () => _onSelection('copy')),
        if (ms.any((m) => m.type != 'call'))
          IconButton(
            tooltip: l.t('share'),
            icon: const Icon(Icons.share_outlined),
            onPressed: () => _onSelection('share'),
          ),
        if (ms.any(_isDownloadable))
          IconButton(
            tooltip: l.t('download'),
            icon: const Icon(Icons.download_rounded),
            onPressed: () => _onSelection('download'),
          ),
        if (ms.any((m) => m.senderId != myId && m.type != 'call'))
          IconButton(
            tooltip: l.t('reportMessage'),
            icon: const Icon(Icons.flag_outlined),
            onPressed: () => _onSelection('report'),
          ),
        if (mineOnly || _isOwner)
          IconButton(
            tooltip: l.t('deleteMessage'),
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _onSelection('delete'),
          ),
      ],
    );
  }

  void _delete(Message m) {
    setState(() => _deleted.add(m.id));
    Api.deleteMessage(m.id).catchError((Object e) {
      if (!mounted) return;
      setState(() => _deleted.remove(m.id));
      showError(context, e);
    });
  }

  /// The stream's copy, unless a local edit is newer than what it has seen.
  Message _current(Message m) {
    final local = _edited[m.id];
    return local != null && m.content != local.content ? local : m;
  }

  /// Takes the pending reply (if any) as message meta and clears the banner.
  Map<String, dynamic> _takeReply() {
    final r = _replyTo;
    if (r == null) return {};
    setState(() => _replyTo = null);
    final text = CustomEmojis.plain(r.content ?? '');
    return {
      'reply': {
        'id': r.id,
        'name': _members[r.senderId]?.displayName ?? '',
        'type': r.type,
        'text': r.type == 'text' ? text.substring(0, text.length.clamp(0, 120)) : null,
      },
    };
  }

  void _react(Message m, String emoji, List<Reaction> current) {
    final mine = current.where((r) => r.userId == myId).firstOrNull?.emoji;
    Api.react(m, emoji, current: mine).catchError((Object e) {
      if (mounted) showError(context, e);
    });
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() => _uploads++);
    try {
      await action();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _uploads--);
    }
  }

  void _sendText() {
    final t = _text.encoded.trim();
    if (t.isEmpty) return;
    _text.clear();
    final editing = _editing;
    if (editing != null) {
      setState(() => _editing = null);
      if (t == editing.content) return;
      setState(
        () => _edited[editing.id] = Message(
          id: editing.id,
          conversationId: editing.conversationId,
          senderId: editing.senderId,
          type: editing.type,
          content: t,
          mediaUrl: editing.mediaUrl,
          meta: {...editing.meta, 'edited': true}..remove('preview'),
          createdAt: editing.createdAt,
        ),
      );
      Api.editMessage(editing, t).catchError((Object e) {
        if (!mounted) return;
        setState(() => _edited.remove(editing.id));
        showError(context, e);
      });
      return;
    }
    _sayTyping(stop: true);
    Api.sendText(widget.conversationId, t, meta: _takeReply()).catchError((Object e) {
      if (mounted) showError(context, e);
    });
  }

  Future<void> _sendImage(XFile x, [Map<String, dynamic> reply = const {}]) => _guard(() async {
    final bytes = await x.readAsBytes();
    final img = await decodeImageFromList(bytes);
    final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'jpg';
    final url = await Api.upload(bytes, ext, contentTypeFor(x.name));
    await Api.send(
      widget.conversationId,
      type: 'image',
      mediaUrl: url,
      meta: {...reply, 'w': img.width, 'h': img.height},
    );
  });

  Future<void> _sendVideo(XFile x, [Map<String, dynamic> reply = const {}]) => _guard(() async {
    final bytes = await x.readAsBytes();
    final ext = x.name.contains('.') ? x.name.split('.').last.toLowerCase() : 'mp4';
    final url = await Api.upload(bytes, ext, contentTypeFor(x.name));
    await Api.send(widget.conversationId, type: 'video', mediaUrl: url, meta: reply);
  });

  Future<void> _sendFile(PlatformFile f, [Map<String, dynamic> reply = const {}]) => _guard(() async {
    final bytes = await f.readAsBytes();
    final ext = f.extension?.toLowerCase() ?? 'bin';
    final url = await Api.upload(bytes, ext, contentTypeFor(f.name));
    await Api.send(
      widget.conversationId,
      type: 'file',
      content: f.name,
      mediaUrl: url,
      meta: {...reply, 'size': bytes.length},
    );
  });

  void _sendSticker(StickerChoice s) {
    Api.send(widget.conversationId, type: 'sticker', mediaUrl: s.url, content: s.emoji, meta: _takeReply()).catchError((
      Object e,
    ) {
      if (mounted) showError(context, e);
      return <String, dynamic>{};
    });
  }

  Future<void> _attach() async {
    final l = L.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: Text(l.t('gallery')),
              onTap: () => Navigator.pop(c, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera),
              title: Text(l.t('camera')),
              onTap: () => Navigator.pop(c, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.videocam),
              title: Text(l.t('recordVideo')),
              onTap: () => Navigator.pop(c, 'recordVideo'),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text(l.t('file')),
              onTap: () => Navigator.pop(c, 'file'),
            ),
            if (!widget.isStatus)
              ListTile(
                leading: const Icon(Icons.poll_outlined),
                title: Text(l.t('poll')),
                onTap: () => Navigator.pop(c, 'poll'),
              ),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'gallery':
        final xs = await _picker.pickMultipleMedia(imageQuality: 80, maxWidth: 1920, maxHeight: 1920);
        if (xs.isEmpty || !mounted) return;
        // Nothing goes until it is looked over: some taken out, more added, words written.
        final picked = await Navigator.of(context).push<MediaToSend>(
          MaterialPageRoute(
            builder: (_) => MediaSendPage(files: xs, picker: _picker),
          ),
        );
        if (picked == null) return;
        final reply = _takeReply();
        for (final (i, x) in picked.files.indexed) {
          final r = i == 0 ? reply : const <String, dynamic>{};
          await (isVideoFile(x) ? _sendVideo(x, r) : _sendImage(x, r));
        }
        if (picked.caption.isNotEmpty) {
          await Api.sendText(widget.conversationId, picked.caption).catchError((Object e) {
            if (mounted) showError(context, e);
          });
        }
      case 'camera':
        final x = await _picker.pickImage(source: ImageSource.camera, imageQuality: 80, maxWidth: 1920);
        if (x != null) await _sendImage(x, _takeReply());
      case 'recordVideo':
        final x = await _picker.pickVideo(source: ImageSource.camera, maxDuration: const Duration(minutes: 3));
        if (x != null) await _sendVideo(x, _takeReply());
      case 'file':
        final files = await FilePicker.pickFiles();
        if (files.isEmpty) return;
        final reply = _takeReply();
        for (final (i, f) in files.indexed) {
          await _sendFile(f, i == 0 ? reply : const {});
        }
      case 'poll':
        if (!mounted) return;
        final p = await Navigator.of(context).push<NewPoll>(MaterialPageRoute(builder: (_) => const NewPollPage()));
        if (p == null) return;
        try {
          await Api.sendPoll(widget.conversationId, p.question, p.options, multi: p.multi, meta: _takeReply());
        } catch (e) {
          if (mounted) showError(context, e);
        }
    }
  }

  /// Phones record AAC. Browsers record what they can: Safari AAC, Chrome Opus/WebM.
  bool _recordingAac = true;

  Future<void> _startRecording() async {
    if (!await _recorder.hasPermission()) {
      if (mounted) toast(context, L.of(context).t('micDenied'));
      return;
    }
    _recBytes.clear();
    if (kIsWeb) {
      _recordingAac = await _recorder.isEncoderSupported(AudioEncoder.aacLc);
      final encoder = _recordingAac ? AudioEncoder.aacLc : AudioEncoder.opus;
      await _recorder.start(RecordConfig(encoder: encoder, bitRate: 64000), path: '');
    } else {
      final stream = await _recorder.startStream(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, numChannels: 1),
      );
      _recSub = stream.listen(_recBytes.add);
    }
    HapticFeedback.mediumImpact();
    setState(() {
      _recording = true;
      _cancelRecording = false;
      _locked = false;
      _paused = false;
      _recBefore = Duration.zero;
      _recStart = DateTime.now();
    });
    _recTicker = Timer.periodic(const Duration(milliseconds: 250), (_) => setState(() {}));
  }

  /// Ends the recording and returns its audio (null when there is none).
  Future<Uint8List?> _finishRecording() async {
    _recTicker?.cancel();
    await _preview?.stop();
    final path = await _recorder.stop();
    if (kIsWeb) return path == null ? null : await XFile(path).readAsBytes();
    await _recSub?.asFuture<void>().timeout(const Duration(seconds: 2), onTimeout: () {});
    _recSub = null;
    return _recBytes.takeBytes();
  }

  void _resetRecording() {
    _preview?.dispose();
    _preview = null;
    setState(() {
      _recording = false;
      _locked = false;
      _paused = false;
    });
  }

  /// Finger lifted (sends unless slid away to cancel), or the send button when locked.
  Future<void> _stopRecording() async {
    if (!_recording) return;
    final ms = _recElapsed.inMilliseconds;
    final cancel = _cancelRecording;
    final bytes = await _finishRecording();
    _resetRecording();
    if (cancel || bytes == null || bytes.isEmpty || ms < 700) return;
    final reply = _takeReply();
    await _guard(() async {
      final url = kIsWeb
          ? (_recordingAac
                ? await Api.upload(bytes, 'm4a', 'audio/mp4')
                : await Api.upload(bytes, 'webm', 'audio/webm'))
          : await Api.upload(bytes, 'aac', 'audio/aac');
      await Api.send(widget.conversationId, type: 'voice', mediaUrl: url, meta: {...reply, 'ms': ms});
    });
  }

  Future<void> _deleteRecording() async {
    await _finishRecording();
    _recBytes.clear();
    _resetRecording();
  }

  /// Pausing makes what was recorded so far playable; continuing stops the playback.
  Future<void> _togglePause() async {
    if (_paused) {
      await _preview?.pause();
      await _recorder.resume();
      setState(() {
        _paused = false;
        _recStart = DateTime.now();
      });
      return;
    }
    await _recorder.pause();
    setState(() {
      _recBefore = _recElapsed;
      _paused = true;
    });
    if (kIsWeb) return; // the browser only hands over the audio when recording stops
    final file = File('${(await getTemporaryDirectory()).path}/voice_preview.aac');
    await file.writeAsBytes(_recBytes.toBytes());
    final player = _preview ??= AudioPlayer();
    await player.setFilePath(file.path);
    if (mounted) setState(() {});
  }

  /// Anyone may rename the group or change its photo there; show the result here.
  Future<void> _openGroupInfo() async {
    final r = await Navigator.of(context).push<GroupInfoResult>(
      MaterialPageRoute(
        builder: (_) => GroupInfoPage(conversationId: widget.conversationId, name: _title, avatarUrl: _avatarUrl),
      ),
    );
    if (r == null || !mounted) return;
    setState(() {
      _title = r.name;
      _avatarUrl = r.avatarUrl;
    });
  }

  void _call(bool video) {
    if (_block != null) return toast(context, L.of(context).t('cantCallBlocked'));
    if (widget.isGroup) {
      if (_members.length < 2) return;
      CallService.instance.callGroup(
        context,
        _members.values.toList(),
        video: video,
        conversationId: widget.conversationId,
        groupName: _title,
      );
      return;
    }
    final peer = _peer;
    if (peer == null) return;
    CallService.instance.call(context, peer, video: video, conversationId: widget.conversationId);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_emojis && _selected.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) {
          setState(() {
            if (_selected.isNotEmpty) {
              _selected.clear();
            } else {
              _emojis = false;
            }
          });
        }
      },
      child: Scaffold(
        appBar: _selected.isNotEmpty
            ? _selectionBar(l)
            : AppBar(
                titleSpacing: 0,
                title: InkWell(
                  onTap: widget.isGroup
                      ? _openGroupInfo
                      : _peer == null
                      ? null
                      : () => _openProfile(_peer!),
                  child: Row(
                    children: [
                      OnlineDot(
                        online: _seen?.online == true,
                        away: _seen?.away == true,
                        child: Avatar(
                          name: _title,
                          url: _avatarUrl ?? _peer?.avatarUrl,
                          radius: 18,
                          group: widget.isGroup && _avatarUrl == null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _title.isEmpty ? (_peer?.displayName ?? '') : _title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            ?_subtitle(l),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  if (!widget.isStatus) ...[
                    IconButton(
                      tooltip: l.t('videoCall'),
                      icon: const Icon(Icons.videocam_outlined),
                      onPressed: () => _call(true),
                    ),
                    IconButton(
                      tooltip: l.t('voiceCall'),
                      icon: const Icon(Icons.call_outlined),
                      onPressed: () => _call(false),
                    ),
                  ],
                  if (widget.isGroup) IconButton(icon: const Icon(Icons.info_outline), onPressed: _openGroupInfo),
                  if (!widget.isGroup && !widget.isStatus && _peer != null)
                    PopupMenuButton<String>(
                      onSelected: (v) => v == 'profile' ? _openProfile(_peer!) : _toggleBlock(),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'profile', child: Text(l.t('viewProfile'))),
                        PopupMenuItem(
                          value: 'block',
                          child: Text(l.t(Peers.blocked.contains(_peer!.id) ? 'unblock' : 'block')),
                        ),
                      ],
                    ),
                ],
              ),
        body: Column(
          children: [
            if (widget.isStatus)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  l.t('statusHint'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Expanded(
              child: StreamBuilder<List<Message>>(
                stream: _messages,
                builder: (context, snap) {
                  if (snap.hasError) return Center(child: Text('${l.t('error')}\n${snap.error}'));
                  final oldest = DateTime.now().subtract(Api.statusLife);
                  final msgs = snap.data
                      ?.where((m) => !_deleted.contains(m.id) && (!widget.isStatus || m.createdAt.isAfter(oldest)))
                      .map(_current)
                      .toList();
                  if (msgs == null) return const Center(child: CircularProgressIndicator());
                  _markRead(msgs);
                  _soundForNew(msgs);
                  return StreamBuilder<Map<String, List<Reaction>>>(
                    stream: _reactions,
                    builder: (context, rsnap) {
                      final reactions = rsnap.data ?? const {};
                      return StreamBuilder<Map<String, ({DateTime? delivered, DateTime? read})>>(
                        stream: _marks,
                        builder: (context, msnap) => StreamBuilder<Map<String, List<Vote>>>(
                          stream: _votes,
                          builder: (context, vsnap) {
                            final votes = vsnap.data ?? const {};
                            final others = (msnap.data ?? const {}).entries
                                .where((e) => e.key != myId)
                                .map((e) => e.value)
                                .toList();
                            return ListView.builder(
                              reverse: true,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              itemCount: msgs.length,
                              itemBuilder: (context, i) {
                                final m = msgs[i];
                                final older = i + 1 < msgs.length ? msgs[i + 1] : null;
                                final newDay = older == null || !DateUtils.isSameDay(older.createdAt, m.createdAt);
                                final sameSender = !newDay && older.senderId == m.senderId;
                                final mine = m.senderId == myId;
                                final sender = _members[m.senderId];
                                return Column(
                                  children: [
                                    if (newDay) _DateChip(date: m.createdAt),
                                    MessageBubble(
                                      key: ValueKey(m.id),
                                      message: m,
                                      mine: mine,
                                      senderName: widget.isGroup && !mine && !sameSender ? sender?.displayName : null,
                                      compact: sameSender,
                                      reactions: reactions[m.id] ?? const [],
                                      onReply: (m) => setState(() {
                                        _replyTo = m;
                                        if (_editing != null) _cancelEdit();
                                      }),
                                      onEdit: _startEdit,
                                      onDelete: _delete,
                                      canDeleteAny: _isOwner,
                                      onSenderTap: sender == null ? null : () => _openProfile(sender),
                                      onReact: (e) => _react(m, e, reactions[m.id] ?? const []),
                                      receipt: mine && !widget.isStatus && msnap.hasData && m.type != 'call'
                                          ? Peers.receipt(m.createdAt, others)
                                          : null,
                                      votes: votes[m.id] ?? const [],
                                      people: _members,
                                      onSelect: widget.isStatus ? null : () => _toggleSelect(m),
                                      selecting: _selected.isNotEmpty,
                                      selected: _selected.containsKey(m.id),
                                    ),
                                  ],
                                );
                              },
                            );
                          },
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            if (_editing != null)
              _ReplyBanner(
                icon: Icons.edit_outlined,
                name: l.t('editMessage'),
                label: _editing!.content ?? '',
                onClose: _cancelEdit,
              )
            else if (_replyTo != null)
              _ReplyBanner(
                icon: Icons.reply,
                name: _replyTo!.senderId == myId ? l.t('you') : (_members[_replyTo!.senderId]?.displayName ?? ''),
                label: lastMessageLabel(l, _replyTo!.type, _replyTo!.content),
                onClose: () => setState(() => _replyTo = null),
              ),
            if (_uploads > 0) LinearProgressIndicator(minHeight: 2, backgroundColor: scheme.surfaceContainerHighest),
            SafeArea(
              top: false,
              child: _block != null
                  ? _BlockedBar(blockedByMe: _block == 'me', onUnblock: _toggleBlock)
                  : !_canSend
                  ? _NoSendBar(text: l.t(_rules!.members[myId]?.canSend == false ? 'youCantSend' : 'onlyOwnersSend'))
                  : _locked
                  ? _LockedRecorder(
                      elapsed: _recElapsed,
                      paused: _paused,
                      preview: _preview,
                      onSend: _stopRecording,
                      onPause: _togglePause,
                      onDelete: _deleteRecording,
                    )
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (!_recording) ...[
                            IconButton(
                              tooltip: l.t(_emojis ? 'keyboard' : 'emoji'),
                              icon: Icon(_emojis ? Icons.keyboard_outlined : Icons.emoji_emotions_outlined),
                              onPressed: _toggleEmojis,
                            ),
                            IconButton(
                              tooltip: l.t('stickers'),
                              icon: const Icon(Icons.sticky_note_2_outlined),
                              onPressed: () => showStickerPanel(context, onPick: _sendSticker),
                            ),
                          ],
                          Expanded(
                            child: _recording
                                ? _RecordingBar(elapsed: _recElapsed, cancelling: _cancelRecording)
                                : TextField(
                                    controller: _text,
                                    focusNode: _focus,
                                    minLines: 1,
                                    maxLines: 6,
                                    textCapitalization: TextCapitalization.sentences,
                                    decoration: InputDecoration(
                                      hintText: l.t('typeMessage'),
                                      isDense: true,
                                      suffixIcon: _text.text.isEmpty
                                          ? IconButton(icon: const Icon(Icons.attach_file), onPressed: _attach)
                                          : null,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 6),
                          _text.text.trim().isNotEmpty
                              ? FloatingActionButton.small(
                                  heroTag: null,
                                  elevation: 0,
                                  onPressed: _sendText,
                                  child: Icon(_editing != null ? Icons.check_rounded : Icons.send_rounded),
                                )
                              : GestureDetector(
                                  onTap: () => toast(context, l.t('holdToRecord')),
                                  onLongPressStart: (_) => _startRecording(),
                                  onLongPressMoveUpdate: (d) {
                                    if (!_recording || _locked) return;
                                    // Up onto the lock: keep recording without holding.
                                    if (d.offsetFromOrigin.dy < -_lockDistance) {
                                      HapticFeedback.mediumImpact();
                                      setState(() {
                                        _locked = true;
                                        _cancelRecording = false;
                                      });
                                      return;
                                    }
                                    final cancel = d.offsetFromOrigin.dx.abs() > 90;
                                    if (cancel != _cancelRecording) setState(() => _cancelRecording = cancel);
                                  },
                                  onLongPressEnd: (_) {
                                    if (!_locked) _stopRecording();
                                  },
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    alignment: Alignment.bottomCenter,
                                    children: [
                                      if (_recording)
                                        Positioned(
                                          bottom: 64,
                                          child: _LockHint(
                                            color: scheme.surfaceContainerHighest,
                                            fg: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      AnimatedContainer(
                                        duration: const Duration(milliseconds: 150),
                                        width: _recording ? 56 : 40,
                                        height: _recording ? 56 : 40,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: _recording ? scheme.error : scheme.primaryContainer,
                                        ),
                                        child: Icon(
                                          Icons.mic,
                                          color: _recording ? scheme.onError : scheme.onPrimaryContainer,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                        ],
                      ),
                    ),
            ),
            if (_emojis && _block == null && _canSend && !_recording)
              SizedBox(
                height: 280,
                child: SafeArea(
                  top: false,
                  child: EmojiPanel(
                    onEmoji: (e) => _text.insert(text: e),
                    onCustom: (p) => _text.insert(path: p),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

const _lockDistance = 80.0;

/// In place of the message box in a chat where someone blocked the other.
class _BlockedBar extends StatelessWidget {
  const _BlockedBar({required this.blockedByMe, required this.onUnblock});

  final bool blockedByMe;
  final VoidCallback onUnblock;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.t(blockedByMe ? 'youBlocked' : 'blockedYou'),
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          if (blockedByMe) TextButton(onPressed: onUnblock, child: Text(l.t('unblock'))),
        ],
      ),
    );
  }
}

/// In place of the message box where this person can't send (a channel).
class _NoSendBar extends StatelessWidget {
  const _NoSendBar({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.campaign_outlined, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    ),
  );
}

/// Above the mic while it is held: slide up to here to lock the recording.
class _LockHint extends StatelessWidget {
  const _LockHint({required this.color, required this.fg});

  final Color color;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(20)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lock_outline, size: 20, color: fg),
          Icon(Icons.keyboard_arrow_up_rounded, size: 20, color: fg),
        ],
      ),
    );
  }
}

/// A locked recording: what was recorded (playable while paused) above
/// delete, pause / continue and send.
class _LockedRecorder extends StatelessWidget {
  const _LockedRecorder({
    required this.elapsed,
    required this.paused,
    required this.preview,
    required this.onSend,
    required this.onPause,
    required this.onDelete,
  });

  final Duration elapsed;
  final bool paused;
  final AudioPlayer? preview;
  final VoidCallback onSend;
  final VoidCallback onPause;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final scheme = Theme.of(context).colorScheme;
    final player = preview;
    const tabular = TextStyle(fontFeatures: [ui.FontFeature.tabularFigures()]);
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(24)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 48,
            child: paused && player != null
                ? StreamBuilder<PlayerState>(
                    stream: player.playerStateStream,
                    builder: (_, snap) {
                      final playing =
                          snap.data?.playing == true && snap.data?.processingState != ProcessingState.completed;
                      return Row(
                        children: [
                          IconButton(
                            icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                            onPressed: () async {
                              if (playing) return player.pause();
                              if (player.processingState == ProcessingState.completed) {
                                await player.seek(Duration.zero);
                              }
                              await player.play();
                            },
                          ),
                          Expanded(
                            child: StreamBuilder<Duration>(
                              stream: player.positionStream,
                              builder: (_, pos) {
                                final total = player.duration ?? elapsed;
                                final at = pos.data ?? Duration.zero;
                                final max = total.inMilliseconds.toDouble().clamp(1, double.infinity).toDouble();
                                return Slider(
                                  max: max,
                                  value: at.inMilliseconds.toDouble().clamp(0, max),
                                  onChanged: (v) => player.seek(Duration(milliseconds: v.round())),
                                );
                              },
                            ),
                          ),
                          Text(formatDuration(elapsed), style: tabular),
                        ],
                      );
                    },
                  )
                : Row(
                    children: [
                      Icon(
                        paused ? Icons.pause_circle_outline : Icons.fiber_manual_record,
                        color: scheme.error,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Text(formatDuration(elapsed), style: tabular),
                    ],
                  ),
          ),
          // Laid out by reading direction: in Arabic delete sits on the right, send on the left.
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: l.t('delete'),
                icon: Icon(Icons.delete_outline, color: scheme.error, size: 28),
                onPressed: onDelete,
              ),
              IconButton.filledTonal(
                tooltip: paused ? l.t('resumeRecording') : l.t('pauseRecording'),
                icon: Icon(paused ? Icons.mic : Icons.pause_rounded),
                onPressed: onPause,
              ),
              FloatingActionButton.small(
                heroTag: null,
                elevation: 0,
                tooltip: l.t('send'),
                onPressed: onSend,
                child: const Icon(Icons.send_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RecordingBar extends StatelessWidget {
  const _RecordingBar({required this.elapsed, required this.cancelling});

  final Duration elapsed;
  final bool cancelling;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(24)),
      child: Row(
        children: [
          Icon(cancelling ? Icons.delete_outline : Icons.fiber_manual_record, color: scheme.error, size: 20),
          const SizedBox(width: 8),
          Text(formatDuration(elapsed), style: const TextStyle(fontFeatures: [ui.FontFeature.tabularFigures()])),
          const Spacer(),
          Flexible(
            child: Text(
              cancelling ? l.t('cancel') : '‹ ${l.t('cancel')} ›   ${l.t('releaseToSend')}',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _DateChip extends StatelessWidget {
  const _DateChip({required this.date});

  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final now = DateTime.now();
    final label = DateUtils.isSameDay(date, now)
        ? l.t('today')
        : DateUtils.isSameDay(date, now.subtract(const Duration(days: 1)))
        ? l.t('yesterday')
        : formatChatDate(context, date);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(label, style: Theme.of(context).textTheme.labelSmall),
      ),
    );
  }
}

class _ReplyBanner extends StatelessWidget {
  const _ReplyBanner({required this.icon, required this.name, required this.label, required this.onClose});

  final IconData icon;
  final String name;
  final String label;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        border: BorderDirectional(start: BorderSide(color: scheme.primary, width: 4)),
      ),
      child: Row(
        children: [
          Icon(icon, color: scheme.primary, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
                ),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(icon: const Icon(Icons.close), onPressed: onClose),
        ],
      ),
    );
  }
}
