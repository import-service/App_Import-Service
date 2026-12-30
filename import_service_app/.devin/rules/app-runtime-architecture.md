---
description: Как устроено МП и как течёт данные — читать ПЕРЕД любой задачей, чтобы не ломать рабочие потоки
trigger: always_on
---

# Архитектура Import Service App (runtime)

**Назначение:** единый документ «как всё работает». Флоу заявки — **`D:\Projects\import_servis\docs\request-lifecycle.md`**. Карта файлов — `app-context-map.md`. Слои — `architecture.md`. API — `D:\Projects\import_servis\docs\api-app.md`, концепция — `project-concept.md`.

**Перед правкой:** найди свой сценарий ниже → меняй только указанные точки → не трогай инварианты в конце документа.

---

## 1. Границы системы

```
МП (этот репо) ←HTTPS→ Сервер (157-22-173-7.sslip.io/api) ←→ 1С
```

- МП **никогда** не ходит в 1С.
- Все файлы и статусы — через сервер.
- Контракт файлов **v2:** create **без** `files[]` → N×`POST /customs-requests/upload` → `GET detail`. `POST …/:id/files` = **410**, не вызывать.

---

## 2. Слои и поток зависимостей

```text
presentation/          pages, widgets, bloc/cubit, helpers
    ↓ только domain
domain/                entities, repository interfaces, use cases (если есть)
    ↑ implements
data/                  models (JSON), datasources, repository impl
    ↓
core/                  di, network, auth, push, i18n, ui feedback, logging
```

| Слой | Ответственность | State |
|------|-----------------|-------|
| **Page** | UI, локальный UI-state (форма, таб), навигация | `setState` только для чисто локального UI |
| **Cubit** | Списки, черновики, флаги внимания, unread чата | `emit`, один инстанс в GetIt |
| **Repository** | Either&lt;Failure,T&gt;, demo/prod ветки | без BuildContext |
| **Remote DS** | Dio, ErrorHandler → ServerException | без UI |

**DI:** только `sl<T>()` из `lib/core/di/injection_container.dart`. **Не** `BlocProvider` для фич. **Не** GetX.

---

## 3. Старт приложения (порядок жёсткий)

```text
main()
  bootstrapLogger()
  await initDependencies()     ← SharedPreferences, Cubit'ы, SecureStorage, Dio, Auth restore
  await initializeDateFormatting(ru/zh)
  await PushNotificationsService.bootstrap()   ← Firebase + bg handler, БЕЗ getToken
  runApp(MyApp)
  postFrame → PushNotificationsService.initialize() + registerPushTokenIfNeeded()
```

**Почему так:** `initDependencies` тяжёлый (Secure Storage на MIUI). `getToken()` до UI → `SERVICE_NOT_AVAILABLE` и краш/нет push.

**AuthSessionController** (`core/auth/`) — `Listenable` для `go_router.refreshListenable`. Токен JWT в памяти + Secure Storage. Демо — отдельный флаг `_isDemo`, не путать с JWT.

---

## 4. Навигация

**Файл:** `lib/presentation/router/app_router.dart`  
**Роль → home:** `lib/core/auth/session_role.dart` (`homeLocationForSession`).

| Маршрут | Кто | Экран |
|---------|-----|--------|
| `/login` | все | Вход, демо-кнопка (демо = клиентский shell) |
| `/home` | клиент | Shell: «Мои авто» / «Чаты» / профиль |
| `/svh-home` | `svh_manager` | Shell СВХ: авто / чаты / профиль (+ QR) |
| `/declarant-home` | `declarant_manager` | Shell декларанта: заявки / чаты / профиль (без QR/медиа) |
| `/request/:id` | клиент / декларант | Деталка заявки (без СВХ-медиа) |
| `/svh-request/:id` | СВХ | Та же `CarRequestDetailPage` (режим СВХ) |
| `/request/:id/chat`, org chat | по роли | Чат заявки / орг |

**Redirect:** без сессии → `/login`; после логина / `activate-role` → `homeLocationForSession`; shells **не** смешивать.

**Не в GoRouter:** `RequestCreatePage`, `RequestFilesUploadPage`, `CarsFiltersPage`, `SvhQrScanPage` — `Navigator.push` / result, не ломая shell.

