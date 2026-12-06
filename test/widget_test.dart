import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/main.dart';
import 'package:geo_groups/theme/app_theme.dart';
import 'package:geo_groups/widgets/qunora_logo.dart';

void main() {
  setUp(() {
    readSessionUserId = () => 'fixture-user';
  });

  testWidgets('Home screen shows the invitation action', (tester) async {
    readSessionUserId = () => 'fixture-user';
    await tester.pumpWidget(const MyApp());

    expect(find.text('Всегда находите друг друга'), findsOneWidget);
    expect(find.text('Карта для тех, кому доверяете'), findsOneWidget);
    expect(find.text('Присоединиться по приглашению'), findsOneWidget);
    expect(find.text('Сайт Qunora'), findsOneWidget);
  });

  testWidgets('light theme background is warm beige', (tester) async {
    await tester.pumpWidget(const MyApp());

    final theme = Theme.of(
      tester.element(find.text('Всегда находите друг друга')),
    );

    expect(theme.scaffoldBackgroundColor, AppColors.surface);
    expect(theme.scaffoldBackgroundColor, const Color(0xFFF3F4FA));
    expect(theme.appBarTheme.backgroundColor, theme.scaffoldBackgroundColor);
    expect(theme.canvasColor, AppColors.surface);
    expect(theme.bottomSheetTheme.backgroundColor, AppColors.surface);
    expect(theme.dialogTheme.backgroundColor, AppColors.surface);
    expect(theme.cardTheme.color, AppColors.surfaceContainer);
    expect(theme.scaffoldBackgroundColor, isNot(theme.cardTheme.color));
    expect(theme.inputDecorationTheme.fillColor, AppColors.surfaceContainer);
  });

  testWidgets('scaffold and cards use different surfaces in both themes', (
    tester,
  ) async {
    for (final themeData in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: themeData,
          themeAnimationStyle: AnimationStyle.noAnimation,
          home: const Scaffold(body: Text('surface')),
        ),
      );

      final theme = Theme.of(tester.element(find.text('surface')));

      expect(theme.scaffoldBackgroundColor, isNot(theme.cardTheme.color));
      expect(theme.appBarTheme.backgroundColor, theme.scaffoldBackgroundColor);
      expect(theme.scaffoldBackgroundColor, isNot(const Color(0xFFFFFFFF)));
      expect(theme.canvasColor, isNot(const Color(0xFFFFFFFF)));
      expect(
        theme.dialogTheme.backgroundColor,
        isNot(const Color(0xFFFFFFFF)),
      );
      expect(
        theme.bottomSheetTheme.backgroundColor,
        isNot(const Color(0xFFFFFFFF)),
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        themeAnimationStyle: AnimationStyle.noAnimation,
        home: const Scaffold(body: Text('dark surface')),
      ),
    );
    final dark = Theme.of(tester.element(find.text('dark surface')));
    expect(dark.scaffoldBackgroundColor, AppColors.surfaceDark);
    expect(dark.cardTheme.color, AppColors.surfaceContainerDark);
    expect(
      dark.cardTheme.color!.computeLuminance(),
      greaterThan(dark.scaffoldBackgroundColor.computeLuminance()),
    );
    expect(dark.cardTheme.color, isNot(const Color(0xFFFFFFFF)));
  });

  testWidgets('home screen uses the Qunora logos', (tester) async {
    readSessionUserId = () => 'fixture-user';
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: _assetImage(QunoraBranding.lockup),
      ),
      findsNothing,
    );
    expect(_assetImage(QunoraBranding.lockup), findsOneWidget);
    expect(_assetImage(QunoraBranding.mark), findsNothing);
    expect(_assetImage(homeMapAsset), findsOneWidget);
    expect(find.byIcon(Icons.groups), findsNothing);
    expect(find.byIcon(Icons.account_circle_outlined), findsOneWidget);

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.groups), findsNothing);
    expect(find.text('Сайт Qunora'), findsOneWidget);
    expect(_assetImage(homeMapAsset), findsOneWidget);
  });

  testWidgets('site link opens qunora.pro via injected opener', (tester) async {
    Uri? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          openExternalUrl: (uri) async {
            opened = uri;
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final siteLink = find.text('Сайт Qunora');
    await tester.ensureVisible(siteLink);
    await tester.pumpAndSettle();
    await tester.tap(siteLink);
    await tester.pumpAndSettle();

    expect(opened, Uri.parse(qunoraSiteUrl));
    expect(opened.toString(), 'https://qunora.pro');
  });

  testWidgets('site link shows SnackBar when opener returns false', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: HomeScreen(
          openExternalUrl: (uri) async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final siteLink = find.text('Сайт Qunora');
    await tester.ensureVisible(siteLink);
    await tester.pumpAndSettle();
    await tester.tap(siteLink);
    await tester.pumpAndSettle();

    expect(find.text('Не удалось открыть сайт'), findsOneWidget);
  });
}

Finder _assetImage(String assetName) {
  return find.byWidgetPredicate((widget) {
    if (widget is! Image) {
      return false;
    }
    ImageProvider image = widget.image;
    if (image is ResizeImage) {
      image = image.imageProvider;
    }
    return image is AssetImage && image.assetName == assetName;
  });
}
