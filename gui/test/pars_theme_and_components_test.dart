import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pars_gui/app/pars_design_tokens.dart';
import 'package:pars_gui/app/pars_theme.dart';
import 'package:pars_gui/widgets/pars_action_group.dart';
import 'package:pars_gui/widgets/pars_adaptive_surface.dart';
import 'package:pars_gui/widgets/pars_page_header.dart';
import 'package:pars_gui/widgets/pars_status_badge.dart';

import 'support/gui_test_harness.dart';

void main() {
  test('semantic themes expose contrast-safe section colors', () {
    for (final theme in <ThemeData>[ParsTheme.light(), ParsTheme.dark()]) {
      expect(theme.extension<ParsSemanticColors>(), isNotNull);
      expect(
        _contrast(
          theme.colorScheme.onSurfaceVariant,
          theme.colorScheme.surface,
        ),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  testWidgets('button grid pairs short labels and stacks long ones', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    Future<void> pumpGrid(String first, String second) {
      return tester.pumpWidget(
        buildLocalizedTestApp(
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: ParsButtonGrid(
                  children: <Widget>[
                    OutlinedButton(onPressed: () {}, child: Text(first)),
                    FilledButton(onPressed: () {}, child: Text(second)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    await pumpGrid('Skip', 'Go');
    final skip = tester.getRect(find.byType(OutlinedButton));
    final go = tester.getRect(find.byType(FilledButton));
    expect(skip.top, go.top);
    expect(skip.width, go.width);
    expect(skip.width, lessThan(180));

    await pumpGrid('Skip', 'Enable biometric unlock on this device');
    final stackedSkip = tester.getRect(find.byType(OutlinedButton));
    final stackedEnable = tester.getRect(find.byType(FilledButton));
    expect(stackedEnable.top, greaterThan(stackedSkip.bottom));
    expect(stackedSkip.width, 360);
    expect(stackedEnable.width, 360);
    expect(
      tester
          .getSize(find.text('Enable biometric unlock on this device'))
          .height,
      lessThan(stackedEnable.height),
    );
    expectNoFlutterOverflow(tester);
  });

  testWidgets('status and destructive actions use matching semantics', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: Column(
          children: <Widget>[
            const ParsStatusBadge(label: 'Failed', kind: ParsStatusKind.error),
            ParsActionGroup(
              actions: <ParsActionItem>[
                ParsActionItem(
                  label: 'Delete',
                  icon: Icons.delete_outline,
                  onPressed: () {},
                  kind: ParsActionKind.destructive,
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    final delete = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Delete'),
    );
    final foreground = delete.style?.foregroundColor?.resolve(<WidgetState>{});
    expect(foreground, ParsTheme.light().colorScheme.error);
    expect(
      tester.getSize(find.widgetWithText(OutlinedButton, 'Delete')).height,
      greaterThanOrEqualTo(ParsSizes.minimumTouchTarget),
    );
    expectNoFlutterOverflow(tester);
  });

  testWidgets('shared headers and actions wrap at 200 percent text scale', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    await tester.pumpWidget(
      buildLocalizedTestApp(
        textScale: 2,
        child: SingleChildScrollView(
          child: Column(
            children: <Widget>[
              const ParsSectionHeader(
                title: 'A deliberately long localized section heading',
              ),
              ParsActionGroup(
                actions: <ParsActionItem>[
                  ParsActionItem(
                    label: 'A long primary action',
                    icon: Icons.check,
                    onPressed: () {},
                    kind: ParsActionKind.primary,
                  ),
                  ParsActionItem(
                    label: 'A long secondary action',
                    icon: Icons.info_outline,
                    onPressed: () {},
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expectNoFlutterOverflow(tester);
  });

  testWidgets('adaptive helper uses sheet on compact and dialog on wide', (
    tester,
  ) async {
    for (final viewport in <GuiTestViewport>[
      GuiTestViewport.compactPhone,
      GuiTestViewport.expanded,
    ]) {
      await configureGuiTestViewport(tester, viewport: viewport);
      await tester.pumpWidget(
        buildLocalizedTestApp(
          child: Builder(
            builder:
                (context) => FilledButton(
                  onPressed:
                      () => showParsAdaptiveSurface<void>(
                        context: context,
                        title: 'Surface',
                        builder: (_) => const Text('Body'),
                      ),
                  child: const Text('Open'),
                ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      if (viewport == GuiTestViewport.compactPhone) {
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
      } else {
        expect(find.byType(Dialog), findsOneWidget);
      }
      expect(find.text('Body'), findsOneWidget);
      expectNoFlutterOverflow(tester);

      Navigator.of(tester.element(find.text('Body'))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('compact modal sheets stay below Dynamic Island safe area', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);

    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: Builder(
          builder:
              (context) => Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FilledButton(
                    onPressed:
                        () => showParsAdaptiveSurface<void>(
                          context: context,
                          title: 'Tall surface',
                          builder: (_) => const SizedBox(height: 1200),
                        ),
                    child: const Text('Open surface'),
                  ),
                  FilledButton(
                    onPressed:
                        () => showParsAdaptiveDetail<void>(
                          context: context,
                          builder:
                              (_) => const SingleChildScrollView(
                                child: SizedBox(height: 1200),
                              ),
                        ),
                    child: const Text('Open detail'),
                  ),
                ],
              ),
        ),
      ),
    );

    await tester.tap(find.text('Open surface'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(BottomSheet)).dy,
      greaterThanOrEqualTo(59),
    );
    expectNoFlutterOverflow(tester);
    Navigator.of(tester.element(find.text('Tall surface'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open detail'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(BottomSheet)).dy,
      greaterThanOrEqualTo(59),
    );
    expectNoFlutterOverflow(tester);
  });
}

double _contrast(Color foreground, Color background) {
  final lighter = foreground.computeLuminance();
  final darker = background.computeLuminance();
  final high = lighter > darker ? lighter : darker;
  final low = lighter > darker ? darker : lighter;
  return (high + 0.05) / (low + 0.05);
}