---

## 5. Авторизация и роли

**Канон (не путать):** сотрудники из админки «Менеджеры» — оба **менеджеры СВХ**; `svh_manager` vs `declarant_manager` = **роль / объём прав** (базовые фото-видео vs больше прав: заявки+чаты), **не** «разные интерфейсы» и **не** две роли сразу. XOR → в админке радиокнопки. Org-чекбоксы ролей — **запрещены**. Отдельного раздела «Декларанты» нет. Полный канон: `project-concept.md` §15.

**Мульти-роль org — отменена.** Учётки менеджеров — отдельные логины, одна `role` на человека. `activate-role` → 410.

| После логина | Куда | Права (кратко) |
|---|---|---|
| `role=user` | `/home` клиент | Свои заявки |
| `role=svh_manager` | `/svh-home` | Базовые: авто / QR / фото-видео |
| `role=declarant_manager` | `/declarant-home` | Больше прав: все заявки + чаты (без медиа СВХ) |

**Видимая роль (только staff):** тост + `SessionRoleBanner` под AppBar на `/svh-home` и `/declarant-home`. Клиенту (`/home`) баннер **не** показываем.

**Фильтр менеджеров 1С:** dropdown: «Мои заявки» (`managerExternal1cId` = session.external1cId; пусто → «Нет заявок») / «Все менеджеры» (без фильтра) / менеджеры A–Я. Persist. Не в профиле.

**Смена роли в админке:** `GET /auth/me` отдаёт роль из БД; если JWT устарел — в ответе новый `accessToken`. МП: `refreshProfile` на cold start и при resume для staff → обновляет токен/роль → `GoRouter` ведёт в нужный shell.

```text
LoginPage._login() / тап по «Недавние входы»
  → AuthService.login() → POST auth/login  (обычная авторизация)
  → session.setToken + SecureStorage + role
  → RecentAccountsService.upsert(email, password, role)  // secure storage, без лимита
  → registerPushTokenIfNeeded()
  → clear inventory; RequestDraftCubit.bindToCurrentOwner()  // черновики НЕ стираются
  → prefs: только last email (пароль формы не в prefs; пароль — в recent accounts)
  → если клиент: CarsRepository.listVehicles()
  → context.go(homeLocationForSession(session))
  → AppUpdateBootstrap.scheduleAfterLogin()
```

**Недавние входы (устройство):** список на экране логина и в профиле (`RecentAccountsList`). Строка: email + роль. Сортировка по дате входа. Тап = logout текущего + обычный login сохранёнными данными → нужный shell. Удаления из списка нет.

**QA-сиды быстрых входов:** `QaKnownAccounts` (`core/auth/qa_known_accounts.dart`) мержатся в `RecentAccountsService.list()` — всегда видны даже на чистом устройстве (логин и профиль). Канон «клиентского» входа для проверок: `admin@gmail.com` / `123456` — на API `role=admin`, shell `/home` (как у клиента). Новые QA-учётки добавлять туда же.

**Chat WSS URL:** `ApiConfig.chatWebsocketUrl` / `orgChatWebsocketUrl` — для `wss`/`ws` всегда явный порт (`443`/`80` или порт из `API_BASE_URL`). Иначе Dart даёт `Uri.port == 0` → коннект на `:0` и `WebSocketException` (upgrade fail).

**Профиль:** в круге — логотип Import Service (`assets/images/logo_import_service.png`), не силуэт человека.

**VIN:** `formatVinForList` / `formatVinForDetail` показывают номер целиком (маскирование снято по требованию заказчика).

**Карточка заявки:** блок «Финансы и оплата» объединяет суммы и секцию файлов оплаты; отдельной «Оплата» под «Документы» нет.

**Ошибки входа:** `login_error_message.dart` → i18n. **Не** показывать сырые коды API.

**Восстановление сессии:** `initDependencies` — token → `session.restore` → `refreshProfile` (активная роль из me/JWT). Push — postFrame в `main`.

**Не путать:** менеджер сделки в 1С (`managerExternal1cId` на заявке) ≠ менеджер СВХ/декларант в МП (`role`).

---

