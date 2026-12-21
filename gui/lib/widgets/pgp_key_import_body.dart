import 'package:material_ui/material_ui.dart';

import '../app/pars_design_tokens.dart';
import '../app/pars_theme.dart';
import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../models/pgp_key_import.dart';
import '../services/key_repository.dart';
import '../services/path_picker_service.dart';
import '../services/pgp_import_service.dart';
import '../services/security_repository.dart';
import '../services/ui_problem.dart';
import 'app_section.dart';
import 'pars_action_group.dart';
import 'path_picker_row.dart';

/// Reusable PGP import body shared by Settings and Onboarding.
///
/// Owns the whole flow: source choice, inspection, the native file picker, the passphrase step for
/// protected private keys, the opt-in Keychain/KMS control, submission, and inline errors. Hosts
/// supply only [onCompleted], so Settings navigation stays out of Onboarding's step history.
///
/// Source (Text or File) is independent of key kind: inspection decides whether the material is
/// public or private, so a public key imports fine from a file.
class PgpKeyImportBody extends StatefulWidget {
  const PgpKeyImportBody({
    super.key,
    required this.keyRepository,
    required this.securityRepository,
    required this.pathPickerService,
    required this.onCompleted,
    this.validateInspection,
    this.initialDirectory,
    this.onCancel,
  });

  final KeyRepository keyRepository;
  final SecurityRepository securityRepository;
  final PathPickerService pathPickerService;

  /// Called after the key is imported and passphrase policy has been applied.
  final Future<void> Function(PgpImportCompletion completion) onCompleted;

  /// Returns a localized error before import is allowed to mutate key or session state.
  final String? Function(PgpKeyInspection inspection)? validateInspection;

  final String? initialDirectory;
  final VoidCallback? onCancel;

  @override
  State<PgpKeyImportBody> createState() => _PgpKeyImportBodyState();
}

class _PgpKeyImportBodyState extends State<PgpKeyImportBody> {
  final TextEditingController _keyText = TextEditingController();
  final TextEditingController _passphrase = TextEditingController();

  PgpImportSource _source = PgpImportSource.text;
  String? _selectedPath;
  PgpKeyInspection? _inspection;
  bool _isInspecting = false;
  bool _isSubmitting = false;
  bool _remember = false;
  String? _error;

