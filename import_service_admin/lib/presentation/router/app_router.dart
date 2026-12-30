import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:import_service_admin/core/auth/auth_session_controller.dart';
import 'package:import_service_admin/core/di/injection_container.dart';
import 'package:import_service_admin/core/navigation/router_keys.dart';
import 'package:import_service_admin/presentation/pages/admins_page.dart';
import 'package:import_service_admin/presentation/pages/svh_manager_detail_page.dart';
import 'package:import_service_admin/presentation/pages/svh_managers_page.dart';
import 'package:import_service_admin/presentation/pages/broadcast_page.dart';
import 'package:import_service_admin/presentation/pages/client_errors_page.dart';
import 'package:import_service_admin/presentation/pages/apk_release_history_page.dart';
import 'package:import_service_admin/presentation/pages/auth_attempts_page.dart';
import 'package:import_service_admin/presentation/pages/dashboard_page.dart';
import 'package:import_service_admin/presentation/pages/login_page.dart';
import 'package:import_service_admin/presentation/pages/organizations_page.dart';
import 'package:import_service_admin/presentation/pages/ratings_page.dart';
import 'package:import_service_admin/presentation/pages/request_detail_page.dart';
import 'package:import_service_admin/presentation/pages/requests_page.dart';
import 'package:import_service_admin/presentation/pages/settings_one_c_page.dart';
import 'package:import_service_admin/presentation/pages/storage_page.dart';
import 'package:import_service_admin/presentation/shell/admin_shell_page.dart';

final GoRouter appRouter = GoRouter(
  navigatorKey: rootNavigatorKey,
  refreshListenable: sl<AuthSessionController>(),
  initialLocation: '/login',
  redirect: (context, state) {
    final path = state.uri.path;
    if (path == '/home') return '/dashboard';

    final loggedIn = sl<AuthSessionController>().isAuthenticated;
    final isLogin = path == '/login';

    if (!loggedIn && !isLogin) return '/login';
    if (loggedIn && isLogin) return '/dashboard';
    return null;
  },
  routes: [
    GoRoute(path: '/home', redirect: (context, state) => '/dashboard'),
    GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) {
        return AdminShellPage(navigationShell: navigationShell);
      },
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/dashboard',
              builder: (context, state) => const DashboardPage(),
              routes: [
                GoRoute(
                  path: 'apk-history',
                  parentNavigatorKey: rootNavigatorKey,
                  builder: (context, state) {
                    final channel = state.uri.queryParameters['channel'] == 'v2'
                        ? 'v2'
                        : 'v1';
                    return ApkReleaseHistoryPage(
                      key: ValueKey(channel),
                      channel: channel,
                    );
                  },
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/requests',
              builder: (context, state) => const RequestsPage(),
              routes: [
                GoRoute(
                  path: ':id',
                  parentNavigatorKey: rootNavigatorKey,
                  builder: (context, state) =>
                      RequestDetailPage(requestId: state.pathParameters['id']!),
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/ratings',
              builder: (context, state) => const RatingsPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/organizations',
              builder: (context, state) => const OrganizationsPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/admins',
              builder: (context, state) => const AdminsPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/svh-managers',
              builder: (context, state) => const SvhManagersPage(),
              routes: [
                GoRoute(
                  path: ':id',
                  parentNavigatorKey: rootNavigatorKey,
                  builder: (context, state) {
                    final id = int.tryParse(state.pathParameters['id'] ?? '');
                    if (id == null || id <= 0) {
                      return const Scaffold(
                        body: Center(child: Text('Некорректный id')),
                      );
                    }
                    return SvhManagerDetailPage(managerId: id);
                  },
                ),
              ],
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/auth-attempts',
              builder: (context, state) => const AuthAttemptsPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/broadcast',
              builder: (context, state) => const BroadcastPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/client-errors',
              builder: (context, state) => const ClientErrorsPage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/storage',
              builder: (context, state) => const StoragePage(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/settings',
              builder: (context, state) => const SettingsOneCPage(),
            ),
          ],
        ),
      ],
    ),
  ],
);
