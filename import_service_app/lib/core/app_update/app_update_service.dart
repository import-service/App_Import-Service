import 'package:import_service_app/core/app_update/version_compare.dart';
import 'dart:async';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_rustore_update/flutter_rustore_update.dart'
    as rustore_update;
import 'package:in_app_update/in_app_update.dart' as play_update;
import 'package:import_service_app/core/app_update/app_distribution.dart';
import 'package:import_service_app/core/app_update/app_install_source.dart';
import 'package:import_service_app/core/app_update/android_server_apk_client.dart';
import 'package:import_service_app/core/app_update/apk_installer.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/logging/app_log.dart';
import 'package:import_service_app/core/ui/app_feedback_kind.dart';
import 'package:import_service_app/core/ui/app_feedback_service.dart';
import 'package:import_service_app/presentation/router/app_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

const String kAndroidPackageName = 'com.importservice.app';
const String kIosAppStoreId = '6785875687';

const String kPlayStoreUrl =
    'https://play.google.com/store/apps/details?id=$kAndroidPackageName';
const String kRuStoreUrl =
    'https://www.rustore.ru/catalog/app/$kAndroidPackageName';
const String kAppStoreUrl = 'https://apps.apple.com/ru/app/id$kIosAppStoreId';

/// Снимок версий для футера профиля.
final class AppProfileVersionInfo {
  const AppProfileVersionInfo({
    required this.localLabel,
    this.serverApkLabel,
    this.googlePlayLabel,
    this.ruStoreLabel,
    this.appStoreLabel,
  });

  final String localLabel;
  final String? serverApkLabel;
  final String? googlePlayLabel;
  final String? ruStoreLabel;
  final String? appStoreLabel;
}

/// Проверка обновления и диалог — один раз за жизнь процесса (cold start).
/// Logout / демо флаг не сбрасывают (см. [AppUpdateBootstrap]).
final class AppUpdateService {
  AppUpdateService(this._dio) : _serverApk = AndroidServerApkClient(_dio);

  final Dio _dio;
  final AndroidServerApkClient _serverApk;
  bool _checkDoneThisSession = false;
  bool _promptInFlight = false;
  bool _serverInstallInFlight = false;
  StreamSubscription<rustore_update.RequestResponse>? _rustoreStateSub;
  StreamSubscription<play_update.InstallStatus>? _playInstallSub;

  void _dbg(String msg) {
    // print — всегда в logcat; debugPrint может резаться.
    // ignore: avoid_print
    print('[AppUpdate] $msg');
  }

  /// Ручной сброс (тесты / редкие случаи). Bootstrap при logout/демо не вызывает.
  void resetSessionFlag() {
    _checkDoneThisSession = false;
    _promptInFlight = false;
    _dbg('session flag reset');
  }

