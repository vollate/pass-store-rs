import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pars_gui/bridge/frb_generated/api.dart' as frb;
import 'package:pars_gui/bridge/pars_bridge_api.dart';
import 'package:pars_gui/models/git_sync.dart';
import 'package:pars_gui/models/key_record.dart';
import 'package:pars_gui/models/password_entry.dart';
import 'package:pars_gui/models/pgp_key_import.dart';
import 'package:pars_gui/services/autofill_repository.dart';
import 'package:pars_gui/services/bridge_backed_repository.dart';
import 'package:pars_gui/services/git_credential_store.dart';
import 'package:pars_gui/services/git_repository.dart';
import 'package:pars_gui/services/mobile_pgp_backend.dart';
import 'package:pars_gui/services/security_repository.dart';
import 'package:pars_gui/services/store_lifecycle.dart';
import 'package:pars_gui/services/vault_metadata_store.dart';
import 'package:pars_gui/services/vault_snapshot_cache.dart';

void main() {
  test('legacy recentPaths metadata is ignored and never written again', () {
    final metadata = VaultMetadata.fromJson(<String, Object?>{
      'storeRoot': '/tmp/store',
      'recentPaths': <String>['example.com/alice'],
    });

    expect(metadata.version, 1);
    expect(metadata.toJson()['version'], VaultMetadata.currentVersion);
    expect(metadata.toJson(), isNot(contains('recentPaths')));
  });

  test(
    'bridge-backed repository loads config stores entries and git status',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.refresh();

      expect(repository.currentRepoName, 'Personal');
      expect(repository.lifecycle.onboardingState, StoreOnboardingState.ready);
      expect(repository.gitStatus, RepoGitStatus.uncommitted);
      expect(
        repository.entries.map((entry) => entry.path),
        contains('work/github'),
      );
      expect(repository.search('git').single.displayName, 'github');
      final secret = await repository.readEntry(repository.entries.first);
      final copiedPassword = await repository.copyEntryPassword(
        repository.entries.first,
      );

      expect(secret.password, 'bridge-secret');
      expect(secret.fieldValue('username'), 'alice');
      expect(secret.fieldValue('url'), 'https://example.com');
      expect(copiedPassword, 'bridge-secret');
      expect(bridge.lastEntryRequest?.root, '/tmp/personal-store');
      expect(bridge.lastEntryRequest?.path, 'work/github');
      expect(bridge.lastEntryRequest?.configPath, '/tmp/pars_config.toml');
      expect(bridge.lastEntryRequest?.passphrase, isNull);
      expect(
        bridge.calledMethods,
        containsAll(<String>[
          'inspect_app_state',
          'list_keys',
          'list_entries',
          'git_status_summary',
          'read_entry',
          'copy_entry_password',
        ]),
      );
      expect(repository.keys.single.name, 'github-mobile');
    },
  );

  test('clean tracking status stays clean', () async {
    final bridge = _LifecycleBridge()..gitSummary = gitSummaryDto();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.refresh();

    expect(repository.gitStatus, RepoGitStatus.clean);
    expect(bridge.calledMethods, isNot(contains('git_status')));
  });

  test('behind tracking status is pull needed, not uncommitted', () async {
    final bridge = _LifecycleBridge()..gitSummary = gitSummaryDto(behind: 1);
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.refresh();

    expect(repository.gitStatus, RepoGitStatus.needPull);
  });

  test('status classification follows the documented order', () {
    GitStatusSummary summary({
      int ahead = 0,
      int behind = 0,
      int changed = 0,
      int conflicted = 0,
      String? upstream = 'origin/main',
      GitOperationState operation = GitOperationState.none,
    }) => GitStatusSummary(
      branch: 'main',
      upstream: upstream,
      ahead: ahead,
      behind: behind,
      changed: changed,
      conflicted: conflicted,
      operation: operation,
      lastFetchedAt: null,
    );
    RepoGitStatus classify(
      GitStatusSummary value, {
      GitSyncConflict? conflict,
    }) =>
        classifyGitStatus(value, mode: StoreGitMode.remote, conflict: conflict);

    expect(classify(summary()), RepoGitStatus.clean);
    expect(classify(summary(ahead: 1)), RepoGitStatus.needPush);
    expect(classify(summary(ahead: 1, behind: 2)), RepoGitStatus.diverged);
    expect(classify(summary(behind: 2)), RepoGitStatus.needPull);
    expect(classify(summary(changed: 1, ahead: 1)), RepoGitStatus.uncommitted);
    expect(
      classify(summary(operation: GitOperationState.rebasing)),
      RepoGitStatus.conflicted,
    );
    expect(classify(summary(conflicted: 1)), RepoGitStatus.conflicted);
    expect(
      classify(
        summary(),
        conflict: const GitSyncConflict(backupBranch: 'b', paths: <String>[]),
      ),
      RepoGitStatus.conflicted,
    );
    expect(classify(summary(upstream: null)), RepoGitStatus.needPush);
    expect(
      classifyGitStatus(summary(upstream: null), mode: StoreGitMode.local),
      RepoGitStatus.clean,
    );
  });

  test(
    'refresh persists a snapshot that hydrate replays without the bridge',
    () async {
      final cache = InMemoryVaultSnapshotCache();
      final metadata = InMemoryVaultMetadataStore();
      final scanned = BridgeBackedRepository(
        bridge: _LifecycleBridge(),
        configPath: '/tmp/pars_config.toml',
        snapshotCache: cache,
        metadataStore: metadata,
      );
      await scanned.refresh();

      final restoreBridge = _LifecycleBridge();
      final restored = BridgeBackedRepository(
        bridge: restoreBridge,
        configPath: '/tmp/pars_config.toml',
        snapshotCache: cache,
        metadataStore: metadata,
      );

      expect(await restored.hydrateFromCache(), isTrue);
      expect(restoreBridge.calledMethods, isEmpty);
      expect(restored.currentRepoName, 'Personal');
      expect(restored.gitStatus, scanned.gitStatus);
      expect(
        restored.entries.map((entry) => entry.path),
        scanned.entries.map((entry) => entry.path),
      );
    },
  );

  test('hydrate is skipped once the store has been removed', () async {
    final cache = InMemoryVaultSnapshotCache();
    final metadata = InMemoryVaultMetadataStore();
    final seed = BridgeBackedRepository(
      bridge: _LifecycleBridge(),
      configPath: '/tmp/pars_config.toml',
      snapshotCache: cache,
      metadataStore: metadata,
    );
    await seed.refresh();
    await metadata.markStoreRemoved();

    final restored = BridgeBackedRepository(
      bridge: _LifecycleBridge(),
      configPath: '/tmp/pars_config.toml',
      snapshotCache: cache,
      metadataStore: metadata,
    );

    expect(await restored.hydrateFromCache(), isFalse);
    expect(restored.entries, isEmpty);
  });

  test('sync sends the commit choice and the rebase default', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();
    bridge.calledMethods.clear();

    final outcome = await repository.sync(commitPending: true);

    expect(bridge.calledMethods, contains('git_sync'));
    expect(bridge.lastSyncRequest?.commitPending, isTrue);
    expect(
      bridge.lastSyncRequest?.strategy,
      frb.GitIntegrationStrategyDto.rebase,
    );
    expect(outcome.pushed, isTrue);
    expect(bridge.calledMethods, isNot(contains('git_pull')));
  });

  test('a sync conflict keeps the badge on conflict until reset', () async {
    final bridge =
        _LifecycleBridge()
          ..syncResult = frb.GitSyncResultDto(
            committed: false,
            pulled: 0,
            pushed: false,
            blockedByChanges: false,
            conflict: const frb.GitSyncConflictDto(
              backupBranch: 'pars/backup-20260930-100000',
              paths: <String>['work/github.gpg'],
            ),
            summary: gitSummaryDto(),
          );
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();

    final outcome = await repository.sync(commitPending: false);

    expect(outcome.conflict?.backupBranch, 'pars/backup-20260930-100000');
    expect(repository.gitStatus, RepoGitStatus.conflicted);

    final reset = await repository.resetToUpstream();
    expect(reset.backupBranch, 'pars/backup-20260930-100000');
    expect(repository.lastConflict, isNull);
    expect(repository.gitStatus, isNot(RepoGitStatus.conflicted));
  });

  test('typed bridge failures become typed exceptions', () async {
    final bridge =
        _LifecycleBridge()
          ..syncFailure = const frb.BridgeFailure(
            category: frb.BridgeFailureCategory.identityRequired,
            message: 'Set a Git name and email before committing.',
          );
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();

    await expectLater(
      repository.sync(commitPending: true),
      throwsA(isA<GitIdentityRequiredException>()),
    );
    expect(repository.gitStatus, isNot(RepoGitStatus.syncFailed));

    bridge.syncFailure = const frb.BridgeFailure(
      category: frb.BridgeFailureCategory.authenticationRequired,
      message: 'The remote needs a username and token.',
    );
    await expectLater(
      repository.sync(commitPending: true),
      throwsA(isA<GitAuthenticationRequiredException>()),
    );

    bridge.syncFailure = const frb.BridgeFailure(
      category: frb.BridgeFailureCategory.gitError,
      message: 'network down',
    );
    await expectLater(
      repository.sync(commitPending: true),
      throwsA(isA<BridgeRepositoryException>()),
    );
    expect(repository.gitStatus, RepoGitStatus.syncFailed);
  });

  test(
    'host rejection stops sync and both fetch paths before branch listing',
    () async {
      const rejected = frb.BridgeFailure(
        category: frb.BridgeFailureCategory.sshHostKeyRejected,
        message: 'Authentication required',
        sshHostKey: frb.SshHostKeyDetails(
          host: 'ssh.github.com',
          port: 443,
          algorithm: 'ssh-ed25519',
          fingerprint: 'SHA256:received',
          isGithub: true,
        ),
      );
      final bridge =
          _LifecycleBridge()
            ..syncFailure = rejected
            ..fetchFailure = rejected;
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        snapshotCache: InMemoryVaultSnapshotCache(),
        metadataStore: InMemoryVaultMetadataStore(),
      );
      await repository.refresh();
      bridge.calledMethods.clear();
      await repository.checkRemoteOnLaunch();
      await repository.checkRemoteOnLaunch();
      expect(repository.lastRemoteCheckFailed, isTrue);
      expect(bridge.calledMethods.where((m) => m == 'git_fetch'), hasLength(1));

      final rejection = throwsA(
        isA<GitSshHostKeyRejectedException>()
            .having((error) => error.details, 'details', (
              host: 'ssh.github.com',
              port: 443,
              algorithm: 'ssh-ed25519',
              fingerprint: 'SHA256:received',
              isGithub: true,
            )),
      );
      await expectLater(repository.remoteBranches(), rejection);
      expect(bridge.calledMethods, isNot(contains('git_list_remote_branches')));
      await expectLater(repository.sync(commitPending: false), rejection);
      expect(repository.gitStatus, RepoGitStatus.syncFailed);

      bridge.syncFailure = const frb.BridgeFailure(
        category: frb.BridgeFailureCategory.sshHostKeyRejected,
        message: 'No details',
      );
      await expectLater(
        repository.sync(commitPending: false),
        throwsA(
          isA<GitSshHostKeyRejectedException>().having(
            (error) => error.details,
            'details',
            isNull,
          ),
        ),
      );
    },
  );

  test('identity, history, and branches go through the bridge', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();

    expect(await repository.identity(), isNull);
    await repository.setIdentity(
      name: 'Ada Lovelace',
      email: 'ada@example.invalid',
    );
    expect(bridge.lastSetIdentityRequest?.name, 'Ada Lovelace');
    expect((await repository.identity())?.email, 'ada@example.invalid');

    final history = await repository.history();
    expect(history.single.summary, 'Edit password work/github');
    expect(history.single.time.toUtc(), DateTime.utc(2026, 9, 30, 10));

    final branches = await repository.remoteBranches();
    expect(branches.branches, <String>['archive', 'main']);
    expect(
      bridge.calledMethods,
      containsAllInOrder(<String>['git_fetch', 'git_list_remote_branches']),
    );

    await repository.pushBackupBranch('pars/backup-20260930-100000');
    expect(bridge.lastPushBranchRequest?.branch, 'pars/backup-20260930-100000');
  });

  test('launch remote check runs once and never throws', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();
    bridge.calledMethods.clear();

    await repository.checkRemoteOnLaunch();
    await repository.checkRemoteOnLaunch();

    expect(bridge.calledMethods.where((m) => m == 'git_fetch'), hasLength(1));
    expect(repository.lastRemoteCheckFailed, isFalse);
  });

  test(
    'credential store keys ignore userinfo and keep secrets apart',
    () async {
      final storage = _MemorySecureStorage();
      final store = GitCredentialStore(storage);

      expect(
        GitCredentialStore.normalizedRemoteKey(
          'https://ada:old@Example.com/pass.git/?x=1#frag',
        ),
        'https://example.com/pass.git',
      );
      await store.writeHttps(
        'https://ada@example.com/pass.git',
        const HttpsCredentials(username: 'ada', token: 'token-value'),
      );
      final read = await store.readHttps('https://example.com/pass.git');
      expect(read?.token, 'token-value');
      await store.deleteHttps('https://example.com/pass.git');
      expect(await store.readHttps('https://example.com/pass.git'), isNull);

      await store.writePassphrase('work', 'secret', remember: false);
      expect(await store.readPassphrase('work'), 'secret');
      expect(storage.values, isEmpty);
      await store.writePassphrase('work', 'secret', remember: true);
      expect(storage.values.values, contains('secret'));
      await store.deletePassphrase('work');
      expect(await store.readPassphrase('work'), isNull);
    },
  );

  test(
    'bridge-backed repository exposes password-store PGP references',
    () async {
      final store = await Directory.systemTemp.createTemp(
        'pars-store-key-reference-',
      );
      addTearDown(() => store.delete(recursive: true));
      await File('${store.path}/.gpg-id').writeAsString(
        '# password-store recipients\n'
        'alice@example.com\n'
        'A70291EF\n',
      );
      final bridge = _LifecycleBridge(storeRoot: store.path);
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.refresh();

      final references = repository.keys
          .where((key) => key.type == KeyRecordType.pgp)
          .toList(growable: false);
      expect(references.map((key) => key.fingerprint), <String>[
        'alice@example.com',
        'A70291EF',
      ]);
      expect(references.every((key) => !key.hasLocalKeyMaterial), isTrue);
      expect(references.every((key) => !key.hasPrivateKey), isTrue);
      expect(references.first.referencedByStores, <String>['Personal']);
    },
  );

  test('store key IDs do not duplicate matching local PGP keys', () async {
    final store = await Directory.systemTemp.createTemp(
      'pars-store-installed-key-',
    );
    addTearDown(() => store.delete(recursive: true));
    await File('${store.path}/.gpg-id').writeAsString('A70291EF\n');
    final bridge = _LifecycleBridge(
      storeRoot: store.path,
      listedKeys: const <frb.KeyRecordDto>[
        frb.KeyRecordDto(
          keyType: 'pgp',
          name: 'Vollate <me@example.com>',
          fingerprint: '3A8E 9C12 77FA 22D1 90BD 48AA A991 D3B4 A702 91EF',
          source: 'GnuPG keyring',
          hasPrivateKey: true,
          encrypted: false,
        ),
      ],
    );
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.refresh();

    expect(repository.keys, hasLength(1));
    expect(repository.keys.single.hasLocalKeyMaterial, isTrue);
    expect(repository.keys.single.hasPrivateKey, isTrue);
  });

  test(
    'bridge-backed repository passes active pgp session passphrase to entry reads',
    () async {
      final bridge = _LifecycleBridge();
      final securityRepository = InMemorySecurityRepository();
      await securityRepository.startPgpSession(
        fingerprint: 'ABC123',
        passphrase: 'session-passphrase',
      );
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        securityRepository: securityRepository,
      );

      await repository.refresh();
      await repository.readEntry(repository.entries.first);

      expect(bridge.lastEntryRequest?.passphrase, 'session-passphrase');
    },
  );

  test(
    'bridge-backed repository incrementally upserts autofill after entry changes',
    () async {
      final bridge = _LifecycleBridge();
      final autofillRepository = FakeAutofillRepository();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        autofillRepository: autofillRepository,
      );

      await repository.refresh();
      await repository.saveEntry(
        path: 'work/new',
        content: 'secret',
        overwrite: false,
      );

      expect(autofillRepository.operations, contains('upsert:work/new'));
      expect(autofillRepository.operations, isNot(contains('rebuild')));
    },
  );

  test(
    'autofill update failures do not roll back successful vault mutations',
    () async {
      final bridge = _LifecycleBridge();
      final autofillRepository = FakeAutofillRepository(
        operationError: StateError('index unavailable'),
      );
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        autofillRepository: autofillRepository,
        metadataStore: InMemoryVaultMetadataStore(),
      );

      await repository.refresh();
      final result = await repository.saveEntry(
        path: 'work/new',
        content: 'secret',
        overwrite: false,
      );

      expect(result.path, 'work/new');
      expect(bridge.calledMethods, contains('insert_entry'));
      expect(autofillRepository.operations, contains('upsert:work/new'));
      expect(autofillRepository.status.message, contains('retry'));
    },
  );

  test(
    'bridge-backed repository clears autofill index when selected store is removed',
    () async {
      final bridge = _LifecycleBridge();
      final autofillRepository = FakeAutofillRepository();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        autofillRepository: autofillRepository,
      );

      await repository.refresh();
      await repository.removeStore(root: '/tmp/personal-store');

      expect(autofillRepository.cleared, isTrue);
    },
  );

  test(
    'canonical removal clears metadata session and Autofill before replacement',
    () async {
      final operations = <String>[];
      final bridge = _LifecycleBridge();
      final metadataStore = _RecordingMetadataStore(
        operations,
        const VaultMetadata.empty(storeRoot: '/tmp/personal-store'),
      );
      final security = _RecordingSecurityRepository(operations);
      await security.savePgpPassphrase(
        fingerprint: 'ABCD 1234',
        passphrase: 'durable',
      );
      await security.startPgpSession(
        fingerprint: 'ABCD 1234',
        passphrase: 'session',
      );
      final autofill = _RecordingAutofillRepository(operations);
      await autofill.useEncryptedLoginAndUrls(const <PasswordEntry>[
        PasswordEntry(
          path: 'work/github',
          displayName: 'github',
          repoName: 'Personal',
          encryptedContent: '',
        ),
      ]);
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        securityRepository: security,
        autofillRepository: autofill,
        metadataStore: metadataStore,
      );
      await repository.refresh();
      operations.clear();
      autofill.operations.clear();
      repository.lifecycleRevision.addListener(
        () => operations.add('lifecycle-published'),
      );

      await repository.removeStore(root: '/tmp/personal-store');

      expect(repository.lifecycle.requiresStoreSetup, isTrue);
      expect(repository.entries, isEmpty);
      expect(operations, <String>[
        'lifecycle-published',
        'metadata-removal-marker',
        'metadata-clear',
        'session-clear',
        'autofill-clear',
        'lifecycle-published',
      ]);
      expect(await security.readActivePgpPassphrase(), isNull);
      expect((await security.readPgpPassphrase())?.passphrase, 'durable');
      expect(autofill.lastEnrichedPaths, isEmpty);

      bridge
        ..storePresent = true
        ..storeRoot = '/tmp/replacement-store';
      operations.clear();
      autofill.operations.clear();
      await repository.refresh();

      expect(repository.store?.root, '/tmp/replacement-store');
      expect(autofill.operations, contains('reconcile'));
      expect(autofill.operations, isNot(contains('rebuild')));
      expect(autofill.status.kind, AutofillStatusKind.ready);
      expect(autofill.lastEnrichedPaths, isEmpty);
    },
  );

  test('one durable metadata sentinel is sufficient for removal', () async {
    final operations = <String>[];
    final bridge = _LifecycleBridge();
    final metadataStore = _RecordingMetadataStore(
      operations,
      const VaultMetadata.empty(storeRoot: '/tmp/personal-store'),
      failClear: true,
    );
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      autofillRepository: _RecordingAutofillRepository(operations),
      metadataStore: metadataStore,
    );
    await repository.refresh();
    bridge.calledMethods.clear();

    await repository.removeStore(root: '/tmp/personal-store');

    expect(metadataStore.removalMarked, isTrue);
    expect(bridge.calledMethods, contains('disconnect_store'));
    expect(repository.lifecycle.requiresStoreSetup, isTrue);
  });

  test(
    'both metadata sentinel failures cancel removal before bridge',
    () async {
      final operations = <String>[];
      final bridge = _LifecycleBridge();
      final metadataStore = _RecordingMetadataStore(
        operations,
        const VaultMetadata.empty(storeRoot: '/tmp/personal-store'),
        failClear: true,
        failMarker: true,
      );
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        autofillRepository: _RecordingAutofillRepository(operations),
        metadataStore: metadataStore,
      );
      await repository.refresh();
      bridge.calledMethods.clear();

      await expectLater(
        repository.removeStore(root: '/tmp/personal-store'),
        throwsA(
          isA<BridgeRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('privacy cleanup could not be saved'),
          ),
        ),
      );

      expect(bridge.calledMethods, isNot(contains('disconnect_store')));
      expect(bridge.storePresent, isTrue);
      expect(bridge.storeRoot, '/tmp/personal-store');
      expect(repository.store?.root, '/tmp/personal-store');
      expect(repository.storeRemovalInProgress, isFalse);
      expect(repository.entries, isEmpty);

      final restarted = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        metadataStore: metadataStore,
      );
      await restarted.refresh();
      expect(restarted.store?.root, '/tmp/personal-store');
      expect(restarted.store?.root, isNot('/tmp/replacement-store'));
    },
  );

  test('Autofill cleanup failure cancels disconnect fail-closed', () async {
    final operations = <String>[];
    final bridge = _LifecycleBridge();
    final metadataStore = _RecordingMetadataStore(
      operations,
      const VaultMetadata.empty(storeRoot: '/tmp/personal-store'),
      failClear: true,
    );
    final security = _RecordingSecurityRepository(operations);
    await security.startPgpSession(
      fingerprint: 'ABCD 1234',
      passphrase: 'session',
    );
    final autofill = _RecordingAutofillRepository(operations, failClear: true);
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      securityRepository: security,
      autofillRepository: autofill,
      metadataStore: metadataStore,
    );
    await repository.refresh();
    operations.clear();

    await expectLater(
      repository.removeStore(root: '/tmp/personal-store'),
      throwsA(isA<AutofillRepositoryException>()),
    );

    expect(bridge.storePresent, isTrue);
    expect(repository.store?.root, '/tmp/personal-store');
    expect(repository.storeRemovalInProgress, isFalse);
    expect(await security.readActivePgpPassphrase(), isNull);
    expect(autofill.cleared, isTrue);
    expect(autofill.status.kind, AutofillStatusKind.syncFailed);
    expect(
      operations,
      containsAllInOrder(<String>[
        'metadata-removal-marker',
        'metadata-clear',
        'session-clear',
        'autofill-clear',
      ]),
    );

    final restarted = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      metadataStore: metadataStore,
    );
    await restarted.refresh();
  });

  test('failed disconnect remounts only after fail-closed cleanup', () async {
    final operations = <String>[];
    final bridge = _LifecycleBridge()..failDisconnect = true;
    final security = _RecordingSecurityRepository(operations);
    await security.startPgpSession(
      fingerprint: 'ABCD 1234',
      passphrase: 'session',
    );
    final autofill = _RecordingAutofillRepository(operations);
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      securityRepository: security,
      autofillRepository: autofill,
      metadataStore: _RecordingMetadataStore(
        operations,
        const VaultMetadata.empty(storeRoot: '/tmp/personal-store'),
      ),
    );
    await repository.refresh();
    operations.clear();
    autofill.operations.clear();

    await expectLater(
      repository.removeStore(root: '/tmp/personal-store'),
      throwsA(isA<BridgeRepositoryException>()),
    );

    expect(bridge.storePresent, isTrue);
    expect(repository.store?.root, '/tmp/personal-store');
    expect(repository.storeRemovalInProgress, isFalse);
    expect(await security.readActivePgpPassphrase(), isNull);
    expect(autofill.cleared, isTrue);
    expect(autofill.operations, isNot(contains('reconcile')));
    expect(autofill.status.kind, AutofillStatusKind.syncFailed);
  });

  test('removal clear is serialized after an in-flight reconcile', () async {
    final operations = <String>[];
    final bridge = _LifecycleBridge();
    final autofill = _RecordingAutofillRepository(operations);
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      autofillRepository: autofill,
    );
    await repository.refresh();
    operations.clear();
    autofill.operations.clear();

    final gate = Completer<void>();
    final started = Completer<void>();
    autofill
      ..reconcileGate = gate
      ..reconcileStarted = started;
    final refresh = repository.refresh();
    await started.future;
    final removal = repository.removeStore(root: '/tmp/personal-store');
    await Future<void>.delayed(Duration.zero);
    expect(bridge.storePresent, isTrue, reason: 'removal waits for reconcile');

    gate.complete();
    await refresh;
    await removal;

    expect(repository.lifecycle.requiresStoreSetup, isTrue);
    expect(repository.store, isNull);
    expect(repository.entries, isEmpty);
    expect(autofill.cleared, isTrue);
    expect(
      operations,
      containsAllInOrder(<String>[
        'autofill-reconcile-start',
        'autofill-reconcile-finish',
        'autofill-clear',
      ]),
    );
    expect(operations.last, 'autofill-clear');
  });

  test('generic remove disconnects even an app-managed store', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      managedStoreBaseDir: '/tmp',
    );

    await repository.refresh();
    bridge.calledMethods.clear();
    await repository.removeStore(root: '/tmp/personal-store');

    expect(bridge.calledMethods, contains('disconnect_store'));
    expect(bridge.calledMethods, isNot(contains('delete_local_store')));
  });

  test(
    'bridge-backed repository passes custom system gpg path to bridge',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        pgpExecutable: '/usr/local/bin/gpg',
        pgpBackendLabel: 'System GPG at /usr/local/bin/gpg',
      );

      await repository.refresh();

      expect(
        bridge.lastInspectAppStateRequest?.pgpExecutable,
        '/usr/local/bin/gpg',
      );
      expect(bridge.lastListKeysRequest?.pgpExecutable, '/usr/local/bin/gpg');
      expect(
        repository.runtimeDiagnostics(InMemorySecurityRepository()).pgpBackend,
        'System GPG at /usr/local/bin/gpg',
      );
    },
  );

  test('mobile pgp runtime configures pure rust backend', () async {
    final supportDir = await Directory.systemTemp.createTemp(
      'pars-mobile-pgp-',
    );
    addTearDown(() => supportDir.delete(recursive: true));
    final bridge = _LifecycleBridge();

    final runtime = await configureDefaultPgpRuntime(
      bridge: bridge,
      desktopConfigPath: '/tmp/desktop_config.toml',
      environment: PgpRuntimeEnvironment(
        isMobile: true,
        supportDirectory: () async => supportDir,
      ),
    );

    expect(runtime.configPath, '${supportDir.path}/pars_config.toml');
    expect(runtime.sshDir, '${supportDir.path}/ssh');
    expect(runtime.storeBaseDir, '${supportDir.path}/stores');
    expect(runtime.pgpExecutable, isNull);
    expect(runtime.diagnosticsLabel, 'Pure Rust OpenPGP (rPGP)');
    expect(
      bridge.lastConfigurePgpBackendRequest?.configPath,
      '${supportDir.path}/pars_config.toml',
    );
    expect(bridge.lastConfigurePgpBackendRequest?.backend, 'pure_rust');
    expect(
      bridge.lastConfigurePgpBackendRequest?.keyringHome,
      '${supportDir.path}/pgp',
    );
    expect(await Directory('${supportDir.path}/pgp').exists(), isTrue);
    expect(await Directory('${supportDir.path}/ssh').exists(), isTrue);
    expect(await Directory('${supportDir.path}/stores').exists(), isTrue);
  });

  test('bridge-backed repository derives app-managed mobile store roots', () {
    final repository = BridgeBackedRepository(
      bridge: _LifecycleBridge(),
      configPath: '/tmp/pars_config.toml',
      managedStoreBaseDir: '/app/support/stores',
    );

    expect(repository.usesAppManagedPaths, isTrue);
    expect(
      repository.storeRootForName('Personal Store'),
      '/app/support/stores/personal-store',
    );
    expect(
      repository.storeRootForRemote('git@example.com:org/passwords.git'),
      '/app/support/stores/passwords',
    );
  });

  test('bridge-backed repository browses directory metadata', () async {
    final metadataStore = InMemoryVaultMetadataStore();
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      metadataStore: metadataStore,
    );

    await repository.refresh();

    expect(repository.browseEntries(null).map((entry) => entry.path), <String>[
      'work',
    ]);
    expect(
      repository.browseEntries('work').map((entry) => entry.path),
      <String>['work/github'],
    );
  });

  test('bridge-backed repository exposes manage operations', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.refresh();

    final saved = await repository.saveEntry(
      path: 'work/new',
      content: 'new-secret',
      overwrite: false,
    );
    final generated = await repository.generateEntry(
      path: 'work/generated',
      length: 32,
      noSymbols: true,
      overwrite: true,
    );
    final edited = await repository.editEntry(
      path: 'work/new',
      content: 'edited-secret\nnote',
    );
    final replaced = await repository.replaceEntryPassword(
      entry: repository.entries.first,
      password: 'rotated-secret',
    );
    final moved = await repository.moveEntry(
      fromPath: 'work/new',
      toPath: 'archive/new',
      overwrite: false,
    );
    final deleted = await repository.deleteEntry(
      path: 'archive/new',
      recursive: false,
    );
    final commit = await repository.commitChanges('Update archive/new');

    expect(saved.path, 'work/new');
    expect(generated.path, 'work/generated');
    expect(edited.path, 'work/new');
    expect(replaced.action, 'Replaced password for');
    expect(moved.path, 'archive/new');
    expect(deleted.action, 'Deleted');
    expect(commit.success, isTrue);
    expect(bridge.lastInsertRequest?.content, 'new-secret');
    expect(bridge.lastInsertRequest?.configPath, '/tmp/pars_config.toml');
    expect(bridge.lastInsertRequest?.pgpExecutable, 'gpg');
    expect(bridge.lastGenerateRequest?.length, 32);
    expect(bridge.lastGenerateRequest?.configPath, '/tmp/pars_config.toml');
    expect(bridge.lastGenerateRequest?.pgpExecutable, 'gpg');
    expect(bridge.lastGenerateRequest?.noSymbols, isTrue);
    expect(bridge.lastEditRequest?.content, contains('rotated-secret'));
    expect(bridge.lastEditRequest?.configPath, '/tmp/pars_config.toml');
    expect(bridge.lastEditRequest?.pgpExecutable, 'gpg');
    expect(bridge.lastEditRequest?.content, contains('username: alice'));
    expect(bridge.lastMoveRequest?.fromPath, 'work/new');
    expect(bridge.lastMoveRequest?.toPath, 'archive/new');
    expect(bridge.lastDeleteRequest?.path, 'archive/new');
    expect(bridge.lastGitCommitRequest?.message, 'Update archive/new');
    expect(
      bridge.calledMethods,
      containsAll(<String>[
        'insert_entry',
        'generate_entry',
        'edit_entry',
        'move_entry',
        'delete_entry',
        'git_commit',
      ]),
    );
  });

  test('bridge-backed repository exposes git operations and remotes', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.refresh();

    final status = await repository.refreshGitStatus();
    final pull = await repository.pull();
    final push = await repository.push();
    final commit = await repository.commit('Sync passwords');
    final remotes = await repository.listRemotes();
    final added = await repository.addRemote(
      name: 'backup',
      url: 'git@example.com:backup/pass.git',
    );
    final edited = await repository.editRemote(
      name: 'origin',
      url: 'git@example.com:new/pass.git',
    );
    final removed = await repository.removeRemote('backup');

    expect(status.command, 'git status --short --branch');
    expect(pull.command, 'git pull');
    expect(push.command, 'git push');
    expect(commit.command, 'git commit -m "Sync passwords"');
    expect(remotes.single.name, 'origin');
    expect(remotes.single.fetchUrl, '***@example.com:org/pass.git');
    expect(
      added.command,
      'git remote add backup ***@example.com:backup/pass.git',
    );
    expect(
      edited.command,
      'git remote set-url origin ***@example.com:new/pass.git',
    );
    expect(removed.command, 'git remote remove backup');
    expect(bridge.lastGitCommitRequest?.message, 'Sync passwords');
    expect(bridge.lastGitArgsRequest, isNull);
    expect(
      bridge.calledMethods,
      containsAll(<String>[
        'git_list_remotes',
        'git_add_remote',
        'git_set_remote_url',
        'git_remove_remote',
      ]),
    );
  });

  test('remote mutation results redact credential-bearing URLs', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );
    await repository.refresh();

    final added = await repository.addRemote(
      name: 'backup',
      url: 'https://token@example.com/pass.git?access_token=secret#fragment',
    );
    final edited = await repository.editRemote(
      name: 'origin',
      url: 'ssh://password@example.com/pass.git?secret=value',
    );
    final scp = await repository.addRemote(
      name: 'scp',
      url: 'token-123@example.com:org/pass.git?secret=value',
    );

    final disabledRepository = BridgeBackedRepository(
      bridge: _LifecycleBridge(gitMode: frb.StoreGitModeDto.disabled),
      configPath: '/tmp/disabled.toml',
    );
    await disabledRepository.refresh();
    final disabled = await disabledRepository.addRemote(
      name: 'backup',
      url: 'https://disabled-secret@example.com/pass.git?token=x',
    );
    final invalidRepository = BridgeBackedRepository(
      bridge: _LifecycleBridge(gitMode: frb.StoreGitModeDto.invalid),
      configPath: '/tmp/invalid.toml',
    );
    await invalidRepository.refresh();
    final invalid = await invalidRepository.editRemote(
      name: 'origin',
      url: 'https://invalid-secret@example.com/pass.git#token',
    );

    for (final result in <GitOperationResult>[
      added,
      edited,
      scp,
      disabled,
      invalid,
    ]) {
      expect(result.command, isNot(contains('token@example')));
      expect(result.command, isNot(contains('password@example')));
      expect(result.command, isNot(contains('token-123@example')));
      expect(result.command, isNot(contains('disabled-secret')));
      expect(result.command, isNot(contains('invalid-secret')));
      expect(result.command, isNot(contains('access_token')));
      expect(result.command, isNot(contains('secret=value')));
      expect(result.command, contains('***@example.com'));
    }
  });

  test(
    'Git-disabled store skips commands and can initialize locally',
    () async {
      final bridge = _LifecycleBridge(gitMode: frb.StoreGitModeDto.disabled);
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.refresh();
      expect(repository.gitStatus, RepoGitStatus.disabled);
      expect(bridge.calledMethods, isNot(contains('git_status')));

      final skippedStatus = await repository.refreshGitStatus();
      final skippedCommit = await repository.commit('No Git commit');
      expect(skippedStatus.success, isTrue);
      expect(skippedCommit.success, isTrue);
      expect(bridge.calledMethods, isNot(contains('git_commit')));

      final initialized = await repository.initializeRepository();
      expect(initialized.command, 'git init');
      expect(bridge.calledMethods, contains('initialize_git_repository'));
      expect(repository.lifecycle.store?.gitMode, StoreGitMode.local);
      expect(repository.gitStatus, isNot(RepoGitStatus.syncFailed));
    },
  );

  test('failed Git initialization leaves local-only store usable', () async {
    final bridge = _LifecycleBridge(
      gitMode: frb.StoreGitModeDto.disabled,
      failGitInitialization: true,
    );
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );
    await repository.refresh();

    await expectLater(
      repository.initializeRepository(),
      throwsA(isA<BridgeRepositoryException>()),
    );
    expect(repository.lifecycle.store?.gitMode, StoreGitMode.disabled);
    expect(repository.entries, isNotEmpty);
    expect((await repository.refreshGitStatus()).success, isTrue);
  });

  test(
    'local Git without remote keeps status but skips pull and push',
    () async {
      final bridge = _LifecycleBridge(gitMode: frb.StoreGitModeDto.local);
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.refresh();
      expect(repository.lifecycle.store?.gitMode, StoreGitMode.local);
      expect(bridge.calledMethods, contains('git_status_summary'));
      bridge.calledMethods.clear();

      final pull = await repository.pull();
      final push = await repository.push();
      expect(pull.stdout, contains('no Git remote'));
      expect(push.stdout, contains('no Git remote'));
      expect(bridge.calledMethods, isNot(contains('git_pull')));
      expect(bridge.calledMethods, isNot(contains('git_push')));
    },
  );

  test(
    'invalid Git remains distinct from disabled and dispatches no status',
    () async {
      final bridge = _LifecycleBridge(gitMode: frb.StoreGitModeDto.invalid);
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.refresh();
      expect(repository.gitStatus, RepoGitStatus.invalid);
      final result = await repository.refreshGitStatus();
      expect(result.success, isFalse);
      expect(result.stderr, contains('invalid Git metadata'));
      expect(bridge.calledMethods, isNot(contains('git_status')));
    },
  );

  test('SCP clone without user selects the imported SSH identity', () async {
    final temp = await Directory.systemTemp.createTemp('pars-scp-');
    addTearDown(() => temp.delete(recursive: true));
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '${temp.path}/config.toml',
      sshDir: '${temp.path}/ssh',
      snapshotCache: InMemoryVaultSnapshotCache(),
      metadataStore: InMemoryVaultMetadataStore(),
    );
    await repository.refresh();
    await repository.cloneStore(
      remoteUrl: 'github.com:org/pass.git',
      root: '${temp.path}/clone',
    );
    expect(
      bridge.lastCloneRequest?.sshPrivateKeyPath,
      '${temp.path}/ssh/github-mobile',
    );
  });

  test('bridge-backed repository exposes store lifecycle operations', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
    );

    await repository.createLocalStore(
      name: 'Work',
      root: '/tmp/work-store',
      pgpKeys: const <String>['alice@example.com'],
      initializeGit: true,
    );
    await repository.importLocalStore(root: '/tmp/existing-store');
    await repository.cloneStore(
      remoteUrl: 'git@example.com:org/pass.git',
      root: '/tmp/cloned-store',
    );
    await repository.removeStore(root: '/tmp/personal-store');
    final deleteRepository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      managedStoreBaseDir: '/tmp',
    );
    await deleteRepository.refresh();
    await deleteRepository.deleteLocalStore(
      root: '/tmp/personal-store',
      confirmation: 'personal-store',
    );

    expect(
      bridge.calledMethods,
      containsAll(<String>[
        'create_local_store',
        'import_local_store',
        'clone_store',
        'disconnect_store',
        'delete_local_store',
      ]),
    );
  });

  test('app-managed repository honors explicit git initialization', () async {
    final bridge = _LifecycleBridge();
    final repository = BridgeBackedRepository(
      bridge: bridge,
      configPath: '/tmp/pars_config.toml',
      managedStoreBaseDir: '/app/support/stores',
    );

    await repository.createLocalStore(
      name: 'Work',
      root: '/app/support/stores/work',
      pgpKeys: const <String>['alice@example.com'],
      initializeGit: true,
    );

    expect(bridge.lastCreateLocalStoreRequest?.initializeGit, isTrue);
  });

  test(
    'bridge-backed repository exposes contextual PGP and SSH operations',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
        sshDir: '/tmp/pars-ssh',
      );

      final key = await repository.generateSshKey('github-mobile');
      final publicKey = await repository.exportSshPublicKey('github-mobile');
      final prepared = await repository.preparePgpPrivateKey(
        fingerprint: 'ABCD 1234',
        passphrase: 'test passphrase',
      );
      await repository.deleteSshKey('github-mobile');
      final github = await repository.githubSshSettingsUri();

      expect(key.type, KeyRecordType.ssh);
      expect(publicKey, startsWith('ssh-ed25519 '));
      expect(bridge.lastDeleteSshKeyRequest?.name, 'github-mobile');
      expect(bridge.lastDeleteSshKeyRequest?.sshDir, '/tmp/pars-ssh');
      expect(bridge.lastPreparePgpPrivateKeyRequest?.fingerprint, 'ABCD 1234');
      expect(
        bridge.lastPreparePgpPrivateKeyRequest?.passphrase,
        'test passphrase',
      );
      expect(prepared.fingerprint, 'ABCD 1234');
      expect(prepared.migrated, isFalse);
      expect(github.toString(), 'https://github.com/settings/keys');
      expect(
        bridge.calledMethods,
        containsAll(<String>[
          'generate_ssh_key',
          'export_ssh_public_key',
          'delete_ssh_key',
          'prepare_pgp_private_key',
          'open_github_ssh_settings',
        ]),
      );
    },
  );

  test(
    'bridge-backed repository exposes generated PGP keys immediately',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      await repository.generatePgpKey(
        name: 'Alice',
        email: 'alice@example.com',
      );

      expect(
        repository.keys.map((key) => key.fingerprint),
        contains('GENERATED PGP'),
      );
    },
  );

  test(
    'PGP file inspection sends only the path, never file contents',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      final inspection = await repository.inspectPgpKeyFile(
        '/tmp/keys/alice.gpg',
      );

      expect(bridge.lastInspectPgpKeyFileRequest?.path, '/tmp/keys/alice.gpg');
      // The request DTO has no field that could carry key bytes back into Dart.
      expect(inspection.fingerprint, 'INSPECTED PGP');
      expect(inspection.identity, 'Alice <alice@example.com>');
      expect(inspection.kind, PgpKeyKind.public);
      expect(inspection.requiresPassphrase, isFalse);
      expect(bridge.calledMethods, contains('inspect_pgp_key_file'));
    },
  );

  test(
    'PGP import preserves the canonical fingerprint from the bridge',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      final result = await repository.importPgpKeyText(
        '-----BEGIN PGP PUBLIC KEY BLOCK-----',
      );

      expect(result.key.fingerprint, 'IMPORTED PGP');
      expect(result.inspection.fingerprint, 'IMPORTED PGP');
      expect(result.key.type, KeyRecordType.pgp);
      // The imported key is visible without an extra refresh.
      expect(
        repository.keys.map((key) => key.fingerprint),
        contains('IMPORTED PGP'),
      );
    },
  );

  test(
    'protected PGP import forwards the passphrase and reports protection',
    () async {
      final bridge = _LifecycleBridge();
      const protected = frb.PgpKeyInspectionDto(
        kind: frb.PgpKeyKindDto.private,
        fingerprint: 'PROTECTED PGP',
        identity: 'Protected <protected@example.com>',
        hasPrivateKey: true,
        requiresPassphrase: true,
        armored: true,
      );
      bridge.pgpImportResponse = const frb.PgpKeyImportResponse(
        inspection: protected,
        key: frb.KeyRecordDto(
          keyType: 'pgp',
          name: 'Protected <protected@example.com>',
          fingerprint: 'PROTECTED PGP',
          source: 'Imported private key',
          hasPrivateKey: true,
          encrypted: false,
        ),
      );
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      final result = await repository.importPgpKeyFile(
        '/tmp/keys/protected.asc',
        passphrase: 'correct passphrase',
      );

      expect(
        bridge.lastImportPgpKeyFileRequest?.passphrase,
        'correct passphrase',
      );
      expect(result.inspection.requiresPassphrase, isTrue);
      expect(result.key.hasPrivateKey, isTrue);
      expect(result.key.fingerprint, 'PROTECTED PGP');
    },
  );

  test(
    'typed PGP import failures are mapped without leaking secret text',
    () async {
      final bridge = _LifecycleBridge();
      final repository = BridgeBackedRepository(
        bridge: bridge,
        configPath: '/tmp/pars_config.toml',
      );

      const cases = <frb.PgpImportFailureKind, PgpImportFailureKind>{
        frb.PgpImportFailureKind.unsupportedMaterial:
            PgpImportFailureKind.unsupportedMaterial,
        frb.PgpImportFailureKind.kindMismatch:
            PgpImportFailureKind.kindMismatch,
        frb.PgpImportFailureKind.passphraseRequired:
            PgpImportFailureKind.passphraseRequired,
        frb.PgpImportFailureKind.incorrectPassphrase:
            PgpImportFailureKind.incorrectPassphrase,
        frb.PgpImportFailureKind.unsupportedProtection:
            PgpImportFailureKind.unsupportedProtection,
        frb.PgpImportFailureKind.reprotectionFailed:
            PgpImportFailureKind.reprotectionFailed,
        frb.PgpImportFailureKind.backendError:
            PgpImportFailureKind.backendError,
      };

      for (final entry in cases.entries) {
        bridge.pgpImportResponse = frb.PgpKeyImportResponse(
          error: frb.BridgeFailure(
            category: frb.BridgeFailureCategory.validationError,
            message: 'the PGP private key passphrase is incorrect',
            pgpImportKind: entry.key,
          ),
        );

        await expectLater(
          repository.importPgpKeyText('material', passphrase: 'super secret'),
          throwsA(
            isA<PgpImportException>()
                .having((error) => error.kind, 'kind', entry.value)
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('super secret')),
                ),
          ),
        );
      }

      // A failure the bridge did not classify still surfaces as a typed exception.
      bridge.pgpImportResponse = const frb.PgpKeyImportResponse(
        error: frb.BridgeFailure(
          category: frb.BridgeFailureCategory.pgpError,
          message: 'something else went wrong',
        ),
      );
      await expectLater(
        repository.importPgpKeyText('material'),
        throwsA(
          isA<PgpImportException>().having(
            (error) => error.kind,
            'kind',
            PgpImportFailureKind.unknown,
          ),
        ),
      );
    },
  );
}

