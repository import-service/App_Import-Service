import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:import_service_app/core/app_update/app_distribution.dart';
import 'package:import_service_app/core/app_update/app_install_source.dart';
import 'package:import_service_app/core/app_update/app_update_service.dart';
import 'package:import_service_app/core/auth/auth_session_controller.dart';
import 'package:import_service_app/core/auth/recent_account.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/error/exceptions.dart';
import 'package:import_service_app/core/extensions/navigation_context.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/logging/app_log.dart';
import 'package:import_service_app/core/themes/app_theme_mode.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/ui/app_feedback_kind.dart';
import 'package:import_service_app/core/ui/app_feedback_service.dart';
import 'package:import_service_app/core/ui/app_ui_version.dart';
import 'package:import_service_app/data/demo/demo_profile_snapshot.dart';
import 'package:import_service_app/data/models/registration_request_model.dart';
import 'package:import_service_app/presentation/helpers/account_login_flow.dart';
import 'package:import_service_app/presentation/helpers/login_error_message.dart';
import 'package:import_service_app/presentation/helpers/org_display_name.dart';
import 'package:import_service_app/presentation/pages/feedback_page.dart';
import 'package:import_service_app/presentation/v2/pages/contacts_page_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:import_service_app/presentation/widgets/auth/recent_accounts_list.dart';
import 'package:import_service_app/presentation/widgets/forms/input_formatters/inn_input_formatter.dart';
import 'package:import_service_app/presentation/widgets/forms/input_formatters/phone_ru_input_formatter.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class ProfileTabViewV2 extends StatefulWidget {
  const ProfileTabViewV2({
    super.key,
    required this.isDemo,
    required this.isActive,
    required this.headlineTitle,
    required this.onLogout,
    this.onDeleteAccount,
    this.showInn = true,
    this.inn,
    this.phone,
    this.email,
    this.managerName,
    this.managerPhone,
    this.managerEmail,
  });

  final bool isDemo;
  final bool isActive;
  final String headlineTitle;
  final VoidCallback onLogout;

  /// Удаление аккаунта (после подтверждения — выход). Не показываем в демо.
  final VoidCallback? onDeleteAccount;
  final bool showInn;
  final String? inn;
  final String? phone;
  final String? email;
  final String? managerName;
  final String? managerPhone;
  final String? managerEmail;

  @override
  State<ProfileTabViewV2> createState() => _ProfileTabViewV2State();
}

