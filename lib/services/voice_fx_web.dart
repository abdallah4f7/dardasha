import 'dart:js_interop';

import 'package:dart_webrtc/dart_webrtc.dart';
import 'package:web/web.dart' as web;

/// The page's `window.dardashaVoice`, from web/voice_fx.js.
@JS('dardashaVoice')
external _Voice? get _voice;

extension type _Voice._(JSObject _) implements JSObject {
  external bool get available;
  external void set(String voice);
  external web.MediaStream start(web.MediaStream mic);
  external void stop();
}

bool get available => _voice?.available ?? false;

void set(String voice) => _voice?.set(voice);

MediaStream start(MediaStream mic) => MediaStreamWeb(_voice!.start((mic as MediaStreamWeb).jsStream), 'local');

void stop() => _voice?.stop();
