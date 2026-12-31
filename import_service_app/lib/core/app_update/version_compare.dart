/// Сравнение dotted-версий вида "2.0.2" — без учёта build-номера.
/// Вынесено из AppUpdateService для прямого unit-теста.
final class VersionCompare {
  VersionCompare._();

  /// true, если [local] старее [store].
  static bool isOlder(String local, String store) {
    final lp = _parts(local);
    final sp = _parts(store);
    final maxLen = lp.length > sp.length ? lp.length : sp.length;
    for (var i = 0; i < maxLen; i++) {
      final l = i < lp.length ? lp[i] : 0;
      final s = i < sp.length ? sp[i] : 0;
      if (l < s) return true;
      if (l > s) return false;
    }
    return false;
  }

  static List<int> _parts(String raw) {
    return raw
        .split('.')
        .map((p) => int.tryParse(p.trim()) ?? 0)
        .toList(growable: false);
  }
}
