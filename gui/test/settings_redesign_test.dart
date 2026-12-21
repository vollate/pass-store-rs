import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pars_gui/l10n/app_localizations_en.dart';
import 'package:pars_gui/models/password_entry.dart';
import 'package:pars_gui/screens/settings/settings_screen.dart';
import 'package:pars_gui/services/autofill_repository.dart';
import 'package:pars_gui/services/fake_pars_repository.dart';
import 'package:pars_gui/services/git_repository.dart';
import 'package:pars_gui/services/security_repository.dart';
import 'package:pars_gui/services/store_lifecycle.dart';
import 'package:pars_gui/services/ui_problem.dart';

import 'support/gui_test_harness.dart';

void main() {
  testWidgets('Settings prioritizes routine groups over advanced support', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    const repository = FakeParsRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
          autofillRepository: FakeAutofillRepository(),
          vaultRepository: repository,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Security and privacy'), findsOneWidget);

    // Advanced content stays below every routine group rather than competing
    // with it for the top of the page.
    await tester.scrollUntilVisible(
      find.text('Advanced Git args'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    for (final routine in <String>[
      'Appearance',
      'Security and privacy',
      'Vault and sync',
      'Autofill',
    ]) {
      expect(
        tester.getTopLeft(find.text('Advanced and support')).dy,
        greaterThan(tester.getTopLeft(find.text(routine)).dy),
        reason: '"Advanced and support" must follow "$routine"',
      );
    }
    expect(find.text('Advanced and support'), findsOneWidget);
    expect(find.text('Runtime diagnostics'), findsOneWidget);
    expectNoFlutterOverflow(tester);
  });

  testWidgets('Autofill failure is concise until Details is expanded', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    const repository = FakeParsRepository();
    final autofill = FakeAutofillRepository();
    const diagnostics =
        'failed to parse /data/user/0/app/files/index.json: unknown field websites';
    autofill.recordSyncFailure(diagnostics);

    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
          autofillRepository: autofill,
          vaultRepository: repository,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('System Autofill'),
      260,
      scrollable: find.byType(Scrollable).last,
    );

    expect(find.text('Sync failed'), findsOneWidget);
    expect(find.textContaining('/data/user/0'), findsNothing);
    await tester.tap(find.text('System Autofill'));
    await tester.pumpAndSettle();

    expect(find.text('Sync failed'), findsWidgets);
    expect(find.text('Diagnostic details'), findsOneWidget);
    expect(find.textContaining('/data/user/0'), findsNothing);
    await tester.tap(find.text('Diagnostic details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('/data/user/0'), findsOneWidget);
  });

  testWidgets('wide SSH management uses a constrained dialog', (tester) async {
    await configureGuiTestViewport(tester, viewport: GuiTestViewport.expanded);
    const repository = FakeParsRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Git sync and remotes'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Git sync and remotes'));
    await tester.pumpAndSettle();
    expect(find.text('SSH keys'), findsOneWidget);
    await tester.tap(find.text('SSH keys'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsWidgets);
    expect(find.byType(BottomSheet), findsNothing);
    expectNoFlutterOverflow(tester);
  });

  testWidgets('Settings exposes one password store and no PGP management', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    const repository = FakeParsRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Password store'), findsOneWidget);
    expect(find.text('Password stores'), findsNothing);
    expect(find.text('PGP keys'), findsNothing);
    await tester.tap(find.text('Password store'));
    await tester.pumpAndSettle();
    expect(find.text('~/.password-store'), findsWidgets);
    expect(find.text('Select'), findsNothing);
    expect(find.text('Set default'), findsNothing);
    expect(find.text('Create'), findsNothing);
    expect(find.text('Import'), findsNothing);
    expect(find.text('Clone'), findsNothing);
    expect(find.text('Disconnect password store'), findsOneWidget);
  });

  testWidgets(
    'Settings presents optional Git separately from store readiness',
    (tester) async {
      await configureGuiTestViewport(tester);
      final repository = _LocalOnlyRepository();
      await tester.pumpWidget(
        buildLocalizedTestApp(
          child: SettingsScreen(
            settingsRepository: repository,
            keyRepository: repository,
            gitRepository: repository,
            securityRepository: InMemorySecurityRepository(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Local Git · no remote'), findsOneWidget);
      expect(find.text('Password store'), findsOneWidget);
      expect(find.text('Configured'), findsNothing);
    },
  );

  testWidgets('SSH management appears only in Git remote context', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    final repository = _LocalOnlyRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Git sync and remotes'));
    await tester.tap(find.text('Git sync and remotes'));
    await tester.pumpAndSettle();

    expect(find.text('SSH keys'), findsNothing);

    Future<void> addRemote(String name, String url) async {
      final add = find.widgetWithText(OutlinedButton, 'Add remote');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Remote name'),
        name,
      );
      await tester.enterText(find.widgetWithText(TextField, 'Remote URL'), url);
      await tester.tap(find.widgetWithText(FilledButton, 'Add remote'));
      await tester.pumpAndSettle();
    }

    await addRemote('mirror', 'https://example.com/pass.git');
    expect(find.text('mirror'), findsOneWidget);
    expect(find.text('SSH keys'), findsNothing);
    await addRemote('origin', 'git@example.com:pass.git');
    expect(find.text('SSH keys'), findsOneWidget);
  });

  testWidgets('SSH deletion asks a yes/no question with the key name', (
    tester,
  ) async {
    await configureGuiTestViewport(tester, viewport: GuiTestViewport.expanded);
    final repository = _SshRecordingRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Git sync and remotes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SSH keys'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Delete github-mobile-ed25519?'),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repository.deletedName, isNull);

    await tester.tap(find.byType(PopupMenuButton<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete').last);
    await tester.pumpAndSettle();
    expect(repository.deletedName, 'github-mobile-ed25519');
  });

  testWidgets(
    'iOS Git sync and sub-pages support edge swipe back and clear Dynamic Island',
    (tester) async {
      await configureGuiTestViewport(tester);
      tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);

      const repository = FakeParsRepository();
      await tester.pumpWidget(
        buildLocalizedTestApp(
          child: SettingsScreen(
            settingsRepository: repository,
            keyRepository: repository,
            gitRepository: repository,
            securityRepository: InMemorySecurityRepository(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Git sync and remotes'),
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Git sync and remotes'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(AppBar), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Git sync and remotes').last).dy,
        greaterThanOrEqualTo(59),
      );
      expectNoFlutterOverflow(tester);

      // Nested SSH keys page also clears Dynamic Island and pops on edge swipe.
      await tester.scrollUntilVisible(
        find.text('SSH keys'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('SSH keys'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        tester.getTopLeft(find.text('SSH keys').first).dy,
        greaterThanOrEqualTo(59),
      );
      await tester.dragFrom(const Offset(4, 400), const Offset(280, 0));
      await tester.pumpAndSettle();
      expect(find.text('Git sync and remotes'), findsOneWidget);

      // Left-edge swipe back pops Git sync and remotes back to Settings.
      await tester.dragFrom(const Offset(4, 400), const Offset(280, 0));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      expectNoFlutterOverflow(tester);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets('every Settings popup shares unified width and drag handle', (
    tester,
  ) async {
    await configureGuiTestViewport(tester);
    const repository = FakeParsRepository();
    await tester.pumpWidget(
      buildLocalizedTestApp(
        child: SettingsScreen(
          settingsRepository: repository,
          keyRepository: repository,
          gitRepository: repository,
          securityRepository: InMemorySecurityRepository(),
          autofillRepository: FakeAutofillRepository(),
          vaultRepository: repository,
          onLocalePreferenceChanged: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    final expectedWidth = GuiTestViewport.compactPhone.size.width;
    for (final label in <String>[
      'Language',
      'PIN lock and biometrics',
      'PGP session timeout',
      'KMS / Keychain passphrase',
      'Password store',
      'System Autofill',
      'Runtime diagnostics',
    ]) {
      await tester.scrollUntilVisible(
        find.text(label),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();

      final sheetFinder = find.byType(BottomSheet);
      expect(sheetFinder, findsOneWidget, reason: '$label should open a sheet');
      final sheet = tester.widget<BottomSheet>(sheetFinder);
      expect(
        sheet.showDragHandle,
        isTrue,
        reason: '$label must show the standard drag handle',
      );
      expect(
        sheet.enableDrag,
        isTrue,
        reason: '$label must support drag to dismiss',
      );
      expect(
        tester.getSize(sheetFinder).width,
        expectedWidth,
        reason: '$label must match the full compact viewport width',
      );
      expect(
        find.byIcon(Icons.close),
        findsNothing,
        reason: '$label sheet already has a drag handle and should omit close',
      );
      expectNoFlutterOverflow(tester);

      Navigator.of(tester.element(sheetFinder)).pop();
      await tester.pumpAndSettle();
    }
  });

  test('UiProblem localizes summary and redacts secret diagnostics', () {
    final localizations = AppLocalizationsEn();
    final problem = UiProblem.fromError(
      localizations,
      StateError('password=hunter2 failed at /internal/path'),
    );
    expect(problem.summary, localizations.operationFailed);
    expect(problem.diagnostics, isNot(contains('hunter2')));
    expect(problem.diagnostics, isNot(contains('/internal/path')));

    final remoteProblem = UiProblem.fromError(
      localizations,
      StateError(
        'provider content://documents/private-id failed for '
        'https://token@example.com/pass.git?access_token=secret#fragment',
      ),
    );
    expect(remoteProblem.diagnostics, contains('[uri]'));
    expect(
      remoteProblem.diagnostics,
      contains('https://***@example.com/pass.git'),
    );
    expect(remoteProblem.diagnostics, isNot(contains('private-id')));
    expect(remoteProblem.diagnostics, isNot(contains('access_token')));

    final privateKey = UiProblem.fromError(
      localizations,
      StateError('BEGIN PGP PRIVATE KEY BLOCK secret'),
    );
    expect(privateKey.diagnostics, isNull);
  });
}

class _SshRecordingRepository extends FakeParsRepository {
  String? deletedName;

  @override
  Future<void> deleteSshKey(String name) async {
    deletedName = name;
  }
}

class _LocalOnlyRepository extends FakeParsRepository {
  static const StoreStatus _localStore = StoreStatus(
    name: 'Local vault',
    root: '/tmp/local-vault',
    exists: true,
    hasGpgId: true,
    pgpRecipients: <String>['ABCD'],
    pgpKeyMissing: false,
    issues: <String>[],
    gitMode: StoreGitMode.local,
  );

  @override
  StoreStatus? get store => _localStore;

  @override
  StoreGitMode get gitMode => StoreGitMode.local;

  final List<GitRemote> remotes = <GitRemote>[];

  @override
  Future<List<GitRemote>> listRemotes() async => List.of(remotes);

  @override
  Future<GitOperationResult> addRemote({
    required String name,
    required String url,
  }) async {
    remotes.add(GitRemote(name: name, fetchUrl: url, pushUrl: url));
    return super.addRemote(name: name, url: url);
  }

  @override
  StoreLifecycleSnapshot get lifecycle => const StoreLifecycleSnapshot(
    configPath: '/tmp/config.toml',
    configExists: true,
    onboardingState: StoreOnboardingState.ready,
    issues: <String>[],
    store: _localStore,
  );
}