class _ProfileTabViewV2State extends State<ProfileTabViewV2> {
  static const _themeModes = [
    ThemeMode.light,
    ThemeMode.dark,
    ThemeMode.system,
  ];
  AppProfileVersionInfo? _versions;
  int _versionLoadId = 0;
  bool _serverApkAllowed = false;
  bool _installing = false;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isIos => !kIsWeb && Platform.isIOS;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersions());
  }

  @override
  void didUpdateWidget(covariant ProfileTabViewV2 oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isDemo != oldWidget.isDemo ||
        (widget.isActive && !oldWidget.isActive)) {
      unawaited(_loadVersions());
    }
  }

  Future<void> _loadVersions() async {
    final loadId = ++_versionLoadId;
    if (widget.isActive && !widget.isDemo) {
      try {
        final info = await sl<AppUpdateService>().loadProfileVersionInfo();
        var allow = _isAndroid && AppDistribution.isServer;
        if (allow) {
          final source = await AppInstallSource.resolve();
          allow = source.kind == AppInstallSourceKind.unknown;
        }
        if (!mounted || loadId != _versionLoadId) return;
        setState(() {
          _versions = info;
          _serverApkAllowed =
              allow && (info.serverApkLabel?.trim().isNotEmpty ?? false);
        });
        return;
      } catch (e, st) {
        AppLog.error(
          'profile version load failed',
          tag: 'Profile',
          error: e,
          stackTrace: st,
        );
      }
    }
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted || loadId != _versionLoadId) return;
      setState(() {
        _versions = AppProfileVersionInfo(
          localLabel: '${info.version}+${info.buildNumber}',
        );
        _serverApkAllowed = false;
      });
    } catch (_) {
      if (!mounted || loadId != _versionLoadId) return;
      setState(() {
        _versions = null;
        _serverApkAllowed = false;
      });
    }
  }

  Future<bool> _confirmSameOrOlderInstall() async {
    final strings = sl<JsonStringsService>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.text('appUpdateServerSameOrOlderTitle')),
        content: Text(
          strings
              .text('appUpdateServerSameOrOlderBody')
              .replaceAll('{server}', _versions?.serverApkLabel ?? '—')
              .replaceAll('{local}', _versions?.localLabel ?? '—'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(strings.text('appUpdateServerSameOrOlderCancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(strings.text('appUpdateServerSameOrOlderConfirm')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _installFromServer() async {
    if (!_isAndroid || !_serverApkAllowed || widget.isDemo || _installing)
      return;
    final service = sl<AppUpdateService>();
    setState(() => _installing = true);
    try {
      final newer = await service.isServerApkUpdateAvailable();
      if (!mounted) return;
      if (!newer) {
        final confirmed = await _confirmSameOrOlderInstall();
        if (!mounted || !confirmed) return;
      }
      await service.installFromServer(context, skipVersionRecheck: true);
      if (mounted) await _loadVersions();
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _switchAccount(RecentAccount account) async {
    final strings = sl<JsonStringsService>();
    try {
      await switchToRecentAccount(context: context, account: account);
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
    }
  }

  Future<void> _openLegalUrl(String url) async {
    try {
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri) &&
          await launchUrl(uri, mode: LaunchMode.externalApplication))
        return;
    } catch (_) {}
    if (!mounted) return;
    sl<AppFeedbackService>().show(
      sl<JsonStringsService>().text('requestDocumentOpenFailed'),
      kind: AppFeedbackKind.error,
    );
  }

  void _openFeedback(JsonStringsService strings) {
    if (widget.isDemo) {
      sl<AppFeedbackService>().show(
        strings.text('feedbackDemoUnavailable'),
        kind: AppFeedbackKind.error,
      );
      return;
    }
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const FeedbackPage()));
  }

  @override
  Widget build(BuildContext context) {
    final strings = sl<JsonStringsService>();
    final theme = Theme.of(context);
    final demo = widget.isDemo;
    final inn = (demo ? DemoProfileSnapshot.inn : widget.inn ?? '').trim();
    final managerName =
        (demo
                ? DemoProfileSnapshot.managerDisplayName
                : widget.managerName ?? '')
            .trim();
    final managerPhone =
        (demo ? DemoProfileSnapshot.phoneDisplay : widget.managerPhone ?? '')
            .trim();
    final managerEmail =
        (demo ? DemoProfileSnapshot.email : widget.managerEmail ?? '').trim();
    final managerRows = [
      if (_hasValue(managerName))
        (Icons.person_outline, strings.profileManagerLabel, managerName),
      if (_hasValue(managerPhone))
        (
          Icons.phone_outlined,
          strings.profilePhoneLabel,
          PhoneRuInputFormatter.formatDisplay(managerPhone),
        ),
      if (_hasValue(managerEmail))
        (Icons.mail_outline, strings.profileEmailLabel, managerEmail),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppThemeV2.screenPadding,
        4,
        AppThemeV2.screenPadding,
        24,
      ),
      children: [
        V2OfficeBanner(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.v2ProfileTitle,
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.white),
              ),
              const SizedBox(height: 18),
              Text(
                widget.headlineTitle,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: Colors.white,
                ),
              ),
              if (widget.showInn && _hasValue(inn)) ...[
                const SizedBox(height: 8),
                Text(
                  '${strings.innLabel} ${InnInputFormatter.formatDigits(inn, maxDigits: inn.replaceAll(RegExp(r'\D'), '').length == 12 ? 12 : 10)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (managerRows.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(strings.profileManagerLabel, style: theme.textTheme.titleMedium),
          const SizedBox(height: 10),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < managerRows.length; i++) ...[
                    if (i > 0) const Divider(),
                    _contactRow(managerRows[i]),
                  ],
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: demo ? null : () => context.pushOrgChat(),
                    child: Text(strings.v2WriteToManager),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        Text(strings.v2ProfileTheme, style: theme.textTheme.titleMedium),
        ValueListenableBuilder<ThemeMode>(
          valueListenable: appThemeMode,
          builder: (context, mode, _) => V2UnderlineTabs(
            labels: [
              strings.text('profileThemeLight'),
              strings.text('profileThemeDark'),
              strings.text('profileThemeSystem'),
            ],
            selectedIndex: _themeModes.indexOf(mode),
            onSelect: (index) => unawaited(
              setAppThemeMode(sl<SharedPreferences>(), _themeModes[index]),
            ),
          ),
        ),
        const SizedBox(height: 18),
        _serviceCard(strings),
        if (_versions case final info?) ...[
          const SizedBox(height: 12),
          Text(
            _versionFooter(strings, info),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }

  bool _hasValue(String? raw) {
    final value = raw?.trim() ?? '';
    return value.isNotEmpty && value != '-' && value != '—';
  }

  Widget _contactRow((IconData, String, String) contact) {
    final (icon, label, value) = contact;
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon),
            const SizedBox(width: 12),
            Expanded(child: Text(value)),
          ],
        ),
      ),
    );
  }

  Widget _serviceCard(JsonStringsService strings) {
    final session = sl<AuthSessionController>();
    final demo = widget.isDemo;
    final company = session.companyName?.trim();
    final isPersonApplicant =
        OrganizationTypeInn.tryParse(session.orgType) ==
        OrganizationType.person;
    final clients = [
      if (!demo &&
          !isPersonApplicant &&
          company != null &&
          !looksLikeEmailOrLogin(company, login: session.login) &&
          company != widget.headlineTitle)
        (Icons.business_outlined, strings.profileCompanyLabel, company),
      if (!demo && _hasValue(widget.phone))
        (
          Icons.phone_outlined,
          strings.profilePhoneLabel,
          PhoneRuInputFormatter.formatDisplay(widget.phone),
        ),
      if (!demo && _hasValue(widget.email))
        (Icons.mail_outline, strings.profileEmailLabel, widget.email!.trim()),
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final contact in clients) _contactRow(contact),
            if (!demo)
              RecentAccountsList(
                excludeEmail: (session.login ?? session.email ?? '')
                    .trim()
                    .toLowerCase(),
                onSelect: _switchAccount,
              ),
            if (!demo && _isAndroid && _serverApkAllowed)
              OutlinedButton.icon(
                onPressed: _installing ? null : _installFromServer,
                icon: const Icon(Icons.download_outlined),
                label: Text(strings.text('appUpdateServerProfileButton')),
              ),
            TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ContactsPageV2(),
                  ),
                );
              },
              child: Text(strings.text('contactsMenuTitle')),
            ),
            TextButton(
              onPressed: () => _openFeedback(strings),
              child: Text(strings.text('feedbackMenuTitle')),
            ),
            TextButton(
              onPressed: () =>
                  _openLegalUrl('https://app.import-service.su/privacy'),
              child: Text(strings.text('profilePrivacyPolicy')),
            ),
            TextButton(
              onPressed: () =>
                  _openLegalUrl('https://app.import-service.su/terms'),
              child: Text(strings.text('profileUserAgreement')),
            ),
            const Divider(),
            TextButton(
              onPressed: widget.onLogout,
              style: TextButton.styleFrom(
                foregroundColor: v2AccentForeground(
                  Theme.of(context).brightness,
                ),
              ),
              child: Text(demo ? strings.v2LogoutDemo : strings.logoutButton),
            ),
            if (!demo && widget.onDeleteAccount != null)
              TextButton(
                onPressed: widget.onDeleteAccount,
                style: TextButton.styleFrom(
                  foregroundColor: AppThemeV2.accentRed,
                ),
                child: Text(strings.text('accountDeleteButton')),
              ),
          ],
        ),
      ),
    );
  }

  String _versionFooter(
    JsonStringsService strings,
    AppProfileVersionInfo info,
  ) {
    final labels = [
      if (_isAndroid) ...[
        ('profileServerVersionParen', info.serverApkLabel),
        ('profileGooglePlayVersionParen', info.googlePlayLabel),
        ('profileRuStoreVersionParen', info.ruStoreLabel),
      ] else if (_isIos)
        ('profileAppStoreVersionParen', info.appStoreLabel),
    ];
    return [
      '${strings.text('profileAppVersionLabel')} ${AppUiVersion.version} ${info.localLabel}',
      for (final (key, label) in labels)
        if (label != null && label.trim().isNotEmpty)
          strings.text(key).replaceAll('{version}', label),
    ].join(' · ');
  }
}
