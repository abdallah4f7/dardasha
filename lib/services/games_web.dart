import 'dart:js_interop';

@JS('dardashaPcGame')
external set _pcGame(JSFunction f);

/// The Windows app calls window.dardashaPcGame(name) every so often with the
/// game it sees running (or null), and this passes it on.
void listenForPcGames(Future<void> Function(String? game) report) {
  _pcGame = ((JSString? game) {
    report(game?.toDart);
  }).toJS;
}
