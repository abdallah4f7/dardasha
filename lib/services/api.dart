import 'dart:io';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models.dart';
import 'link_preview.dart';
import 'push.dart';

SupabaseClient get db => Supabase.instance.client;

/// Who sends in a group (Api.sendRules).
typedef SendRules = ({bool ownersOnly, String? mainOwner, Map<String, ({bool owner, bool? canSend})> members});

extension SendRulesOf on SendRules {
  /// The main owner always sends; anyone set apart as they were set; the rest
  /// as the group goes.
  bool sends(String userId) {
    final m = members[userId];
    if (m == null) return false;
    return userId == mainOwner || (m.canSend ?? (!ownersOnly || m.owner));
  }

  /// What [sends] would say for [userId] without anything set for them.
  bool usual(String userId) => !ownersOnly || (members[userId]?.owner ?? false);
}

String get myId => db.auth.currentUser!.id;

const maxUploadBytes = 50 * 1024 * 1024;

/// A search finds someone who isn't a friend only when it is the start of their
/// username and at most two letters short of it, so nobody can browse everyone.
bool usernameFound(String username, String query) {
  final q = query.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '').toLowerCase();
  final u = username.toLowerCase();
  return q.isNotEmpty && u.startsWith(q) && u.length - q.length <= 2;
}

class Api {
  static final Map<String, Profile> _profileCache = {};

  static Future<Profile?> profile(String id, {bool refresh = false}) async {
    if (!refresh && _profileCache.containsKey(id)) return _profileCache[id];
    final row = await db.from('profiles').select().eq('id', id).maybeSingle();
    if (row == null) return null;
    return _profileCache[id] = Profile.fromMap(row);
  }

  static void cacheProfile(Profile p) => _profileCache[p.id] = p;

