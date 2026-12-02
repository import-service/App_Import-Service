# Жизненный цикл заявки (единый эталон)

**Это главный документ по флоу заявки.** Все агенты (сервер, МП, админка, 1С) сверяются **сначала с ним**.

| Если нужно | Документ |
|------------|----------|
| Коды `statusSubType`, `docType`, `dealType` | [catalog-reference.md](catalog-reference.md) |
| HTTP-контракт upload/state | [contract-files-v2.md](contract-files-v2.md) |
| API МП / 1С | [api-app.md](api-app.md), [api-1c.md](api-1c.md) |
| Полное ТЗ | [TZ-zayavka-mp-server-1c.md](TZ-zayavka-mp-server-1c.md) |
| Краткая концепция для агента | `.devin/rules/project-concept.md` |

**Прод:** `https://157-22-173-7.sslip.io` · **HTML:** `/docs` (вкладка ТЗ)

---

## 1. Участники

```
МП  ←—— HTTPS ——→  Сервер  ←—— Bearer ——→  1С
```

- МП **не** вызывает 1С.
- 1С **не** вызывает МП.
- Все файлы и статусы — **через сервер**.

---

## 2. Статусы верхнего уровня

| Код | В МП | Условие |
|-----|------|---------|
| `new` | Новая | Заявка на сервере, **нет** `external1cId` |
| `on_review` | На рассмотрении | Есть `external1cId`, **нет** менеджера |
| `in_progress` | В работе | В `state` пришёл менеджер |
| `in_transit` | В пути | Транзит / СВХ (по `state` от 1С) |
| `delivered` | Доставлено | Выдача клиенту, таможня пройдена |
| `closed` | Закрыта | `request_closed` |
| `cancelled` | Отменена | По бизнес-процессу |

### Переходы (кто меняет)

| Было | Стало | Кто / как |
|------|-------|-----------|
| — | `new` | МП `POST /customs-requests` |
| `new` | `on_review` | Ответ 1С на create `{ external1cId }` **или** demo после 11 upload |
| `on_review` | `in_progress` | 1С `state`: менеджер + обычно `dealType` |
| `in_progress` | `in_transit` | 1С `state` |
| `in_progress` / `in_transit` | `delivered` | 1С `state` |
| `delivered` | `closed` | 1С `state`: `request_closed` |

**Пока нет `external1cId` — заявка не «в работе»**, даже если файлы уже загружены.

---

## 3. Схема этапов (бизнес)

```mermaid
flowchart LR
  A[1. Создание] --> B[2. На рассмотрении]
  B --> C[3. В работе + dealType]
  C --> D[4. Пакет на подпись]
  C --> E[5. Оплаты]
  C --> F[6. Архив транзита]
  E --> G[7. Итог + закрытие]
  F --> G
  D --> G
```

**Этапы 4 (подпись) и 5 (оплаты) параллельны** — квитанция утилизации может прийти **до** всех подписей.

---

## 4. Пошаговый цикл (что происходит)

### Этап 1 — Создание (МП → сервер → 1С)

| Шаг | Действие |
|-----|----------|
| 1 | МП: `POST /api/customs-requests` **без** `files[]` — поля формы + **`individualInn`** (12); `legalInn` сервер берёт из профиля org (ИНН организации необязателен: некорректный ИНН профиля — не 10/12 цифр — игнорируется и заявку **не блокирует**, в 1С уйдёт `null`) |
|   | Авто: марка, модель, VIN. Люк/панорама и полный привод — да/нет. **Даты предыдущего ввоза** (`previousImportDates`) и **авто в собственности** (`ownedVehicles`: название + год) — списки, без галочек. |
|   | Владелец авто = **физлицо на кого заявка**: ФИО, телефон, СНИЛС — **вручную** на каждую заявку (не из профиля). Выбор типа заявителя на форме создания **нет** (только в регистрации). |
| 2 | МП: **11 обязательных** upload + опционально `add_doc1`, `add_doc2` |
| 3 | Upload: `POST /api/customs-requests/upload` — `requestId`, `docType`, `file`, `uploadIndex`, `uploadTotal` |
| 4 | На последнем upload (`uploadIndex === uploadTotal`) сервер: create в 1С, rename файлов `r{id}__` → `{external1cId}__` |
| 5 | Статус → **`on_review`**, push `request_state_update` |

