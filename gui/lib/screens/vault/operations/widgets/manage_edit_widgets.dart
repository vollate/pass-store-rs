part of '../vault_operations.dart';

class _EntryForm extends StatefulWidget {
  const _EntryForm({required this.repository, this.entry});

  final ManageRepository repository;
  final PasswordEntry? entry;

  @override
  State<_EntryForm> createState() => _EntryFormState();
}

// Each row has its own identity: an entry can contain several URLs, for example.
class _EditableField {
  _EditableField(this.key, [this.value = '']);

  final String key;
  String value;
}

class _EntryFormState extends State<_EntryForm> {
  final _fields = <_EditableField>[];
  var _path = '';
  var _password = '';
  var _notes = '';
  var _overwrite = false;
  var _loaded = false;
  var _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    if (entry == null) {
      _fields.addAll([_EditableField('login'), _EditableField('url')]);
      _loaded = true;
    } else {
      _loadEntry(entry);
    }
  }

  Future<void> _loadEntry(PasswordEntry entry) async {
    try {
      final secret = await widget.repository.readEntry(entry);
      if (!mounted) return;
      setState(() {
        _password = secret.password;
        for (final field in secret.fields) {
          _fields.add(_EditableField(field.key, field.value));
        }
        _notes = secret.rawNotes;
        _loaded = true;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final editing = widget.entry != null;
    final path = widget.entry?.path ?? _path.trim();
    final content = [
      _password,
      for (final field in _fields)
        if (field.value.trim().isNotEmpty)
          '${field.key}: ${field.value.trim()}',
      if (_notes.isNotEmpty) _notes,
    ].join('\n');
    try {
      final repository = widget.repository;
      final result =
          editing
              ? await repository.editEntry(path: path, content: content)
              : await repository.saveEntry(
                path: path,
                content: content,
                overwrite: _overwrite,
              );
      if (!mounted) return;
      final localizations = context.l10n;
      final committed = await _commitEntryOperation(
        context: context,
        failureMessage: localizations.postMutationCommitFailed(
          localizedEntryOperationSummary(localizations, result),
        ),
        repository: repository,
        result: result,
        message: editing ? 'Edit password $path' : 'Save password $path',
      );
      if (mounted) Navigator.of(context).pop(committed);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final l10n = context.l10n;
    final error = _error;
    final errorMessage =
        error == null ? null : _manageErrorMessage(context, error);
    // Never turn a failed decryption into an empty, writable form.
    if (!_loaded && entry != null) {
      return _operationSheet(
        children: [
          Text(l10n.pathValue(entry.path)),
          _ErrorText(errorMessage),
          if (error == null)
            const LinearProgressIndicator()
          else
            OutlinedButton(
              onPressed: () {
                setState(() => _error = null);
                _loadEntry(entry);
              },
              child: Text(l10n.retry),
            ),
        ],
      );
    }
    return _operationSheet(
      children: [
        if (entry == null)
          TextFormField(
            enabled: !_saving,
            decoration: InputDecoration(
              labelText: l10n.entryPath,
              hintText: l10n.entryPathExample,
            ),
            onChanged: (value) => _path = value,
          )
        else
          Text(l10n.pathValue(entry.path)),
        const SizedBox(height: ParsSpacing.sm),
        TextFormField(
          enabled: !_saving,
          initialValue: _password,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: l10n.password),
          onChanged: (value) => _password = value,
        ),
        for (final field in _fields)
          Padding(
            key: ObjectKey(field),
            padding: const EdgeInsets.only(top: ParsSpacing.sm),
            child: TextFormField(
              enabled: !_saving,
              initialValue: field.value,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l10n.entryFieldLabel(field.key),
                suffixIcon: IconButton(
                  tooltip: l10n.removeEntryField(
                    l10n.entryFieldLabel(field.key),
                  ),
                  onPressed:
                      _saving
                          ? null
                          : () => setState(() => _fields.remove(field)),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ),
              onChanged: (value) => field.value = value,
            ),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: MenuAnchor(
            menuChildren: [
              for (final key in PassEntryParser.fieldKeys)
                MenuItemButton(
                  onPressed:
                      () => setState(() => _fields.add(_EditableField(key))),
                  child: Text(l10n.entryFieldLabel(key)),
                ),
            ],
            builder:
                (context, controller, _) => TextButton.icon(
                  onPressed:
                      _saving
                          ? null
                          : controller.isOpen
                          ? controller.close
                          : controller.open,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.addEntryField),
                ),
          ),
        ),
        TextFormField(
          enabled: !_saving,
          initialValue: _notes,
          autocorrect: false,
          enableSuggestions: false,
          minLines: 2,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: l10n.entryNotes,
            helperText: l10n.entryNotesHelp,
            helperMaxLines: 6,
          ),
          onChanged: (value) => _notes = value,
        ),
        if (entry == null)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _overwrite,
            onChanged:
                _saving
                    ? null
                    : (value) => setState(() => _overwrite = value ?? false),
            title: Text(l10n.overwriteEntry),
          ),
        _ErrorText(errorMessage),
        _SubmitButton(
          saving: _saving,
          label: entry == null ? l10n.savePassword : l10n.save,
          onPressed: _submit,
        ),
      ],
    );
  }
}