class _RecordingMetadataStore implements VaultMetadataStore {
  _RecordingMetadataStore(
    this.operations,
    this.metadata, {
    this.failClear = false,
    this.failMarker = false,
  });

  final List<String> operations;
  final bool failClear;
  final bool failMarker;
  VaultMetadata metadata;
  bool removalMarked = false;

  @override
  Future<VaultMetadata> load() async => metadata;

  @override
  Future<void> save(VaultMetadata value) async {
    if (value.removalTombstone) {
      operations.add('metadata-clear');
      if (failClear) throw StateError('metadata cleanup failed');
    }
    metadata = value;
  }

  @override
  Future<void> markStoreRemoved() async {
    operations.add('metadata-removal-marker');
    if (failMarker) throw StateError('metadata marker failed');
    removalMarked = true;
  }

  @override
  Future<bool> wasStoreRemoved() async => removalMarked;

  @override
  Future<void> clearStoreRemovedMarker() async {
    removalMarked = false;
  }
}

class _RecordingSecurityRepository extends InMemorySecurityRepository {
  _RecordingSecurityRepository(this.operations);

  final List<String> operations;

  @override
  Future<void> clearPgpSession() async {
    operations.add('session-clear');
    await super.clearPgpSession();
  }
}

class _RecordingAutofillRepository extends FakeAutofillRepository {
  _RecordingAutofillRepository(
    this.cleanupOperations, {
    this.failClear = false,
  });