**Обязательные docType при create:** см. [catalog-reference.md §1](catalog-reference.md#1-создание-заявки-мп--upload).

**Секция МП:** «Документы при подаче».

**Черновики заявки в МП:** форма создания сохраняется локально как черновик (`RequestDraftCubit`, SharedPreferences + вложения в `request_draft_attachments/<draftId>/`). Черновики **привязаны к пользователю** (ключ хранилища содержит `userId` сессии; без сессии — отдельный «анонимный» бакет демо) и **не стираются** при выходе из аккаунта и повторном входе: смена аккаунта чужих черновиков не показывает, возврат — свои на месте. Удаляются только при удалении самого черновика (вместе с вложениями) или при входе в демо — только демо-черновики.

---

### Этап 2 — Менеджер и суммы (1С → сервер → МП)

| Шаг | Действие |
|-----|----------|
| 1 | 1С: `POST /api/integration/customs-requests/state` |
| 2 | Поля: `external1cId`, `status=in_progress`, `managerExternal1cId`, `managerFullName`, **`dealType`** (один раз), `advancePayment`, `actualPayment`, `statusSubType=manager_execution` |
| 3 | МП: push state, карточка — менеджер, суммы, `refundAmount` = аванс − факт (считает сервер) |

**`dealType` null** → в МП **нет** пакета на подпись.

**Справочник dealType:** [catalog-reference.md §dealType](catalog-reference.md#тип-сделки-dealtype).

---

### Этап 3 — Пакет на подпись (1С ↔ МП)

| Шаг | Кто | Действие |
|-----|-----|----------|
| 1 | 1С | Upload **оригиналов** по матрице `dealType` → [catalog-reference §2](catalog-reference.md#2-пакет-на-подпись-1с--upload-оригинал-мп--upload-_sign) |
| 2 | 1С | `state`: `statusSubType=primary_documents_sent` (или сервер выставит после upload) |
| 3 | МП | Push `request_files_update` → `GET /customs-requests/:id` |
| 4 | Клиент | Скачивает оригинал, подписывает |
| 5 | МП | Upload `docType_sign` (например `contract_sign`, `kuts_sign`) |
| 6 | Сервер | Update в 1С с изменёнными файлами |
| 7 | 1С | При браке: `state` → `signature_revision_required` → клиент перезагружает только `*_sign` |

**Правило двух файлов:** оригинал `contract` + подпись `contract_sign`. Оригинал **не** перезаписывается подписью.

**`funds_transfer_application`** в UI «На подпись» МП не показывается.

**Паспорт (нотариальная копия)** — с 2026-11-27 НЕ часть пакета на подпись: обычный документ клиента. Слот upload в секции «Документы при подаче», доступен на любом этапе, docType `passport_notarized_copy_sign` (имя сохранено для контракта 1С).

**Секция МП:** «На подпись» — **только** docType из `files[]` + матрица `dealType`, **не** все типы из enum заранее.

**Два контракта — разные `docType`:** при создании заявки — **`contract_original`** (МП → upload); в пакете на подпись — **`contract`** (1С → upload) + **`contract_sign`** (МП). В UI не смешивать секции: «Документы при создании» vs «На подпись».

---

### Этап 4 — Утилизационный сбор (1С ↔ МП, параллельно п.3)

| docType | Направление |
|---------|-------------|
| `payment_recycling_fee` | 1С → МП (скачать) |
| `payment_recycling_fee_receipt` | МП → 1С (upload) |

**Секция МП:** «Оплата».

---

### Этап 5 — Госпошлина (1С ↔ МП, параллельно п.3, часто при транзите)

| docType | Направление |
|---------|-------------|
| `payment_customs_duty` | 1С → МП |
| `payment_customs_duty_receipt` | МП → 1С |

---

### Этап 6 — Архив перед транзитом (1С → МП)

| docType | Примечание |
|---------|------------|
| `transit_archive_photo_1`, `_2`, … | Только скачивание |
| `transit_archive_video` | Только скачивание |

Статус часто → **`in_transit`**. **Секция МП:** «Архив перед транзитом».

---

### Этап 7 — Итог и закрытие (1С → МП)

| docType | Примечание |
|---------|------------|
| `epts`, `sbkts` | Только скачивание |

| Статус | Подстатус |
|--------|-----------|
| `delivered` | `issued_to_client` и др. |
| `closed` | `request_closed` |

**Секция МП:** «Итоговые документы».

---

## 5. API и push (кратко)

| Событие | Endpoint / push |
|---------|-----------------|
| Создание | `POST /customs-requests` + upload |
| Файл | `POST /customs-requests/upload` |
| Метаданные от 1С | `POST /integration/customs-requests/state` |
| Файл от 1С | тот же upload с `external1cId` |
| Карточка | `GET /customs-requests/:id` → `files[]`, суммы-строки |
| Push state | `request_update` + `previousStatus` (если сменился status) + `changeSummary` |
| Push files | `request_files_update` + `changedDocTypes` + `changeSummary` → refresh detail |
| Push chat | `new_message` |

Подробно: [contract-files-v2.md](contract-files-v2.md).

---

## 6. Секции карточки МП (фиксированный порядок)

1. Документы при подаче  
2. На подпись  
3. Оплата  
4. Архив перед транзитом  
5. Итоговые документы  

Подсветка «нужно действие» = незагруженный `*_sign` / чек + релевантный `statusSubType`.

Правила напоминаний/подсветки (МП):
- Пустой слот подписи (нет оригинала и `*_sign`, нужна подпись клиента) — hint «Загрузить» (`requestFileUploadHint`), не красное «Требуется подпись».
- `originals_complete_*` → подсказки «Передайте оригиналы» нет (`requestStatusActionHint` → `null`); остаётся у `originals_partial_*`/`originals_missing_*`.
- Блок оплаты красный только пока нет чека (либо чек «new/changed» от 1С); загруженный клиентом чек снимается с «new/changed» сразу (`markUploadedDocSeen`).
- Push-бейдж «Требуются подписи/документы» ставится только если есть реально незагруженные клиентом файлы; после загрузки всех `*_sign` гаснет сразу.
- `commentText` в 1С уходит обогащённым на всех путях (create/retry/resend): + «Повторный ввоз…» и «Авто в собственности: name, year» — идемпотентно.

---

## 7. Demo-прогон (без 1С)

**Триггер:** ФИО **`Тестов Тест Тестович`** (`DEMO_FLOW_ENABLED=true` на сервере).

| # | Авто | Ждёт от клиента | Статус |
|---|------|-----------------|--------|
| 0 | 11 upload → `on_review`, `DEMO-1C-{id}` | 11 файлов create | `on_review` |
| 1 | Менеджер, суммы, чат | — | `in_progress` |
| 2 | Upload **`contract` + `kuts`** (2 оригинала) | — | `primary_documents_sent` |
| 3 | — | `contract_sign`, `kuts_sign` | ждёт |
| 4 | Квитанция утилизации | — | — |
| 5 | — | `payment_recycling_fee_receipt` | ждёт |
| 6 | Транзит + архив | — | `in_transit` |
| 7 | Госпошлина | — | — |
| 8 | — | `payment_customs_duty_receipt` | ждёт |
| 9 | `epts`, `sbkts` | — | `delivered` |
| 10 | Закрытие | — | `closed` |

- **Чат:** сообщение клиента → автоответ менеджера (~4 с).  
- **Сброс:** `/admin/` → «Удалить последнюю demo-заявку».  
- Код: `import_service_server/src/services/demoFlow.js`.

Demo **не** шлёт лишние docType на подпись и **ждёт** upload клиента между шагами.

---

## 8. Контракт API (кратко)

| Канал | Назначение |
|-------|------------|
| `upload` | Все файлы (1С и МП) |
| `state` | Метаданные: статус, менеджер, суммы, авто |
| `GET :id` | Карточка с `files[]` для МП |

Подробно: [contract-files-v2.md](contract-files-v2.md).

---

## 9. При расхождении

1. **Этот файл** (`request-lifecycle.md`)  
2. [catalog-reference.md](catalog-reference.md)  
3. [contract-files-v2.md](contract-files-v2.md)  
4. `.devin/rules/project-concept.md`  
5. [TZ-zayavka-mp-server-1c.md](TZ-zayavka-mp-server-1c.md)  
6. HTML `/docs`

**Не плодить** отдельные one-off промпты и сценарии — правки сюда или в catalog-reference / contract-files-v2.

## Дополнение (02.12.2026, IS-2)

- **Вопрос о ввозе за 12 мес** — да/нет + свободный текст `previousImportNote` (марка/модель ранее ввезённых авто, необязательно) вместо выбора дат. Легаси-даты в черновиках переносятся текстом в note. `previousImportDates` в payload остаётся, но новые МП шлют пустой массив.
- **`originalsSendDate`** — опциональное поле `state` от 1С (`YYYY-MM-DD`): плановая дата направления оригиналов. МП показывает синюю плашку с датой, за 2 дня до срока и после — красную напоминалку. Без поля UI не меняется, старые версии не затронуты.
- **ПТД**: подстатусы `ptd_submitted` / `ptd_submitted_paid` / `ptd_release` — при переходе клиент получает push с текстом «Подана ПТД (таможенная декларация)» и т.п.
- **Пуши**: в текст добавлены ФИО физика и марка/модель авто (`Фамилия И.О. · Машина: …`). На сервере логируется результат каждой отправки (success/failed/invalid + коды ошибок FCM).
- **Алармы МП**: при возврате приложения в фон/форграунд список заявок обновляется с сервера, push-флаги сверяются с вычисленным состоянием файлов (`reconcileRequestAttentionWithInventory`) — алармы оплаты/подписи не зависят от доставки push и не зависают.
- **Кнопка** «Загрузка фото» переименована в «Загрузка документов».
- **Активный алерт исходящих в 1С**: если create/update не уходит в 1С больше суток — письмо на `ONEC_ALERT_MAIL_TO` (env, раз в день) в дополнение к пассивному блоку в админке.

