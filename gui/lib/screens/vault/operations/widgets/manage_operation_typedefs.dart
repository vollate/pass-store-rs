part of '../vault_operations.dart';

typedef _GenerateEntrySubmit =
    Future<EntryOperationResult> Function(
      String path,
      bool noSymbols,
      bool overwrite,
    );

typedef _MoveOrRenameEntrySubmit =
    Future<EntryOperationResult> Function(
      PasswordEntry entry,
      String target,
      bool overwrite,
    );

typedef _DeleteEntrySubmit =
    Future<EntryOperationResult> Function(PasswordEntry entry);

typedef _BatchRegenerateSubmit =
    Future<BatchOperationResult> Function(bool noSymbols);