  final List<String> cleanupOperations;
  final bool failClear;
  Completer<void>? reconcileGate;
  Completer<void>? reconcileStarted;

  @override
  Future<void> reconcileIndex(List<PasswordEntry> entries) async {
    cleanupOperations.add('autofill-reconcile-start');
    reconcileStarted?.complete();
    await reconcileGate?.future;
    await super.reconcileIndex(entries);
    cleanupOperations.add('autofill-reconcile-finish');
  }

  @override
  Future<void> clearIndex() async {
    cleanupOperations.add('autofill-clear');
    await super.clearIndex();
    if (failClear) throw StateError('autofill file cleanup failed');
  }

  @override
  Future<void> publishPlatformState() async {
    cleanupOperations.add('autofill-publish');
    await super.publishPlatformState();
  }
}

class _LifecycleBridge implements ParsBridgeApi {
  _LifecycleBridge({
    this.storeRoot = '/tmp/personal-store',
    this.gitMode = frb.StoreGitModeDto.remote,
    this.failGitInitialization = false,
    this.listedKeys = const <frb.KeyRecordDto>[
      frb.KeyRecordDto(
        keyType: 'ssh',
        name: 'github-mobile',
        fingerprint: 'SHA256:test',
        source: 'SSH key directory',
        hasPrivateKey: true,
        encrypted: false,
      ),
    ],
  });

