import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pars_gui/models/password_entry.dart';
import 'package:pars_gui/screens/onboarding/onboarding_screen.dart';
import 'package:pars_gui/screens/security/lock_screen.dart';
import 'package:pars_gui/screens/settings/settings_screen.dart';
import 'package:pars_gui/screens/shell/shell_view_state.dart';
import 'package:pars_gui/screens/vault/entry_detail_sheet.dart';
import 'package:pars_gui/screens/vault/vault_screen.dart';
import 'package:pars_gui/services/autofill_repository.dart';
import 'package:pars_gui/services/fake_pars_repository.dart';
import 'package:pars_gui/services/security_repository.dart';
import 'package:pars_gui/services/ui_preferences_store.dart';

import 'support/gui_test_harness.dart';

void main() {
  const repository = FakeParsRepository();
  final entry = repository.entries.singleWhere(
    (entry) => entry.path == 'work/dev/github',
  );

  testWidgets(
    'compact Vault opens a folder without exposing nested entries at root',
    (tester) async {
      await configureGuiTestViewport(tester);
      await tester.pumpWidget(
        buildLocalizedTestApp(
          child: VaultScreen(
            vaultRepository: repository,
            gitRepository: repository,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Browse'), findsOneWidget);
      expect(find.text('Stripe'), findsNothing);
      await tester.tap(find.text('finance'));
      await tester.pumpAndSettle();

      expect(find.text('Browse: finance'), findsOneWidget);
      expect(find.text('Stripe'), findsOneWidget);
      expect(find.byTooltip('Copy password'), findsOneWidget);
      expectNoFlutterOverflow(tester);
    },
  );

  testWidgets('Chinese dark Vault restores a search and clears stale results', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    final state = VaultDestinationState()..setQuery('stripe');
    addTearDown(state.dispose);
    await tester.pumpWidget(
      buildLocalizedTestApp(
        locale: const Locale('zh'),
        brightness: Brightness.dark,
        child: VaultScreen(
          vaultRepository: repository,
          gitRepository: repository,
          viewState: state,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('搜索结果'), findsOneWidget);
    expect(find.text('Stripe'), findsOneWidget);
    expect(find.byTooltip('复制密码'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'no-such-entry');
    await tester.pumpAndSettle();

    expect(find.text('Stripe'), findsNothing);
    expect(find.text('没有符合搜索条件的条目。'), findsOneWidget);
    expectNoFlutterOverflow(tester);
  });

  Future<void> pumpDetail(
    WidgetTester tester,
    FakeParsRepository source, {
    Brightness brightness = Brightness.light,
  }) async {
    await configureGuiTestViewport(tester);
    await tester.pumpWidget(
      buildLocalizedTestApp(
        brightness: brightness,
        child: EntryDetailSheet(entry: entry, repository: source),
      ),
    );
  }

  testWidgets('dark detail shows metadata but keeps the password masked', (
    tester,
  ) async {
    await pumpDetail(tester, repository, brightness: Brightness.dark);
    await tester.pumpAndSettle();

    expect(find.text(entry.path), findsOneWidget);
    expect(find.text('Vollate'), findsOneWidget);
    expect(find.text('Open URL'), findsOneWidget);
    expect(find.text('s3cret-github'), findsNothing);
    expect(find.byTooltip('Reveal'), findsOneWidget);
    expectNoFlutterOverflow(tester);
  });

  testWidgets('failed decryption offers a retry instead of secret actions', (
    tester,
  ) async {
    final source = _PendingReadRepository();
    await pumpDetail(tester, source);
    source.firstRead.completeError(StateError('read failed'));
    await tester.pumpAndSettle();

    expect(find.text('Could not decrypt entry'), findsOneWidget);
    expect(find.text('Copy password'), findsNothing);
    expect(find.byTooltip('Reveal'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('Retry'), findsNothing);
    expect(find.byTooltip('Reveal'), findsOneWidget);
    expectNoFlutterOverflow(tester);
  });

  testWidgets('detail actions appear only after decryption finishes', (
    tester,
  ) async {
    final source = _PendingReadRepository();
    await pumpDetail(tester, source);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Copy password'), findsNothing);
    expect(find.byTooltip('Reveal'), findsNothing);

    source.firstRead.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Copy password'), findsOneWidget);
    expectNoFlutterOverflow(tester);
  });

  for (final viewport in [
    GuiTestViewport.compactPhone,
    GuiTestViewport.expanded,
  ]) {
    final compact = viewport == GuiTestViewport.compactPhone;
    testWidgets('Settings adapts the language picker to ${viewport.name}', (
      tester,
    ) async {
      await configureGuiTestViewport(tester, viewport: viewport);
      AppLocalePreference? selected;
      await tester.pumpWidget(
        buildLocalizedTestApp(
          locale: compact ? const Locale('zh') : const Locale('en'),
          brightness: compact ? Brightness.light : Brightness.dark,
          child: SettingsScreen(
            settingsRepository: repository,
            keyRepository: repository,
            gitRepository: repository,
            securityRepository: InMemorySecurityRepository(),
            autofillRepository: FakeAutofillRepository(),
            vaultRepository: repository,
            onLocalePreferenceChanged: (value) async => selected = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(compact ? '语言' : 'Language'));
      await tester.pumpAndSettle();

      final picker = find.byType(compact ? BottomSheet : Dialog);
      await tester.tap(
        find.descendant(
          of: picker,
          matching: find.text(compact ? '英语' : 'English'),
        ),
      );
      await tester.pumpAndSettle();
      expect(selected, AppLocalePreference.english);
      expect(picker, findsNothing);
      expectNoFlutterOverflow(tester);
    });
  }

  testWidgets('Chinese onboarding asks for confirmation before saving a PIN', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    final security = InMemorySecurityRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        locale: const Locale('zh'),
        child: OnboardingScreen(
          onComplete: () {},
          settingsRepository: repository,
          keyRepository: repository,
          securityRepository: security,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('设置 PIN 码锁'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await _tapPin(tester, '123456');
    expect(find.text('PIN 码已输入，请再确认一次。'), findsOneWidget);
    expect(security.hasPinVerifier, isFalse);
    expectNoFlutterOverflow(tester);
  });

  testWidgets('Chinese dark lock screen accepts a retry after a wrong PIN', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    var unlocked = false;
    await tester.pumpWidget(
      buildLocalizedTestApp(
        locale: const Locale('zh'),
        brightness: Brightness.dark,
        child: LockScreen(
          securityRepository: InMemorySecurityRepository.withPin('123456'),
          unlockWithBiometrics: () async => false,
          onUnlocked: () => unlocked = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('解锁 Pars'), findsOneWidget);
    await _tapPin(tester, '654321');
    expect(unlocked, isFalse);
    expect(find.text('PIN 码错误'), findsOneWidget);
    await _tapPin(tester, '123456');
    expect(unlocked, isTrue);
    expectNoFlutterOverflow(tester);
  });
}

Future<void> _tapPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.byKey(Key('pin-key-$digit')));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

class _PendingReadRepository extends FakeParsRepository {
  final firstRead = Completer<void>();

  @override
  Future<SecretContent> readEntry(PasswordEntry entry) async {
    if (!firstRead.isCompleted) await firstRead.future;
    return super.readEntry(entry);
  }
}
