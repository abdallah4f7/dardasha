import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/api.dart';
import 'avatar.dart';
import 'common.dart';

/// One person's choice in a poll. Someone may hold several in a poll that allows it.
typedef Vote = ({String userId, int option});

/// A new poll's question, its answers, and whether more than one may be picked.
typedef NewPoll = ({String question, List<String> options, bool multi});

/// A poll in a chat: tap an answer to vote, tap it again to take the vote back.
/// Everyone in the chat sees the counts and who voted for what.
class PollContent extends StatefulWidget {
  const PollContent({
    super.key,
    required this.message,
    required this.votes,
    required this.color,
    this.people = const {},
  });

  /// Who is voting; tests set it, as they have no signed-in account.
  static String Function() me = () => myId;

  final Message message;
  final List<Vote> votes;
  final Color color;

  /// The chat's members, for the list of who voted.
  final Map<String, Profile> people;

  @override
  State<PollContent> createState() => _PollContentState();
}

class _PollContentState extends State<PollContent> {
  String get _me => PollContent.me();

  /// My answers as just tapped, shown until the server's votes catch up.
  List<int>? _mine;

  List<String> get _options => [for (final o in widget.message.meta['options'] as List? ?? const []) '$o'];
  bool get _multi => widget.message.meta['multi'] == true;

  @override
  void didUpdateWidget(PollContent old) {
    super.didUpdateWidget(old);
    if (_mine != null && _sameAs(_fromServer)) _mine = null;
  }

  List<int> get _fromServer => [
    for (final v in widget.votes)
      if (v.userId == _me) v.option,
  ]..sort();

  bool _sameAs(List<int> other) {
    final a = [...?_mine]..sort();
    return a.length == other.length && Iterable.generate(a.length).every((i) => a[i] == other[i]);
  }

  Future<void> _tap(int option) async {
    final now = _mine ?? _fromServer;
    final next = _multi
        ? (now.contains(option) ? (now.where((o) => o != option).toList()) : [...now, option])
        : (now.length == 1 && now.first == option ? <int>[] : [option]);
    setState(() => _mine = next);
    try {
      await Api.vote(widget.message.id, next);
    } catch (e) {
      if (!mounted) return;
      setState(() => _mine = null);
      showError(context, e);
    }
  }

  /// Everyone's votes, with mine as just tapped.
  List<Vote> get _shown {
    final mine = _mine;
    if (mine == null) return widget.votes;
    return [
      for (final v in widget.votes)
        if (v.userId != _me) v,
      for (final o in mine) (userId: _me, option: o),
    ];
  }

  void _showVoters(List<Vote> votes) {
    final l = L.of(context);
    final options = _options;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * .7),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Text(widget.message.content ?? '', style: Theme.of(c).textTheme.titleMedium),
              for (final (i, o) in options.indexed) ...[
                const SizedBox(height: 14),
                Text(
                  '$o · ${votes.where((v) => v.option == i).length}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: Theme.of(c).colorScheme.primary),
                ),
                for (final v in votes.where((v) => v.option == i))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Avatar(
                      name: widget.people[v.userId]?.displayName ?? '?',
                      url: widget.people[v.userId]?.avatarUrl,
                      radius: 16,
                    ),
                    title: Text(v.userId == _me ? l.t('you') : (widget.people[v.userId]?.displayName ?? '')),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final color = widget.color;
    final options = _options;
    final votes = _shown;
    final mine = {
      for (final v in votes)
        if (v.userId == _me) v.option,
    };
    final voters = votes.map((v) => v.userId).toSet().length;
    final most = Iterable.generate(
      options.length,
      (i) => votes.where((v) => v.option == i).length,
    ).fold(0, (a, b) => a > b ? a : b);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 220),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.poll_outlined, size: 18, color: color.withValues(alpha: .8)),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    widget.message.content ?? '',
                    style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              l.t(_multi ? 'pollPickMany' : 'pollPickOne'),
              style: TextStyle(color: color.withValues(alpha: .7), fontSize: 12),
            ),
            const SizedBox(height: 6),
            for (final (i, o) in options.indexed)
              _Answer(
                text: o,
                count: votes.where((v) => v.option == i).length,
                share: voters == 0 ? 0 : votes.where((v) => v.option == i).length / voters,
                top: most > 0 && votes.where((v) => v.option == i).length == most,
                picked: mine.contains(i),
                multi: _multi,
                color: color,
                onTap: () => _tap(i),
              ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: color,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: voters == 0 ? null : () => _showVoters(votes),
                child: Text(voters == 0 ? l.t('pollNoVotes') : l.t('pollVotes').replaceAll('{n}', '$voters')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Answer extends StatelessWidget {
  const _Answer({
    required this.text,
    required this.count,
    required this.share,
    required this.top,
    required this.picked,
    required this.multi,
    required this.color,
    required this.onTap,
  });

  final String text;
  final int count;
  final double share;
  final bool top;
  final bool picked;
  final bool multi;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final icon = multi
        ? (picked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded)
        : (picked ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          text,
                          style: TextStyle(color: color, fontWeight: top ? FontWeight.w600 : null),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text('$count', style: TextStyle(color: color.withValues(alpha: .8), fontSize: 13)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: share),
                      duration: const Duration(milliseconds: 250),
                      builder: (_, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 6,
                        color: color.withValues(alpha: .85),
                        backgroundColor: color.withValues(alpha: .15),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Writing a new poll: a question, 2 to 12 answers, and whether more than one may be picked.
class NewPollPage extends StatefulWidget {
  const NewPollPage({super.key});

  static const maxOptions = 12;

  @override
  State<NewPollPage> createState() => _NewPollPageState();
}

class _NewPollPageState extends State<NewPollPage> {
  final _question = TextEditingController();
  final _options = [TextEditingController(), TextEditingController()];
  bool _multi = false;

  List<String> get _filled => [
    for (final c in _options)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  bool get _ready => _question.text.trim().isNotEmpty && _filled.length >= 2;

  @override
  void dispose() {
    _question.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }

  void _add() {
    if (_options.length >= NewPollPage.maxOptions) return;
    setState(() => _options.add(TextEditingController()));
  }

  void _remove(int i) {
    setState(() => _options.removeAt(i).dispose());
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.t('newPoll')),
        actions: [
          TextButton(
            onPressed: _ready
                ? () => Navigator.pop<NewPoll>(context, (
                    question: _question.text.trim(),
                    options: _filled,
                    multi: _multi,
                  ))
                : null,
            child: Text(l.t('send')),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _question,
            autofocus: true,
            maxLength: 200,
            maxLines: null,
            decoration: InputDecoration(labelText: l.t('pollQuestion')),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          for (final (i, c) in _options.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                key: ObjectKey(c),
                controller: c,
                maxLength: 80,
                decoration: InputDecoration(
                  labelText: l.t('pollOption').replaceAll('{n}', '${i + 1}'),
                  counterText: '',
                  suffixIcon: _options.length > 2
                      ? IconButton(tooltip: l.t('remove'), icon: const Icon(Icons.close), onPressed: () => _remove(i))
                      : null,
                ),
                textInputAction: i == _options.length - 1 ? TextInputAction.done : TextInputAction.next,
                onChanged: (_) => setState(() {}),
              ),
            ),
          if (_options.length < NewPollPage.maxOptions)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: Text(l.t('addOption'))),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.t('pollMulti')),
            value: _multi,
            onChanged: (v) => setState(() => _multi = v),
          ),
        ],
      ),
    );
  }
}
