part of '../vault_operations.dart';

class _SubmitButton extends StatelessWidget {
  const _SubmitButton({
    required this.saving,
    required this.label,
    required this.onPressed,
    this.danger = false,
  });

  final bool saving;
  final String label;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final child = SizedBox(
      width: double.infinity,
      child: Center(
        child:
            saving
                ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
                : Text(label),
      ),
    );
    if (danger) {
      return FilledButton.tonal(
        onPressed: saving ? null : onPressed,
        style: FilledButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
          backgroundColor: Theme.of(context).colorScheme.errorContainer,
        ),
        child: child,
      );
    }
    return FilledButton(onPressed: saving ? null : onPressed, child: child);
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.message);

  final String? message;

  @override
  Widget build(BuildContext context) {
    final message = this.message;
    if (message == null) {
      return const SizedBox(height: ParsSpacing.sm);
    }
    return Padding(
      padding: const EdgeInsets.only(
        top: ParsSpacing.xs,
        bottom: ParsSpacing.sm,
      ),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

Widget _operationSheet({required List<Widget> children}) {
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: children,
  );
}

String _basename(String path) {
  final index = path.lastIndexOf('/');
  return index == -1 ? path : path.substring(index + 1);
}

String _joinEntryPath(String parent, String child) {
  final trimmedParent = parent.trim();
  final trimmedChild = child.trim();
  if (trimmedParent.isEmpty) {
    return trimmedChild;
  }
  return '$trimmedParent/$trimmedChild';
}
