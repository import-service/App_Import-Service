// Web-only file picker (admin is Flutter Web).
// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:async';
import 'dart:html' as html;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:import_service_admin/core/di/injection_container.dart';
import 'package:import_service_admin/core/theme/app_theme.dart';
import 'package:import_service_admin/core/ui/server_error_ui.dart';
import 'package:import_service_admin/core/error/exceptions.dart';
import 'package:import_service_admin/data/datasources/remote/android_apk_remote_data_source.dart';
import 'package:import_service_admin/data/datasources/remote/store_versions_remote_data_source.dart';
import 'package:import_service_admin/domain/repositories/customs_requests_repository.dart';
import 'package:import_service_admin/domain/repositories/organizations_repository.dart';
import 'package:import_service_admin/presentation/widgets/apk_release_history_tile.dart';
import 'package:url_launcher/url_launcher.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int? _requestsTotal;
  int? _newCount;
  int? _orgsTotal;
  String? _error;
  List<Map<String, dynamic>> _storeVersions = const [];
  String? _storeVersionsError;
  bool _scanningStores = false;
  Map<String, dynamic>? _apkStatus;
  String? _apkError;
  bool _uploadingApk = false;
  bool _verifyingApk = false;
  final _apkVersionCtrl = TextEditingController();
  final _apkChangelogCtrl = TextEditingController();
  Uint8List? _apkBytes;
  String? _apkFileName;
  String? _apkVerifyResult;
  Map<String, dynamic>? _apkV2Status;
  String? _apkV2Error;
  bool _loadingApkV2 = false;
  bool _uploadingApkV2 = false;
  bool _verifyingApkV2 = false;
  String? _apkV2VerifyResult;
  final _apkV2VersionCtrl = TextEditingController();
  final _apkV2BuildCtrl = TextEditingController();
  final _apkV2ChangelogCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _apkVersionCtrl.dispose();
    _apkChangelogCtrl.dispose();
    _apkV2VersionCtrl.dispose();
    _apkV2BuildCtrl.dispose();
    _apkV2ChangelogCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _requestsTotal = null;
      _newCount = null;
      _orgsTotal = null;
      _storeVersionsError = null;
      _apkError = null;
    });
    unawaited(_loadApkV2());
    try {
      final all = await sl<CustomsRequestsRepository>().listRequests(
        limit: 200,
      );
      final newList = await sl<CustomsRequestsRepository>().listRequests(
        limit: 1,
        status: 'new',
      );
      final orgs = await sl<OrganizationsRepository>().list(limit: 1);
      List<Map<String, dynamic>> stores = const [];
      String? storesErr;
      try {
        stores = await sl<StoreVersionsRemoteDataSource>().fetchLatest();
      } catch (e) {
        storesErr = e is ServerException ? e.message : e.toString();
      }
      Map<String, dynamic>? apk;
      String? apkErr;
      try {
        apk = await sl<AndroidApkRemoteDataSource>().fetchStatus();
      } catch (e) {
        apkErr = e is ServerException ? e.message : e.toString();
      }
      if (!mounted) return;
      setState(() {
        _requestsTotal = all.total;
        _newCount = newList.total;
        _orgsTotal = orgs.total;
        _storeVersions = stores;
        _storeVersionsError = storesErr;
        _apkStatus = apk;
        _apkError = apkErr;
      });
    } catch (e) {
      if (!mounted) return;
      if (shouldHideErrorForAuth(e)) return;
      setState(() {
        _error = e is ServerException ? e.message : e.toString();
      });
    }
  }

  Future<void> _loadApkV2() async {
    if (_loadingApkV2 || _uploadingApkV2 || _verifyingApkV2) return;
    setState(() {
      _loadingApkV2 = true;
      _apkV2Error = null;
    });
    try {
      final status = await sl<AndroidApkRemoteDataSource>().fetchStatus(
        channel: 'v2',
      );
      if (!mounted) return;
      setState(() => _apkV2Status = status);
    } catch (e) {
      if (!mounted || shouldHideErrorForAuth(e)) return;
      setState(
        () => _apkV2Error = e is ServerException ? e.message : e.toString(),
      );
    } finally {
      if (mounted) setState(() => _loadingApkV2 = false);
    }
  }

  Future<void> _pickApk() async {
    if (_uploadingApk) return;
    final file = await _pickApkFile();
    if (!mounted || file == null) return;
    setState(() {
      _apkBytes = file.bytes;
      _apkFileName = file.name;
    });
    await _showPublishApkDialog();
  }

  Future<({String name, Uint8List bytes})?> _pickApkFile() async {
    final input = html.FileUploadInputElement()
      ..accept = '.apk,application/vnd.android.package-archive';
    final selected = Future.any([
      input.onChange.first,
      input.on['cancel'].first,
    ]);
    input.click();
    await selected;
    final files = input.files;
    if (files == null || files.isEmpty) return null;
    final file = files.first;
    final reader = html.FileReader();
    reader.readAsArrayBuffer(file);
    await reader.onLoad.first;
    final raw = reader.result;
    late Uint8List bytes;
    if (raw is ByteBuffer) {
      bytes = raw.asUint8List();
    } else if (raw is Uint8List) {
      bytes = raw;
    } else {
      return null;
    }
    return (name: file.name, bytes: bytes);
  }

  /// Версия только в модалке после выбора файла — не на дашборде.
  Future<void> _showPublishApkDialog() async {
    if (_apkBytes == null || _apkFileName == null) return;
    final published = _apkStatus?['versionName']?.toString().trim();
    _apkVersionCtrl.text = (published != null && published.isNotEmpty)
        ? published
        : '';
    _apkChangelogCtrl.text = '';
    final fileName = _apkFileName!;
    final sizeMb = (_apkBytes!.length / (1024 * 1024)).toStringAsFixed(1);
    String? dialogError;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: !_uploadingApk,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final build = _buildFromVersion(_apkVersionCtrl.text);
            return AlertDialog(
              title: const Text('Публикация APK'),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Файл: $fileName ($sizeMb МБ)'),
                      const Gap(16),
                      TextField(
                        controller: _apkVersionCtrl,
                        enabled: !_uploadingApk,
                        autofocus: true,
                        decoration: InputDecoration(
                          labelText: 'Версия',
                          hintText: '1.0.54',
                          helperText: build == null
                              ? 'Формат X.Y.Z — билд = последние цифры'
                              : 'Билд: $build',
                          border: const OutlineInputBorder(),
                          errorText: dialogError,
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onChanged: (_) =>
                            setDialogState(() => dialogError = null),
                      ),
                      const Gap(12),
                      TextField(
                        controller: _apkChangelogCtrl,
                        enabled: !_uploadingApk,
                        maxLines: 6,
                        decoration: const InputDecoration(
                          labelText: 'Что изменилось',
                          hintText: '• пункт 1\n• пункт 2\n• пункт 3',
                          border: OutlineInputBorder(),
                          alignLabelWithHint: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _uploadingApk
                      ? null
                      : () => Navigator.of(ctx).pop(false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: _uploadingApk
                      ? null
                      : () {
                          final code = _buildFromVersion(_apkVersionCtrl.text);
                          if (code == null) {
                            setDialogState(() {
                              dialogError = 'Укажите версию вида 1.0.54';
                            });
                            return;
                          }
                          if (_apkChangelogCtrl.text.trim().isEmpty) {
                            setDialogState(() {
                              dialogError =
                                  'Укажите, что изменилось в этой версии';
                            });
                            return;
                          }
                          Navigator.of(ctx).pop(true);
                        },
                  child: _uploadingApk
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Опубликовать'),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed != true) {
      if (mounted) {
        setState(() {
          _apkBytes = null;
          _apkFileName = null;
        });
      }
      return;
    }
    await _uploadApk();
  }

  String _fmtMb(Object? bytes) {
    final n = bytes is num ? bytes.toDouble() : double.tryParse('$bytes');
    if (n == null || n <= 0) return '—';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse('$v');
  }

  String _apkStatusText(Map<String, dynamic>? status) {
    if (status == null) return 'Статус неизвестен';
    if (status['available'] != true) return 'APK ещё не загружен';
    final code = status['versionCode'];
    final name = status['versionName'];
    final updated = status['updatedAt'];
    final size = status['sizeBytes'] ?? status['fileSizeBytes'];
    final sizeMatches = status['sizeMatches'];
    final sha = status['sha256']?.toString() ?? '';
    final shaShort = sha.length > 12 ? '${sha.substring(0, 12)}…' : sha;
    final sizeLine = sizeMatches == false
        ? 'Размер: ${_fmtMb(size)} ⚠ не совпадает с файлом на диске'
        : 'Размер: ${_fmtMb(size)}';
    final changelog = status['changelog']?.toString().trim() ?? '';
    return 'Опубликован: ${name ?? '—'}'
        '${code != null ? ' (build $code)' : ''}'
        '\n$sizeLine'
        '${shaShort.isNotEmpty ? '\nSHA256: $shaShort' : ''}'
        '${updated != null ? '\n$updated' : ''}'
        '${changelog.isNotEmpty ? '\n\nЧто изменилось:\n$changelog' : ''}';
  }

  List<Map<String, dynamic>> _apkHistoryRows(Map<String, dynamic>? status) {
    final raw = status?['history'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// На дашборде только 2 последних билда.
  List<Map<String, dynamic>> _apkHistoryPreviewRows() {
    final all = _apkHistoryRows(_apkStatus);
    if (all.length <= 2) return all;
    return all.take(2).toList(growable: false);
  }

  /// Билд из хвоста версии: 1.0.53 → 53.
  int? _buildFromVersion(String raw) {
    final name = raw.trim();
    final re = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');
    final m = re.firstMatch(name);
    if (m == null) return null;
    final code = int.tryParse(m.group(3)!);
    if (code == null || code < 1) return null;
    return code;
  }

  Future<void> _verifyApkOnServer() async {
    if (_verifyingApk) return;
    setState(() {
      _verifyingApk = true;
      _apkVerifyResult = null;
    });
    try {
      final result = await sl<AndroidApkRemoteDataSource>().verify();
      if (!mounted) return;
      final ok = result['ok'] == true;
      final msg = ok
          ? 'Проверка OK: ${_fmtMb(result['sizeBytes'])}, '
                'sha совпадает, ZIP magic OK'
          : 'Проверка FAIL: sizeMatches=${result['sizeMatches']}, '
                'shaMatches=${result['shaMatches']}, '
                'zipMagicOk=${result['zipMagicOk']} '
                '(файл ${_fmtMb(result['sizeBytes'])}, '
                'манифест ${_fmtMb(result['manifestSizeBytes'])})';
      setState(() {
        _apkVerifyResult = msg;
        if (result['available'] == true) {
          _apkStatus = {
            ...?_apkStatus,
            'available': true,
            'versionCode': result['versionCode'],
            'versionName': result['versionName'],
            'sizeBytes': result['sizeBytes'],
            'fileSizeBytes': result['sizeBytes'],
            'sizeMatches': result['sizeMatches'],
            'sha256': result['sha256'],
            'updatedAt': result['updatedAt'],
            'apkUrl': result['apkUrl'],
          };
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      final msg = e is ServerException ? e.message : 'Не удалось проверить APK';
      setState(() => _apkVerifyResult = msg);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _verifyingApk = false);
    }
  }

  Future<void> _uploadApk() async {
    final versionName = _apkVersionCtrl.text.trim();
    final code = _buildFromVersion(versionName);
    if (code == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Укажите версию вида 1.0.53 (билд = последние цифры)'),
        ),
      );
      return;
    }
    if (_apkBytes == null || _apkBytes!.isEmpty || _apkFileName == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Выберите APK файл')));
      return;
    }
    final localSize = _apkBytes!.length;
    setState(() {
      _uploadingApk = true;
      _apkVerifyResult = null;
    });
    try {
      final result = await sl<AndroidApkRemoteDataSource>().upload(
        fileBytes: _apkBytes!,
        fileName: _apkFileName!,
        versionName: versionName,
        changelog: _apkChangelogCtrl.text.trim(),
      );
      if (!mounted) return;
      final remoteSize = _asInt(result['sizeBytes']);
      final sizeOk = remoteSize == localSize;
      final verify = await sl<AndroidApkRemoteDataSource>().verify();
      if (!mounted) return;
      final integrityOk = verify['ok'] == true;
      final msg = !sizeOk
          ? 'ОШИБКА: локальный размер ${_fmtMb(localSize)} ≠ на сервере ${_fmtMb(remoteSize)}'
          : !integrityOk
          ? 'ОШИБКА после выкладки: проверка sha/размера не прошла'
          : 'APK опубликован: $versionName (build $code), ${_fmtMb(localSize)}, проверка OK';
      setState(() {
        _apkStatus = result;
        _apkBytes = null;
        _apkFileName = null;
        _apkVerifyResult = msg;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is ServerException ? e.message : 'Не удалось загрузить APK',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _uploadingApk = false);
    }
  }

  Future<void> _pickApkV2() async {
    final file = await _pickApkFile();
    if (!mounted || file == null || _uploadingApkV2 || _verifyingApkV2) return;
    _apkV2VersionCtrl.text = _apkV2Status?['versionName']?.toString() ?? '';
    _apkV2BuildCtrl.clear();
    _apkV2ChangelogCtrl.clear();
    final formKey = GlobalKey<FormState>();
    final metadata =
        await showDialog<({String versionName, int build, String changelog})>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Публикация APK v2'),
            content: SingleChildScrollView(
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('${file.name} · ${_fmtMb(file.bytes.length)}'),
                    const Gap(12),
                    TextFormField(
                      controller: _apkV2VersionCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Версия (например 2.0.0)',
                      ),
                      validator: (value) =>
                          RegExp(
                            r'^\d+\.\d+\.\d+$',
                          ).hasMatch(value?.trim() ?? '')
                          ? null
                          : 'Укажите версию вида 2.0.0',
                    ),
                    const Gap(8),
                    TextFormField(
                      controller: _apkV2BuildCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Build / versionCode (например 200)',
                      ),
                      validator: (value) =>
                          (int.tryParse(value?.trim() ?? '', radix: 10) ?? 0) >=
                              1
                          ? null
                          : 'Укажите целый build ≥ 1',
                    ),
                    const Gap(8),
                    TextFormField(
                      controller: _apkV2ChangelogCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Что изменилось (необязательно)',
                      ),
                      maxLines: 4,
                      maxLength: 4000,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () {
                  if (!formKey.currentState!.validate()) return;
                  Navigator.of(ctx).pop((
                    versionName: _apkV2VersionCtrl.text.trim(),
                    build: int.parse(_apkV2BuildCtrl.text.trim(), radix: 10),
                    changelog: _apkV2ChangelogCtrl.text.trim(),
                  ));
                },
                child: const Text('Опубликовать'),
              ),
            ],
          ),
        );
    if (!mounted || metadata == null) return;
    setState(() {
      _uploadingApkV2 = true;
      _apkV2Error = null;
      _apkV2VerifyResult = null;
    });
    try {
      final status = await sl<AndroidApkRemoteDataSource>().upload(
        channel: 'v2',
        fileBytes: file.bytes,
        fileName: file.name,
        versionName: metadata.versionName,
        versionCode: metadata.build,
        changelog: metadata.changelog,
      );
      if (!mounted) return;
      setState(() => _apkV2Status = status);
      await _verifyApkV2OnServer(expectedSize: file.bytes.length);
    } catch (e) {
      if (!mounted || shouldHideErrorForAuth(e)) return;
      setState(
        () => _apkV2Error = e is ServerException
            ? e.message
            : 'Не удалось загрузить APK v2',
      );
    } finally {
      if (mounted) setState(() => _uploadingApkV2 = false);
    }
  }

  Future<void> _verifyApkV2OnServer({int? expectedSize}) async {
    if (_verifyingApkV2) return;
    setState(() {
      _verifyingApkV2 = true;
      _apkV2VerifyResult = null;
    });
    try {
      final result = await sl<AndroidApkRemoteDataSource>().verify(
        channel: 'v2',
      );
      if (!mounted) return;
      final size = _asInt(result['sizeBytes']);
      final available = result['available'] == true;
      final String message;
      if (!available) {
        message = 'Проверка FAIL: APK v2 не найден';
      } else if (expectedSize != null && size != expectedSize) {
        message =
            'Проверка FAIL: локальный размер ${_fmtMb(expectedSize)} '
            '≠ на сервере ${_fmtMb(size)}';
      } else if (result['ok'] == true) {
        message = 'Проверка OK: ${_fmtMb(size)}, sha совпадает, ZIP magic OK';
      } else {
        message =
            'Проверка FAIL: sizeMatches=${result['sizeMatches']}, '
            'shaMatches=${result['shaMatches']}, zipMagicOk=${result['zipMagicOk']}';
      }
      setState(() {
        _apkV2VerifyResult = message;
        _apkV2Status = {
          ...?_apkV2Status,
          'available': available,
          if (available) ...{
            'sizeMatches': result['sizeMatches'],
            'fileSizeBytes': size,
          },
        };
      });
    } catch (e) {
      if (!mounted || shouldHideErrorForAuth(e)) return;
      final message = e is ServerException
          ? e.message
          : 'Не удалось проверить APK v2';
      setState(() => _apkV2VerifyResult = 'Проверка FAIL: $message');
    } finally {
      if (mounted) setState(() => _verifyingApkV2 = false);
    }
  }

  Widget _buildApkV2Section() {
    final available = _apkV2Status?['available'] == true;
    final url =
        _apkV2Status?['apkUrl']?.toString() ??
        'https://app.import-service.su/api/app/android-apk/v2/download';
    final history = _apkHistoryRows(_apkV2Status).take(2).toList();
    final theme = Theme.of(context);
    final result = _apkV2VerifyResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'APK v2 на сервере (тест дизайна)',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const Gap(12),
        if (_apkV2Error != null)
          Text(
            _apkV2Error!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppTheme.accentRed,
            ),
          ),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFFE0E0E0)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _loadingApkV2
                      ? 'Загрузка статуса…'
                      : _apkStatusText(_apkV2Status),
                ),
                if (result != null) ...[
                  const Gap(8),
                  Text(
                    result,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: result.startsWith('Проверка OK')
                          ? const Color(0xFF2E7D32)
                          : AppTheme.accentRed,
                    ),
                  ),
                ],
                const Gap(12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed:
                          _loadingApkV2 || _uploadingApkV2 || _verifyingApkV2
                          ? null
                          : _pickApkV2,
                      icon: const Icon(Icons.attach_file),
                      label: Text(
                        _uploadingApkV2 ? 'Публикация…' : 'Выбрать APK v2',
                      ),
                    ),
                    if (available) ...[
                      OutlinedButton.icon(
                        onPressed: () => launchUrl(
                          Uri.parse(url),
                          mode: LaunchMode.externalApplication,
                        ),
                        icon: const Icon(Icons.download),
                        label: const Text('Скачать APK v2'),
                      ),
                      OutlinedButton.icon(
                        onPressed:
                            _loadingApkV2 || _uploadingApkV2 || _verifyingApkV2
                            ? null
                            : _verifyApkV2OnServer,
                        icon: const Icon(Icons.verified_outlined),
                        label: Text(
                          _verifyingApkV2
                              ? 'Проверка…'
                              : 'Проверить на сервере',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Ссылка на APK v2 скопирована'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.link),
                        label: const Text('Скопировать ссылку'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        if (history.isNotEmpty) ...[
          const Gap(16),
          Row(
            children: [
              Text(
                'Последние выкладки v2',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () =>
                    context.push('/dashboard/apk-history?channel=v2'),
                child: const Text('История'),
              ),
            ],
          ),
          const Gap(8),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFE0E0E0)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  for (var i = 0; i < history.length; i++) ...[
                    if (i > 0) const Divider(height: 20),
                    ApkReleaseHistoryTile(row: history[i]),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _scanStores() async {
    if (_scanningStores) return;
    setState(() => _scanningStores = true);
    try {
      final stores = await sl<StoreVersionsRemoteDataSource>().scanNow();
      if (!mounted) return;
      setState(() {
        _storeVersions = stores;
        _storeVersionsError = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сканирование сторов завершено')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is ServerException ? e.message : 'Не удалось сканировать сторы',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _scanningStores = false);
    }
  }

  void _goRequests({String? status}) {
    if (status != null && status.isNotEmpty) {
      context.go('/requests?status=${Uri.encodeQueryComponent(status)}');
    } else {
      context.go('/requests');
    }
  }

  void _goOrganizations() {
    context.go('/organizations');
  }

  String _storeLabel(String store) {
    switch (store) {
      case 'google_play':
        return 'Google Play';
      case 'rustore':
        return 'RuStore';
      case 'app_store':
        return 'App Store';
      default:
        return store;
    }
  }

  String _formatStoreVersion(Map<String, dynamic> row) {
    final name = row['versionName']?.toString();
    final code = row['versionCode'];
    if (name != null && name.isNotEmpty) {
      if (code != null) return '$name (build $code)';
      return name;
    }
    if (code != null) return 'build $code';
    return '—';
  }

  String _formatStoreMeta(Map<String, dynamic> row) {
    final status = row['status']?.toString() ?? '';
    if (status == 'error') {
      return row['errorMessage']?.toString() ?? 'ошибка';
    }
    final source = row['scanSource']?.toString().trim();
    final scanned = row['scannedAt']?.toString() ?? '—';
    if (source != null && source.isNotEmpty) {
      return '$source · $scanned';
    }
    return scanned;
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const Gap(12),
            FilledButton(onPressed: _load, child: const Text('Повторить')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Обзор',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final uri = Uri.parse('https://app.import-service.su/docs');
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                },
                icon: const Icon(Icons.menu_book_outlined, size: 18),
                label: const Text('Документация API'),
              ),
            ],
          ),
          const Gap(20),
          Wrap(
            spacing: 16,
            runSpacing: 16,
            children: [
              _StatCard(
                title: 'Заявки',
                value: _requestsTotal?.toString() ?? '…',
                icon: Icons.assignment_outlined,
                color: AppTheme.primaryBlue,
                onTap: () => _goRequests(),
              ),
              _StatCard(
                title: 'Статус new',
                value: _newCount?.toString() ?? '…',
                subtitle: 'можно отправить в 1С',
                icon: Icons.upload_outlined,
                color: AppTheme.accentRed,
                onTap: () => _goRequests(status: 'new'),
              ),
              _StatCard(
                title: 'Организации',
                value: _orgsTotal?.toString() ?? '…',
                icon: Icons.business_outlined,
                color: const Color(0xFF2E7D32),
                onTap: _goOrganizations,
              ),
            ],
          ),
          const Gap(28),
          Text(
            'APK на сервере',
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const Gap(12),
          if (_apkError != null)
            Text(
              _apkError!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.accentRed),
            ),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFE0E0E0)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(_apkStatusText(_apkStatus)),
                  if (_apkVerifyResult != null) ...[
                    const Gap(8),
                    Text(
                      _apkVerifyResult!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color:
                            _apkVerifyResult!.startsWith('ОШИБКА') ||
                                _apkVerifyResult!.startsWith('Проверка FAIL')
                            ? AppTheme.accentRed
                            : const Color(0xFF2E7D32),
                      ),
                    ),
                  ],
                  const Gap(12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _uploadingApk ? null : _pickApk,
                        icon: _uploadingApk
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.attach_file),
                        label: Text(
                          _uploadingApk ? 'Публикация…' : 'Выбрать APK',
                        ),
                      ),
                      if (_apkStatus != null &&
                          _apkStatus!['available'] == true)
                        OutlinedButton.icon(
                          onPressed: (_uploadingApk || _verifyingApk)
                              ? null
                              : _verifyApkOnServer,
                          icon: _verifyingApk
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.verified_outlined),
                          label: const Text('Проверить на сервере'),
                        ),
                      if (_apkStatus != null &&
                          _apkStatus!['available'] == true)
                        OutlinedButton.icon(
                          onPressed: () async {
                            final url =
                                _apkStatus!['apkUrl']?.toString() ??
                                'https://app.import-service.su/api/app/android-apk/download';
                            await Clipboard.setData(ClipboardData(text: url));
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Ссылка на APK скопирована'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.link),
                          label: const Text('Скопировать ссылку'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_apkHistoryRows(_apkStatus).isNotEmpty) ...[
            const Gap(16),
            Row(
              children: [
                Text(
                  'Последние выкладки',
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => context.push('/dashboard/apk-history'),
                  child: const Text('История'),
                ),
              ],
            ),
            const Gap(8),
            Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFFE0E0E0)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    for (
                      var i = 0;
                      i < _apkHistoryPreviewRows().length;
                      i++
                    ) ...[
                      if (i > 0) const Divider(height: 20),
                      ApkReleaseHistoryTile(row: _apkHistoryPreviewRows()[i]),
                    ],
                  ],
                ),
              ),
            ),
          ],
          const Gap(28),
          _buildApkV2Section(),
          const Gap(28),
          Row(
            children: [
              Text(
                'Версии в сторах',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: _scanningStores ? null : _scanStores,
                icon: _scanningStores
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 18),
                label: const Text('Сканировать'),
              ),
            ],
          ),
          const Gap(12),
          if (_storeVersionsError != null)
            Text(
              _storeVersionsError!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.accentRed),
            ),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFE0E0E0)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  if (_storeVersions.isEmpty)
                    const Text('Нет данных — запустите сканирование')
                  else
                    for (final row in _storeVersions)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                _storeLabel(row['store']?.toString() ?? ''),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                _formatStoreVersion(row),
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                _formatStoreMeta(row),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    this.subtitle,
    this.onTap,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 220,
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFFE0E0E0)),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: color, size: 28),
                const Gap(12),
                Text(
                  value,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
                const Gap(4),
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                if (subtitle != null) ...[
                  const Gap(4),
                  Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