## 6. Режимы: prod vs demo

| | Prod (JWT) | Demo (кнопка на логине) |
|--|------------|-------------------------|
| Список заявок | `GET customs-requests`, старт **пустой** + загрузка | `DefaultCarsSeed` через `bootstrapDemoRequests` |
| Create | API create + upload | Локальный id + симуляция upload в `CarsRepositoryImpl._demoCreateVehicle` |
| Деталка | `GET :id` | Из `CarInventoryCubit` |

**Запрещено:** автодемо при cold start. Демо только после явного нажатия.

**Источник списка на главной:** `CarInventoryCubit` ← `CarsRepository` ← remote или seed.

---

## 7. Создание заявки (полный поток)

Форма: блок **клиента (организация)** и блок **физлица «кому везут»** (разные цвета).  
В форме заявки **нет** ИНН организации — только `personInn` → `individualInn` (**строго 12**).  
ИНН ЮЛ/ИП — **только в профиле** (из БД); на create сервер сам кладёт `legalInn` из `organizations.inn`.

**Префилл организации** из `/auth/me` / сессии: название, email, телефон, `orgType` (без ИНН в форму).  
Блок «кому везут» **не** префиллится из профиля org.  
Подпись поля ИНН везде **«ИНН»**.

**Черновики заявки:** `RequestDraftCubit` (GetIt, SharedPreferences). Ключ хранилища — `request_drafts_v1:<userId>` текущей сессии (`AuthSessionController.userId`); без сессии — `request_drafts_v1:anon` (демо). Черновики **не** стираются при logout/login и `prefs.clear()` (ключи сохраняются в `clearSessionPrefsKeepLanguage`). При входе `bindToCurrentOwner()` мигрирует старый общий ключ `request_drafts_v1` на вошедшего пользователя и грузит только его черновики. Удаляются при `delete(id)` (вместе с вложениями); `clearAll()` — только бакет текущего владельца (вход в демо чистит `anon`).

```text
Home → RequestCreatePage (форма + черновик)
  RequestDraftCubit (SharedPreferences, ключ по userId)
  RequestFormModel — поля + List<String> путей к файлам на диске

  Кнопка «Файлы» → RequestFilesUploadPage (Navigator)
    локальные пути в draft attachments: request_draft_attachments/<draftId>/
    возврат RequestFilesPayload → merge в форму

  Submit → CarsRepository.createVehicle(form)
    prod: CustomsRequestsRemoteDataSource.createRequestWithFiles
      1) POST customs-requests (только поля формы)
      2) uploadRequestFilesBatch (uploadIndex/uploadTotal)
      3) GET detail → CarListItem в CarInventoryCubit
    UI: прогресс, _failedUploadDocTypes, retry через retryPendingUploads
```

**Модель заявки в списке:** `domain/entities/car_list_item.dart` — `files[]`, `advancePayment` / `actualPayment` / `refundAmount`, `statusSubTypeDateTime`. Legacy-поля только для demo-seed, не парсить с API.

---

## 8. Файлы на экране загрузки (КРИТИЧНО — не ломать)

**Файлы:** `request_files_upload_page.dart`, `request_photo_row_field.dart`, `request_draft_attachments_space.dart`, `core/util/single_file_path_list.dart`

### Как работает

1. **13 слотов** (11 обязательных + 2 optional): каждый слот — **отдельный** `List<String>` в `State`.
2. **Инициализация слота:** `mutableSlotPaths(initial)` → **`List<String>.from(...).take(1)`** — всегда **изменяемый** список.
3. **Добавление фото:** камера (`CameraView`) → `RequestDraftAttachmentsSpace.ingestPickedFile` → **`target.add(stored)`** если слот пуст.
4. **Лимит 1 файл:** `RequestPhotoRowField(maxPhotos: 1)` скрывает «+» когда есть файл; `_addPhotoTo` делает `if (target.isNotEmpty) return`.
5. **Удаление:** `target.removeAt(index)` + удаление файла с диска.
6. **Завершение:** `pop(RequestFilesPayload)` — копии списков `List<String>.from(...)`.

### Что было сломано (и нельзя повторять)

