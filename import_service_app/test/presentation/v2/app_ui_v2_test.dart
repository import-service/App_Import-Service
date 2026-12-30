import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/themes/app_theme.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/core/ui/app_ui_version.dart';
import 'package:import_service_app/domain/entities/car_list_item.dart';
import 'package:import_service_app/domain/entities/customs_request_file.dart';
import 'package:import_service_app/domain/entities/request_status.dart';
import 'package:import_service_app/presentation/models/demo_car.dart';
import 'package:import_service_app/presentation/v2/widgets/car_card_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/car_thumbnail_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final strings = JsonStringsService();
  setUpAll(() => strings.load(const Locale('ru')));

  test('v2 theme tokens and shared screen palettes', () {
    for (final theme in [AppThemeV2.light(), AppThemeV2.dark()]) {
      final palette = AppThemeV2.colors(theme.brightness);
      expect(theme.scaffoldBackgroundColor, palette.pageBackground);
      expect(theme.cardTheme.color, palette.cardBackground);
      expect(theme.textTheme.headlineLarge?.fontFamily, AppThemeV2.fontFamily);
      expect(theme.textTheme.headlineLarge?.fontSize, 30);
    }
    addTearDown(() => AppTheme.bindBrightness(Brightness.light));
    AppTheme.bindBrightness(Brightness.light);
    expect(
      AppTheme.pageBackground,
      AppUiVersion.isV2 ? const Color(0xFFF1F5F9) : const Color(0xFFF5F6F8),
    );
    AppTheme.bindBrightness(Brightness.dark);
    expect(
      AppTheme.cardBackground,
      AppUiVersion.isV2 ? const Color(0xFF19324A) : const Color(0xFF1E1E1E),
    );
  });

  test('search tolerates case and whitespace', () {
    expect(v2MatchesSearch('  MODEL  A ', ['Model A', null]), isTrue);
    expect(v2MatchesSearch('0123', ['Test vehicle', 'VIN0123']), isTrue);
    expect(v2MatchesSearch('missing', ['Test vehicle']), isFalse);
  });

  test('thumbnail uses a real car photo instead of a document or asset', () {
    const car = CarListItem(
      id: '12',
      ownerFullName: '',
      carMake: 'Test',
      carModel: 'Car',
      vin: '',
      status: RequestStatus.inProgress,
      vehiclePhotoUrls: ['assets/images/demo.png'],
      files: [
        CustomsRequestFile(
          docType: 'passport',
          fileUrl: 'https://example.com/document.png',
        ),
        CustomsRequestFile(
          docType: 'svh_car_photo_1',
          fileUrl: 'https://example.com/car.png',
          previewUrl: 'https://example.com/car-preview.png',
        ),
      ],
    );
    expect(carThumbnailUrlV2(car), 'https://example.com/car-preview.png');
    expect(carThumbnailUrlV2(car.copyWith(files: [])), isNull);
  });

  testWidgets(
    'car card shows pending action and keeps details and chat separate',
    (tester) async {
      var detailsTaps = 0;
      var chatTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeV2.dark(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: 320,
                child: CarCardV2(
                  car: DemoCar(
                    id: '10',
                    ownerFullName: 'Test Client',
                    carMake: 'Test',
                    carModel: 'Model',
                    vin: 'VIN123',
                    statusLabel: strings.carStatusInWork,
                    requestStatus: RequestStatus.inProgress,
                    external1cId: '42',
                    hasUnreadChat: true,
                    pendingActionHints: [strings.requestCardDocsActionHint],
                  ),
                  strings: strings,
                  onOpenDetails: () => detailsTaps++,
                  onOpenChat: () => chatTaps++,
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text(strings.v2CarRequestNumber('42')), findsOneWidget);
      expect(find.text(strings.requestCardDocsActionHint), findsOneWidget);
      expect(find.byIcon(Icons.directions_car_outlined), findsOneWidget);
      expect(find.byType(V2UnreadDot), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded));
      expect(chatTaps, 1);
      expect(detailsTaps, 0);
      await tester.tap(find.text('Test Model'));
      expect(detailsTaps, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
