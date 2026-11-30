import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../emoji_list.dart';
import '../l10n.dart';
import '../services/emojis.dart';
import 'common.dart';

/// Below the message box in place of the keyboard: emojis by category, and my
/// own emojis with a button to make one from a picture.
class EmojiPanel extends StatefulWidget {
  const EmojiPanel({super.key, required this.onEmoji, required this.onCustom});

  final void Function(String emoji) onEmoji;
  final void Function(String path) onCustom;

  @override
  State<EmojiPanel> createState() => _EmojiPanelState();
}

class _EmojiPanelState extends State<EmojiPanel> {
  bool _making = false;

  @override
  void initState() {
    super.initState();
    CustomEmojis.load().catchError((_) {}); // offline: the emojis still work, "mine" stays empty
  }

  Future<void> _make() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1024, maxHeight: 1024);
    if (x == null) return;
    setState(() => _making = true);
    try {
      final path = await CustomEmojis.create(await x.readAsBytes());
      widget.onCustom(path);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _making = false);
    }
  }

  Future<void> _forget(String path) async {
    final l = L.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: CachedNetworkImage(imageUrl: CustomEmojis.url(path), height: 96),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.t('cancel'))),
          FilledButton.tonal(onPressed: () => Navigator.pop(c, true), child: Text(l.t('removeEmoji'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await CustomEmojis.forget(path);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Widget _mine(L l) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<List<String>>(
      valueListenable: CustomEmojis.mine,
      builder: (context, mine, _) => GridView.builder(
        padding: const EdgeInsets.all(8),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 52),
        itemCount: mine.length + 1,
        itemBuilder: (_, i) {
          if (i == 0) {
            return Tooltip(
              message: l.t('addEmoji'),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _making ? null : _make,
                child: Ink(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: scheme.outlineVariant, width: 2),
                  ),
                  child: Center(
                    child: _making
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.add),
                  ),
                ),
              ),
            );
          }
          final path = mine[i - 1];
          return InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => widget.onCustom(path),
            onLongPress: () => _forget(path),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: CachedNetworkImage(imageUrl: CustomEmojis.url(path), fit: BoxFit.contain),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return DefaultTabController(
      length: emojiCategories.length + 1,
      initialIndex: 1,
      child: Column(
        children: [
          TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelPadding: const EdgeInsets.symmetric(horizontal: 10),
            tabs: [
              Tab(text: l.t('myEmojis')),
              for (final c in emojiCategories)
                Tooltip(
                  message: l.t(c.key),
                  child: Tab(child: Text(c.icon, style: const TextStyle(fontSize: 22))),
                ),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _mine(l),
                for (final c in emojiCategories)
                  GridView.builder(
                    padding: const EdgeInsets.all(6),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 46),
                    itemCount: c.emojis.length,
                    itemBuilder: (_, i) => InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => widget.onEmoji(c.emojis[i]),
                      child: Center(child: Text(c.emojis[i], style: const TextStyle(fontSize: 26))),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
