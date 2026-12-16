import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../l10n.dart';

/// Photos and videos picked to send, and words to go with them.
typedef MediaToSend = ({List<XFile> files, String caption});

bool isVideoFile(XFile x) =>
    (x.mimeType ?? '').startsWith('video/') ||
    RegExp(r'\.(mp4|mov|m4v|webm|mkv|3gp|avi)$', caseSensitive: false).hasMatch(x.name);

/// What was picked, before it goes: take some out, add more, write something, then send.
class MediaSendPage extends StatefulWidget {
  const MediaSendPage({super.key, required this.files, required this.picker});

  final List<XFile> files;
  final ImagePicker picker;

  static const most = 30;

  @override
  State<MediaSendPage> createState() => _MediaSendPageState();
}

class _MediaSendPageState extends State<MediaSendPage> {
  late final List<XFile> _files = widget.files.take(MediaSendPage.most).toList();
  final _caption = TextEditingController();

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _addMore() async {
    final more = await widget.picker.pickMultipleMedia(imageQuality: 80, maxWidth: 1920, maxHeight: 1920);
    if (!mounted || more.isEmpty) return;
    setState(() {
      final have = _files.map((f) => f.path).toSet();
      _files.addAll(more.where((f) => !have.contains(f.path)).take(MediaSendPage.most - _files.length));
    });
  }

  void _send() => Navigator.pop<MediaToSend>(context, (files: _files, caption: _caption.text.trim()));

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('${l.t('gallery')} · ${_files.length}')),
      body: Column(
        children: [
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(8),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 160,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              itemCount: _files.length + (_files.length < MediaSendPage.most ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == _files.length) {
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _addMore,
                    child: Container(
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.add_photo_alternate_outlined, size: 36, color: scheme.primary),
                    ),
                  );
                }
                final f = _files[i];
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: _Thumb(file: f),
                    ),
                    PositionedDirectional(
                      top: 4,
                      end: 4,
                      child: Material(
                        color: Colors.black54,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () {
                            setState(() => _files.removeAt(i));
                            if (_files.isEmpty) Navigator.pop(context);
                          },
                          child: const Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(Icons.close, size: 18, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _caption,
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(
                        hintText: l.t('addCaption'),
                        filled: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: l.t('send'),
                    onPressed: _files.isEmpty ? null : _send,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.file});

  final XFile file;

  @override
  Widget build(BuildContext context) {
    if (isVideoFile(file)) {
      return Container(
        color: Colors.black87,
        alignment: Alignment.center,
        child: const Icon(Icons.play_circle_outline, color: Colors.white, size: 44),
      );
    }
    return FutureBuilder(
      future: file.readAsBytes(),
      builder: (context, snap) => snap.hasData
          ? Image.memory(snap.data!, fit: BoxFit.cover, cacheWidth: 320)
          : ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest),
    );
  }
}