  /// Strangers are found only by (nearly) their whole username, see [usernameFound].
  static Future<List<Profile>> searchUsers(String query) async {
    final q = query.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '').toLowerCase();
    if (q.isEmpty) return [];
    final rows = await db.from('profiles').select().ilike('username', '$q%').neq('id', myId).limit(50);
    // ilike treats "_" as a wildcard, so the exact check happens here.
    return rows.map(Profile.fromMap).where((p) => usernameFound(p.username, query)).toList();
  }

  /// Members of a conversation with their profiles.
  static Future<List<Profile>> members(String conversationId) async {
    final rows = await db.from('conversation_members').select('profiles(*)').eq('conversation_id', conversationId);
    final list = rows.map((r) => Profile.fromMap(r['profiles'] as Map<String, dynamic>)).toList();
    list.forEach(cacheProfile);
    return list;
  }

  /// For each of my DM conversations, the other person's profile.
  static Future<Map<String, Profile>> dmPeers() async {
    final rows = await db
        .from('conversation_members')
        .select('conversation_id, user_id, profiles(*), conversations!inner(is_group)')
        .neq('user_id', myId)
        .eq('conversations.is_group', false);
    final map = <String, Profile>{};
    for (final r in rows) {
      final p = Profile.fromMap(r['profiles'] as Map<String, dynamic>);
      cacheProfile(p);
      map[r['conversation_id'] as String] = p;
    }
    return map;
  }

  static Future<String> openDm(String otherId) async =>
      await db.rpc('get_or_create_dm', params: {'other': otherId}) as String;

  static Future<String> createGroup(String name, List<String> memberIds) async =>
      await db.rpc('create_group', params: {'group_name': name, 'member_ids': memberIds}) as String;

  static Future<void> addMembers(String conversationId, List<String> ids) => db
      .from('conversation_members')
      .insert(ids.map((id) => {'conversation_id': conversationId, 'user_id': id}).toList());

  /// The group's owner (whoever created it, or was handed it when they left).
  static Future<Set<String>> admins(String conversationId) async {
    final rows = await db
        .from('conversation_members')
        .select('user_id')
        .eq('conversation_id', conversationId)
        .eq('role', 'admin');
    return {for (final r in rows) r['user_id'] as String};
  }

  /// Who sends in a group: only its owners (a channel), or everyone; and the
  /// people set apart from that, both ways.
  static Future<SendRules> sendRules(String conversationId) async {
    final c = await db.from('conversations').select('owners_only, created_by').eq('id', conversationId).single();
    final rows = await db
        .from('conversation_members')
        .select('user_id, role, can_send')
        .eq('conversation_id', conversationId);
    return (
      ownersOnly: c['owners_only'] == true,
      mainOwner: c['created_by'] as String?,
      members: {
        for (final r in rows) r['user_id'] as String: (owner: r['role'] == 'admin', canSend: r['can_send'] as bool?),
      },
    );
  }

  /// Owners only (the database refuses anyone else).
  static Future<void> setOwnersOnly(String conversationId, bool on) =>
      db.from('conversations').update({'owners_only': on}).eq('id', conversationId);

  /// [allow] null: as the group goes. Owners only, and never the main owner.
  static Future<void> setCanSend(String conversationId, String userId, bool? allow) => db
      .from('conversation_members')
      .update({'can_send': allow})
      .eq('conversation_id', conversationId)
      .eq('user_id', userId);

  /// The main owner: whoever created the group, or was handed it.
  static Future<String?> groupCreator(String conversationId) async {
    final row = await db.from('conversations').select('created_by').eq('id', conversationId).single();
    return row['created_by'] as String?;
  }

  /// Owners make another member an owner too, or take it back (never from the main owner).
  static Future<void> setOwner(String conversationId, String userId, bool owner) => db
      .from('conversation_members')
      .update({'role': owner ? 'admin' : 'member'})
      .eq('conversation_id', conversationId)
      .eq('user_id', userId);

  /// The main owner hands the group over: [userId] becomes its only owner.
  static Future<void> transferGroup(String conversationId, String userId) =>
      db.rpc('transfer_group', params: {'conv': conversationId, 'new_owner': userId});

  /// Owner only (the database refuses anyone else).
  static Future<void> removeMember(String conversationId, String userId) =>
      db.from('conversation_members').delete().eq('conversation_id', conversationId).eq('user_id', userId);

  /// Owner only: the group, its members and all its messages.
  static Future<void> deleteGroup(String conversationId) => db.from('conversations').delete().eq('id', conversationId);

  /// Any member may rename the group or change its photo.
  static Future<void> updateGroup(String conversationId, {String? name, String? avatarUrl}) =>
      db.from('conversations').update({'name': ?name, 'avatar_url': ?avatarUrl}).eq('id', conversationId);

  static Future<void> leave(String conversationId) =>
      db.from('conversation_members').delete().eq('conversation_id', conversationId).eq('user_id', myId);

  static Future<String> upload(Uint8List bytes, String ext, String contentType) async {
    if (bytes.length > maxUploadBytes) throw const FileTooLarge();
    final path = '$myId/${const Uuid().v4()}.$ext';
    await db.storage.from('media').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: contentType));
    return db.storage.from('media').getPublicUrl(path);
  }

  static Future<String> uploadFile(File file, String contentType) async {
    final ext = file.path.contains('.') ? file.path.split('.').last.toLowerCase() : 'bin';
    return upload(await file.readAsBytes(), ext, contentType);
  }

  static Future<Map<String, dynamic>> send(
    String conversationId, {
    required String type,
    String? content,
    String? mediaUrl,
    Map<String, dynamic> meta = const {},
  }) async {
    final row = await db
        .from('messages')
        .insert({
          'conversation_id': conversationId,
          'type': type,
          'content': content,
          'media_url': mediaUrl,
          'meta': meta,
        })
        .select()
        .single();
    if (type != 'call') Push.notify({'type': 'message', 'message_id': row['id']});
    return row;
  }

  /// A poll: the question as the message, the answers in its meta.
  static Future<void> sendPoll(
    String conversationId,
    String question,
    List<String> options, {
    bool multi = false,
    Map<String, dynamic> meta = const {},
  }) => send(conversationId, type: 'poll', content: question, meta: {...meta, 'options': options, 'multi': multi});

  /// My answers to a poll, in place of my earlier ones; none takes my vote back.
  static Future<void> vote(String messageId, List<int> choices) =>
      db.rpc('vote', params: {'msg': messageId, 'choices': choices});

  /// Sends a text message, then attaches a preview card if it contains a link.
  static Future<void> sendText(String conversationId, String text, {Map<String, dynamic> meta = const {}}) async {
    final row = await send(conversationId, type: 'text', content: text, meta: meta);
    await _attachPreview(row['id'] as String, text, meta);
  }

  static Future<void> _attachPreview(String messageId, String text, Map<String, dynamic> meta) async {
    final url = LinkPreview.firstUrl(text);
    if (url == null) return;
    final preview = await LinkPreview.fetch(url);
    if (preview == null) return;
    await db
        .from('messages')
        .update({
          'meta': {...meta, 'preview': preview.toMap()},
        })
        .eq('id', messageId);
  }

  static Future<void> editMessage(Message m, String text) async {
    final meta = {...m.meta, 'edited': true}..remove('preview');
    await db.from('messages').update({'content': text, 'meta': meta}).eq('id', m.id);
    await _attachPreview(m.id, text, meta);
  }

  /// Sends a copy of [m] to another chat, without its reply quote or edit mark.
  static Future<void> forward(Message m, String conversationId) => send(
    conversationId,
    type: m.type,
    content: m.content,
    mediaUrl: m.mediaUrl,
    meta: {...m.meta}
      ..remove('reply')
      ..remove('edited'),
  );

  static Future<void> deleteMessage(String id) => db.from('messages').delete().eq('id', id);

  // ───── Statuses ─────

  static const statusLife = Duration(hours: 24);

  /// My status is a chat of my own: what is sent there becomes a status.
  static Future<String> myStatusConversation() async => await db.rpc('my_status') as String;

  static Future<int> myStatusCount() async {
    final rows = await db
        .from('messages')
        .select('id, conversations!inner(is_status)')
        .eq('conversations.is_status', true)
        .eq('sender_id', myId)
        .gt('created_at', DateTime.now().subtract(statusLife).toUtc().toIso8601String());
    return rows.length;
  }

  /// Statuses of friends and people in a group with me; the database decides who that is.
  static Future<List<Message>> statusFeed() async {
    final rows = await db.rpc('status_feed') as List;
    return rows.map((r) => Message.fromMap(r as Map<String, dynamic>)).toList();
  }

  // ───── Reports and bans ─────

  static Future<void> reportMessage(Message m, String note) async {
    final id = await db.rpc('report_message', params: {'msg': m.id, 'note': note});
    Push.notify({'type': 'report', 'report_id': id});
  }

  static Future<Ban?> myBan() => banOf(myId);

  static Future<Ban?> banOf(String userId) async {
    final row = await db.from('bans').select().eq('user_id', userId).maybeSingle();
    final ban = row == null ? null : Ban.fromMap(row);
    return ban != null && ban.active ? ban : null;
  }

  /// Open reports, or null for anyone who isn't a moderator.
  static Future<int?> openReportCount() async {
    final me = await db.from('moderators').select('user_id').eq('user_id', myId).maybeSingle();
    if (me == null) return null;
    final rows = await db.from('reports').select('id').eq('status', 'open');
    return rows.length;
  }

  static const _reportFields =
      '*, reporter:profiles!reports_reporter_id_fkey(*), reported:profiles!reports_reported_id_fkey(*)';

  static Future<List<Report>> reports() async {
    final rows = await db
        .from('reports')
        .select(_reportFields)
        .order('status', ascending: true) // "open" sorts before "resolved"
        .order('created_at', ascending: false)
        .limit(200);
    return rows.map(Report.fromMap).toList();
  }

  static Future<Report> report(String id) async =>
      Report.fromMap(await db.from('reports').select(_reportFields).eq('id', id).single());

  /// The messages around the reported one, and the chat's name.
  static Future<Map<String, dynamic>> reportContext(String id) async =>
      Map<String, dynamic>.from(await db.rpc('report_context', params: {'rep': id}) as Map);

  static Future<void> resolveReport(String id, {required String action, int? minutes, required String reason}) async {
    await db.rpc('resolve_report', params: {'rep': id, 'act': action, 'minutes': minutes, 'why': reason});
    if (action != 'none') Push.notify({'type': 'moderation', 'report_id': id});
  }

  static Future<void> liftBan(String userId) => db.rpc('lift_ban', params: {'member': userId});

  /// Which message of mine a moderator removed and why, once.
  static Future<Map<String, dynamic>?> takeModerationNotice() async {
    final notice = await db.rpc('take_moderation_notice');
    return notice == null ? null : Map<String, dynamic>.from(notice as Map);
  }

  /// One reaction per person per message; picking the same emoji again removes it.
  static Future<void> react(Message m, String emoji, {String? current}) {
    if (current == emoji) {
      return db.from('reactions').delete().eq('message_id', m.id).eq('user_id', myId);
    }
    return db.from('reactions').upsert({
      'message_id': m.id,
      'conversation_id': m.conversationId,
      'user_id': myId,
      'emoji': emoji,
    }, onConflict: 'message_id,user_id');
  }

  // ───── Friends ─────

  static Future<List<Friendship>> friendships() async {
    final rows = await db
        .from('friendships')
        .select(
          'requester, addressee, status, req:profiles!friendships_requester_fkey(*), addr:profiles!friendships_addressee_fkey(*)',
        );
    return rows.map(Friendship.fromMap).toList();
  }

  static Future<int> pendingRequestCount() async {
    final rows = await db.from('friendships').select('requester').eq('addressee', myId).eq('status', 'pending');
    return rows.length;
  }

  static Future<void> requestFriend(String userId) async {
    await db.from('friendships').insert({'requester': myId, 'addressee': userId});
    Push.notify({'type': 'friend_request', 'to': userId});
  }

  static Future<void> acceptFriend(String requesterId) async {
    await db.from('friendships').update({'status': 'accepted'}).eq('requester', requesterId).eq('addressee', myId);
    Push.notify({'type': 'friend_accept', 'to': requesterId});
  }

  static Future<void> removeFriendship(Friendship f) =>
      db.from('friendships').delete().eq('requester', f.requesterId).eq('addressee', f.addresseeId);

  static Future<List<String>> savedStickers() async {
    final rows = await db
        .from('saved_stickers')
        .select('url')
        .eq('user_id', myId)
        .order('created_at', ascending: false);
    return rows.map((r) => r['url'] as String).toList();
  }

  static Future<void> saveSticker(String url) =>
      db.from('saved_stickers').upsert({'user_id': myId, 'url': url}, onConflict: 'user_id,url');

  static Future<void> removeSticker(String url) =>
      db.from('saved_stickers').delete().eq('user_id', myId).eq('url', url);
}

class FileTooLarge implements Exception {
  const FileTooLarge();
}
