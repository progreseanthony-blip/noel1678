import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noel_data/noel_data.dart';

enum _Step { email, reset }

class PasswordRecoveryDialog extends StatefulWidget {
  const PasswordRecoveryDialog({
    super.key,
    required this.initialEmail,
    required this.recovery,
  });

  final String initialEmail;
  final PasswordRecoveryService recovery;

  @override
  State<PasswordRecoveryDialog> createState() => _PasswordRecoveryDialogState();
}

class _PasswordRecoveryDialogState extends State<PasswordRecoveryDialog> {
  late final _email = TextEditingController(text: widget.initialEmail);
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  _Step _step = _Step.email;
  bool _verified = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    unawaited(widget.recovery.close());
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  String? _validate() {
    final email = _email.text.trim();
    switch (_step) {
      case _Step.email:
        if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
          return 'Enter a valid email address.';
        }
      case _Step.reset:
        if (!_verified &&
            _code.text.length != PasswordRecoveryService.codeLength) {
          return 'Enter the 6-digit code from your email.';
        }
        if (_password.text.length < 6) return 'Use at least 6 characters.';
        if (_password.text != _confirmation.text) {
          return 'Passwords do not match.';
        }
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final error = _validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      switch (_step) {
        case _Step.email:
          await widget.recovery.sendCode(_email.text.trim());
          if (mounted) setState(() => _step = _Step.reset);
        case _Step.reset:
          // A rejected password can be corrected without spending the OTP twice.
          if (!_verified) {
            await widget.recovery.verifyCode(_code.text);
            if (!mounted) return;
            _code.clear();
            setState(() => _verified = true);
          }
          await widget.recovery.updatePassword(_password.text);
          if (mounted) Navigator.of(context).pop(_email.text.trim());
      }
    } on RecoveryError catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error) {
          RecoveryError.invalidCode =>
            'Invalid or expired code. Try the latest code or request another.',
          RecoveryError.expiredSession =>
            'This reset expired. Cancel and start again.',
          RecoveryError.samePassword =>
            'Choose a password you haven’t used before.',
          RecoveryError.weakPassword =>
            'Choose a stronger password with more characters and a mix of letters, numbers and symbols.',
          RecoveryError.rateLimited =>
            'Too many attempts. Wait a few minutes and try again.',
          RecoveryError.unavailable =>
            'Could not complete this step. Check your connection and try again.',
        };
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _passwordField(
    TextEditingController controller,
    String label, {
    bool last = false,
  }) => TextField(
    controller: controller,
    enabled: !_busy,
    decoration: InputDecoration(labelText: label),
    autofillHints: const [AutofillHints.newPassword],
    obscureText: true,
    enableSuggestions: false,
    autocorrect: false,
    textInputAction: last ? TextInputAction.done : TextInputAction.next,
    onSubmitted: last ? (_) => _submit() : null,
  );

  void _changeEmail() {
    _code.clear();
    _password.clear();
    _confirmation.clear();
    setState(() {
      _error = null;
      _step = _Step.email;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final emailStep = _step == _Step.email;
    return PopScope(
      canPop: !_busy,
      child: Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            title: const Text('Reset password'),
            actions: [
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: theme.appBarTheme.foregroundColor,
                ),
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
          body: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 32,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        emailStep
                            ? 'Find your account'
                            : 'Choose a new password',
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        emailStep
                            ? 'Enter your work email to receive a one-time code.'
                            : 'If an account exists for ${_email.text.trim()}, you’ll receive a 6-digit code. Use at least 6 characters for your new password.',
                      ),
                      const SizedBox(height: 24),
                      if (emailStep)
                        TextField(
                          key: const ValueKey('recovery-email'),
                          controller: _email,
                          enabled: !_busy,
                          decoration: const InputDecoration(
                            labelText: 'Email address',
                          ),
                          keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.email],
                          autocorrect: false,
                          onSubmitted: (_) => _submit(),
                        )
                      else ...[
                        if (_verified)
                          const Text('Code verified')
                        else
                          TextField(
                            key: const ValueKey('recovery-code'),
                            controller: _code,
                            enabled: !_busy,
                            decoration: const InputDecoration(
                              labelText: 'Recovery code',
                            ),
                            keyboardType: TextInputType.number,
                            autofillHints: const [AutofillHints.oneTimeCode],
                            textInputAction: TextInputAction.next,
                            maxLength: PasswordRecoveryService.codeLength,
                            // Never silently truncate a longer pasted token.
                            maxLengthEnforcement: MaxLengthEnforcement.none,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                          ),
                        const SizedBox(height: 16),
                        _passwordField(_password, 'New password'),
                        const SizedBox(height: 16),
                        _passwordField(
                          _confirmation,
                          'Confirm password',
                          last: true,
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _error!,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          backgroundColor: theme.colorScheme.secondary,
                          foregroundColor: theme.colorScheme.onSecondary,
                        ),
                        onPressed: _busy ? null : _submit,
                        child: Text(
                          emailStep ? 'Send code' : 'Update password',
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                      if (!emailStep && !_verified)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.secondary,
                          ),
                          onPressed: _busy ? null : _changeEmail,
                          child: const Text(
                            'Change email or request another code',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
