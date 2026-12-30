import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:import_service_app/core/app_update/app_update_service.dart';
import 'package:import_service_app/core/auth/auth_service.dart';
import 'package:import_service_app/core/auth/auth_session_controller.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/error/exceptions.dart';
import 'package:import_service_app/core/i18n/app_locale.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/navigation/home_cars_navigation_controller.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/ui/app_feedback_kind.dart';
import 'package:import_service_app/core/ui/app_feedback_service.dart';
import 'package:import_service_app/presentation/bloc/chat_list/chat_list_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_state.dart';
import 'package:import_service_app/presentation/helpers/account_login_flow.dart';
import 'package:import_service_app/presentation/helpers/org_display_name.dart';
import 'package:import_service_app/presentation/pages/cars_filters_page.dart';
import 'package:import_service_app/presentation/pages/request_create_page.dart';
import 'package:import_service_app/presentation/v2/widgets/cars_tab_view_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/chats_tab_view_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/profile_tab_view_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:import_service_app/presentation/widgets/app_bar/settings_app_bar_action.dart';
import 'package:import_service_app/presentation/widgets/bottom_sheets/account_delete_confirm_bottom_sheet.dart';
import 'package:import_service_app/presentation/widgets/bottom_sheets/logout_confirm_bottom_sheet.dart';

class HomePageV2 extends StatefulWidget {
  const HomePageV2({super.key});

  @override
  State<HomePageV2> createState() => _HomePageV2State();
}

class _HomePageV2State extends State<HomePageV2> {
  static const _cars = 0;
  static const _chats = 1;
  static const _profile = 2;
  final _navigation = sl<HomeCarsNavigationController>();
  final _session = sl<AuthSessionController>();
  int _selected = _cars;