- `const []` или `singleFilePathList` → `const []` для State → **`.clear()` / `.add()` падает**.
- Замена `List.from` + `add` на «умные» хелперы без прогона камеры.
- Несколько фото в одном слоте — контракт v2 **один docType = один файл**.

### Деталка / подпись / чек

- Группировка: `domain/services/request_files_grouper.dart`
- Upload с деталки: `CarsRepository.attachRequestFile` → `uploadRequestFile` (не `/:id/files`)
- Picker: `presentation/helpers/request_file_picker.dart`

---

## 9. Push (FCM)

**Файлы:** `push_notifications_service.dart`, `main.dart`, `auth_service.dart`

Тест с VPS: `node scripts/send-test-push.js <login-email>`.

```text
AndroidManifest: firebase_messaging_auto_init_enabled=false
bootstrap → setAutoInitEnabled(false)
postFrame initialize → permission, listeners
iOS: AppDelegate.registerForRemoteNotifications; wait getAPNSToken → ensureFcmToken
ensureFcmToken → setAutoInitEnabled(true) → getToken с retry
onFcmTokenReady / tokenRefreshStream → AuthService POST push/tokens (если сессия)
PackageInfo + Dio POST с timeout
MyApp слушает requestOpenStream / requestUpdateStream
  request_files_update → refresh detail + RequestAttentionCubit.markFileHighlights
```

**Инвариант:** FCM на устройстве ≠ пуш работает. Нужен успешный `POST /push/tokens` после логина/restore.
**Не переносить** `getToken` в `main()` до `runApp`.
**Entitlements:** Debug → `RunnerDebug.entitlements` (`development`); Release/Profile → `Runner.entitlements` (`production`).

---
## 10. Сотрудники СВХ в МП (роли, не «интерфейсы»)

Один раздел людей в админке → две **роли** с разным объёмом прав. Технически разные shells (`/svh-home` / `/declarant-home`), продуктово — **оба менеджеры СВХ**.

### 10a. `svh_manager` — базовые права

**Файлы:** `session_role.dart`, `svh_home_page.dart`, `svh_cars_tab_view.dart`, `svh_qr_scan_page.dart`, `svh_bottom_nav_bar.dart`, деталка — `car_request_detail_page.dart` + `customs_catalog.dart` (`isSvhManagerAllowedDocType`).

| Что может | Что нельзя |
|-----------|------------|
| Список авто СВХ, поиск VIN, QR → фильтр VIN | Создавать клиентскую анкету / демо-seed как клиент |
| Upload: `svh_car_photo_1…80`, `svh_car_video_1…3`, `transit_archive_*`, `add_doc1/2` | Подписи `*_sign`, оплаты, паспорт/инвойс клиента |
| Чаты / профиль (общие вкладки) | Ходить в `/home` client shell |

**Устарело:** `svh_request_detail_page.dart` — роутер ведёт на `CarRequestDetailPage`.

**Сервер:** видео при upload нормализуются (ffmpeg); при провале — `422 VIDEO_NORMALIZE_FAILED`, оригинал **не** хранить.

### 10b. `declarant_manager` — больше прав

Тот же класс учёток «Менеджеры», роль с расширенными правами (заявки + чаты), **не** отдельный тип пользователя и **не** «второй интерфейс».

**Файлы:** `declarant_home_page.dart`, `svh_cars_tab_view.dart` (`openAsClientDetail`, `applyManagerFilter`), `profile_manager_filter_section.dart`, чат → `createMessageFromAppManager`.

| Что может | Что нельзя |
|-----------|------------|
| Каталог всех заявок, фильтр менеджера | Медиа СВХ / QR |
| Чат с клиентом (пуш клиенту) | Создавать заявки / оценки клиента |
| Карточка `/request/:id` как у клиента (документы) | Shell `/svh-home` |

**Фильтр менеджеров:** dropdown: Мои (session.external1cId) / Все менеджеры / A–Я; persist; не в профиле.

**Секции документов (клиентская карточка):** всегда видны на любом статусе; пустые — «Пока нет файлов». Красный кружок = новые; жёлтый `!` = изменённые. Открыли секцию → новые гасятся сразу, жёлтый через 1 мин. Пуш при смене `statusSubType` — сервер `notifyStateChangedFrom1C`.

