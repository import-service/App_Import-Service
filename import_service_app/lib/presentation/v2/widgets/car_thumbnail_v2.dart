import 'package:flutter/material.dart';
import 'package:import_service_app/core/auth/auth_session_controller.dart';
import 'package:import_service_app/core/constants/api_config.dart';
import 'package:import_service_app/core/constants/customs_catalog.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/domain/entities/car_list_item.dart';
import 'package:import_service_app/presentation/helpers/request_file_preview_helper.dart';

String? carThumbnailUrlV2(CarListItem car) {
  for (final raw in [
    ...car.files
        .where((file) => isSvhCarGalleryDocType(file.docType))
        .map((file) => file.displayImageUrl),
    ...car.vehiclePhotoUrls,
  ].whereType<String>()) {
    final value = raw.trim();
    if (value.isEmpty || value.startsWith('assets/')) continue;
    if (Uri.tryParse(value) == null) continue;
    final url = resolveApiAbsoluteUrl(value);
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'https' || uri.scheme == 'http')) {
      return url;
    }
  }
  return null;
}

class CarThumbnailV2 extends StatelessWidget {
  const CarThumbnailV2({
    super.key,
    this.url,
    this.width = 96,
    this.height = 64,
  });

  final String? url;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeV2.colors(Theme.of(context).brightness);
    final fallback = ColoredBox(
      color: palette.pageBackground,
      child: Center(
        child: Icon(
          Icons.directions_car_outlined,
          color: palette.textSecondary,
        ),
      ),
    );
    final uri = Uri.tryParse(url ?? '');
    final remote =
        uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'https' || uri.scheme == 'http');
    final api = Uri.parse(ApiConfig.baseUrl.trim());
    final sameOrigin =
        remote &&
        uri.scheme == api.scheme &&
        uri.host == api.host &&
        uri.port == api.port;
    final token = sameOrigin ? sl<AuthSessionController>().accessToken : null;
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppThemeV2.inputRadius),
        child: remote
            ? Image.network(
                uri.toString(),
                headers: token == null
                    ? null
                    : {'Authorization': 'Bearer $token'},
                cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                frameBuilder: (context, child, frame, synchronous) =>
                    synchronous || frame != null ? child : fallback,
                errorBuilder: (context, error, stackTrace) => fallback,
              )
            : fallback,
      ),
    );
  }
}