  String storeRoot;
  bool storePresent = true;
  bool failDisconnect = false;
  String gitStatusStdout = '## main\n M example.gpg\n';
  frb.GitStatusSummaryDto gitSummary = gitSummaryDto(changed: 1);
  frb.GitSyncResultDto? syncResult;
  frb.BridgeFailure? syncFailure;
  frb.BridgeFailure? fetchFailure;
  frb.CloneStoreRequest? lastCloneRequest;
  frb.GitSyncRequest? lastSyncRequest;
  frb.GitResetRequest? lastResetRequest;
  frb.GitPushBranchRequest? lastPushBranchRequest;
  frb.GitSetIdentityRequest? lastSetIdentityRequest;
  frb.GitIdentityDto? identityDto;
  frb.StoreGitModeDto gitMode;
  final bool failGitInitialization;
  final List<frb.KeyRecordDto> listedKeys;
  final List<String> calledMethods = <String>[];
  Completer<void>? inspectGate;
  frb.InspectAppStateRequest? lastInspectAppStateRequest;
  frb.ConfigurePgpBackendRequest? lastConfigurePgpBackendRequest;
  frb.ListKeysRequest? lastListKeysRequest;
  frb.EntryRequest? lastEntryRequest;
  frb.InsertEntryRequest? lastInsertRequest;
  frb.GenerateEntryRequest? lastGenerateRequest;
  frb.EditEntryRequest? lastEditRequest;
  frb.MoveEntryRequest? lastMoveRequest;
  frb.DeleteEntryRequest? lastDeleteRequest;
  frb.PreparePgpPrivateKeyRequest? lastPreparePgpPrivateKeyRequest;
  frb.DeleteSshKeyRequest? lastDeleteSshKeyRequest;
  frb.CreateLocalStoreRequest? lastCreateLocalStoreRequest;
  frb.GitCommitRequest? lastGitCommitRequest;
  frb.GitArgsRequest? lastGitArgsRequest;
  frb.InspectPgpKeyTextRequest? lastInspectPgpKeyTextRequest;
  frb.InspectPgpKeyFileRequest? lastInspectPgpKeyFileRequest;
  frb.ImportPgpKeyTextRequest? lastImportPgpKeyTextRequest;
  frb.ImportPgpKeyFileRequest? lastImportPgpKeyFileRequest;
  frb.PgpKeyInspectionResponse pgpInspectionResponse =
      const frb.PgpKeyInspectionResponse(
        inspection: frb.PgpKeyInspectionDto(
          kind: frb.PgpKeyKindDto.public,
          fingerprint: 'INSPECTED PGP',
          identity: 'Alice <alice@example.com>',
          hasPrivateKey: false,
          requiresPassphrase: false,
          armored: true,
        ),
      );
  frb.PgpKeyImportResponse pgpImportResponse = const frb.PgpKeyImportResponse(
    inspection: frb.PgpKeyInspectionDto(
      kind: frb.PgpKeyKindDto.public,
      fingerprint: 'IMPORTED PGP',
      identity: 'Alice <alice@example.com>',
      hasPrivateKey: false,
      requiresPassphrase: false,
      armored: true,
    ),
    key: frb.KeyRecordDto(
      keyType: 'pgp',
      name: 'Alice <alice@example.com>',
      fingerprint: 'IMPORTED PGP',
      source: 'Imported public key',
      hasPrivateKey: false,
      encrypted: false,
    ),
  );

