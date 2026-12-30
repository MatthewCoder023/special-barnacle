import 'package:flutter/services.dart' show TextInput;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

/// Sign-in and registration, used when the app runs with a backend.
///
/// Registration asks for three things only: email, password and a name.
/// City, vehicle and ownership verification stay optional in the guide
/// and Profile. Google and Apple appear when enabled in Supabase.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.startWithSignIn = false});

  final bool startWithSignIn;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _nameFocus = FocusNode();
  final _feedback = GlobalKey();
  bool _showPassword = false;
  late int _mode = widget.startWithSignIn ? 0 : 1; // 0 sign in, 1 register
  PlatformRole _role = PlatformRole.member;
  bool _chooseRole = false;
  bool _busy = false;
  String? _error;
  String? _notice;
  late final Future<Set<String>> _providers = context
      .read<AppState>()
      .oauthProviders();

  static const _roles = [
    (PlatformRole.member, 'EV owner', 'Join communities, post, vote and RSVP'),
    (
      PlatformRole.guest,
      'Prospective owner',
      'Read discussions and join open groups',
    ),
    (
      PlatformRole.provider,
      'Service provider',
      'List your shop and read feedback',
    ),
  ];

  @override
  void dispose() {
    for (final c in [_email, _password, _name]) {
      c.dispose();
    }
    _nameFocus.dispose();
    super.dispose();
  }

  bool get _registering => _mode == 1;

  /// What the form still needs before it can be submitted, or null.
  String? get _missing {
    if (_busy) return null;
    final email = _email.text.trim();
    if (!email.contains('@') ||
        (_registering && !RegExp(r'^[^\s@]+@[^\s@]+$').hasMatch(email))) {
      return 'Enter your email address.';
    }
    if (_password.text.length < 8) {
      return 'Enter a password of at least 8 characters.';
    }
    if (_registering && !isStrongPassword(_password.text)) {
      return 'Use both letters and numbers in your password.';
    }
    if (_registering && _name.text.trim().length < 2) {
      return 'Enter at least 2 characters for your name.';
    }
    return null;
  }

  bool get _ready => !_busy && _missing == null;

  void _changed(String _) => setState(() => _error = null);

  void _showFeedback() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _feedback.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(
          target,
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.move,
        );
      }
    });
  }

  Future<void> _submit() async {
    if (!_ready) return;
    final state = context.read<AppState>();
    final navigator = Navigator.of(context);
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      var signedIn = true;
      if (_registering) {
        signedIn = await state.register(
          email: _email.text.trim(),
          password: _password.text,
          name: _name.text.trim(),
          region: '',
          role: _role,
        );
      } else {
        await state.signInWithPassword(_email.text.trim(), _password.text);
      }
      if (!mounted) return;
      if (signedIn) {
        TextInput.finishAutofillContext();
        // The root swaps to the app once a user is set.
        navigator.popUntil((r) => r.isFirst);
      } else {
        setState(() {
          _mode = 0;
          _showPassword = false;
          _chooseRole = false;
          if (state.remote?.userId != null) {
            _error =
                state.syncError ??
                'Could not load your profile. Please sign in again.';
          } else {
            _notice =
                'Check ${_email.text.trim()} for a confirmation link. Open it, then sign in here.';
          }
        });
        _showFeedback();
      }
    } on RemoteException catch (e) {
      if (mounted) {
        setState(() => _error = e.message);
        _showFeedback();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _oauth(String provider) async {
    if (_busy) return;
    final state = context.read<AppState>();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      // Opens the browser. When it returns, the session arrives and the
      // root swaps to the app.
      await state.signInWithOAuth(provider);
    } on RemoteException catch (e) {
      if (mounted) {
        setState(() => _error = e.message);
        _showFeedback();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final signedIn = context.select<AppState, bool>(
      (s) => s.currentUser != null,
    );
    // A Google or Apple sign-in finished while this screen was open.
    if (signedIn) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
      });
    }

    final media = MediaQuery.of(context);
    final inline =
        media.size.height - media.viewInsets.bottom < 520 ||
        media.textScaler.scale(14) > 21;
    final submit = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Says why the button is not active yet, so it never fails silently.
        AppAnimatedSize(
          child: _missing == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    _missing!,
                    textAlign: TextAlign.center,
                    style: text.bodySmall,
                  ),
                ),
        ),
        AppButton(
          label: _registering ? 'Create account' : 'Sign in',
          busy: _busy,
          fitLabel: true,
          expand: true,
          onTap: _ready ? _submit : null,
        ),
      ],
    );
    return AutofillGroup(
      onDisposeAction: AutofillContextAction.cancel,
      child: DetailScaffold(
        title: _registering ? 'Create account' : 'Sign in',
        bottom: inline
            ? null
            : Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: submit,
                ),
              ),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedTabs(
                    labels: const ['Sign in', 'Create account'],
                    index: _mode,
                    onChanged: _busy
                        ? (_) {}
                        : (i) => setState(() {
                            FocusScope.of(context).unfocus();
                            _mode = i;
                            _error = null;
                            _notice = null;
                            _showPassword = false;
                          }),
                  ),
                  const SizedBox(height: 18),
                  _providerOptions(),
                  if (_error != null || _notice != null)
                    Semantics(
                      key: _feedback,
                      liveRegion: true,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _error != null
                            ? NoticeBox(
                                _error!,
                                tone: Tone.danger,
                                icon: 'alert',
                              )
                            : NoticeBox(
                                _notice!,
                                tone: Tone.success,
                                icon: 'check',
                              ),
                      ),
                    ),
                  _credentials(text),
                  _registrationFields(text),
                  if (inline) ...[const SizedBox(height: 20), submit],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _providerOptions() => FutureBuilder<Set<String>>(
    future: _providers,
    builder: (context, snapshot) {
      final providers = snapshot.data ?? const <String>{};
      return AppAnimatedSize(
        child: providers.isEmpty
            ? const SizedBox(width: double.infinity)
            : Column(
                children: [
                  if (providers.contains('google'))
                    _ProviderButton(
                      label: 'Continue with Google',
                      mark: 'G',
                      onTap: () => _oauth('google'),
                    ),
                  if (providers.contains('apple'))
                    _ProviderButton(
                      label: 'Continue with Apple',
                      mark: '',
                      onTap: () => _oauth('apple'),
                    ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Expanded(child: Divider()),
                        Expanded(
                          flex: 3,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 12),
                            child: Text(
                              'or with email',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.inkSoft,
                              ),
                            ),
                          ),
                        ),
                        Expanded(child: Divider()),
                      ],
                    ),
                  ),
                ],
              ),
      );
    },
  );

  Widget _credentials(TextTheme text) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const FieldLabel('Email'),
      TextField(
        controller: _email,
        readOnly: _busy,
        autofillHints: const [AutofillHints.email],
        keyboardType: TextInputType.emailAddress,
        textInputAction: TextInputAction.next,
        autocorrect: false,
        onChanged: (_) => setState(() {
          _error = null;
          _notice = null;
        }),
        decoration: const InputDecoration(hintText: 'you@example.com'),
      ),
      const SizedBox(height: 14),
      const FieldLabel('Password'),
      TextField(
        controller: _password,
        readOnly: _busy,
        obscureText: !_showPassword,
        autofillHints: [
          _registering ? AutofillHints.newPassword : AutofillHints.password,
        ],
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: _registering
            ? TextInputAction.next
            : TextInputAction.done,
        onChanged: _changed,
        onEditingComplete: () {
          if (_registering) {
            _nameFocus.requestFocus();
          } else {
            _submit();
          }
        },
        decoration: InputDecoration(
          hintText: 'Password',
          suffixIcon: IconButton(
            tooltip: _showPassword ? 'Hide password' : 'Show password',
            onPressed: _busy
                ? null
                : () => setState(() => _showPassword = !_showPassword),
            icon: Text(
              _showPassword ? 'Hide' : 'Show',
              style: text.labelMedium?.copyWith(color: AppColors.tealDeep),
            ),
          ),
        ),
      ),
      const SizedBox(height: 8),
    ],
  );

  Widget _registrationFields(TextTheme text) {
    final roleLabel = _roles.firstWhere((r) => r.$1 == _role).$2;
    final strong = isStrongPassword(_password.text);
    return AppReveal(
      expanded: _registering,
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppValueTransition(
                value: strong,
                duration: AppMotion.fast,
                child: AppIcon(
                  strong ? 'check' : 'lock',
                  size: 16,
                  color: strong ? AppColors.tealDeep : AppColors.inkSoft,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '8+ characters with letters and numbers',
                  style: text.bodySmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const FieldLabel('Name'),
          TextField(
            controller: _name,
            focusNode: _nameFocus,
            readOnly: _busy,
            autofillHints: const [AutofillHints.name],
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.words,
            onChanged: _changed,
            decoration: const InputDecoration(hintText: 'Shown on your posts'),
          ),
          const SizedBox(height: 8),
          // Most people are owners, so the choice stays folded
          // away until someone needs it.
          Pressable(
            onTap: _busy
                ? null
                : () {
                    FocusScope.of(context).unfocus();
                    setState(() => _chooseRole = !_chooseRole);
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 4,
                      children: [
                        Text('Joining as', style: text.bodyMedium),
                        Text(
                          roleLabel,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Semantics(
                    expanded: _chooseRole,
                    child: Text(
                      _chooseRole ? 'Done' : 'Change',
                      style: const TextStyle(
                        color: AppColors.tealDeep,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _roleChoices(text),
          const SizedBox(height: 6),
          Text(
            _role == PlatformRole.provider
                ? 'Add your shop details later in Listings.'
                : 'You can add a city and vehicle after signing up.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _roleChoices(TextTheme text) => AppReveal(
    expanded: _chooseRole,
    builder: (context) => Column(
      children: [
        const SizedBox(height: 6),
        for (final (role, title, detail) in _roles)
          Pressable(
            onTap: _busy ? null : () => setState(() => _role = role),
            child: Semantics(
              selected: role == _role,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.fast),
                curve: AppMotion.move,
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: role == _role
                      ? AppColors.cyanSoft
                      : AppColors.white.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: role == _role ? AppColors.cyan : AppColors.white,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(detail, style: text.bodySmall),
                        ],
                      ),
                    ),
                    if (role == _role)
                      const AppIcon(
                        'check',
                        size: 18,
                        color: AppColors.cyanDeep,
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _ProviderButton extends StatelessWidget {
  const _ProviderButton({
    required this.label,
    required this.mark,
    required this.onTap,
  });

  final String label;

  /// Letter shown in the round mark; empty for none. The official provider
  /// logos are added with the rest of the brand assets.
  final String mark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Pressable(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 13),
          decoration: BoxDecoration(
            color: AppColors.white.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.white),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (mark.isNotEmpty) ...[
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppColors.cyanSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Text(
                    mark,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.cyanDeep,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Flexible(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
