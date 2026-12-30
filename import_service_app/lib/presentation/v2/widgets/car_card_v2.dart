import 'package:flutter/material.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/util/vin_display.dart';
import 'package:import_service_app/domain/entities/request_status.dart';
import 'package:import_service_app/presentation/helpers/request_status_labels.dart';
import 'package:import_service_app/presentation/models/demo_car.dart';
import 'package:import_service_app/presentation/v2/widgets/car_thumbnail_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:import_service_app/presentation/widgets/cards/request_rating_block.dart';

class CarCardV2 extends StatelessWidget {
  const CarCardV2({
    super.key,
    required this.car,
    required this.strings,
    this.photoUrl,
    this.onOpenDetails,
    this.onOpenChat,
  });

  final DemoCar car;
  final JsonStringsService strings;
  final String? photoUrl;
  final VoidCallback? onOpenDetails;
  final VoidCallback? onOpenChat;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    final accent = v2AccentForeground(theme.brightness);
    final radius = BorderRadius.circular(AppThemeV2.cardRadius);
    final showChat =
        onOpenChat != null &&
        requestChatAvailable(
          status: car.requestStatus,
          external1cId: car.external1cId,
          managerFullName: car.managerFullName,
          isArchivedOffline: car.isArchivedOffline,
        );
    final tone = car.hasPendingActions
        ? AppThemeV2StatusTone.danger
        : car.requestStatus == RequestStatus.delivered
        ? AppThemeV2StatusTone.success
        : AppThemeV2StatusTone.info;
    final chip = AppThemeV2.statusChipColors(tone, theme.brightness);
    final subType = car.statusSubTypeLabel?.trim() ?? '';
    final statusText = car.hasPendingActions
        ? car.pendingActionHints.join('\n')
        : subType.isEmpty
        ? car.statusLabel
        : subType;
    final updatedSummary = car.statusUpdateSummary?.trim() ?? '';
    final externalNumber = car.external1cId?.trim() ?? '';
    final number = strings.v2CarRequestNumber(
      externalNumber.isEmpty ? car.id : externalNumber,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: theme.brightness == Brightness.light
            ? const [
                BoxShadow(
                  color: Color(0x080E2338),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Material(
        color: palette.cardBackground,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: car.hasPendingActions
              ? const BorderSide(color: AppThemeV2.accentRed)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: onOpenDetails,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                number,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                              if (car.ownerFullName.trim().isNotEmpty)
                                Text(
                                  car.ownerFullName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              const SizedBox(height: 3),
                              Text(
                                car.displayCarLine,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                formatVinForList(car.vin),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        CarThumbnailV2(url: photoUrl),
                      ],
                    ),
                    if (car.isArchivedOffline)
                      Text(
                        strings.requestArchivedOffline(car.archivedByName),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.textSecondary,
                        ),
                      ),
                    const SizedBox(height: 8),
                    Divider(height: 1, color: palette.outline),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: chip.background,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 6,
                                ),
                                child: Text(
                                  statusText,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: chip.foreground,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (showChat)
                          IconButton(
                            onPressed: onOpenChat,
                            tooltip: car.hasUnreadChat
                                ? '${strings.requestCardGoToChat}: ${strings.requestCardNewMessageHint}'
                                : strings.requestCardGoToChat,
                            color: accent,
                            icon: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                const Icon(Icons.chat_bubble_outline_rounded),
                                if (car.hasUnreadChat)
                                  const Positioned(
                                    top: -2,
                                    right: -2,
                                    child: V2UnreadDot(),
                                  ),
                              ],
                            ),
                          ),
                        Icon(Icons.chevron_right, color: palette.textPrimary),
                      ],
                    ),
                    if (car.hasStatusUpdate && !car.hasPendingActions)
                      Text(
                        updatedSummary.isEmpty
                            ? strings.requestCardStatusUpdatedHint
                            : updatedSummary,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: accent,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (car.showRatingBlock)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: RequestRatingBlock(
                  requestId: car.id,
                  existingRating: car.clientRating,
                  existingComment: car.clientRatingComment,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
