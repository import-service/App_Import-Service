import 'package:flutter_test/flutter_test.dart';
import 'package:import_service_app/core/app_update/version_compare.dart';

void main() {
  group('VersionCompare.isOlder', () {
    test('equal versions are not older', () {
      expect(VersionCompare.isOlder('2.0.2', '2.0.2'), isFalse);
    });

    test('equal major/minor with missing patch is not older', () {
      expect(VersionCompare.isOlder('2.0', '2.0.0'), isFalse);
    });

    test('patch bump detected', () {
      expect(VersionCompare.isOlder('2.0.1', '2.0.2'), isTrue);
    });

    test('major bump detected', () {
      expect(VersionCompare.isOlder('1.0.66', '2.0.2'), isTrue);
    });

    test('local newer than store is not older', () {
      expect(VersionCompare.isOlder('2.0.3', '2.0.2'), isFalse);
    });

    test('minor bump detected', () {
      expect(VersionCompare.isOlder('2.0.2', '2.1.0'), isTrue);
    });
  });
}
