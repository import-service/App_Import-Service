import 'package:flutter/material.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/ui/app_feedback_kind.dart';
import 'package:import_service_app/core/ui/app_feedback_service.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:url_launcher/url_launcher.dart';

/// Публичная страница «О нас» — контакты и реквизиты компании
/// (данные с import-service.su). Доступна и в демо — информация открытая,
/// без привязки к аккаунту.
class ContactsPageV2 extends StatelessWidget {
  const ContactsPageV2({super.key});

  static const _mapUrl =
      'https://yandex.com/maps/974/nahodka/house/ZUoEaA9oTUYHX0JuYWJ5dX9nZgA%3D/';

  Future<void> _open(BuildContext context, Uri uri) async {
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      sl<AppFeedbackService>().show(
        sl<JsonStringsService>().text('requestDocumentOpenFailed'),
        kind: AppFeedbackKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = sl<JsonStringsService>();
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);

    return Scaffold(
      appBar: AppBar(title: Text(strings.text('contactsMenuTitle'))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              _card(
                context,
                palette,
                title: strings.text('contactsAddressTitle'),
                children: [
                  Text(
                    strings.text('contactsAddressValue'),
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    strings.text('contactsHoursValue'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: () => _open(context, Uri.parse(_mapUrl)),
                    child: Text(
                      strings.text('contactsOpenMap'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: v2AccentForeground(theme.brightness),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                context,
                palette,
                title: strings.text('contactsPhonesTitle'),
                children: [
                  _phoneRow(
                    context,
                    label: strings.text('contactsPhoneReception'),
                    phone: '+7 (902) 070-70-01',
                    tel: '+79020707001',
                  ),
                  _phoneRow(
                    context,
                    label: strings.text('contactsPhonePersons'),
                    phone: '+7 (914) 716-41-03',
                    tel: '+79147164103',
                  ),
                  _phoneRow(
                    context,
                    label: strings.text('contactsPhoneBusiness'),
                    phone: '+7 (902) 480-44-86',
                    tel: '+79024804486',
                  ),
                  _phoneRow(
                    context,
                    label: strings.text('contactsPhoneCommon'),
                    phone: '8 (800) 777-03-01',
                    tel: '+78007770301',
                    divider: false,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                context,
                palette,
                title: strings.text('contactsEmailLabel'),
                children: [
                  InkWell(
                    onTap: () => _open(
                      context,
                      Uri.parse('mailto:info@import-service.su'),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.mail_outline,
                            size: 20,
                            color: palette.textSecondary,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'info@import-service.su',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: v2AccentForeground(theme.brightness),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                context,
                palette,
                title: strings.text('contactsRequisitesTitle'),
                children: [
                  Text(
                    strings.text('contactsRequisitesValue'),
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card(
    BuildContext context,
    AppThemeV2Colors palette, {
    required String title,
    required List<Widget> children,
  }) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.cardBackground,
        borderRadius: BorderRadius.circular(AppThemeV2.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  Widget _phoneRow(
    BuildContext context, {
    required String label,
    required String phone,
    required String tel,
    bool divider = true,
  }) {
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    return Column(
      children: [
        InkWell(
          onTap: () => _open(context, Uri.parse('tel:$tel')),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.phone_outlined,
                  size: 20,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                      Text(
                        phone,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: v2AccentForeground(theme.brightness),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (divider) Divider(height: 1, color: palette.outline),
      ],
    );
  }
}
