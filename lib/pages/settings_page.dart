import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/accounts.dart';
import '../services/api.dart';
import '../services/presence.dart';
import '../services/push.dart';
import '../services/settings.dart';
import '../widgets/avatar.dart';
import '../widgets/block.dart';
import '../widgets/common.dart';
import 'auth_page.dart';
import 'new_chat_page.dart';

const _sounds = MethodChannel('dardasha/sounds');

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _player = AudioPlayer();
  Map<String, Profile> _people = {};
  List<SavedAccount> _accounts = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final accounts = await Accounts.all();
    final people = <String, Profile>{};
    for (final id in Settings.people.keys) {
      final p = await Api.profile(id).catchError((_) => null);
      if (p != null) people[id] = p;
    }
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _people = people;
    });
  }

  Future<void> _saveNotifications() async {
    setState(() {});
    await Settings.saveNotifications();
    await Push.syncSettings();
  }

  String _toneName(L l, Tone t) => t.id != null ? l.t('${t is Ring ? 'ring' : 'tone'}_${t.id}') : (t.title ?? '');

  Future<void> _play(Tone t) async {
    try {
      await _player.stop();
      t.asset != null ? await _player.setAsset(t.asset!) : await _player.setUrl(t.uri!);
      await _player.play();
    } catch (_) {} // a phone sound may be gone; the list still works
  }

  /// Dardasha's sounds, each played when tapped, and the phone's own: message
  /// sounds, or ringtones when [current] is a [Ring].
  Future<T?> _pickTone<T extends Tone>(T current) {
    final l = L.of(context);
    final ring = current is Ring;
    final choices = (ring ? Ring.builtIn : Tone.builtIn).cast<T>();
    var picked = current;
    return showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final t in choices)
                ListTile(
                  leading: Icon(t == picked ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                  title: Text(_toneName(l, t)),
                  trailing: const Icon(Icons.play_arrow_rounded),
                  onTap: () {
                    setSheet(() => picked = t);
                    _play(t);
                  },
                ),
              if (Push.available)
                ListTile(
                  leading: Icon(picked.uri != null ? Icons.radio_button_checked : Icons.library_music_outlined),
                  title: Text(l.t(ring ? 'phoneRing' : 'phoneSound')),
                  subtitle: picked.uri != null ? Text(picked.title ?? '') : null,
                  onTap: () async {
                    final r = await _sounds.invokeMapMethod<String, dynamic>('pick', {
                      'current': picked.uri,
                      'type': ring ? 'ringtone' : 'notification',
                    });
                    if (r == null) return;
                    final uri = r['uri'] as String;
                    final title = r['title'] as String? ?? '';
                    setSheet(() => picked = (ring ? Ring.phone(uri, title) : Tone.phone(uri, title)) as T);
                  },
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(onPressed: () => Navigator.pop(c, picked), child: Text(l.t('save'))),
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(_player.stop);
  }

  Future<void> _addPeople() async {
    final ids = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(builder: (_) => NewChatPage(pickMany: true, exclude: {myId, ...Settings.people.keys})),
    );
    if (ids == null || ids.isEmpty || !mounted) return;
    final tone = await _pickTone(Settings.tone);
    if (tone == null) return;
    for (final id in ids) {
      Settings.people[id] = tone;
    }
    await _saveNotifications();
    await _load();
  }

  Future<void> _switchTo(SavedAccount a) async {
    try {
      await Accounts.switchTo(a);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(L.of(context).t('accountEnded'))));
      _load();
    }
  }

  /// The sign-in page over this one; signing in moves to the new account and
  /// the old one stays saved to switch back to.
  void _addAccount() {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AuthPage()));
  }

  Future<void> _delete() async {
    final l = L.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.t('deleteAccount')),
        content: Text(l.t('deleteAccountBody')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.t('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
            onPressed: () => Navigator.pop(c, true),
            child: Text(l.t('deleteForGood')),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await Accounts.deleteMine();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _privacy(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) setState(() {});
  }

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final scheme = Theme.of(context).colorScheme;
    final others = _accounts.where((a) => a.id != myId).toList();
    return Scaffold(
      appBar: AppBar(title: Text(l.t('settings'))),
      body: ListView(
        children: [
          if (Push.available) ...[
            _header(l.t('notifications')),
            SwitchListTile(
              secondary: const Icon(Icons.chat_bubble_outline),
              title: Text(l.t('messageNotifications')),
              value: Settings.messages,
              onChanged: (v) {
                Settings.messages = v;
                _saveNotifications();
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.call_outlined),
              title: Text(l.t('callNotifications')),
              subtitle: Settings.calls ? null : Text(l.t('callNotificationsHint')),
              value: Settings.calls,
              onChanged: (v) {
                Settings.calls = v;
                _saveNotifications();
              },
            ),
            ListTile(
              enabled: Settings.messages,
              leading: const Icon(Icons.music_note_outlined),
              title: Text(l.t('notificationSound')),
              subtitle: Text(_toneName(l, Settings.tone)),
              onTap: () async {
                final t = await _pickTone(Settings.tone);
                if (t == null) return;
                Settings.tone = t;
                await _saveNotifications();
              },
            ),
            ListTile(
              enabled: Settings.messages,
              leading: const Icon(Icons.record_voice_over_outlined),
              title: Text(l.t('peopleSounds')),
              subtitle: Text(l.t('peopleSoundsHint')),
              trailing: const Icon(Icons.person_add_alt_1_outlined),
              onTap: _addPeople,
            ),
            for (final e in Settings.people.entries)
              ListTile(
                contentPadding: const EdgeInsetsDirectional.only(start: 32, end: 8),
                leading: Avatar(name: _people[e.key]?.displayName ?? '', url: _people[e.key]?.avatarUrl, radius: 16),
                title: Text(_people[e.key]?.displayName ?? '…'),
                subtitle: Text(_toneName(l, e.value)),
                onTap: () async {
                  final t = await _pickTone(e.value);
                  if (t == null) return;
                  Settings.people[e.key] = t;
                  await _saveNotifications();
                },
                trailing: IconButton(
                  tooltip: l.t('remove'),
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    Settings.people.remove(e.key);
                    _saveNotifications();
                  },
                ),
              ),
          ],
          _header(l.t('callsSection')),
          ListTile(
            leading: const Icon(Icons.ring_volume_outlined),
            title: Text(l.t('ringtone')),
            subtitle: Text(_toneName(l, Settings.ring)),
            onTap: () async {
              final r = await _pickTone(Settings.ring);
              if (r == null) return;
              Settings.ring = r;
              await _saveNotifications();
            },
          ),
          _header(l.t('privacy')),
          SwitchListTile(
            secondary: const Icon(Icons.done_all_rounded),
            title: Text(l.t('readReceipts')),
            subtitle: Text(l.t('readReceiptsHint')),
            value: !Peers.hideRead,
            onChanged: (v) => _privacy(() => Peers.setHideRead(!v)),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.visibility_outlined),
            title: Text(l.t('lastSeenSetting')),
            subtitle: Text(l.t('lastSeenHint')),
            value: !Peers.hideSeen,
            onChanged: (v) => _privacy(() => Peers.setHideSeen(!v)),
          ),
          ListTile(
            leading: const Icon(Icons.block),
            title: Text(l.t('blockedPeople')),
            trailing: Text('${Peers.blocked.length}'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BlockedPage())),
          ),
          _header(l.t('appearance')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(value: ThemeMode.system, label: Text(l.t('themeSystem'))),
                ButtonSegment(
                  value: ThemeMode.light,
                  icon: const Icon(Icons.light_mode_outlined),
                  label: Text(l.t('themeLight')),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  icon: const Icon(Icons.dark_mode_outlined),
                  label: Text(l.t('themeDark')),
                ),
              ],
              selected: {Settings.theme.value},
              onSelectionChanged: (s) => Settings.setTheme(s.first),
            ),
          ),
          _header(l.t('language')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: SegmentedButton<String>(
              segments: [
                ButtonSegment(value: '', label: Text(l.t('themeSystem'))),
                const ButtonSegment(value: 'ar', label: Text('العربية')),
                const ButtonSegment(value: 'en', label: Text('English')),
              ],
              selected: {Settings.language.value ?? ''},
              onSelectionChanged: (s) async {
                await Settings.setLanguage(s.first.isEmpty ? null : s.first);
                await Push.syncSettings(); // notifications come in the new language
              },
            ),
          ),
          _header(l.t('account')),
          for (final a in others)
            ListTile(
              leading: Avatar(name: a.name, url: a.avatarUrl, radius: 18),
              title: Text(a.name),
              subtitle: Text(l.t('switchAccount')),
              trailing: const Icon(Icons.swap_horiz),
              onTap: () => _switchTo(a),
            ),
          ListTile(leading: const Icon(Icons.person_add_outlined), title: Text(l.t('addAccount')), onTap: _addAccount),
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(l.t('logout')),
            onTap: () async {
              Navigator.of(context).popUntil((r) => r.isFirst);
              await Accounts.signOut();
            },
          ),
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: scheme.error),
            title: Text(l.t('deleteAccount'), style: TextStyle(color: scheme.error)),
            onTap: _delete,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// The people I blocked, each with a button to unblock.
class BlockedPage extends StatefulWidget {
  const BlockedPage({super.key});

  @override
  State<BlockedPage> createState() => _BlockedPageState();
}

class _BlockedPageState extends State<BlockedPage> {
  List<Profile>? _people;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final people = <Profile>[];
    for (final id in Peers.blocked) {
      final p = await Api.profile(id).catchError((_) => null);
      if (p != null) people.add(p);
    }
    if (mounted) setState(() => _people = people);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final people = _people;
    return Scaffold(
      appBar: AppBar(title: Text(l.t('blockedPeople'))),
      body: people == null
          ? const Center(child: CircularProgressIndicator())
          : people.isEmpty
          ? Center(child: Text(l.t('noBlocked')))
          : ListView(
              children: [
                for (final p in people)
                  ListTile(
                    leading: Avatar(name: p.displayName, url: p.avatarUrl),
                    title: Text(p.displayName),
                    subtitle: Text('@${p.username}', textDirection: TextDirection.ltr),
                    trailing: TextButton(
                      onPressed: () async {
                        if (await toggleBlock(context, p)) _load();
                      },
                      child: Text(l.t('unblock')),
                    ),
                  ),
              ],
            ),
    );
  }
}
