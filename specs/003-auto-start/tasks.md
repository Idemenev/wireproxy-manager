---
description: "Задачи фичи 003-auto-start"
---

# Tasks: Автоматический запуск wireproxy при запуске Manager

**Input**: `specs/003-auto-start/` — [spec.md](spec.md), [plan.md](plan.md),
[research.md](research.md), [quickstart.md](quickstart.md)

**Tests**: Решение об автоматическом запуске подлежит обязательному TDD
(TR-001, конституция 3.1.0, принцип V). Тесты T002 пишутся до изменения кода
(T004), и их красная фаза записывается. Существующие тесты Start,
восстановления и ручных команд не меняют ожиданий (TR-002).

**Объём**: в спецификации одна история (US1). Отдельные фазы Setup и
Foundational не нужны: новых целей, зависимостей и инфраструктуры нет.
Используются существующие `AcceptanceStand` (`Stand`), `FakeWireproxy`,
`FakeSettingsStore`, вспомогательные функции `StateInventoryTests` и тестовые
doubles `RecoveryTests`. Повторной приёмки MVP и измерений нет.

**Ограничения**: супервизор (`Sources/WireproxyCore/Supervisor/`) не меняется;
`.swiftpm/` не трогать; работающий Manager и туннель не останавливать.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: можно выполнять параллельно (разные файлы, нет зависимостей)
- **[Story]**: история из spec.md

---

## Phase 1: Подготовка затронутых тестов

**Purpose**: два существующих теста собирают композицию с уже заданными путями
и сами выполняют Start; после изменения процесс стартовал бы при сборке
(research.md R-3).

- [X] T001 В `Tests/AcceptanceTests/StateInventoryTests.swift`
  (`ownStateOfTheCompositionAndTheInterfaceIsInTheInventory`) и
  `Tests/AcceptanceTests/RepetitionTests.swift`
  (`repeatedEventsDoNotAccumulateState`) перед `composition.assemble(...)`
  сохранить и снять пути (`stand.settings.set(nil, for: .binaryPath)`,
  `.configPath`) и вернуть их, когда Start, начатый сборкой, окончен:
  после первого ожидания теста — опрос существующего флага `commandInFlight`
  через `inspectState` (`StateInventoryTests.report`), без задержек
  (research.md R-3). Сценарий и ожидания тестов не менять. Оба теста
  проходят на текущем коде.

**Checkpoint**: профильный прогон этих двух тестов — PASS.

---

## Phase 2: User Story 1 — Прокси работает сразу после запуска Manager (Priority: P1) 🎯 MVP

**Goal**: при запуске Manager композиция выполняет существующую команду Start
вместо одного восстановления (research.md R-1, R-2).

**Independent Test**: собрать композицию с заданными путями — процесс
`Running` без команд, запуск один; без путей — `Stopped` без сообщений; при
отказе конфигурации — сообщение, как при ручном Start, одна попытка.

### Tests for User Story 1 (TDD, пишутся первыми) ⚠️

- [X] T002 [P] [US1] Создать `Tests/AcceptanceTests/AutoStartTests.swift`:
  три сценария research.md R-4 на уровне композиции, собранной так же, как в
  `StateInventoryTests` (`AppDelegate`, `composition.assemble(directory:
  stand.directory, store: stand.settings)`, `StateInventoryTests.stored` для
  доступа к супервизору композиции; адрес проверки — `*.invalid`, как там же).
  Команды Start тест не вызывает.
  1. Пути заданы стендом, записи экземпляра нет → супервизор композиции
     достигает `Running`; в журнале заглушки ровно один запуск
     (`stand.runPIDs().count == 1`).
  2. Пути сняты до сборки → после завершения действия при запуске состояние
     `Stopped`, `notice == nil`, запусков заглушки нет.
  3. Конфигурация отклонена проверкой wireproxy (существующий способ
     `LaunchSecretsAcceptanceTests`: файл управления заглушки,
     `check.exitCode = 1`) → исход ручного Start: `Stopped` с сообщением
     `Configuration rejected by wireproxy…`. Однократность — по наблюдаемому
     поведению: после конца команды в журнале заглушки ровно одна проверка и
     ни одного процесса, в логе приложения одно сообщение об отказе, сообщение
     в меню сохраняется.
  В конце теста процесс останавливается и стенд убирается так же, как в
  существующих тестах композиции. Запустить на текущем коде: сценарии 1 и 3
  падают, сценарий 2 проходит (охраняет FR-005). Красную фазу (имена
  упавших проверок) записать в отчёт о реализации.
