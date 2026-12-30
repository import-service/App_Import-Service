import 'package:dio/dio.dart';
import 'package:import_service_admin/core/error/error_handler.dart';
import 'package:import_service_admin/core/error/exceptions.dart';

class AndroidApkRemoteDataSource {
  AndroidApkRemoteDataSource(this._dio);

  final Dio _dio;

  String _prefix(String channel) =>
      channel == 'v2' ? 'admin/android-apk/v2' : 'admin/android-apk';

  Future<Map<String, dynamic>> fetchStatus({String channel = 'v1'}) async {
    try {
      final response = await _dio.get<dynamic>(_prefix(channel));
      final data = response.data;
      if (data is! Map) {
        throw const UnknownServerException('Некорректный ответ android-apk');
      }
      return data.map((k, v) => MapEntry(k.toString(), v));
    } on DioException catch (e) {
      throw ErrorHandler.handle(e);
    }
  }

  Future<Map<String, dynamic>> upload({
    required List<int> fileBytes,
    required String fileName,
    required String versionName,
    String changelog = '',
    String channel = 'v1',
    int? versionCode,
  }) async {
    try {
      final form = FormData.fromMap(<String, dynamic>{
        'versionName': versionName.trim(),
        if (versionCode != null) 'versionCode': versionCode.toString(),
        if (changelog.trim().isNotEmpty) 'changelog': changelog.trim(),
        'file': MultipartFile.fromBytes(fileBytes, filename: fileName),
      });
      final response = await _dio.post<dynamic>(
        _prefix(channel),
        data: form,
        options: Options(
          sendTimeout: const Duration(minutes: 10),
          receiveTimeout: const Duration(minutes: 10),
        ),
      );
      final data = response.data;
      if (data is! Map) {
        throw const UnknownServerException('Некорректный ответ загрузки APK');
      }
      return data.map((k, v) => MapEntry(k.toString(), v));
    } on DioException catch (e) {
      throw ErrorHandler.handle(e);
    }
  }

  /// Полная проверка файла на диске (размер + sha256).
  Future<Map<String, dynamic>> verify({String channel = 'v1'}) async {
    try {
      final response = await _dio.get<dynamic>('${_prefix(channel)}/verify');
      final data = response.data;
      if (data is! Map) {
        throw const UnknownServerException('Некорректный ответ verify APK');
      }
      return data.map((k, v) => MapEntry(k.toString(), v));
    } on DioException catch (e) {
      throw ErrorHandler.handle(e);
    }
  }
}
