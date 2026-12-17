import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'l10n.dart';
import 'models.dart';
import 'pages/auth_page.dart';
import 'pages/banned_page.dart';
import 'pages/complete_profile_page.dart';
import 'pages/home_page.dart';
import 'services/accounts.dart';
import 'services/api.dart';
import 'services/calls.dart';
import 'services/games.dart';
import 'services/incoming_share.dart';
import 'services/presence.dart';
import 'services/push.dart';
import 'services/settings.dart';
import 'services/web_alerts.dart';
import 'services/web_push.dart';

final navigatorKey = GlobalKey<NavigatorState>();

const brand = Color(0xFF4F6BED);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Right-click opens our message menu, not the browser's.
  if (kIsWeb) await BrowserContextMenu.disableContextMenu();
  await Supabase.initialize(url: supabaseUrl, publishableKey: supabasePublishableKey);
  await Settings.load();
  Accounts.start();
  CallService.instance.navigatorKey = navigatorKey;
  await Push.init(navigatorKey);
  WebPush.init();
  IncomingShare.init(navigatorKey);
  runApp(const ChatApp());
}

ThemeData _theme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: brand, brightness: b);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: .6),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
    ),
  );
}

class ChatApp extends StatelessWidget {
  const ChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Settings.theme, Settings.language]),
      builder: (_, _) => MaterialApp(
        navigatorKey: navigatorKey,
        debugShowCheckedModeBanner: false,
        scrollBehavior: const _Scroll(),
        onGenerateTitle: (c) => L.of(c).t('appName'),
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: Settings.theme.value,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('ar'), Locale('en')],
        locale: Settings.language.value == null ? null : Locale(Settings.language.value!),
        localeResolutionCallback: (locale, _) => locale?.languageCode == 'ar' ? const Locale('ar') : const Locale('en'),
        home: const AuthGate(),
      ),
    );
  }
}

/// On a computer every list gets a bar on the right that stays in sight and
/// can be dragged with the mouse, in Arabic too.
class _Scroll extends MaterialScrollBehavior {
  const _Scroll();

  static bool get _computer =>
      kIsWeb &&
      const {TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}.contains(defaultTargetPlatform);

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    if (!_computer || axisDirectionToAxis(details.direction) != Axis.vertical) {
      return super.buildScrollbar(context, child, details);
    }
    return Scrollbar(
      controller: details.controller,
      thumbVisibility: true,
      interactive: true,
      thickness: 10,
      radius: const Radius.circular(8),
      scrollbarOrientation: ScrollbarOrientation.right,
      child: child,
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

enum _Stage { loading, auth, setupProfile, home, banned }

/// Signed out → login/sign-up. Signed in without a profile → profile setup,
/// unless the account was just created by "Log in with …", which goes back to sign-up.
class _AuthGateState extends State<AuthGate> {
  late final StreamSubscription<AuthState> _sub;
  _Stage _stage = _Stage.loading;
  String? _userId;
  bool _startOnRegister = false;
  String? _notice;
  int _run = 0;
  Ban? _ban;
  RealtimeChannel? _banWatch;

  @override
  void initState() {
    super.initState();
    _evaluate();
    _sub = db.auth.onAuthStateChange.listen((e) {
      final id = e.session?.user.id;
      if (id != _userId) {
        // Another account: whatever was open belonged to the one before.
        navigatorKey.currentState?.popUntil((r) => r.isFirst);
        _evaluate();
      }
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    if (_banWatch != null) db.removeChannel(_banWatch!);
    super.dispose();
  }

  /// A ban takes effect right away, even with the app open.
  void _watchBan(String? userId) {
    if (_banWatch != null) db.removeChannel(_banWatch!);
    _banWatch = null;
    if (userId == null) return;
    _banWatch = db
        .channel('ban:$userId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'bans',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: userId),
          callback: (_) => _evaluate(),
        )
        .subscribe();
  }

  Future<void> _evaluate() async {
    final run = ++_run;
    final user = db.auth.currentUser;
    if (user?.id != _userId || _banWatch == null) _watchBan(user?.id);
    _userId = user?.id;
    if (user == null) {
      CallService.instance.stop();
      Peers.instance.stop();
      WebAlerts.stop();
      setState(() => _stage = _Stage.auth);
      return;
    }
    setState(() => _stage = _Stage.loading);

    Profile? profile;
    var failed = false;
    Ban? ban;
    try {
      profile = await Api.profile(user.id, refresh: true);
      ban = await Api.myBan();
    } catch (_) {
      failed = true; // offline: let them in, the app retries its own loads
    }
    if (run != _run || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final intent = prefs.getString(authIntentKey);
    await prefs.remove(authIntentKey);

    if (ban != null) {
      CallService.instance.stop();
      setState(() {
        _ban = ban;
        _stage = _Stage.banned;
      });
    } else if (profile != null || failed) {
      CallService.instance.start();
      Peers.instance.start();
      WebAlerts.start(navigatorKey);
      Games.load();
      Push.register();
      setState(() => _stage = _Stage.home);
    } else if (intent == 'oauth_login') {
      _startOnRegister = true;
      _notice = 'noAccountForEmail';
      await db.auth.signOut();
    } else {
      setState(() => _stage = _Stage.setupProfile);
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (_stage) {
      case _Stage.loading:
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      case _Stage.auth:
        final page = AuthPage(key: ValueKey(_notice), startOnRegister: _startOnRegister, notice: _notice);
        _startOnRegister = false;
        _notice = null;
        return page;
      case _Stage.setupProfile:
        return CompleteProfilePage(onDone: _evaluate);
      case _Stage.home:
        return HomePage(key: ValueKey(_userId));
      case _Stage.banned:
        return BannedPage(ban: _ban!, onRetry: _evaluate);
    }
  }
}