- [X] T003 [P] [US1] В `Tests/WireproxyCoreTests/RecoveryTests.swift` добавить
  подтверждающий тест (с пометкой «Подтверждающий»): `start()` на свежем
  супервизоре с неподтверждаемой записью экземпляра, без предварительного
  `recover()` → `.rejected`, `notice == .previousProcessUnverifiable`,
  запусков нет. Использовать подготовку из
  `unreadableRecordBlocksTheStartEvenIfTheAddressesAreFree`. Проходит на
  текущем коде.

### Implementation for User Story 1

- [X] T004 [US1] В `Sources/WireproxyManagerApp/Composition.swift`:
  в `assemble` заменить `Task { await supervisor.recover() }` на
  `Task { _ = await supervisor.start() }`, комментарий — «Восстановление
  управления и автоматический запуск при запуске приложения (FR-013 MVP,
  FR-001 003)»; в `installTestBuildAids` заменить `await supervisor.recover()`
  на `_ = await supervisor.start()`, аргументы `--test-*` оставить (R-2).
  Других изменений нет. Зелёная фаза: T001 — T003 и профильные тесты
  (`RecoveryTests`, `QuitTests`, тесты супервизора, `StateInventoryTests`,
  `RepetitionTests`, `LogWindowTimingTests`, `AutoStartTests`) проходят.

### Manual verification for User Story 1

- [X] T005 [US1] Ручная проверка на изолированной тестовой сборке по
  [quickstart.md](quickstart.md), разделы 2 — 3, сценарии 1 — 5 (сценарий 5 —
  Quit при работающей заглушке). Инструкции готовит агент, выполняет
  владелец; лишние процессы заглушки — только по проверенному PID. Итог
  записать в quickstart.md, раздел «Результат».

**Результат T001 — T004 (2026-12-05)**:

- T001: оба теста — PASS на текущем коде.
- Красная фаза T002 на коде до T004: сценарий 1 — FAIL (`process == .running`,
  журнал `["check", "run"]`, один процесс, состояние в композиции); сценарий
  3 — FAIL (сообщения нет); сценарий 2 — PASS (охраняет FR-005). T003 — PASS
  (подтверждающий).
- Зелёная фаза после T004: `AutoStartTests` 3/3, `WireproxyCoreTests`
  413/413, `StateInventoryTests`, `RepetitionTests` (2 ожидаемых known issue
  самопроверки, как в MVP), `LogWindowTimingTests` (замер окна пропускается
  без переменной замера, как в MVP) — PASS. `AutoStartTests` и тест
  композиции `StateInventoryTests` — 10 повторов подряд, все PASS.

**Checkpoint**: US1 работает; меню и Quit во время автоматического запуска —
существующим путём (research.md R-5).

---

## Phase 3: Завершение

- [X] T006 Полные прогоны Debug и Release (`swift test`, `swift test -c
  release`), `git diff --check`; итог записать в quickstart.md, раздел
  «Результат». Известный нестабильный тест MVP
  (`LaunchSequenceFactoryTests.secondStartDoesNotRunAnotherCheckUntilTheFirstIsConfirmedGone`)
  при падении — повторить адресно и записать как известный технический
  долг, а не как результат этой фичи.
