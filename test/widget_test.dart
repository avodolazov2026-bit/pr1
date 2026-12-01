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

    expect(find.text('Qunora'), findsOneWidget);
    expect(find.text('Присоединиться по приглашению'), findsOneWidget);
  });

  testWidgets('light theme background is warm beige', (tester) async {
    await tester.pumpWidget(const MyApp());

    final theme = Theme.of(tester.element(find.text('Qunora')));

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

    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: _assetImage(QunoraBranding.mark),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: _assetImage(QunoraBranding.lockup),
      ),
      findsNothing,
    );
    expect(_assetImage(QunoraBranding.lockup), findsOneWidget);
    expect(find.byIcon(Icons.groups), findsNothing);

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MyApp());
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.groups), findsNothing);
  });
}

Finder _assetImage(String assetName) {
  return find.byWidgetPredicate((widget) {
    if (widget is! Image) {
      return false;
    }
    var image = widget.image;
    if (image is ResizeImage) {
      image = image.imageProvider;
    }
    return image is AssetImage && image.assetName == assetName;
  });
}