  @override
  Future<frb.PgpKeyInspectionResponse> inspectPgpKeyText({
    required frb.InspectPgpKeyTextRequest request,
  }) async {
    calledMethods.add('inspect_pgp_key_text');
    lastInspectPgpKeyTextRequest = request;
    return pgpInspectionResponse;
  }

  @override
  Future<frb.PgpKeyInspectionResponse> inspectPgpKeyFile({
    required frb.InspectPgpKeyFileRequest request,
  }) async {
    calledMethods.add('inspect_pgp_key_file');
    lastInspectPgpKeyFileRequest = request;
    return pgpInspectionResponse;
  }

  @override
  Future<frb.PgpKeyImportResponse> importPgpKeyText({
    required frb.ImportPgpKeyTextRequest request,
  }) async {
    calledMethods.add('import_pgp_key_text');
    lastImportPgpKeyTextRequest = request;
    return pgpImportResponse;
  }

  @override
  Future<frb.PgpKeyImportResponse> importPgpKeyFile({
    required frb.ImportPgpKeyFileRequest request,
  }) async {
    calledMethods.add('import_pgp_key_file');
    lastImportPgpKeyFileRequest = request;
    return pgpImportResponse;
  }

  @override
  Future<frb.InspectStoreGitResponse> inspectStoreGit({
    required frb.InspectStoreGitRequest request,
  }) async => frb.InspectStoreGitResponse(mode: gitMode);

