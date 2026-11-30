import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'voice_fx_stub.dart' if (dart.library.js_interop) 'voice_fx_web.dart' as browser;

/// Changes this device's voice in a call before it leaves the device, so everyone
/// in the call hears it. Android changes the microphone's sound in native code
/// (VoiceFx.kt), browsers in an audio worklet (web/voice_fx.js). iPhone apps
/// don't have it.
class VoiceFx {
  VoiceFx._();

  static const _channel = MethodChannel('dardasha/camera_fx');

  static const voices = ['normal', 'deep', 'high', 'alien', 'robot', 'echo'];

  static bool get supported => kIsWeb ? browser.available : defaultTargetPlatform == TargetPlatform.android;

  static String voice = 'normal';

  static Future<void> apply() async {
    if (!supported) return;
    if (kIsWeb) return browser.set(voice);
    try {
      await _channel.invokeMethod('voice', {'voice': voice});
    } on PlatformException catch (_) {} // the call carries on with the plain voice
  }

  static Future<void> reset() async {
    voice = 'normal';
    await apply();
  }

  /// Browsers can't change a microphone track in place: this is a second stream
  /// that carries the changed voice.
  static MediaStream startEditing(MediaStream mic) => browser.start(mic);

  static void stopEditing() => browser.stop();
}