- [X] T007 Одно независимое ревью изменений (ревьюер — по решению владельца),
  исправление подтверждённых замечаний, запись итога в quickstart.md; коммит
  — по решению владельца, без `.swiftpm/`.

  **Ревью 1 (Codex, 2026-12-05) — вердикт: «пока не готова к приёмке»**
  (исторический, сохраняется). Замечания, приняты владельцем:
  1. *Блокер* — тест отсутствия путей мог дать ложный PASS: признак конца
     Start `commandInFlight == false` совпадает с состоянием до начала
     команды.
  2. *Существенный дефект* — подготовка `StateInventoryTests` и
     `RepetitionTests` могла дать ложный FAIL по той же причине.

  **Исправление (2026-12-06)**: `Composition` хранит задачу Start,
  поставленную сборкой (`startup: Task<CommandResult, Never>?`), в обеих
  сборках; приложение её не ждёт, тестовая сборка выполняет `--test-*` после
  её конца. Тесты ждут конца этой задачи (`await task.value`) вместо опроса
  флага: `AutoStartTests` проверяют итог после конца задачи (без путей —
  `.rejected`), два существующих теста возвращают пути после её конца.
  Значение `Composition.startup` внесено в опись `StateInventoryTests`.
  Супервизор, модель состояний и поведение приложения не менялись
  (research.md R-2, R-3).

  **Ревью 2 (Codex, целевое повторное, 2026-12-06) — вердикт: PASS.** Оба
  замечания CLOSED: тест без путей проверяет итог после конца задачи
  `startup`; два существующих теста возвращают пути после её конца, порядок
  не зависит от исполнения на акторе. Регрессий от хранения задачи не
  выявлено: меню не ждёт Start, Quit идёт через `prepareToQuit`, в тестовой
  сборке `--test-*` выполняются после автоматического запуска. Принято
  владельцем. Проверки с реальным wireproxy и объектами входа остаются
  отложенными.

Отложенные проверки (quickstart.md, раздел 4: реальный wireproxy при
установке обновления, объекты входа при следующем входе) задачами этого этапа
не являются и до проведения выполненными не считаются.

---

## Dependencies & Execution Order

- T001 → T002, T003 → T004 → T005 → T006 → T007.
- T002 и T003 — разные файлы, можно параллельно; оба до T004 (TDD).
- T005 и T006 не зависят друг от друга по файлам кода, но T006 выполняется
  после ручной проверки, чтобы прогоны шли на итоговом коде.

## Parallel Example: User Story 1

```text
Task: "AutoStartTests — три сценария R-4 в Tests/AcceptanceTests/AutoStartTests.swift"
Task: "Подтверждающий тест start() с неподтверждаемой записью в Tests/WireproxyCoreTests/RecoveryTests.swift"
```

## Implementation Strategy

Одна история — это и есть MVP фичи: T001 — T005, затем T006 — T007 перед
коммитом.

## Покрытие

| Требование | Задачи |
|------------|--------|
| FR-001, SC-001 | T002 (1), T004, T005 (2, 4) |
| FR-002 | T004 (вызов Start), T002 (3) |
| FR-003, SC-002 | существующий `RecoveryTests.recordFoundOnlyAtTheStartCommandIsHandledTheSameWay` (R-4) |
| FR-004, SC-002 | T003 |
| FR-005, SC-003 | T002 (2), T005 (1) |
| FR-006 | T002 (3): одна проверка в журнале заглушки, одно сообщение в логе |
| FR-007, TR-002, SC-004 | T001, T004 (профильные тесты), T005 (3, 5), T006 |
| FR-008 | T004 (новых настроек и пунктов меню нет), T007 |
| TR-001 | T002, T003 до T004; Quit во время запуска — существующие `QuitTests` (R-4, R-5) |
| US1-7 (объекты входа) | отложенная проверка, quickstart.md, раздел 4 |