  @override
  Future<frb.UnitResponse> initializeGitRepository({
    required frb.InitializeGitRepositoryRequest request,
  }) async {
    calledMethods.add('initialize_git_repository');
    if (failGitInitialization) {
      return const frb.UnitResponse(
        error: frb.BridgeFailure(
          category: frb.BridgeFailureCategory.gitError,
          message: 'Git initialization failed',
        ),
      );
    }
    gitMode = frb.StoreGitModeDto.local;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.AppStateResponse> inspectAppState({
    required frb.InspectAppStateRequest request,
  }) async {
    calledMethods.add('inspect_app_state');
    lastInspectAppStateRequest = request;
    final response = frb.AppStateResponse(
      state: frb.AppStateDto(
        configPath: '/tmp/pars_config.toml',
        configExists: true,
        onboardingState: storePresent ? 'ready' : 'store_missing',
        issues:
            storePresent ? const <String>[] : const <String>['store_missing'],
        store:
            storePresent
                ? frb.StoreStatusDto(
                  name: 'Personal',
                  root: storeRoot,
                  exists: true,
                  hasGpgId: true,
                  pgpRecipients: const <String>['ABCD 1234'],
                  gitMode: gitMode,
                  pgpKeyMissing: false,
                  issues: const <String>[],
                )
                : null,
      ),
    );
    final gate = inspectGate;
    if (gate != null) {
      inspectGate = null;
      await gate.future;
    }
    return response;
  }

  @override
  Future<frb.ListEntriesResponse> listEntries({
    required frb.ListEntriesRequest request,
  }) async {
    calledMethods.add('list_entries');
    return const frb.ListEntriesResponse(
      entries: <frb.EntrySummaryDto>[
        frb.EntrySummaryDto(
          path: 'work/github',
          name: 'github',
          entryType: 'Password',
          childCount: 0,
        ),
        frb.EntrySummaryDto(
          path: 'work',
          name: 'work',
          entryType: 'Directory',
          childCount: 1,
        ),
      ],
    );
  }

  @override
  Future<frb.GitCommandResponse> gitStatus({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_status');
    return frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git status --short --branch',
        stdout: gitStatusStdout,
        stderr: '',
        success: true,
      ),
    );
  }