---

## 11. Обновление приложения (APK / сторы)

**Канал сборки:** `--dart-define=APP_DISTRIBUTION=server|store` (`app_distribution.dart`).
Native самоустановка APK (`ApkInstallSupport` + PackageInstaller) — **только** flavor `server` (`src/server`). В `store` — stub без `EXTRA_INTENT` (Play Intent Redirection).
**Файлы:** `core/app_update/*`, профиль `profile_tab_view.dart` (`isActive` — refresh манифеста при показе вкладки).

**Flavor server:**

1. Разрешение unknown sources **до** скачивания (`_ensureUnknownSourcesPermission` + resume).
2. Прогресс: connecting / downloading / verifying.
3. После скачивания — диалог **«Установить?»** (`appUpdateServerInstallTitle` / `InstallAction`); по подтверждению native `PackageInstaller.Session` (`MainActivity.kt`), не `ACTION_VIEW`.
4. Профиль: локальная версия + **Android:** сервер / Google / RuStore; **iOS:** App Store (без server APK и без кнопки скачивания).

**Flavor store:** Play / RuStore / ссылки; без `REQUEST_INSTALL_PACKAGES`.

Манифест API: `GET /api/app/android-apk` по умолчанию. При `APP_UI_VERSION=v2` клиент APK использует `GET /api/app/android-apk/v2`, а резервная ссылка скачивания — `/api/app/android-apk/v2/download`. Флаг также выбирает тему v2, но не меняет `APP_DISTRIBUTION` или версию приложения.

При `APP_UI_VERSION=v2` только `/login` и клиентский `/home` заменяют UI на экраны `presentation/v2/`. Детали заявок, создание, диалоги и shell СВХ/декларанта остаются общими; их адаптивные поверхности получают палитру v2 через геттеры `AppTheme`. В v1 маршруты и значения цветов прежние. Для превью используются только фото из данных заявки, при отсутствии фото показывается плейсхолдер.

---

## 12. Медиа: кэш, превью, сохранить / поделиться

**Файлы:** `request_file_preview_helper.dart`, `cached_auth_image.dart`, `request_video_player_page.dart`, `request_file_video_thumb.dart`.

- Диск-кэш: `request_media/` в cache dir; ключ `sha256(stamp|url)`; stamp = `id|fileSizeBytes|updatedAt`.
- Повторное открытие / Share — из кэша, без повторной загрузки.
- **Скачать** → галерея (`gal`: `Gal.putImage` / `Gal.putVideo`), **не** share sheet.
- **Поделиться** → `share_plus` / `shareLocalRequestFile`.
- **URL файлов:** `resolveApiAbsoluteUrl` — path `/api/customs-requests/files/…` стыковать к base `…/api/` **с** ведущим `/` (`Uri.resolve`). Отрезать `/` → `/api/api/…`, чат-вложения не открываются. То же для деталки через `_resolveFileUrl` → тот же хелпер. Открытие чата: `chat_attachment_open_helper.dart`.
- **Имена вложений в чате:** без `TextDecoration.underline` (подчёркивание было только в пузыре чата, не в теме глобально; `AppAccentUnderlinedTextButton` на логине — отдельно, осознанно). Длинные имена — `middleEllipsizeFileName` (точки в середине, max **25**, расширение сохраняем).
- **Changelog следующего билда** (для модалки APK / сайта): копить в `docs/customer-tasks/NEXT_BUILD_CHANGELOG.md` сразу после каждой фичи/фикса до релиза.
- **Оценка:** блок на карточке списка только при `statusSubType=issued_to_client` (или `request_closed` / closed).
- **Список заявок:** API list отдаёт `files[]` (для алармов чек/подпись без деталки).
- **Аларм подписи:** info-hint по `primaryDocumentsSent` не дублирует urgent; после загрузки *_sign — `clearDocsAction`. Канон: urgent снимается по факту загруженных подписей, не по дате оригиналов в 1С.
- **После upload `*_sign`:** секция «На подпись» остаётся раскрытой (не `saveExpanded(false)`, не автосворот по снятию `needsAction`).
- **APK server-flavor:** `ApkInstallSupport` обязан `startActivity` на EXTRA_INTENT системного installer (не фильтровать по package нашего приложения).
- **СВХ медиа:** секции «Фото/Видео машины» всегда в карточке клиента; upload только `svh_manager`.

