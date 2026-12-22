import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:noel_data/noel_data.dart';

Future<void> showAccountSettings(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Account settings'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(Supabase.instance.client.auth.currentUser?.email ?? ''),
          const Divider(),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            icon: const Icon(Icons.delete_forever_outlined),
            label: const Text('Delete account'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );
  if (confirmed == true && context.mounted) await showDeleteAccount(context);
}

Future<void> showDeleteAccount(BuildContext context) async {
  final client = Supabase.instance.client;
  final user = client.auth.currentUser;
  if (user == null) return;
  final deleted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => DeleteAccountDialog(
      email: user.email ?? '',
      onDelete: (password) async {
        if (client.auth.currentUser?.id != user.id) {
          throw StateError('Session changed');
        }
        final response = await client.functions
            .invoke(
              'delete-account',
              body: {'password': password, 'confirm': true},
            )
            .timeout(const Duration(seconds: 30));
        if (response.status != 200 || response.data?['deleted'] != true) {
          throw StateError('Deletion not confirmed');
        }
        // Supabase clears the local session before attempting the remote logout.
        if (client.auth.currentUser?.id == user.id) {
          try {
            await client.auth
                .signOut(scope: SignOutScope.local)
                .timeout(const Duration(seconds: 5));
          } catch (_) {
            if (client.auth.currentUser != null) rethrow;
          }
        }
      },
    ),
  );
  if (deleted == true && context.mounted) {
    final messenger = ScaffoldMessenger.of(context);
    context.go('/signin');
    messenger.showSnackBar(
      const SnackBar(content: Text('Your account has been deleted.')),
    );
  }
}

class DeleteAccountDialog extends StatefulWidget {
  const DeleteAccountDialog({
    super.key,
    required this.email,
    required this.onDelete,
  });
  final String email;
  final Future<void> Function(String password) onDelete;

  @override
  State<DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<DeleteAccountDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    if (_busy || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onDelete(_password.text);
      if (mounted) Navigator.pop(context, true);
      return;
    } catch (e) {
      if (!mounted) return;
      final status = e is FunctionException ? e.status : null;
      setState(() {
        _busy = false;
        _password.clear();
        _error = switch (status) {
          401 => 'Please sign in again before deleting your account.',
          403 => 'Check your current password and try again.',
          409 =>
            'Assign another active administrator before deleting the last administrator account.',
          429 => 'Too many attempts. Please wait before trying again.',
          _ =>
            'We could not confirm deletion. Check your connection and sign in again to check your account.',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: const Text('Delete account?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.email, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            const Text(
              'This permanently removes your sign-in and personal profile. You cannot undo this.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Your organization keeps its work records, including reports, job photos and payroll history.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Current password'),
              onChanged: (_) => setState(() => _error = null),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: colors.error)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: _busy || _password.text.isEmpty ? null : _delete,
            child: Text(_busy ? 'Deleting…' : 'Delete permanently'),
          ),
        ],
      ),
    );
  }
}