  @override
  Future<frb.ListKeysResponse> listKeys({
    required frb.ListKeysRequest request,
  }) async {
    calledMethods.add('list_keys');
    lastListKeysRequest = request;
    return frb.ListKeysResponse(keys: listedKeys);
  }

  @override
  Future<frb.UnitResponse> createLocalStore({
    required frb.CreateLocalStoreRequest request,
  }) async {
    calledMethods.add('create_local_store');
    lastCreateLocalStoreRequest = request;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.UnitResponse> importLocalStore({
    required frb.ImportLocalStoreRequest request,
  }) async {
    calledMethods.add('import_local_store');
    return const frb.UnitResponse();
  }

  @override
  Future<frb.UnitResponse> cloneStore({
    required frb.CloneStoreRequest request,
  }) async {
    lastCloneRequest = request;
    calledMethods.add('clone_store');
    return const frb.UnitResponse();
  }

  @override
  Future<frb.UnitResponse> disconnectStore({
    required frb.DisconnectStoreRequest request,
  }) async {
    calledMethods.add('disconnect_store');
    if (failDisconnect) {
      return const frb.UnitResponse(
        error: frb.BridgeFailure(
          category: frb.BridgeFailureCategory.storeError,
          message: 'disconnect failed',
        ),
      );
    }
    storePresent = false;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.UnitResponse> deleteLocalStore({
    required frb.DeleteLocalStoreRequest request,
  }) async {
    calledMethods.add('delete_local_store');
    storePresent = false;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.UnitResponse> initializeStoreRecipients({
    required frb.InitializeStoreRecipientsRequest request,
  }) async {
    calledMethods.add('initialize_store_recipients');
    return const frb.UnitResponse();
  }

  @override
  Future<frb.KeyMutationResponse> generateSshKey({
    required frb.GenerateSshKeyRequest request,
  }) async {
    calledMethods.add('generate_ssh_key');
    return const frb.KeyMutationResponse(
      key: frb.KeyRecordDto(
        keyType: 'ssh',
        name: 'github-mobile',
        fingerprint: 'SHA256:test',
        source: 'SSH key directory',
        hasPrivateKey: true,
        encrypted: false,
      ),
    );
  }

  @override
  Future<frb.KeyExportResponse> exportSshPublicKey({
    required frb.ExportSshKeyRequest request,
  }) async {
    calledMethods.add('export_ssh_public_key');
    return const frb.KeyExportResponse(
      export_: frb.KeyExportDto(armoredText: 'ssh-ed25519 AAAAtest'),
    );
  }

  @override
  Future<frb.UnitResponse> deleteSshKey({
    required frb.DeleteSshKeyRequest request,
  }) async {
    calledMethods.add('delete_ssh_key');
    lastDeleteSshKeyRequest = request;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.PreparePgpPrivateKeyResponse> preparePgpPrivateKey({
    required frb.PreparePgpPrivateKeyRequest request,
  }) async {
    calledMethods.add('prepare_pgp_private_key');
    lastPreparePgpPrivateKeyRequest = request;
    return frb.PreparePgpPrivateKeyResponse(
      fingerprint: request.fingerprint,
      migrated: false,
    );
  }

  @override
  Future<frb.OpenExternalUrlResponse> openGithubSshSettings({
    required frb.OpenGithubSshSettingsRequest request,
  }) async {
    calledMethods.add('open_github_ssh_settings');
    return const frb.OpenExternalUrlResponse(
      url: 'https://github.com/settings/keys',
    );
  }

  @override
  Future<frb.ConfigResponse> loadConfig({
    required frb.LoadConfigRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<frb.UnitResponse> saveConfig({
    required frb.SaveConfigRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<frb.UnitResponse> configurePgpBackend({
    required frb.ConfigurePgpBackendRequest request,
  }) async {
    calledMethods.add('configure_pgp_backend');
    lastConfigurePgpBackendRequest = request;
    return const frb.UnitResponse();
  }

  @override
  Future<frb.EntrySecretResponse> readEntry({
    required frb.EntryRequest request,
  }) async {
    calledMethods.add('read_entry');
    lastEntryRequest = request;
    return const frb.EntrySecretResponse(
      secret: frb.EntrySecretDto(
        password: 'bridge-secret',
        fields: <frb.ParsedEntryFieldDto>[
          frb.ParsedEntryFieldDto(
            key: 'username',
            label: 'Username',
            value: 'alice',
          ),
          frb.ParsedEntryFieldDto(
            key: 'url',
            label: 'URL',
            value: 'https://example.com',
          ),
        ],
        rawNotes: 'raw note',
      ),
    );
  }

  @override
  Future<frb.CopyEntryPasswordResponse> copyEntryPassword({
    required frb.EntryRequest request,
  }) async {
    calledMethods.add('copy_entry_password');
    lastEntryRequest = request;
    return const frb.CopyEntryPasswordResponse(
      result: frb.CopyEntryPasswordResult(
        path: 'work/github',
        password: 'bridge-secret',
      ),
    );
  }

  @override
  Future<frb.InsertEntryResponse> insertEntry({
    required frb.InsertEntryRequest request,
  }) async {
    calledMethods.add('insert_entry');
    lastInsertRequest = request;
    return frb.InsertEntryResponse(
      result: frb.InsertEntryResultDto(
        entryPath: request.path,
        overwroteExisting: request.overwrite,
      ),
    );
  }

  @override
  Future<frb.GenerateEntryResponse> generateEntry({
    required frb.GenerateEntryRequest request,
  }) async {
    calledMethods.add('generate_entry');
    lastGenerateRequest = request;
    return frb.GenerateEntryResponse(
      result: frb.GenerateEntryResultDto(
        entryPath: request.path,
        password: 'generated-secret',
        overwroteExisting: request.overwrite,
      ),
    );
  }

  @override
  Future<frb.MutationResponse> editEntry({
    required frb.EditEntryRequest request,
  }) async {
    calledMethods.add('edit_entry');
    lastEditRequest = request;
    return frb.MutationResponse(
      result: frb.MutationResultDto(path: request.path),
    );
  }

  @override
  Future<frb.MutationResponse> moveEntry({
    required frb.MoveEntryRequest request,
  }) async {
    calledMethods.add('move_entry');
    lastMoveRequest = request;
    return frb.MutationResponse(
      result: frb.MutationResultDto(path: request.toPath),
    );
  }

  @override
  Future<frb.DeleteEntryResponse> deleteEntry({
    required frb.DeleteEntryRequest request,
  }) async {
    calledMethods.add('delete_entry');
    lastDeleteRequest = request;
    return frb.DeleteEntryResponse(
      result: frb.DeleteEntryResultDto(
        deletedPath: request.path,
        deletedType: 'Password',
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitPull({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_pull');
    return const frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git pull',
        stdout: 'Already up to date.',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitPush({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_push');
    return const frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git push',
        stdout: 'Pushed.',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitCommit({
    required frb.GitCommitRequest request,
  }) async {
    calledMethods.add('git_commit');
    lastGitCommitRequest = request;
    return frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git commit -m "${request.message}"',
        stdout: 'Committed',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitListRemotes({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_list_remotes');
    return const frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git remote -v',
        stdout:
            'origin\tgit@example.com:org/pass.git (fetch)\norigin\tgit@example.com:org/pass.git (push)\n',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitAddRemote({
    required frb.GitRemoteRequest request,
  }) async {
    calledMethods.add('git_add_remote');
    return _successfulGitRemoteMutation('add', request);
  }

  @override
  Future<frb.GitCommandResponse> gitSetRemoteUrl({
    required frb.GitRemoteRequest request,
  }) async {
    calledMethods.add('git_set_remote_url');
    return _successfulGitRemoteMutation('set-url', request);
  }

  @override
  Future<frb.GitCommandResponse> gitRemoveRemote({
    required frb.GitRemoteRequest request,
  }) async {
    calledMethods.add('git_remove_remote');
    return _successfulGitRemoteMutation('remove', request);
  }

  frb.GitCommandResponse _successfulGitRemoteMutation(
    String action,
    frb.GitRemoteRequest request,
  ) {
    return frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: [
          'git remote',
          action,
          request.name,
          if (request.url != null) request.url!,
        ].join(' '),
        stdout: '',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitStatusSummaryResponse> gitStatusSummary({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_status_summary');
    return frb.GitStatusSummaryResponse(summary: gitSummary);
  }

  @override
  Future<frb.GitStatusSummaryResponse> gitFetch({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_fetch');
    final failure = fetchFailure;
    if (failure != null) return frb.GitStatusSummaryResponse(error: failure);
    return frb.GitStatusSummaryResponse(summary: gitSummary);
  }

  @override
  Future<frb.GitSyncResponse> gitSync({
    required frb.GitSyncRequest request,
  }) async {
    calledMethods.add('git_sync');
    lastSyncRequest = request;
    final failure = syncFailure;
    if (failure != null) return frb.GitSyncResponse(error: failure);
    return frb.GitSyncResponse(
      result:
          syncResult ??
          frb.GitSyncResultDto(
            committed: request.commitPending,
            pulled: 0,
            pushed: true,
            blockedByChanges: false,
            summary: gitSummaryDto(),
          ),
    );
  }

  @override
  Future<frb.GitResetResponse> gitResetToUpstream({
    required frb.GitResetRequest request,
  }) async {
    calledMethods.add('git_reset_to_upstream');
    lastResetRequest = request;
    return frb.GitResetResponse(
      result: frb.GitResetResultDto(
        committed: false,
        backupBranch: 'pars/backup-20260930-100000',
        summary: gitSummaryDto(),
      ),
    );
  }

  @override
  Future<frb.GitCommandResponse> gitPushBranch({
    required frb.GitPushBranchRequest request,
  }) async {
    calledMethods.add('git_push_branch');
    lastPushBranchRequest = request;
    return frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git push ${request.branch}',
        stdout: '',
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.GitLogResponse> gitLog({
    required frb.GitLogRequest request,
  }) async {
    calledMethods.add('git_log');
    return frb.GitLogResponse(
      entries: <frb.GitLogEntryDto>[
        frb.GitLogEntryDto(
          id: 'b3da0f4',
          summary: 'Edit password work/github',
          author: 'Pars Test',
          time: 1790762400,
        ),
      ],
    );
  }

  @override
  Future<frb.GitRemoteBranchesResponse> gitListRemoteBranches({
    required frb.GitRequest request,
  }) async {
    calledMethods.add('git_list_remote_branches');
    return const frb.GitRemoteBranchesResponse(
      remote: 'origin',
      current: 'main',
      branches: <String>['archive', 'main'],
    );
  }

  @override
  Future<frb.GitStatusSummaryResponse> gitSwitchBranch({
    required frb.GitSwitchBranchRequest request,
  }) async {
    calledMethods.add('git_switch_branch');
    return frb.GitStatusSummaryResponse(summary: gitSummary);
  }

  @override
  Future<frb.GitIdentityResponse> gitIdentity({
    required frb.GitIdentityRequest request,
  }) async {
    calledMethods.add('git_identity');
    return frb.GitIdentityResponse(identity: identityDto);
  }

  @override
  Future<frb.UnitResponse> gitSetIdentity({
    required frb.GitSetIdentityRequest request,
  }) async {
    calledMethods.add('git_set_identity');
    lastSetIdentityRequest = request;
    identityDto = frb.GitIdentityDto(
      name: request.name,
      email: request.email,
      local: true,
    );
    return const frb.UnitResponse();
  }

  @override
  Future<frb.GitCommandResponse> runGitArgs({
    required frb.GitArgsRequest request,
  }) async {
    calledMethods.add('run_git_args');
    lastGitArgsRequest = request;
    final args = request.commandLine.trim();
    final stdout =
        args == 'remote -v'
            ? 'origin\tgit@example.com:org/pass.git (fetch)\norigin\tgit@example.com:org/pass.git (push)\n'
            : '';
    return frb.GitCommandResponse(
      output: frb.GitCommandOutputDto(
        command: 'git $args',
        stdout: stdout,
        stderr: '',
        exitCode: 0,
        success: true,
      ),
    );
  }

  @override
  Future<frb.KeyDetectionResponse> detectImportedKey({
    required frb.ImportKeyTextRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<frb.KeyMutationResponse> generatePgpKey({
    required frb.GeneratePgpKeyRequest request,
  }) async {
    calledMethods.add('generate_pgp_key');
    return const frb.KeyMutationResponse(
      key: frb.KeyRecordDto(
        keyType: 'pgp',
        name: 'Alice <alice@example.com>',
        fingerprint: 'GENERATED PGP',
        source: 'Generated key',
        hasPrivateKey: true,
        encrypted: false,
      ),
    );
  }

  @override
  Future<frb.KeyMutationResponse> importSshPrivateKeyFile({
    required frb.ImportKeyFileRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<frb.KeyMutationResponse> importSshPrivateKeyText({
    required frb.ImportKeyTextRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<frb.KeyExportResponse> exportSshPrivateKey({
    required frb.ExportSshKeyRequest request,
  }) {
    throw UnimplementedError();
  }
}

frb.GitStatusSummaryDto gitSummaryDto({
  int ahead = 0,
  int behind = 0,
  int changed = 0,
  int conflicted = 0,
  String? upstream = 'origin/main',
  frb.GitStatusOperationDto operation = frb.GitStatusOperationDto.none,
}) {
  return frb.GitStatusSummaryDto(
    branch: 'main',
    upstream: upstream,
    ahead: ahead,
    behind: behind,
    changed: changed,
    conflicted: conflicted,
    operation: operation,
  );
}

class _MemorySecureStorage implements SecureStorageAdapter {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