  @override
  void initState() {
    super.initState();
    _navigation.addListener(_onCarsNavigationIntent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onCarsNavigationIntent();
      unawaited(sl<ChatListCubit>().load());
      if (_session.hasActiveSession && _session.isAuthenticated) {
        unawaited(_maybePromptForUpdate());
      }
    });
  }

  Future<void> _maybePromptForUpdate() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    await sl<AppUpdateService>().maybePromptForUpdate(context);
  }

  void _onCarsNavigationIntent() {
    if (!mounted || !_navigation.focusCarsTab || _selected == _cars) return;
    setState(() => _selected = _cars);
  }

  @override
  void dispose() {
    _navigation.removeListener(_onCarsNavigationIntent);
    super.dispose();
  }

  Future<void> _logout() async {
    final confirmed = await LogoutConfirmBottomSheet.show(context);
    if (!confirmed || !mounted) return;
    await _performLogout();
  }

  Future<void> _deleteAccount() async {
    final confirmed = await AccountDeleteConfirmBottomSheet.show(context);
    if (!confirmed || !mounted) return;
    await _performLogout();
  }

  Future<void> _performLogout() async {
    try {
      if (_session.isAuthenticated) {
        await sl<AuthService>().logout();
      } else {
        _session.clear();
      }
      await resetLocalStateAfterLogout();
      if (!mounted) return;
      context.go('/login');
    } on ServerException catch (e) {
      if (!mounted) return;
      sl<AppFeedbackService>().show(e.message, kind: AppFeedbackKind.error);
    } catch (_) {
      if (!mounted) return;
      sl<AppFeedbackService>().show(
        sl<JsonStringsService>().logoutUnknownError,
        kind: AppFeedbackKind.error,
      );
    }
  }

  List<Widget> _headerActions(JsonStringsService strings) {
    if (_selected == _profile) {
      return [SettingsAppBarAction(tooltip: strings.settingsTitle)];
    }
    final cars = _selected == _cars;
    return [
      IconButton(
        onPressed: cars ? refreshCarsV2 : sl<ChatListCubit>().load,
        icon: const Icon(Icons.refresh_rounded),
        tooltip: strings.carsRefreshTooltip,
      ),
      if (cars) ...[
        IconButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const CarsFiltersPage()),
          ),
          icon: const Icon(Icons.tune_outlined),
          tooltip: strings.carsFilterTooltip,
        ),
        const SizedBox(width: 4),
        SizedBox.square(
          dimension: 44,
          child: IconButton.filled(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const RequestCreatePage(),
              ),
            ),
            tooltip: strings.carsAddButtonTooltip,
            icon: const Icon(Icons.add_rounded),
            style: IconButton.styleFrom(
              backgroundColor: AppThemeV2.primaryBlue,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppThemeV2.buttonRadius),
              ),
            ),
          ),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([appLocale, _session]),
      builder: (context, _) {
        final strings = sl<JsonStringsService>();
        final theme = Theme.of(context);
        final palette = AppThemeV2.colors(theme.brightness);
        final labels = [
          strings.carsTabTitle,
          strings.chatsTabTitle,
          strings.profileTabTitle,
        ];
        final isDemo = _session.isDemo;
        return Scaffold(
          backgroundColor: palette.pageBackground,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppThemeV2.screenPadding,
                    12,
                    AppThemeV2.screenPadding,
                    10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          labels[_selected],
                          style: theme.textTheme.headlineLarge,
                        ),
                      ),
                      ..._headerActions(strings),
                    ],
                  ),
                ),
                Expanded(
                  child: IndexedStack(
                    index: _selected,
                    children: [
                      CarsTabViewV2(key: ValueKey((_cars, isDemo))),
                      ChatsTabViewV2(key: ValueKey((_chats, isDemo))),
                      ProfileTabViewV2(
                        isDemo: isDemo,
                        isActive: _selected == _profile,
                        headlineTitle: isDemo
                            ? strings.demoClientName
                            : orgDisplayNameFromSession(_session),
                        inn: _session.inn,
                        phone: _session.phone,
                        email: _session.email,
                        managerName: _session.managerName,
                        managerPhone: _session.managerPhone,
                        managerEmail: _session.managerEmail,
                        onLogout: _logout,
                        onDeleteAccount: isDemo ? null : _deleteAccount,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: _bottomNavigation(labels),
        );
      },
    );
  }

  Widget _bottomNavigation(List<String> labels) {
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    final accent = v2AccentForeground(theme.brightness);
    Color colorFor(Set<WidgetState> states) =>
        states.contains(WidgetState.selected) ? accent : palette.textSecondary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.cardBackground,
        border: Border(top: BorderSide(color: palette.outline)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 1),
        child: BlocBuilder<RequestChatUnreadCubit, RequestChatUnreadState>(
          bloc: sl<RequestChatUnreadCubit>(),
          builder: (context, unread) {
            return NavigationBarTheme(
              data: theme.navigationBarTheme.copyWith(
                indicatorColor: Colors.transparent,
                iconTheme: WidgetStateProperty.resolveWith(
                  (states) => IconThemeData(color: colorFor(states)),
                ),
                labelTextStyle: WidgetStateProperty.resolveWith(
                  (states) => theme.textTheme.labelMedium?.copyWith(
                    color: colorFor(states),
                    fontWeight: states.contains(WidgetState.selected)
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
              ),
              child: NavigationBar(
                height: 62,
                backgroundColor: palette.cardBackground,
                selectedIndex: _selected,
                onDestinationSelected: (index) {
                  setState(() => _selected = index);
                  if (index == _chats) unawaited(sl<ChatListCubit>().load());
                },
                destinations: [
                  NavigationDestination(
                    icon: const Icon(Icons.directions_car_outlined),
                    selectedIcon: const Icon(Icons.directions_car_rounded),
                    label: labels[_cars],
                  ),
                  NavigationDestination(
                    icon: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const Icon(Icons.chat_bubble_outline_rounded),
                        if (unread.hasAny)
                          const Positioned(
                            top: -2,
                            right: -2,
                            child: V2UnreadDot(),
                          ),
                      ],
                    ),
                    label: labels[_chats],
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.person_outline_rounded),
                    selectedIcon: const Icon(Icons.person_rounded),
                    label: labels[_profile],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
