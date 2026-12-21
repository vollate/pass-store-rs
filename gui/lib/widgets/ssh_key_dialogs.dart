import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/pars_design_tokens.dart';
import '../app/pars_theme.dart';
import '../l10n/l10n.dart';
import '../models/git_sync.dart';
import '../services/sensitive_clipboard_service.dart';
import 'app_notification.dart';
import 'pars_dialog.dart';

final Uri githubSshKeysUri = Uri.parse('https://github.com/settings/keys');

Future<void> showSshPublicKeyDialog(
  BuildContext context, {
  required String keyName,
  required String publicKey,
}) {
  return showDialog<void>(
    context: context,
    builder:
        (dialogContext) =>
            _SshPublicKeyDialog(keyName: keyName, publicKey: publicKey.trim()),
  );
}

Future<bool> confirmDeleteSshKey(BuildContext context, String keyName) async {
  final approved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final localizations = dialogContext.l10n;
      return ParsDialog(
        title: localizations.deleteKeyTitle(localizations.sshStep),
        content: Text(localizations.deleteSshKeyQuestion(keyName)),
        destructive: true,
        secondary: ParsDialogAction(
          label: localizations.cancel,
          onPressed: () => Navigator.of(dialogContext).pop(false),
        ),
        primary: ParsDialogAction(
          label: localizations.delete,
          onPressed: () => Navigator.of(dialogContext).pop(true),
        ),
      );
    },
  );
  return approved ?? false;
}

final _githubFingerprintsUri = Uri.parse(
  'https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints',
);

Future<void> showSshHostKeyRejection(
  BuildContext context,
  GitSshHostKeyRejectedException error,
) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final l10n = dialogContext.l10n;
      final details = error.details;
      final github = details?.isGithub ?? false;
      final mono = ParsTheme.mono(
        Theme.of(dialogContext).textTheme.bodyMedium ?? const TextStyle(),
      );
      return ParsDialog(
        title: l10n.gitSshBlocked,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(l10n.gitHostKeyUnverified),
            const SizedBox(height: ParsSpacing.md),
            if (details != null) ...<Widget>[
              Text(
                l10n.gitSshEndpoint(details.host, details.port),
                style: mono,
              ),
              Text(details.algorithm, style: mono),
              const SizedBox(height: ParsSpacing.sm),
            ],
            if (details == null || details.fingerprint.isEmpty)
              Text(l10n.gitFingerprintUnavailable)
            else
              SelectableText(details.fingerprint, style: mono),
            if (details != null) ...<Widget>[
              const SizedBox(height: ParsSpacing.md),
              Text(github ? l10n.gitVerifyGithubKey : l10n.gitVerifyServerKey),
            ],
          ],
        ),
        secondary:
            github
                ? ParsDialogAction(
                  label: l10n.gitGithubDocs,
                  icon: Icons.open_in_new,
                  onPressed:
                      () =>
                          _openGithubUrl(dialogContext, _githubFingerprintsUri),
                )
                : null,
        primary: ParsDialogAction(
          label: l10n.close,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      );
    },
  );
}

Future<void> openGithubSshSettings(BuildContext context) =>
    _openGithubUrl(context, githubSshKeysUri);

Future<void> _openGithubUrl(BuildContext context, Uri uri) async {
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    opened = false;
  }
  if (!opened && context.mounted) {
    AppNotification.show(
      context,
      uri.toString(),
      severity: AppNotificationSeverity.warning,
    );
  }
}

class _SshPublicKeyDialog extends StatelessWidget {
  const _SshPublicKeyDialog({required this.keyName, required this.publicKey});

  final String keyName;
  final String publicKey;

  @override
  Widget build(BuildContext context) {
    final localizations = context.l10n;
    return ParsDialog(
      title: keyName,
      showClose: true,
      content: SelectableText(
        publicKey,
        key: const Key('ssh-public-key-text'),
        style: ParsTheme.mono(
          Theme.of(context).textTheme.bodyMedium ?? const TextStyle(),
        ),
      ),
      secondary: ParsDialogAction(
        label: localizations.githubSettings,
        icon: Icons.open_in_new,
        onPressed: () => openGithubSshSettings(context),
      ),
      primary: ParsDialogAction(
        label: localizations.copy,
        icon: Icons.copy,
        onPressed: () => _copy(context),
      ),
    );
  }

  Future<void> _copy(BuildContext context) async {
    final clipboard = SensitiveClipboardService();
    try {
      await clipboard.copyPublic(publicKey);
    } finally {
      clipboard.dispose();
    }
    if (!context.mounted) return;
    AppNotification.show(
      context,
      context.l10n.copiedField(context.l10n.publicKeyMaterial),
      severity: AppNotificationSeverity.success,
    );
  }
}

// Text or file source choice shared by the onboarding and Settings SSH import.
Future<String?> chooseSshImportSource(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) {
      final localizations = dialogContext.l10n;
      return ParsDialog(
        title: localizations.importSshKey,
        showClose: true,
        secondary: ParsDialogAction(
          label: localizations.textSource,
          icon: Icons.notes_outlined,
          onPressed: () => Navigator.of(dialogContext).pop('text'),
        ),
        primary: ParsDialogAction(
          label: localizations.fileSource,
          icon: Icons.insert_drive_file_outlined,
          onPressed: () => Navigator.of(dialogContext).pop('file'),
        ),
      );
    },
  );
}