  Future<void> maybePromptForUpdate(BuildContext? context) async {
    if (_checkDoneThisSession) {
      _dbg('skip: already checked this session');
      return;
    }
    if (_promptInFlight) {
      _dbg('skip: prompt in flight');
      return;
    }
    if (kIsWeb) return;
    if (!Platform.isAndroid && !Platform.isIOS) return;

    _promptInFlight = true;
    _dbg('check start');

    try {
      final check = await _evaluateUpdate();
      _dbg('updateNeeded=${check?.needed}');
      if (check == null || !check.needed) {
        return;
      }

      final ctx = _dialogContext(context);
      if (ctx == null) {
        // _evaluateUpdate уже мог выставить флаг — откатываем, иначе диалог не покажем.
        _checkDoneThisSession = false;
        _dbg('no dialog context — will retry next call');
        return;
      }

      final strings = sl<JsonStringsService>();
      final message = strings
          .text('appUpdateMessage')
          .replaceAll('{storeVersion}', check.storeVersion)
          .replaceAll('{localVersion}', check.localVersion);
      // Серверный APK — только для server-сборки, установленной не из стора:
      // сторовые бинарники переподписаны магазином, поверх них APK не встанет.
      final installSource = Platform.isAndroid
          ? await AppInstallSource.resolve()
          : (kind: AppInstallSourceKind.unknown, installerPackage: null);
      var showServerApkButton =
          Platform.isAndroid &&
          AppDistribution.isServer &&
          installSource.kind == AppInstallSourceKind.unknown;
      // Кнопка-ловушка запрещена: если серверный канал не новее установленной
      // сборки, скачивание ничего не решает и диалог вернётся снова.
      if (showServerApkButton) {
        try {
          final localBuildNow =
              int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ??
                  0;
          final serverManifest = await _serverApk.fetchManifest();
          final serverCode = serverManifest?.versionCode;
          final serverNewer = serverCode != null && serverCode > localBuildNow;
          if (!serverNewer) {
            showServerApkButton = false;
          }
          _dbg(
            'serverApkNewer=$serverNewer local=$localBuildNow server=$serverCode',
          );
        } catch (_) {
          showServerApkButton = false;
        }
      }
      _dbg(
        'serverApkButton=$showServerApkButton '
        'distribution=${AppDistribution.channel} '
        'installSource=${installSource.kind.name}',
      );
      final choice = await showDialog<String>(
        context: ctx,
        useRootNavigator: true,
        barrierDismissible: false,
        builder: (dialogCtx) => AlertDialog(
          title: Text(strings.text('appUpdateTitle')),
          content: Text(message),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showServerApkButton)
                  FilledButton.tonal(
                    onPressed: () => Navigator.of(dialogCtx).pop('server'),
                    child: Text(strings.text('appUpdateViaServer')),
                  ),
                if (showServerApkButton) const SizedBox(height: 8),
                FilledButton(
                  onPressed: () => Navigator.of(dialogCtx).pop('store'),
                  child: Text(strings.text('appUpdateViaStore')),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop('later'),
                  child: Text(strings.text('appUpdateLater')),
                ),
              ],
            ),
          ],
        ),
      );

      _dbg('dialogResult=$choice');
      _checkDoneThisSession = true;
      if (choice == null || choice == 'later') return;
      final afterCtx = _dialogContext(context);
      if (afterCtx == null) return;
      if (choice == 'server') {
        await installFromServer(afterCtx);
        return;
      }
      await _performUpdate(afterCtx);
    } catch (e, st) {
      AppLog.error(
        'app update check failed',
        tag: 'AppUpdate',
        error: e,
        stackTrace: st,
      );
      _dbg('error: $e');
    } finally {
      _promptInFlight = false;
    }
  }

  /// Есть ли на сервере опубликованный APK (кнопка в профиле / раздача).
  Future<bool> isServerApkPublished() => _serverApk.isServerApkPublished();

  /// Манифест APK с сервера (для подписи версии в профиле).
  Future<AndroidServerApkInfo?> fetchServerApkInfo() =>
      _serverApk.fetchManifest();

  /// Версии для футера профиля: локальная + сторы (+ server APK только Android).
  Future<AppProfileVersionInfo> loadProfileVersionInfo() async {
    final packageInfo = await PackageInfo.fromPlatform();
    final localLabel = '${packageInfo.version}+${packageInfo.buildNumber}';
    String? serverLabel;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final info = await fetchServerApkInfo();
        if (info != null && info.available) {
          final name = (info.versionName ?? '').trim();
          final code = info.versionCode;
          if (name.isNotEmpty && code != null) {
            serverLabel = '$name+$code';
          } else if (name.isNotEmpty) {
            serverLabel = name;
          } else if (code != null) {
            serverLabel = '$code';
          }
        }
      } catch (e, st) {
        AppLog.error(
          'profile server apk version check failed',
          tag: 'AppUpdate',
          error: e,
          stackTrace: st,
        );
      }
    }

    final stores = await _fetchStoreVersions();
    String? labelOf(String storeId) {
      for (final s in stores) {
        if (s.store != storeId) continue;
        final name = (s.versionName ?? '').trim();
        if (name.isNotEmpty) {
          return s.versionCode != null ? '$name+${s.versionCode}' : name;
        }
        if (s.versionCode != null) return '${s.versionCode}';
      }
      return null;
    }

    return AppProfileVersionInfo(
      localLabel: localLabel,
      serverApkLabel: serverLabel,
      googlePlayLabel: labelOf('google_play'),
      ruStoreLabel: labelOf('rustore'),
      appStoreLabel: labelOf('app_store'),
    );
  }

  /// Есть ли на сервере APK новее установленного.
  Future<bool> isServerApkUpdateAvailable() =>
      _serverApk.isServerNewerThanInstalled();

  /// Скачать APK с сервера с прогрессом, проверить размер/sha, открыть установщик.
  /// [skipVersionRecheck] — ручной сценарий из профиля, где пользователь
  /// осознанно подтвердил установку той же/более старой версии.
  Future<void> installFromServer(
    BuildContext? context, {
    bool skipVersionRecheck = false,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (_serverInstallInFlight) return;
    _serverInstallInFlight = true;
    final strings = sl<JsonStringsService>();
    final dialogCtx = _dialogContext(context);
    final progress = ValueNotifier<_ServerApkProgress>(
      const _ServerApkProgress(
        received: 0,
        total: null,
        verifying: false,
        connecting: true,
      ),
    );
    final cancelToken = CancelToken();
    var dialogOpen = false;

    Future<void> closeDialog() async {
      if (!dialogOpen) return;
      dialogOpen = false;
      final navCtx = _dialogContext(context);
      if (navCtx != null &&
          Navigator.of(navCtx, rootNavigator: true).canPop()) {
        Navigator.of(navCtx, rootNavigator: true).pop();
      }
    }

    try {
      // Store-сборка без REQUEST_INSTALL_PACKAGES — только ссылка в браузер.
      if (AppDistribution.isStore) {
        _feedback(
          strings: strings.text('appUpdateServerOpeningLink'),
          kind: AppFeedbackKind.warning,
        );
        await _serverApk.openDownloadInBrowser();
        return;
      }

      // Разрешение на установку — ДО скачивания, иначе после настроек
      // пользователь остаётся без продолжения установки.
      final allowed = await _ensureUnknownSourcesPermission(
        context: dialogCtx,
        strings: strings,
      );
      if (!allowed) return;

      if (dialogCtx != null) {
        dialogOpen = true;
        unawaited(
          showDialog<void>(
            context: dialogCtx,
            useRootNavigator: true,
            barrierDismissible: false,
            builder: (dCtx) {
              return PopScope(
                canPop: false,
                child: AlertDialog(
                  title: Text(strings.text('appUpdateServerDownloadingTitle')),
                  content: ValueListenableBuilder<_ServerApkProgress>(
                    valueListenable: progress,
                    builder: (_, p, child) {
                      final total = p.total;
                      final frac = (total != null && total > 0)
                          ? (p.received / total).clamp(0.0, 1.0)
                          : null;
                      final receivedMb = (p.received / (1024 * 1024))
                          .toStringAsFixed(1);
                      final totalMb = total != null && total > 0
                          ? (total / (1024 * 1024)).toStringAsFixed(1)
                          : '…';
                      final pctValue = frac != null
                          ? (frac * 100).toStringAsFixed(0)
                          : null;
                      final pct = pctValue != null ? ' ($pctValue%)' : '';
                      final status = p.verifying
                          ? strings.text('appUpdateServerVerifying')
                          : p.connecting
                          ? strings.text('appUpdateServerConnecting')
                          : strings.text('appUpdateServerDownloadingStatus');
                      final line = p.verifying
                          ? status
                          : strings
                                .text('appUpdateServerProgress')
                                .replaceAll('{received}', receivedMb)
                                .replaceAll('{total}', totalMb)
                                .replaceAll('{percent}', pct);
                      final barValue =
                          (p.verifying || p.connecting || frac == null)
                          ? null
                          : frac;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            status,
                            style: Theme.of(dCtx).textTheme.titleMedium,
                          ),
                          if (pctValue != null && !p.verifying) ...[
                            const SizedBox(height: 8),
                            Text(
                              '$pctValue%',
                              textAlign: TextAlign.center,
                              style: Theme.of(dCtx).textTheme.headlineMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ],
                          const SizedBox(height: 16),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: barValue,
                              minHeight: 10,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            line,
                            textAlign: TextAlign.center,
                            style: Theme.of(dCtx).textTheme.bodyMedium,
                          ),
                        ],
                      );
                    },
                  ),
                  actions: [
                    TextButton(
                      onPressed: () {
                        cancelToken.cancel('user');
                        Navigator.of(dCtx).pop();
                        dialogOpen = false;
                      },
                      child: Text(strings.text('appUpdateServerCancel')),
                    ),
                  ],
                ),
              );
            },
          ).whenComplete(() => dialogOpen = false),
        );
        // Дать диалогу отрисоваться.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      final manifest = await _serverApk.fetchManifest();
      if (manifest?.sizeBytes != null && manifest!.sizeBytes! > 0) {
        progress.value = _ServerApkProgress(
          received: 0,
          total: manifest.sizeBytes,
          verifying: false,
          connecting: false,
        );
      } else {
        progress.value = const _ServerApkProgress(
          received: 0,
          total: null,
          verifying: false,
          connecting: false,
        );
      }

      final file = await _serverApk.downloadApkToTemp(
        cancelToken: cancelToken,
        onProgress: (received, total) {
          progress.value = _ServerApkProgress(
            received: received,
            total: total != null && total > 0 ? total : progress.value.total,
            verifying: false,
            connecting: false,
          );
        },
        onVerifying: () {
          progress.value = _ServerApkProgress(
            received: progress.value.received,
            total: progress.value.total,
            verifying: true,
            connecting: false,
          );
        },
      );
      await closeDialog();

      // Гонка с фоновым автообновлением стора: пока качался APK, версия
      // могла уже обновиться. Перечитываем локальную версию перед установкой.
      if (!skipVersionRecheck) {
        final localNow = await PackageInfo.fromPlatform();
        final localBuildNow = int.tryParse(localNow.buildNumber) ?? 0;
        final serverBuild = manifest?.versionCode;
        if (serverBuild != null && localBuildNow >= serverBuild) {
          _dbg(
            'skip install: local $localBuildNow >= server $serverBuild '
            '(updated in background?)',
          );
          _feedback(
            strings: strings.text('appUpdateServerAlreadyCurrent'),
            kind: AppFeedbackKind.success,
          );
          return;
        }
      }

      // Повторная проверка на случай, если разрешение сняли во время скачивания.
      final stillAllowed = await ApkInstaller.canRequestPackageInstalls();
      if (!stillAllowed) {
        _feedback(
          strings: strings.text('appUpdateServerNeedInstallPermission'),
          kind: AppFeedbackKind.warning,
        );
        final (resumed, listener) = _armResumeWait();
        await ApkInstaller.openUnknownAppSettings();
        await _waitAppResume(resumed: resumed, listener: listener);
        if (!await ApkInstaller.canRequestPackageInstalls()) {
          _feedback(
            strings: strings.text('appUpdateServerNeedInstallPermission'),
            kind: AppFeedbackKind.warning,
          );
          return;
        }
      }

      final installCtx = _dialogContext(dialogCtx);
      var shouldInstall = true;
      if (installCtx != null && installCtx.mounted) {
        final confirmed = await showDialog<bool>(
          context: installCtx,
          useRootNavigator: true,
          builder: (dCtx) => AlertDialog(
            title: Text(strings.text('appUpdateServerInstallTitle')),
            content: Text(strings.text('appUpdateServerInstallPrompt')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dCtx).pop(false),
                child: Text(strings.text('appUpdateServerCancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dCtx).pop(true),
                child: Text(strings.text('appUpdateServerInstallAction')),
              ),
            ],
          ),
        );
        shouldInstall = confirmed == true;
      }
      if (!shouldInstall) {
        _feedback(
          strings: strings.text('appUpdateServerInstallSkipped'),
          kind: AppFeedbackKind.warning,
        );
        return;
      }

      await ApkInstaller.installApk(file.path);
      _feedback(
        strings: strings.text('appUpdateServerReady'),
        kind: AppFeedbackKind.success,
      );
    } on DioException catch (e) {
      await closeDialog();
      if (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel) {
        _feedback(
          strings: strings.text('appUpdateServerCancelled'),
          kind: AppFeedbackKind.warning,
        );
        return;
      }
      AppLog.error(
        'server apk download failed',
        tag: 'AppUpdate',
        error: e,
        stackTrace: e.stackTrace,
      );
      _feedback(
        strings: strings.text('appUpdateServerFailed'),
        kind: AppFeedbackKind.error,
      );
    } catch (e, st) {
      await closeDialog();
      final msg = e.toString();
      AppLog.error(
        'server apk download failed',
        tag: 'AppUpdate',
        error: e,
        stackTrace: st,
      );
      if (msg.contains('SIZE_MISMATCH')) {
        _feedback(
          strings: strings.text('appUpdateServerSizeMismatch'),
          kind: AppFeedbackKind.error,
        );
      } else if (msg.contains('SHA_MISMATCH')) {
        _feedback(
          strings: strings.text('appUpdateServerShaMismatch'),
          kind: AppFeedbackKind.error,
        );
      } else if (msg.contains('INSTALL') || msg.contains('FileProvider')) {
        _feedback(
          strings: strings.text('appUpdateServerInstallFailed'),
          kind: AppFeedbackKind.error,
        );
      } else {
        _feedback(
          strings: strings.text('appUpdateServerFailed'),
          kind: AppFeedbackKind.error,
        );
      }
    } finally {
      progress.dispose();
      _serverInstallInFlight = false;
    }
  }

  BuildContext? _dialogContext(BuildContext? preferred) {
    if (preferred != null && preferred.mounted) return preferred;
    return appRouter.routerDelegate.navigatorKey.currentContext;
  }

  /// Ждём возврат приложения на передний план (после экрана настроек).
  /// Listener должен быть активен **до** открытия настроек.
  Future<void> _waitAppResume({
    required Completer<void> resumed,
    required AppLifecycleListener listener,
  }) async {
    try {
      await resumed.future.timeout(const Duration(minutes: 5));
    } on TimeoutException {
      // Пользователь не вернулся — выходим без ошибки.
    } finally {
      listener.dispose();
    }
    // Система иногда обновляет canRequestPackageInstalls с задержкой.
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }

  (Completer<void>, AppLifecycleListener) _armResumeWait() {
    final resumed = Completer<void>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    return (resumed, listener);
  }

  /// Запросить разрешение на установку из неизвестных источников ДО скачивания.
  /// `true` — можно качать и ставить; `false` — отмена / отказано.
  Future<bool> _ensureUnknownSourcesPermission({
    required BuildContext? context,
    required JsonStringsService strings,
  }) async {
    if (await ApkInstaller.canRequestPackageInstalls()) return true;

    final ctx = _dialogContext(context);
    if (ctx != null) {
      final openSettings = await showDialog<bool>(
        context: ctx,
        useRootNavigator: true,
        barrierDismissible: false,
        builder: (dCtx) => AlertDialog(
          title: Text(
            strings.text('appUpdateServerNeedInstallPermissionTitle'),
          ),
          content: Text(
            strings.text('appUpdateServerNeedInstallPermissionBody'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(false),
              child: Text(strings.text('appUpdateServerCancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dCtx).pop(true),
              child: Text(strings.text('appUpdateServerOpenSettings')),
            ),
          ],
        ),
      );
      if (openSettings != true) return false;
    }

    final (resumed, listener) = _armResumeWait();
    await ApkInstaller.openUnknownAppSettings();
    await _waitAppResume(resumed: resumed, listener: listener);

    if (await ApkInstaller.canRequestPackageInstalls()) {
      _feedback(
        strings: strings.text('appUpdateServerPermissionGranted'),
        kind: AppFeedbackKind.success,
      );
      return true;
    }

    _feedback(
      strings: strings.text('appUpdateServerNeedInstallPermission'),
      kind: AppFeedbackKind.warning,
    );
    return false;
  }

  /// `null` = нет данных (можно повторить). Иначе результат сравнения.
  Future<_UpdateCheckResult?> _evaluateUpdate() async {
    final packageInfo = await PackageInfo.fromPlatform();
    final stores = await _fetchStoreVersions();
    if (stores.isEmpty) {
      _dbg('no store versions from API (will retry later)');
      return null;
    }

    // Успешно получили каталог сторов — повтор в этой сессии не нужен,
    // даже если обновление не требуется.
    _checkDoneThisSession = true;

    final localLabel = packageInfo.version;

    if (Platform.isIOS) {
      final appStore = stores.firstWhere(
        (s) => s.store == 'app_store',
        orElse: () => const _StoreVersionInfo(store: 'app_store'),
      );
      if (appStore.versionName == null) {
        return _UpdateCheckResult(
          needed: false,
          localVersion: localLabel,
          storeVersion: localLabel,
        );
      }
      final older = VersionCompare.isOlder(packageInfo.version, appStore.versionName!);
      _dbg(
        'ios local=${packageInfo.version} store=${appStore.versionName} older=$older',
      );
      return _UpdateCheckResult(
        needed: older,
        localVersion: localLabel,
        storeVersion: appStore.versionName!,
      );
    }

    if (Platform.isAndroid) {
      final localBuild = int.tryParse(packageInfo.buildNumber) ?? 0;
      int maxStoreBuild = 0;
      String? bestStoreName;
      for (final store in stores) {
        if (store.store != 'google_play' && store.store != 'rustore') continue;
        final code = store.versionCode;
        if (code != null && code > maxStoreBuild) {
          maxStoreBuild = code;
          bestStoreName = store.versionName;
        } else if (code == null &&
            store.versionName != null &&
            (bestStoreName == null ||
                VersionCompare.isOlder(bestStoreName, store.versionName!))) {
          bestStoreName = store.versionName;
        }
      }

      var needed = maxStoreBuild > 0 && localBuild < maxStoreBuild;
      if (!needed &&
          maxStoreBuild <= 0 &&
          bestStoreName != null &&
          bestStoreName.isNotEmpty) {
        needed = VersionCompare.isOlder(packageInfo.version, bestStoreName);
      }

      final storeLabel = (bestStoreName != null && bestStoreName.isNotEmpty)
          ? bestStoreName
          : (maxStoreBuild > 0 ? maxStoreBuild.toString() : localLabel);

      _dbg(
        'android local=${packageInfo.version}+${packageInfo.buildNumber} '
        'maxStoreBuild=$maxStoreBuild storeName=$bestStoreName needed=$needed '
        'stores=${stores.map((s) => '${s.store}:${s.versionCode}/${s.versionName}').join(',')}',
      );
      final localWithBuild =
          '${packageInfo.version} (${packageInfo.buildNumber})';
      final storeWithBuild = maxStoreBuild > 0
          ? '$storeLabel ($maxStoreBuild)'
          : storeLabel;
      return _UpdateCheckResult(
        needed: needed,
        localVersion: localWithBuild,
        storeVersion: storeWithBuild,
      );
    }

    return _UpdateCheckResult(
      needed: false,
      localVersion: localLabel,
      storeVersion: localLabel,
    );
  }

  Future<List<_StoreVersionInfo>> _fetchStoreVersions() async {
    try {
      final response = await _dio.get<dynamic>('app/store-versions');
      final data = response.data;
      final map = _asStringKeyedMap(data);
      if (map == null) {
        _dbg('store-versions bad payload type=${data.runtimeType}');
        return const [];
      }
      final raw = map['stores'];
      if (raw is! List) {
        _dbg('store-versions missing stores[]');
        return const [];
      }
      final list = <_StoreVersionInfo>[];
      for (final item in raw) {
        final row = _asStringKeyedMap(item);
        if (row == null) continue;
        list.add(_StoreVersionInfo.fromJson(row));
      }
      _dbg('store-versions ok count=${list.length}');
      return list;
    } on DioException catch (e) {
      _dbg(
        'store-versions fetch failed: ${e.message} '
        'status=${e.response?.statusCode} data=${e.response?.data}',
      );
      return const [];
    } catch (e) {
      _dbg('store-versions unexpected: $e');
      return const [];
    }
  }

  Map<String, dynamic>? _asStringKeyedMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    return null;
  }

  Future<void> _performUpdate(BuildContext context) async {
    _dbg('performUpdate start platform=${Platform.operatingSystem}');
    if (Platform.isIOS) {
      _dbg('ios → open App Store only');
      _feedback(
        strings: sl<JsonStringsService>().text('appUpdateOpeningStore'),
      );
      await _openExternalUrl(kAppStoreUrl);
      return;
    }

    if (!Platform.isAndroid) return;

    final strings = sl<JsonStringsService>();
    final target = await _resolveAndroidTargetStore();
    _dbg('performUpdate targetStore=$target (single store only)');

    _feedback(
      strings: strings.text('appUpdateTryingInApp'),
      kind: AppFeedbackKind.warning,
    );

    switch (target) {
      case _AndroidTargetStore.googlePlay:
        final playOk = await _tryPlayFlexibleUpdate(context);
        _dbg('playFlexibleOk=$playOk');
        if (playOk) {
          _dbg('performUpdate done via Play in-app');
          return;
        }
        _dbg('Play in-app failed → open Play Store URL only');
        _feedback(strings: strings.text('appUpdateOpeningStore'));
        await _openExternalUrl(kPlayStoreUrl);
        _dbg('performUpdate done via Play URL');
        return;

      case _AndroidTargetStore.rustore:
        final rustoreOk = await _tryRuStoreFlexibleUpdate(context);
        _dbg('rustoreFlexibleOk=$rustoreOk');
        if (rustoreOk) {
          _dbg('performUpdate done via RuStore in-app');
          return;
        }
        _dbg('RuStore in-app failed → open RuStore URL only');
        _feedback(strings: strings.text('appUpdateOpeningStore'));
        await _openExternalUrl(kRuStoreUrl);
        _dbg('performUpdate done via RuStore URL');
        return;
    }
  }

  /// Один стор: источник установки (если у него есть апдейт) → иначе где выше versionCode → иначе RuStore.
  Future<_AndroidTargetStore> _resolveAndroidTargetStore() async {
    final packageInfo = await PackageInfo.fromPlatform();
    final localBuild = int.tryParse(packageInfo.buildNumber) ?? 0;
    final stores = await _fetchStoreVersions();
    final playCode = _versionCodeOf(stores, 'google_play');
    final rustoreCode = _versionCodeOf(stores, 'rustore');
    final playHas = playCode != null && playCode > localBuild;
    final rustoreHas = rustoreCode != null && rustoreCode > localBuild;

    final source = await AppInstallSource.resolve();
    _dbg(
      'installSource kind=${source.kind.name} '
      'installer=${source.installerPackage} '
      'localBuild=$localBuild playCode=$playCode rustoreCode=$rustoreCode '
      'playHasUpdate=$playHas rustoreHasUpdate=$rustoreHas',
    );

    if (source.kind == AppInstallSourceKind.googlePlay && playHas) {
      _dbg('target=Play (install source + has update)');
      return _AndroidTargetStore.googlePlay;
    }
    if (source.kind == AppInstallSourceKind.rustore && rustoreHas) {
      _dbg('target=RuStore (install source + has update)');
      return _AndroidTargetStore.rustore;
    }

    if (playHas && rustoreHas) {
      if (playCode > rustoreCode) {
        _dbg('target=Play (higher versionCode than RuStore)');
        return _AndroidTargetStore.googlePlay;
      }
      if (rustoreCode > playCode) {
        _dbg('target=RuStore (higher versionCode than Play)');
        return _AndroidTargetStore.rustore;
      }
      _dbg('target=RuStore (same versionCode, default)');
      return _AndroidTargetStore.rustore;
    }
    if (playHas) {
      _dbg('target=Play (only Play has update)');
      return _AndroidTargetStore.googlePlay;
    }
    if (rustoreHas) {
      _dbg('target=RuStore (only RuStore has update)');
      return _AndroidTargetStore.rustore;
    }

    if (source.kind == AppInstallSourceKind.googlePlay) {
      _dbg('target=Play (no API delta, keep install source)');
      return _AndroidTargetStore.googlePlay;
    }
    _dbg('target=RuStore (default / unknown source)');
    return _AndroidTargetStore.rustore;
  }

  int? _versionCodeOf(List<_StoreVersionInfo> stores, String storeId) {
    for (final s in stores) {
      if (s.store == storeId && s.versionCode != null) return s.versionCode;
    }
    return null;
  }

  void _feedback({
    required String strings,
    AppFeedbackKind kind = AppFeedbackKind.warning,
  }) {
    try {
      sl<AppFeedbackService>().show(strings, kind: kind);
    } catch (e) {
      _dbg('feedback show failed: $e');
    }
  }

  Future<bool> _tryPlayFlexibleUpdate(BuildContext context) async {
    try {
      _dbg('Play checkForUpdate…');
      final info = await play_update.InAppUpdate.checkForUpdate();
      _dbg(
        'Play info availability=${info.updateAvailability} '
        'flexible=${info.flexibleUpdateAllowed} '
        'immediate=${info.immediateUpdateAllowed} '
        'updatePriority=${info.updatePriority}',
      );
      if (info.updateAvailability !=
          play_update.UpdateAvailability.updateAvailable) {
        _dbg('Play: update not available');
        return false;
      }
      if (info.flexibleUpdateAllowed != true) {
        _dbg('Play: flexible not allowed');
        return false;
      }

      _playInstallSub?.cancel();
      _playInstallSub = play_update.InAppUpdate.installUpdateListener.listen((
        status,
      ) {
        _dbg('Play installStatus=$status');
        if (status == play_update.InstallStatus.downloaded) {
          unawaited(_completePlayFlexible(context));
        }
      }, onError: (Object e) => _dbg('Play install listener error: $e'));

      _dbg('Play startFlexibleUpdate…');
      final result = await play_update.InAppUpdate.startFlexibleUpdate();
      _dbg('Play startFlexibleUpdate result=$result');
      return result == play_update.AppUpdateResult.success;
    } catch (e) {
      _dbg('Play in-app update failed: $e');
      return false;
    }
  }

  Future<void> _completePlayFlexible(BuildContext context) async {
    _dbg('Play downloaded → ask install');
    final ctx = _dialogContext(context);
    if (ctx == null) {
      _dbg('Play complete: no dialog context');
      return;
    }
    final strings = sl<JsonStringsService>();
    final install = await showDialog<bool>(
      context: ctx,
      useRootNavigator: true,
      builder: (dialogCtx) => AlertDialog(
        title: Text(strings.text('appUpdateReadyTitle')),
        content: Text(strings.text('appUpdateReadyMessage')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(strings.text('appUpdateLater')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(strings.text('appUpdateInstallButton')),
          ),
        ],
      ),
    );
    _dbg('Play install dialog result=$install');
    if (install == true) {
      await play_update.InAppUpdate.completeFlexibleUpdate();
      _dbg('Play completeFlexibleUpdate called');
    }
  }

  /// `true` = in-app поток реально пошёл (скачивание/установка) или юзер отменил шит.
  /// `false` = нельзя / тишина / ошибка → нужен fallback в стор.
  Future<bool> _tryRuStoreFlexibleUpdate(BuildContext context) async {
    try {
      _dbg('RuStore info()…');
      final info = await rustore_update.RustoreUpdateClient.info();
      _dbg(
        'RuStore info avail=${info.updateAvailability}'
        '(${info.updateAvailabilityValue.name}) '
        'installStatus=${info.installStatus}'
        '(${info.installStatusValue.name}) '
        'availableVersionCode=${info.availableVersionCode} '
        'package=${info.packageName}',
      );

      // Пакет уже скачан — сразу установка, без download()/шита.
      if (info.installStatusValue == rustore_update.InstallStatus.downloaded) {
        _dbg('RuStore: already downloaded → complete flexible now');
        await _completeRuStoreFlexible(context);
        return true;
      }

      if (info.updateAvailabilityValue !=
              rustore_update.UpdateAvailability.available &&
          info.updateAvailabilityValue !=
              rustore_update.UpdateAvailability.inProgress) {
        _dbg('RuStore: update not available');
        return false;
      }

      final outcome = Completer<_RuStoreFlowOutcome>();
      var sawProgress = false;

      _rustoreStateSub?.cancel();
      _rustoreStateSub = rustore_update.RustoreUpdateClient.stateStream.listen(
        (state) {
          final status = state.installStatusValue;
          final err = state.installError;
          final progress = state.downloadProgress;
          _dbg(
            'RuStore state status=${state.installStatus}(${status.name}) '
            'errCode=${state.installErrorCode}(${err.name}) '
            'bytes=${state.bytesDownloaded}/${state.totalBytesToDownload} '
            'progress=$progress package=${state.packageName}',
          );

          if (status == rustore_update.InstallStatus.downloading ||
              status == rustore_update.InstallStatus.pending ||
              status == rustore_update.InstallStatus.installing) {
            sawProgress = true;
          }

          if (status == rustore_update.InstallStatus.downloaded) {
            sawProgress = true;
            if (!outcome.isCompleted) {
              outcome.complete(_RuStoreFlowOutcome.downloaded);
            }
            unawaited(_completeRuStoreFlexible(context));
          } else if (status == rustore_update.InstallStatus.failed) {
            if (!outcome.isCompleted) {
              outcome.complete(_RuStoreFlowOutcome.failed);
            }
          }
        },
        onError: (Object e, StackTrace st) {
          _dbg('RuStore stateStream error: $e');
          if (!outcome.isCompleted) {
            outcome.complete(_RuStoreFlowOutcome.failed);
          }
        },
      );

      _dbg('RuStore download() — ждём шит/подтверждение…');
      final download = await rustore_update.RustoreUpdateClient.download();
      _dbg(
        'RuStore download() returned code=${download.code} '
        '(OK=${rustore_update.ACTIVITY_RESULT_OK} '
        'CANCELED=${rustore_update.ACTIVITY_RESULT_CANCELED} '
        'NOT_FOUND=${rustore_update.ACTIVITY_RESULT_NOT_FOUND})',
      );

      if (download.code == rustore_update.ACTIVITY_RESULT_CANCELED) {
        _dbg('RuStore: user canceled sheet');
        _feedback(
          strings: sl<JsonStringsService>().text('appUpdateCanceled'),
          kind: AppFeedbackKind.warning,
        );
        return true;
      }
      if (download.code == rustore_update.ACTIVITY_RESULT_NOT_FOUND) {
        _dbg('RuStore: activity not found');
        return false;
      }

      _feedback(
        strings: sl<JsonStringsService>().text('appUpdateDownloading'),
        kind: AppFeedbackKind.success,
      );

      _dbg('RuStore: waiting stateStream (timeout 25s)…');
      final result = await Future.any<_RuStoreFlowOutcome>([
        outcome.future,
        Future<_RuStoreFlowOutcome>.delayed(
          const Duration(seconds: 25),
          () => _RuStoreFlowOutcome.timeout,
        ),
      ]);
      _dbg('RuStore wait result=$result sawProgress=$sawProgress');

      switch (result) {
        case _RuStoreFlowOutcome.downloaded:
          return true;
        case _RuStoreFlowOutcome.failed:
          return false;
        case _RuStoreFlowOutcome.timeout:
          if (sawProgress) {
            _dbg('RuStore: timeout but saw progress — считаем in-app живым');
            return true;
          }
          _dbg('RuStore: timeout without progress → fallback');
          return false;
      }
    } catch (e, st) {
      _dbg('RuStore in-app update failed: $e');
      AppLog.error(
        'RuStore in-app update failed',
        tag: 'AppUpdate',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  Future<void> _completeRuStoreFlexible(BuildContext context) async {
    _dbg('RuStore downloaded → ask install');
    final ctx = _dialogContext(context);
    if (ctx == null) {
      _dbg('RuStore complete: no dialog context');
      return;
    }
    final strings = sl<JsonStringsService>();
    final install = await showDialog<bool>(
      context: ctx,
      useRootNavigator: true,
      builder: (dialogCtx) => AlertDialog(
        title: Text(strings.text('appUpdateReadyTitle')),
        content: Text(strings.text('appUpdateReadyMessage')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(strings.text('appUpdateLater')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(strings.text('appUpdateInstallButton')),
          ),
        ],
      ),
    );
    _dbg('RuStore install dialog result=$install');
    if (install == true) {
      try {
        await rustore_update.RustoreUpdateClient.completeUpdateFlexible();
        _dbg('RuStore completeUpdateFlexible called');
      } catch (e) {
        _dbg('RuStore completeUpdateFlexible failed: $e');
      }
    }
  }

  Future<void> _openExternalUrl(String url) async {
    _dbg('openExternalUrl $url');
    final uri = Uri.parse(url);
    final ok = await canLaunchUrl(uri);
    _dbg('canLaunchUrl=$ok');
    if (ok) {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      _dbg('launchUrl result=$launched');
    }
  }

  void dispose() {
    _rustoreStateSub?.cancel();
    _playInstallSub?.cancel();
  }
}

enum _AndroidTargetStore { googlePlay, rustore }

enum _RuStoreFlowOutcome { downloaded, failed, timeout }

final class _UpdateCheckResult {
  const _UpdateCheckResult({
    required this.needed,
    required this.localVersion,
    required this.storeVersion,
  });

  final bool needed;
  final String localVersion;
  final String storeVersion;
}

final class _StoreVersionInfo {
  const _StoreVersionInfo({
    required this.store,
    this.versionName,
    this.versionCode,
  });

  final String store;
  final String? versionName;
  final int? versionCode;

  factory _StoreVersionInfo.fromJson(Map<String, dynamic> json) {
    final codeRaw = json['versionCode'];
    return _StoreVersionInfo(
      store: json['store']?.toString() ?? '',
      versionName: json['versionName']?.toString(),
      versionCode: codeRaw is num ? codeRaw.toInt() : int.tryParse('$codeRaw'),
    );
  }
}

final class _ServerApkProgress {
  const _ServerApkProgress({
    required this.received,
    required this.total,
    required this.verifying,
    this.connecting = false,
  });

  final int received;
  final int? total;
  final bool verifying;

  /// До первого байта / манифеста — диалог не «пустой».
  final bool connecting;
}