---

## 13. UI-обратная связь и i18n

- SnackBar: **только** `sl<AppFeedbackService>().show(text, kind: AppFeedbackKind.*)`
- Строки: **только** `assets/i18n/ru.json` + `zh.json`, геттеры `JsonStringsService`
- Подтверждения: **шторки** (`AppModalBottomSheet`), не `AlertDialog`

---

## 14. Ошибки сети

```text
DioException → ErrorHandler.handle → ServerException
Repository → Left(ServerFailure(message))  // message может быть кодом API
Presentation → маппинг в человекочитаемый текст (login_error_message и аналоги)
```

Коды API в UI **запрещены** для пользователя.

---

## 15. Где что менять (матрица задач)

| Задача | Трогать | Не трогать без нужды |
|--------|---------|----------------------|
| Новое поле формы заявки | `RequestFormModel`, create payload в DS, i18n, виджеты формы | upload batch, push init |
| Новый docType | `customs_catalog.dart`, docs, labels, file slots на create/upload | auth, router redirect |
| Upload / retry | `customs_requests_remote_data_source.dart`, `cars_repository_impl.dart`, create page progress | `request_files_upload_page` init lists |
| Деталка / файлы | `car_request_detail_page`, `request_detail_files_sections.dart`, grouper | demo seed unless needed |
| СВХ роль / слоты | `session_role`, `svh_*`, `isSvhManagerAllowedDocType`, detail page | client create form |
| APK update / профиль | `app_update/*`, `MainActivity` installer, `profile_tab_view` | store AAB signing |
| Кэш медиа / галерея | `request_file_preview_helper`, `cached_auth_image` | upload batch |
| Push тип | `push_notifications_service`, `main.dart` listener, server contract | file upload page |
| Новый экран в shell | `home_page` / `svh_home_page`, `go_router` | `initDependencies` порядок |

---

## 16. Инварианты (нарушение = регрессия)

1. **Данные → сессия → навигация** (роль → правильный home; у клиента список до/с `go`).
2. **Файловые слоты клиента:** изменяемые `List<String>.from`, один файл, `target.add`, `maxPhotos: 1`.
3. **FCM:** bootstrap без getToken; token после UI; register после login/restore.
4. **Demo:** только по кнопке; prod-список не сидится автоматически; демо ≠ СВХ.
5. **Upload v2:** create без files; не вызывать `POST …/:id/files`.
6. **UI-строки и ошибки:** i18n + AppFeedbackService; не сырые коды API.
7. **Cubit-списки:** `emit` с **новым** списком, не мутировать `state.items` на месте.
8. **СВХ:** только allowed docTypes; не открывать client `/home`.
9. **Server APK install:** PackageInstaller session, не share/ACTION_VIEW; permission до download.

---

## 17. Ручной smoke после изменений

- [ ] Cold start → login клиент → `/home`, список
- [ ] Login `svh_manager` → `/svh-home`, QR/VIN, upload фото/видео
- [ ] Демо → home, seed (не СВХ)
- [ ] Создание заявки → **фото в слот** → submit / retry upload
- [ ] Деталка → группы файлов; повторное открытие фото/видео из кэша
- [ ] Профиль (server): версия в скобках, скачивание APK → системный Install
- [ ] Logcat: FCM token после старта; нет `Unhandled Exception` после камеры

---

## 18. Связанные документы

| Документ | Когда |
|----------|--------|
| `app-context-map.md` | Где лежит файл/виджет |
| `../../.devin/rules/agent-docs-keep-fresh.md` | Обязательный апдейт agent docs после фичи |
| `api-upload-v2-migration.md` | Контракт upload v2 |
| `pitfalls-and-regression-guards.md` | Чек-лист ловушек |
| `presentation-widgets.md` | Новые виджеты |
| `AGENTS.md` | Точка входа для агента |

**При любом новом флоу/UI/роли** — обнови **этот файл** и `app-context-map.md` (см. `agent-docs-keep-fresh.md`).