  @override
  void dispose() {
    // Secrets must not outlive the form.
    _keyText.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  /// True once the protected-private passphrase step is showing.
  bool get _needsPassphrase => _inspection?.requiresPassphrase ?? false;

  bool get _hasMaterial => switch (_source) {
    PgpImportSource.text => _keyText.text.trim().isNotEmpty,
    PgpImportSource.file => _selectedPath != null,
  };

  bool get _canSubmit {
    if (_isSubmitting || _isInspecting || !_hasMaterial) {
      return false;
    }
    if (_needsPassphrase) {
      return _passphrase.text.isNotEmpty;
    }
    return true;
  }

  String get _initialDirectory =>
      widget.initialDirectory ?? defaultUserDirectory();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SegmentedButton<PgpImportSource>(
          segments: <ButtonSegment<PgpImportSource>>[
            for (final source in PgpImportSource.values)
              ButtonSegment<PgpImportSource>(
                value: source,
                label: Text(_sourceLabel(localizations, source)),
              ),
          ],
          selected: <PgpImportSource>{_source},
          onSelectionChanged: _isSubmitting ? null : _changeSource,
        ),
        const SizedBox(height: ParsSpacing.sm),
        if (_source == PgpImportSource.text)
          TextField(
            controller: _keyText,
            minLines: 4,
            maxLines: 8,
            enabled: !_isSubmitting,
            decoration: InputDecoration(
              labelText: localizations.keyTextField,
              helperText: localizations.pastePgpKeyHelp,
            ),
            onChanged: (_) => _resetInspection(),
          )
        else
          PathPickerRow(
            title: localizations.keyFileField,
            path: _selectedPath ?? _initialDirectory,
            isSelected: _selectedPath != null,
            onPressed: _isSubmitting ? null : _chooseFile,
          ),
        if (_inspection != null) ...<Widget>[
          const SizedBox(height: ParsSpacing.sm),
          _InspectionSummary(inspection: _inspection!),
        ],
        if (_needsPassphrase) ...<Widget>[
          const SizedBox(height: ParsSpacing.sm),
          TextField(
            controller: _passphrase,
            obscureText: true,
            enabled: !_isSubmitting,
            decoration: InputDecoration(
              labelText: localizations.pgpPassphraseLabel,
              helperText: localizations.pgpPassphraseUnlockHelp,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: ParsSpacing.sm),
          AppSectionBox(
            padding: EdgeInsets.zero,
            children: <Widget>[
              ParsSectionRow(
                leading: const ParsSectionRowIcon(icon: Icons.key_outlined),
                title: localizations.rememberInKeychain,
                subtitle: localizations.rememberPassphraseDescription,
                onTap:
                    _isSubmitting
                        ? null
                        : () => setState(() => _remember = !_remember),
                trailing: Switch(
                  value: _remember,
                  onChanged:
                      _isSubmitting
                          ? null
                          : (value) => setState(() => _remember = value),
                ),
              ),
            ],
          ),
        ],
        if (_isInspecting) ...<Widget>[
          const SizedBox(height: ParsSpacing.sm),
          Row(
            children: <Widget>[
              const SizedBox(
                width: ParsSizes.iconTiny,
                height: ParsSizes.iconTiny,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: ParsSpacing.sm),
              Text(localizations.inspectingKeyMaterial),
            ],
          ),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: ParsSpacing.sm),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: ParsSpacing.md),
        ParsButtonGrid(
          children: <Widget>[
            if (widget.onCancel != null)
              OutlinedButton(
                onPressed: _isSubmitting ? null : _cancel,
                child: Text(localizations.cancel),
              ),
            FilledButton(
              onPressed: _canSubmit ? _submit : null,
              child: Text(
                _isSubmitting && _needsPassphrase
                    ? localizations.pgpPreparationInProgress
                    : _needsPassphrase
                    ? localizations.unlockAndImport
                    : localizations.importAction,
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _sourceLabel(AppLocalizations localizations, PgpImportSource source) {
    return switch (source) {
      PgpImportSource.text => localizations.textSource,
      PgpImportSource.file => localizations.fileSource,
    };
  }

  void _changeSource(Set<PgpImportSource> selection) {
    final source = selection.first;
    if (source == _source) {
      return;
    }
    setState(() {
      _source = source;
      // Material from the previous source no longer applies.
      _keyText.clear();
      _selectedPath = null;
      _clearTransientState();
    });
  }

  /// Drops inspection state whenever the material changes, so a stale
  /// "protected" verdict cannot be applied to different bytes.
  void _resetInspection() {
    if (_inspection == null && _error == null && _passphrase.text.isEmpty) {
      setState(() {});
      return;
    }
    setState(_clearTransientState);
  }

  void _clearTransientState() {
    _inspection = null;
    _error = null;
    _remember = false;
    _passphrase.clear();
  }

  Future<void> _chooseFile() async {
    try {
      final path = await widget.pathPickerService.pickFile(
        initialDirectory: _initialDirectory,
      );
      if (path == null) {
        // Cancelling the picker leaves any earlier selection untouched.
        return;
      }
      if (!mounted) return;
      setState(() {
        _selectedPath = path;
        _clearTransientState();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = UiProblem.fromError(context.l10n, error).summary);
    }
  }

  Future<void> _submit() async {
    // Inspect first so a protected key gets its passphrase step instead of a failed import.
    if (_inspection == null) {
      final inspection = await _inspect();
      if (inspection == null || !mounted) {
        return;
      }
      if (inspection.requiresPassphrase) {
        // Wait for the passphrase before importing.
        return;
      }
    }
    await _import();
  }

  Future<PgpKeyInspection?> _inspect() async {
    setState(() {
      _isInspecting = true;
      _error = null;
    });
    try {
      final inspection = switch (_source) {
        PgpImportSource.text => await widget.keyRepository.inspectPgpKeyText(
          _keyText.text,
        ),
        PgpImportSource.file => await widget.keyRepository.inspectPgpKeyFile(
          _selectedPath!,
        ),
      };
      if (!mounted) return null;
      final validationError = widget.validateInspection?.call(inspection);
      if (validationError != null) {
        setState(() {
          _inspection = null;
          _isInspecting = false;
          _error = validationError;
          _remember = false;
          _passphrase.clear();
        });
        return null;
      }
      setState(() {
        _inspection = inspection;
        _isInspecting = false;
      });
      return inspection;
    } catch (error) {
      if (!mounted) return null;
      setState(() {
        _isInspecting = false;
        _error = _messageFor(error);
      });
      return null;
    }
  }

  Future<void> _import() async {
    setState(() {
      _isSubmitting = true;
      _error = null;
    });
    try {
      final completion = await importPgpKeyWithSecurity(
        keyRepository: widget.keyRepository,
        securityRepository: widget.securityRepository,
        source: _source,
        value: _source == PgpImportSource.text ? _keyText.text : _selectedPath!,
        passphrase: _needsPassphrase ? _passphrase.text : null,
        remember: _remember,
      );
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        // Clear every secret before handing control back to the host.
        _keyText.clear();
        _passphrase.clear();
        _selectedPath = null;
        _inspection = null;
        _remember = false;
      });
      await widget.onCompleted(completion);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _error = _messageFor(error);
        // Keep the passphrase step visible so the user can retry, but never keep the value.
        _passphrase.clear();
      });
    }
  }

  void _cancel() {
    setState(() {
      _keyText.clear();
      _selectedPath = null;
      _clearTransientState();
    });
    widget.onCancel?.call();
  }

  /// Import errors are already sanitized in Rust; this only reshapes the wording.
  String _messageFor(Object error) {
    if (error is PgpImportException) {
      final localizations = context.l10n;
      switch (error.kind) {
        case PgpImportFailureKind.passphraseRequired:
          return localizations.pgpPassphraseRequired;
        case PgpImportFailureKind.incorrectPassphrase:
          return localizations.pgpPassphraseIncorrect;
        case PgpImportFailureKind.unsupportedProtection:
          return localizations.pgpUnsupportedProtection;
        case PgpImportFailureKind.reprotectionFailed:
          return localizations.pgpReprotectionFailed;
        case PgpImportFailureKind.unsupportedMaterial:
        case PgpImportFailureKind.kindMismatch:
        case PgpImportFailureKind.backendError:
        case PgpImportFailureKind.unknown:
          return error.message;
      }
    }
    return UiProblem.fromError(context.l10n, error).summary;
  }
}

class _InspectionSummary extends StatelessWidget {
  const _InspectionSummary({required this.inspection});

  final PgpKeyInspection inspection;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AppSectionBox(
      padding: EdgeInsets.zero,
      children: <Widget>[
        ParsSectionRow(
          leading: ParsSectionRowIcon(
            icon: inspection.isPrivate ? Icons.key : Icons.vpn_key_outlined,
          ),
          title: inspection.identity,
          subtitle:
              '${_kindLabel(context.l10n, inspection.kind)} · '
              '${inspection.fingerprint}',
          subtitleStyle: ParsTheme.mono(
            Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ) ??
                const TextStyle(),
          ),
        ),
      ],
    );
  }

  String _kindLabel(AppLocalizations localizations, PgpKeyKind kind) {
    return switch (kind) {
      PgpKeyKind.public => localizations.publicKeyMaterial,
      PgpKeyKind.private => localizations.privateKeyMaterial,
    };
  }
}
