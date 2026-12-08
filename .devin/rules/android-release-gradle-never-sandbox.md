---
description: Android release — никогда не Gradle в Cursor sandbox-cache
trigger: always_on
---

# Android release / Gradle (Import Service)

## Корневая причина зависаний (2026-09)

Сборка APK зависала на `assembleRelease` на десятки минут / часы, когда Gradle кэш уходил в:

`%LOCALAPPDATA%\Temp\cursor-sandbox-cache\…\gradle\caches\…`

Это **подмена Cursor sandbox**, не нормальный `%USERPROFILE%\.gradle`. Повторные `flutter build` без разбора — пустая трата времени.

## Жёсткие правила для агента

1. **Release APK/AAB** — только через скрипт:
```powershell
   cd D:\Projects\import_servis
   .\scripts\build-release-android.ps1 -AlsoStoreAab
   # + на сервер:
   .\scripts\build-release-android.ps1 -AlsoStoreAab -UploadApk
```
2. Перед сборкой скрипт выставляет `GRADLE_USER_HOME=%USERPROFILE%\.gradle` и **отказывается** работать, если путь содержит `cursor-sandbox-cache`.
3. **Не** запускать параллельно два `flutter build` / несколько Java Gradle.
4. Если `assembleRelease` > **10 минут** без новой строки в логе — **стоп** процессов этой сборки, `gradlew --stop`, разбор (кэш/HOME), **не** третий подряд слепой рестарт.
5. Shell для релиза — с полным доступом к диску (не sandbox), иначе снова упрётесь в temp-cache.
6. Детали артефактов / bump версии / push — `import_service_app/.devin/rules/release-apk-handoff.md`.

## Запрещено

- Игнорировать `cursor-sandbox-cache` в логах Gradle и «ещё раз flutter build».
- Считать «код сломан», если сборка висит только на Gradle без compile-ошибок.

## Flutter 3.50+ / AGP 9 (2026-12, v1.0.65)

После автообновления Flutter SDK до 3.50.1 сборка падает: новый Flutter требует Gradle/AGP новее,
а AGP 9 превращает deprecated DSL в ОШИБКИ. Рабочая конфигурация (проверена v65):

1) Gradle wrapper 9.1.0 + AGP 9.0.1 (как в v64) — НЕ поднимать AGP до 9.1.1 (там deprecation=error для старого DSL).
2) В `android/app/build.gradle.kts` ЗАПРЕЩЁН блок `kotlinOptions {}` — это hard error в новом KGP.
   Вместо него в конец файла: `kotlin { compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 } }`.
   Блок `android {}` при этом даёт только WARNING, не ошибку — не трогать.
3) Во все `flutter build` в `scripts/build-release-android.ps1` добавлен флаг `--android-skip-build-dependency-validation`.
4) Миграция на newDsl/builtInKotlin НЕ работает — pub-плагины (camera и др.) несовместимы. Не пытаться.
