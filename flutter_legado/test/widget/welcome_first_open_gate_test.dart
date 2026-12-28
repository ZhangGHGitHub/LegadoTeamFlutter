import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/onboarding_screen.dart';
import 'package:flutter_legado/src/screens/welcome_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// [首启 4 页引导] 闪屏结束后按首启标志分流回归测试
///
/// 覆盖：首次启动 闪屏 → 引导页 → 完成 → 主界面；非首次启动 闪屏 → 主界面。
void main() {
  setUp(() {
    AppStrings.setLocale('zh');
  });

  Future<void> pumpGateApp(
    WidgetTester tester, {
    required Map<String, Object> prefs,
  }) async {
    SharedPreferences.setMockInitialValues({'app_locale': 'zh', ...prefs});
    final api = MockBookApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          initialRoute: AppRoutes.welcome,
          routes: {
            '/': (_) =>
                const Scaffold(body: Center(child: Text('home-marker'))),
            AppRoutes.welcome: (_) => const WelcomeScreen(),
            AppRoutes.onboarding: (_) => const OnboardingScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首次启动：闪屏结束后进入引导页，完成后进入主界面', (tester) async {
    await pumpGateApp(tester, prefs: {PrefKeys.welcomeShowTime: 0});

    expect(find.text(AppStrings.onboardingTitleWelcome), findsOneWidget);
    expect(find.text('home-marker'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(PrefKeys.firstOpen),
      isFalse,
      reason: '首启标志读后即清',
    );

    await tester.tap(find.text(AppStrings.onboardingNextAgree));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.onboardingNextStep));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.onboardingNextStep));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.onboardingNextDone));
    await tester.pumpAndSettle();

    expect(find.text('home-marker'), findsOneWidget);
    expect(find.text(AppStrings.onboardingTitleTheme), findsNothing);
  });

  testWidgets('非首次启动：闪屏结束后直接进入主界面', (tester) async {
    await pumpGateApp(
      tester,
      prefs: {PrefKeys.welcomeShowTime: 0, PrefKeys.firstOpen: false},
    );

    expect(find.text('home-marker'), findsOneWidget);
    expect(find.text(AppStrings.onboardingTitleWelcome), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PrefKeys.firstOpen), isFalse);
  });
}
