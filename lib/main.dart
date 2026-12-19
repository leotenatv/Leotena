import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'theme/app_theme.dart';
import 'theme/responsive.dart';
import 'state/app_state.dart';
import 'services/radio_player_service.dart';
import 'data/push_notifications.dart';
import 'screens/splash_screen.dart';
import 'security/integrity_gate.dart';
import 'app_route_observer.dart';
import 'desktop/tv_layout.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    MediaKit.ensureInitialized();
  }
  await TvLayout.detect();
  if (TvLayout.active) {
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }
  // Android 16 (targetSdk 36) enforces edge-to-edge with no opt-out.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: Brightness.dark,
    systemNavigationBarDividerColor: Colors.transparent,
  ));

  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    await setupLocalNotifications();
    FirebaseMessaging.onMessage.listen(showForegroundNotification);
    await attachNotificationOpenHandlers();
  } catch (_) {
    // No google-services config for this build target, no Play services on
    // the device, etc. — push notifications just won't work; nothing else
    // in the app depends on Firebase being present.
  }

  runApp(const LeotenaApp());
}

class LeotenaApp extends StatelessWidget {
  const LeotenaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppState()),
        ChangeNotifierProvider(create: (_) => RadioPlayerService()),
      ],
      child: MaterialApp(
        title: 'Leotena',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        navigatorObservers: [appRouteObserver],
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: clampTextScale(mq),
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: const IntegrityGate(child: SplashScreen()),
      ),
    );
  }
}
