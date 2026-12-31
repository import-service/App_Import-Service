final class AppUiVersion {
  AppUiVersion._();

  static const String version = String.fromEnvironment(
    'APP_UI_VERSION',
    defaultValue: 'v2',
  );

  static bool get isV2 => version == 'v2';

  static bool get isV1 => !isV2;
}
