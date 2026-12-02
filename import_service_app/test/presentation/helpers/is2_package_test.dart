import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/data/models/registration_request_model.dart';
import 'package:import_service_app/data/models/request_form_model.dart';
import 'package:import_service_app/domain/entities/car_list_item.dart';
import 'package:import_service_app/domain/entities/request_status.dart';
import 'package:import_service_app/presentation/helpers/request_detail_pending_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late JsonStringsService strings;
  setUpAll(() async {
    strings = JsonStringsService();
    await strings.load(const Locale('ru'));
  });

  group('originalsSendDate (IS-2)', () {
    test('due: сегодня/вчера/послезавтра → true; +3 дня → false', () {
      final now = DateTime.now();
      String fmt(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      expect(originalsSendDateIsDue(fmt(now)), isTrue);
      expect(
        originalsSendDateIsDue(fmt(now.add(const Duration(days: 2)))),
        isTrue,
      );
      expect(
        originalsSendDateIsDue(fmt(now.add(const Duration(days: 3)))),
        isFalse,
      );
      expect(originalsSendDateIsDue(null), isFalse);
      expect(originalsSendDateIsDue(''), isFalse);
      expect(originalsSendDateIsDue('мусор'), isFalse);
    });

    test('ui format yyyy-mm-dd → dd.mm.yyyy', () {
      expect(originalsSendDateUi('2026-12-20'), '20.12.2026');
      expect(originalsSendDateUi('битое'), 'битое');
    });

    test('urgent hints: горящая дата даёт напоминалку, далёкая — нет', () {
      final now = DateTime.now();
      final soon =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final item = CarListItem(
        id: '1',
        ownerFullName: 'T',
        carMake: 'A',
        carModel: 'B',
        vin: 'V',
        status: RequestStatus.inProgress,
        originalsSendDate: soon,
      );
      final hints = requestDetailUrgentActionHints(item, strings);
      expect(hints.any((h) => h.contains('оригиналы')), isTrue);

      final far = DateTime.now().add(const Duration(days: 10));
      final item2 = CarListItem(
        id: '1',
        ownerFullName: 'T',
        carMake: 'A',
        carModel: 'B',
        vin: 'V',
        status: RequestStatus.inProgress,
        originalsSendDate:
            '${far.year}-${far.month.toString().padLeft(2, '0')}-${far.day.toString().padLeft(2, '0')}',
      );
      expect(
        requestDetailUrgentActionHints(
          item2,
          strings,
        ).any((h) => h.contains('оригиналы')),
        isFalse,
      );
    });

    test('CarListItem json roundtrip originalsSendDate', () {
      final item = CarListItem(
        id: '7',
        ownerFullName: 'T',
        carMake: 'A',
        carModel: 'B',
        vin: 'V',
        status: RequestStatus.inProgress,
        originalsSendDate: '2026-12-20',
      );
      final restored = CarListItem.fromJson(item.toJson());
      expect(restored.originalsSendDate, '2026-12-20');
      // snake_case с сервера
      final fromApi = CarListItem.fromJson({
        'id': 7,
        'status': 'in_progress',
        'originals_send_date': '2026-12-20',
      });
      expect(fromApi.originalsSendDate, '2026-12-20');
    });
  });

  group('previousImportNote (IS-2)', () {
    test('model: note/flag сериализуются, wasInRussia выводится', () {
      final form = RequestFormModel(
        organizationType: OrganizationType.ooo,
        companyName: '',
        companyInn: '',
        companyEmail: '',
        companyPhone: '',
        personFullName: '',
        personPhone: '',
        personSnils: '',
        personInn: '',
        carBrand: '',
        carModel: '',
        vin: '',
        hasSunroof: false,
        hasAllWheelDrive: false,
        importedLast12Months: true,
        previousImportNote: 'Toyota Crown',
        comment: '',
      );
      expect(form.wasInRussiaLast12Months, isTrue);
      final restored = RequestFormModel.fromJson(form.toJson());
      expect(restored.importedLast12Months, isTrue);
      expect(restored.previousImportNote, 'Toyota Crown');
    });

    test('model: note без флага тоже считается ввозом; пустое — нет', () {
      RequestFormModel base({
        bool flag = false,
        String note = '',
        List<String> dates = const [],
      }) => RequestFormModel(
        organizationType: OrganizationType.ooo,
        companyName: '',
        companyInn: '',
        companyEmail: '',
        companyPhone: '',
        personFullName: '',
        personPhone: '',
        personSnils: '',
        personInn: '',
        carBrand: '',
        carModel: '',
        vin: '',
        hasSunroof: false,
        hasAllWheelDrive: false,
        importedLast12Months: flag,
        previousImportNote: note,
        previousImportDates: dates,
        comment: '',
      );
      expect(base(note: 'BMW X5').wasInRussiaLast12Months, isTrue);
      expect(base().wasInRussiaLast12Months, isFalse);
      // легаси-даты из старых черновиков
      expect(base(dates: const ['2024-01-01']).wasInRussiaLast12Months, isTrue);
    });
  });
}
