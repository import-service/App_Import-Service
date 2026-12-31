---
description: Быстрый запуск Flutter МП на Android — без часовых зависаний
trigger: glob
globs: ["import_service_app/**"]
---

# Android run (МП)

## Канон

Из корня монорепо:

```powershell
.\scripts\app-run-android.ps1
.\scripts\app-run-android.ps1 -NoPub
.\scripts\app-run-android.ps1 -ShowVersion
```

Первый раз за сессию (холодный Gradle):

```powershell
.\scripts\app-run-android.ps1 -WarmGradle
```

## Запрещено агенту

- Пайпить `flutter run` через `Tee-Object` / `2>&1 | …` (ломает вывод, кажется «зависанием»).
- `Stop-Process` / kill во время `Running Gradle task 'assembleDebug'`.
- Считать «запущено», пока в логе нет `Flutter run key commands` / `Syncing files`.
- Проверять versionCode через догадки — только `-ShowVersion` или `package_info` в UI профиля.

## Апдейт-флоу

Локальный `version` в `pubspec` должен быть **ниже** store `versionCode` (сейчас на проде Play/RuStore = 28).  
В логах ищи `[AppUpdate]`. Диалог — после логина или на Home/SvhHome.

## ЖЕЛЕЗО (дополнено 06.01 после повторного провала)

Запуск ТОЛЬКО через `.\scripts\app-run-android.ps1` из корня монорепо. Ручной `flutter run` агенту запрещён — каждый раз забывается что-то из списка ниже и сгорает 10+ минут.

Скрипт уже содержит всё необходимое:
1) **adb warmup** — `adb start-server` перед `flutter devices`, иначе телефон «не подключён»
2) **`--android-skip-build-dependency-validation`** — обязателен, без него Gradle 9.1 vs Flutter 9.3.1 роняет сборку через 3 минуты молчания
3) flavor `server` + автопоиск Android-устройства

Типовой быстрый сценарий «пользователь хочет просто глянуть»:
```
.\scripts\app-run-android.ps1
```
Первый раз за день (холодный Gradle) — сначала `.\scripts\app-run-android.ps1 -WarmGradle`, затем обычный запуск с `-NoPub`.

Подводные камни, проверенные болью:
- Телефон со сторовой сборкой → `INSTALL_FAILED_UPDATE_INCOMPATIBLE` — норма, flutter сам сносит и ставит debug; **вход сбросится**, это ожидаемо, а не баг
- «Lost connection to device» после успешного запуска — пользователь просто закрыл/заблокировал телефон, перезапуск не нужен, если он уже посмотрел
- Холодная первая сборка дня — 8-11 минут, это норма Gradle, НЕ зависание. Hot restart (R) после этого — секунды
