import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models.dart';
import '../services/presence.dart';
import 'common.dart';

/// Blocks [user] after asking, or unblocks them. True when it changed.
Future<bool> toggleBlock(BuildContext context, Profile user) async {
  final l = L.of(context);
  final blocking = !Peers.blocked.contains(user.id);
  if (blocking) {
    final sure = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.t('blockQ').replaceAll('{name}', user.displayName)),
        content: Text(l.t('blockBody')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.t('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
            onPressed: () => Navigator.pop(c, true),
            child: Text(l.t('block')),
          ),
        ],
      ),
    );
    if (sure != true) return false;
  }
  try {
    blocking ? await Peers.block(user.id) : await Peers.unblock(user.id);
    if (context.mounted) toast(context, l.t(blocking ? 'blockedDone' : 'unblockedDone'));
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}
