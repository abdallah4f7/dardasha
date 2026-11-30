import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'api.dart';

/// Home-made emojis: a small square picture that sits inside text. In a message
/// each is written as ⟦e:PATH⟧, PATH being its file in the media bucket, so
/// whoever gets the message can show it (and keep it) without asking anyone.
class CustomEmojis {
  CustomEmojis._();

  static final pattern = RegExp(r'⟦e:([0-9a-f-]{36}/[0-9a-f-]{36}\.png)⟧');
  static String token(String path) => '⟦e:$path⟧';

  /// Each custom emoji as 🖼️, for chat lists, replies and notifications.
  static String plain(String text) => text.replaceAll(pattern, '🖼️');

  static String url(String path) => db.storage.from('media').getPublicUrl(path);

  /// Mine, newest first.
  static final mine = ValueNotifier<List<String>>([]);
  static bool _loaded = false;

  static Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final rows = await db.from('saved_emojis').select('path').eq('user_id', myId).order('created_at', ascending: false);
    mine.value = rows.map((r) => r['path'] as String).toList();
    _loaded = true;
  }

  static Future<void> keep(String path) async {
    await db.from('saved_emojis').upsert({'user_id': myId, 'path': path}, onConflict: 'user_id,path');
    mine.value = [path, ...mine.value.where((p) => p != path)];
  }

  static Future<void> forget(String path) async {
    await db.from('saved_emojis').delete().eq('user_id', myId).eq('path', path);
    mine.value = mine.value.where((p) => p != path).toList();
  }

  /// Makes a picture into an emoji: the middle square, 128 pixels, saved as mine.
  static Future<String> create(Uint8List picture) async {
    final png = await square(picture, 128);
    final url = await Api.upload(png, 'png', 'image/png');
    final path = url.substring(url.indexOf('/media/') + '/media/'.length);
    await keep(path);
    return path;
  }

  static Future<Uint8List> square(Uint8List picture, int size) async {
    final codec = await ui.instantiateImageCodec(picture);
    final image = (await codec.getNextFrame()).image;
    final side = image.width < image.height ? image.width : image.height;
    final src = Rect.fromLTWH((image.width - side) / 2, (image.height - side) / 2, side.toDouble(), side.toDouble());
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      image,
      src,
      Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final out = await recorder.endRecording().toImage(size, size);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }
}

/// The message box's text, where custom emojis show as pictures. Each one is a
/// single private-use character while editing (so the cursor treats it as one
/// letter) and becomes its ⟦e:…⟧ token when sent.
class EmojiTextController extends TextEditingController {
  final Map<String, String> _paths = {}; // character → path
  final Map<String, String> _chars = {}; // path → character
  int _next = 0xE000;

  String _charFor(String path) => _chars.putIfAbsent(path, () {
    final c = String.fromCharCode(_next++);
    _paths[c] = path;
    return c;
  });

  /// Puts [text] (an emoji, or a custom one by [path]) where the cursor is.
  void insert({String? text, String? path}) {
    final piece = path != null ? _charFor(path) : text!;
    final sel = selection.isValid ? selection : TextSelection.collapsed(offset: this.text.length);
    final next = this.text.replaceRange(sel.start, sel.end, piece);
    value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: sel.start + piece.length),
    );
  }

  /// What gets sent.
  String get encoded => text.split('').map((c) => _paths.containsKey(c) ? CustomEmojis.token(_paths[c]!) : c).join();

  /// Starts editing a sent message.
  set encoded(String value) {
    text = value.replaceAllMapped(CustomEmojis.pattern, (m) => _charFor(m.group(1)!));
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    if (_paths.isEmpty || !text.split('').any(_paths.containsKey)) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final size = (style?.fontSize ?? 16) * 1.3;
    final children = <InlineSpan>[];
    final run = StringBuffer();
    for (final c in text.split('')) {
      final path = _paths[c];
      if (path == null) {
        run.write(c);
        continue;
      }
      if (run.isNotEmpty) {
        children.add(TextSpan(text: run.toString()));
        run.clear();
      }
      children.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Image.network(CustomEmojis.url(path), width: size, height: size),
        ),
      );
    }
    if (run.isNotEmpty) children.add(TextSpan(text: run.toString()));
    return TextSpan(style: style, children: children);
  }
}
