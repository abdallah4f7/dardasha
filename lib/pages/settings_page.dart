import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/accounts.dart';
import '../services/api.dart';
import '../services/games.dart';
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
  bool _usageAccess = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _load();
    _checkUsageAccess();
    // Back from Android's settings, perhaps with usage access now granted.
    _life = AppLifecycleListener(
      onResume: () async {
        final had = _usageAccess;
        await _checkUsageAccess();
        if (!had && _usageAccess) await Games.resumeWatcher();
      },
    );
  }

  @override
  void dispose() {
    _player.dispose();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final accounts = await Accounts.all();
    final people = <String, Profile>{};
    for (final id in {...Settings.people.keys, ...Settings.ringPeople.keys}) {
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
      // The ringtones don't fit a half-height sheet: the list scrolls and Save stays in sight.
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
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
                  ],
                ),
              ),
              const Divider(height: 1),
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

  /// Picks people, then the sound (or ringtone) they get: into [map], starting from [start].
  Future<void> _addPeople<T extends Tone>(Map<String, T> map, T start) async {
    final ids = await Navigator.of(
      context,
    ).push<List<String>>(MaterialPageRoute(builder: (_) => NewChatPage(pickMany: true, exclude: {myId, ...map.keys})));
    if (ids == null || ids.isEmpty || !mounted) return;
    final tone = await _pickTone(start);
    if (tone == null) return;
    for (final id in ids) {
      map[id] = tone;
    }
    await _saveNotifications();
    await _load();
  }

  /// Each person given their own sound in [map], to change or remove.
  List<Widget> _peopleTiles<T extends Tone>(L l, Map<String, T> map) => [
    for (final e in map.entries)
      ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 32, end: 8),
        leading: Avatar(name: _people[e.key]?.displayName ?? '', url: _people[e.key]?.avatarUrl, radius: 16),
        title: Text(_people[e.key]?.displayName ?? '…'),
        subtitle: Text(_toneName(l, e.value)),
        onTap: () async {
          final t = await _pickTone(e.value);
          if (t == null) return;
          map[e.key] = t;
          await _saveNotifications();
        },
        trailing: IconButton(
          tooltip: l.t('remove'),
          icon: const Icon(Icons.close),
          onPressed: () {
            map.remove(e.key);
            _saveNotifications();
          },
        ),
      ),
  ];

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

  Future<void> _setShareGames(bool on) async {
    try {
      await Games.setShare(on);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    await _checkUsageAccess();
    if (on && Games.canWatchPhone && !_usageAccess && mounted) {
      final l = L.of(context);
      final open = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(l.t('usageAccess')),
          content: Text(l.t('usageAccessBody')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.t('later'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(l.t('openSettings'))),
          ],
        ),
      );
      if (open == true) await Games.openUsageAccess();
    }
    if (mounted) setState(() {});
  }

  Future<void> _checkUsageAccess() async {
    final has = await Games.hasUsageAccess();
    if (mounted && has != _usageAccess) setState(() => _usageAccess = has);
  }

  /// A game typed in by hand, for any device; it shows for six hours.
  Future<void> _typeGame() async {
    final l = L.of(context);
    final name = TextEditingController();
    var device = 'console';
    final r = await showDialog<(String?, String)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(l.t('typeGame')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                maxLength: 80,
                decoration: InputDecoration(hintText: l.t('gameName')),
              ),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'phone', icon: const Icon(Icons.smartphone), tooltip: l.t('onPhone')),
                  ButtonSegment(value: 'pc', icon: const Icon(Icons.computer), tooltip: l.t('onPc')),
                  ButtonSegment(value: 'console', icon: const Icon(Icons.sports_esports), tooltip: l.t('onConsole')),
                ],
                selected: {device},
                onSelectionChanged: (s) => set(() => device = s.first),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, (null, device)), child: Text(l.t('stopPlaying'))),
            FilledButton(onPressed: () => Navigator.pop(c, (name.text.trim(), device)), child: Text(l.t('save'))),
          ],
        ),
      ),
    );
    if (r == null) return;
    try {
      await Games.setManual(r.$1 == null || r.$1!.isEmpty ? null : r.$1, r.$2);
      if (mounted) toast(context, l.t(r.$1 == null || r.$1!.isEmpty ? 'gameCleared' : 'gameSaved'));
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
              onTap: () => _addPeople(Settings.people, Settings.tone),
            ),
            ..._peopleTiles(l, Settings.people),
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
          ListTile(
            leading: const Icon(Icons.contact_phone_outlined),
            title: Text(l.t('peopleRings')),
            subtitle: Text(l.t('peopleRingsHint')),
            trailing: const Icon(Icons.person_add_alt_1_outlined),
            onTap: () => _addPeople(Settings.ringPeople, Settings.ring),
          ),
          ..._peopleTiles(l, Settings.ringPeople),
          _header(l.t('games')),
          SwitchListTile(
            secondary: const Icon(Icons.sports_esports_outlined),
            title: Text(l.t('shareGames')),
            subtitle: Text(l.t('shareGamesHint')),
            value: Games.share,
            onChanged: _setShareGames,
          ),
          if (Games.share && Games.canWatchPhone && !_usageAccess)
            ListTile(
              leading: Icon(Icons.info_outline, color: scheme.error),
              title: Text(l.t('usageAccess')),
              subtitle: Text(l.t('usageAccessHint')),
              onTap: Games.openUsageAccess,
            ),
          if (Games.share)
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(l.t('typeGame')),
              subtitle: Text(l.t('typeGameHint')),
              onTap: _typeGame,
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
