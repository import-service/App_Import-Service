import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:import_service_app/core/auth/auth_session_controller.dart';
import 'package:import_service_app/core/auth/session_preferences_keys.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/error/exceptions.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/logging/app_log.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/ui/app_feedback_kind.dart';
import 'package:import_service_app/core/ui/app_feedback_service.dart';
import 'package:import_service_app/domain/repositories/cars_repository.dart';
import 'package:import_service_app/presentation/bloc/request_draft/request_draft_cubit.dart';
import 'package:import_service_app/presentation/helpers/account_login_flow.dart';
import 'package:import_service_app/presentation/helpers/login_error_message.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:import_service_app/presentation/widgets/app_bar/settings_app_bar_action.dart';
import 'package:import_service_app/presentation/widgets/auth/login_brand_logo.dart';
import 'package:import_service_app/presentation/widgets/auth/recent_accounts_list.dart';
import 'package:import_service_app/presentation/widgets/bottom_sheets/registration_request_bottom_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LoginPageV2 extends StatefulWidget {
  const LoginPageV2({super.key});

  @override
  State<LoginPageV2> createState() => _LoginPageV2State();
}

class _LoginPageV2State extends State<LoginPageV2> {
  static final _emailPattern = RegExp(
    r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$',
  );
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hidePassword = true;

  bool get _canSubmit =>
      _email.text.trim().isNotEmpty && _password.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    final prefs = sl<SharedPreferences>();
    _email.text = prefs.getString(SessionPreferencesKeys.authLastEmail) ?? '';
    unawaited(prefs.remove(SessionPreferencesKeys.authLastPassword));
    _email.addListener(_onFieldsChanged);
    _password.addListener(_onFieldsChanged);
  }

  void _onFieldsChanged() => setState(() {});

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final strings = sl<JsonStringsService>();
    final email = _email.text.trim();
    if (!_canSubmit) {
      sl<AppFeedbackService>().show(
        strings.fieldRequiredError,
        kind: AppFeedbackKind.warning,
      );
      return;
    }
    if (email.contains('..') || !_emailPattern.hasMatch(email)) {
      sl<AppFeedbackService>().show(
        strings.emailFormatError,
        kind: AppFeedbackKind.warning,
      );
      return;
    }
    await _login(email, _password.text);
  }

  Future<void> _login(String email, String password) async {
    if (_busy) return;
    final strings = sl<JsonStringsService>();
    setState(() => _busy = true);
    try {
      await completeCredentialLogin(
        context: context,
        login: email,
        password: password,
      );
    } on ServerException catch (e) {
      if (!mounted) return;
      sl<AppFeedbackService>().show(
        loginErrorMessage(e, strings),
        kind: AppFeedbackKind.error,
      );
    } catch (_) {
      if (!mounted) return;
      sl<AppFeedbackService>().show(
        strings.loginUnknownError,
        kind: AppFeedbackKind.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enterDemo() async {
    if (_busy) return;
    setState(() => _busy = true);
    final session = sl<AuthSessionController>();
    try {
      session.enableDemo();
      await sl<RequestDraftCubit>().clearAll();
      final boot = await sl<CarsRepository>().bootstrapDemoRequests();
      boot.fold(
        (failure) {
          AppLog.error('demo bootstrap fail', error: failure, tag: 'Auth');
          session.clear();
          sl<AppFeedbackService>().show(
            failure.message,
            kind: AppFeedbackKind.error,
          );
        },
        (_) {
          if (mounted) context.go('/home');
        },
      );
    } catch (e, st) {
      AppLog.error(
        'demo bootstrap fail',
        error: e,
        stackTrace: st,
        tag: 'Auth',
      );
      session.clear();
      sl<AppFeedbackService>().show(
        sl<JsonStringsService>().loginUnknownError,
        kind: AppFeedbackKind.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = sl<JsonStringsService>();
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    final linkStyle = TextButton.styleFrom(
      foregroundColor: v2AccentForeground(theme.brightness),
    );
    return Scaffold(
      backgroundColor: palette.cardBackground,
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Text(
                      strings.text('loginHeaderContacts'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  _LoginHero(settingsTooltip: strings.settingsTitle),
                  Padding(
                    padding: const EdgeInsets.all(AppThemeV2.loginPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          strings.v2LoginTitle,
                          style: theme.textTheme.headlineLarge,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          strings.v2LoginSubtitle,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 24),
                        TextField(
                          controller: _email,
                          enabled: !_busy,
                          textInputAction: TextInputAction.next,
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(
                            labelText: strings.v2LoginEmail,
                            prefixIcon: const Icon(Icons.mail_outline),
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _password,
                          enabled: !_busy,
                          obscureText: _hidePassword,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: strings.passwordLabel,
                            suffixIcon: IconButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(
                                      () => _hidePassword = !_hidePassword,
                                    ),
                              tooltip: _hidePassword
                                  ? strings.v2ShowPassword
                                  : strings.v2HidePassword,
                              icon: Icon(
                                _hidePassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed: _busy || !_canSubmit ? null : _submit,
                          child: _busy
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(strings.loginButton),
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          style: linkStyle,
                          onPressed: _busy ? null : _enterDemo,
                          child: Text(strings.demoLoginButton),
                        ),
                        TextButton.icon(
                          style: linkStyle,
                          onPressed: _busy
                              ? null
                              : () => RegistrationRequestBottomSheet.show(
                                  context,
                                ),
                          iconAlignment: IconAlignment.end,
                          icon: const Icon(Icons.arrow_forward_rounded),
                          label: Text(strings.submitRequestButton),
                        ),
                        RecentAccountsList(
                          enabled: !_busy,
                          onSelect: (account) =>
                              _login(account.email, account.password),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LoginHero extends StatelessWidget {
  const _LoginHero({required this.settingsTooltip});

  final String settingsTooltip;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.17,
      child: ColoredBox(
        color: Colors.white,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Align(
              alignment: Alignment.bottomCenter,
              child: FractionallySizedBox(
                widthFactor: 1,
                heightFactor: .79,
                child: Image.asset(
                  'assets/images/v2_login_hero.png',
                  fit: BoxFit.cover,
                  alignment: Alignment.bottomCenter,
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white, Colors.white, Color(0x00FFFFFF)],
                  stops: [0, .16, .4],
                ),
              ),
            ),
            const Positioned(
              top: 20,
              left: 0,
              right: 0,
              child: LoginBrandLogo(widthFactor: .34),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconTheme(
                data: const IconThemeData(color: AppThemeV2.primaryBlue),
                child: SettingsAppBarAction(tooltip: settingsTooltip),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
