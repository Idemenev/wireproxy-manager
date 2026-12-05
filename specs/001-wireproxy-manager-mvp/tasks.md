---

description: "Task list for Wireproxy Manager MVP"
---

# Tasks: Wireproxy Manager MVP

**Status**: Approved

**Approved**: 2026-11-30

<!-- Status may be changed to Approved and the approval date
     recorded only after explicit human approval. -->

**Input**: Design documents from `/specs/001-wireproxy-manager-mvp/`

**Prerequisites**: plan.md (утверждён 2026-11-30), spec.md (утверждена 2026-11-30), research.md, data-model.md, contracts/, quickstart.md

**Tests**: тестовые задачи обязательны. Конституция (принцип V) и TR-001 спецификации требуют TDD для управления
жизненным циклом процесса, функционального состояния приложения, обработки конфигурации, обработки ошибок и
восстановления, а также для настроек, логов, лимита хранилища и единственного экземпляра.

**UI verification**: визуальное представление проверяется документированными ручными сценариями (R-16, TR-002);
логика отображения — автоматическими тестами моделей.

**Organization**: задачи сгруппированы по пользовательским историям спецификации, внутри истории — по
компонентам: тест компонента, затем его реализация.

**Редакция**: порядок и тексты задач изменены 2026-11-30 по результатам `/speckit-analyze`; задачи
перенумерованы, их число прежнее — 159.

**Ревью и утверждение**: независимое ревью Codex 2026-11-30 дало пять замечаний — C1, H1 — H3 и M1; все
исправлены. При контрольной проверке C1, H2, H3 и M1 подтверждены закрытыми, заключение ревью: после уточнения
T092 можно переходить к реализации. T092 приведена к матрице R-12 по этому уточнению. Список задач утверждён
владельцем проекта 2026-11-30.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: можно выполнять параллельно с предшествующими незавершёнными задачами — другие файлы, нет зависимости
  от них. Задача, которая зависит от непосредственно предшествующей, пометки не имеет
- **[Story]**: история спецификации — US1, US2, US3, US4
- В описании указан точный путь файла

## Path Conventions

Один пакет Swift в корне репозитория, структура — по plan.md: `Sources/WireproxyCore/`,
`Sources/WireproxySystem/`, `Sources/WireproxyManagerApp/`, `Sources/wpm-measure/`,
`Sources/wpm-config-check/`, `Tests/…`, `Scripts/`, `App/`.

Уточнения структуры, которых нет в дереве plan.md:

- `Tests/TestSupport/` — общие подставные реализации портов; в состав приложения не входит;
- `Sources/WireproxySystem/AppDirectory.swift` и `Sources/WireproxySystem/SystemClock.swift` — в корне цели;
- `Sources/WireproxyCore/Config/Settings.swift` — настройки и проверка адреса проверки;
- `Sources/WireproxyManagerApp/Composition.swift` и `Sources/WireproxyManagerApp/WakeObserver.swift` — рядом с `AppDelegate.swift`;
- `specs/001-wireproxy-manager-mvp/reviews/` — результат независимого ревью реализации.

## Правила для исполнителя

- Рабочую VPN-конфигурацию и приватные ключи исполнитель не читает. Тесты и автоматические проверки используют
  только конфигурации с искусственными секретами из `Tests/Fixtures/`.
- Задачи с пометкой **«выполняет пользователь»** требуют эталонной сборки awg-wireproxy с рабочей конфигурацией
  или показа интерфейса. Исполнитель готовит инструкцию и файл результата, а прогон и запись результата делает
  пользователь. Такую задачу нельзя закрыть без записанного результата.
- Исходники и бинарник awg-wireproxy не изменяются и в репозиторий не копируются.
- Решения, обозначенные R-xx, — в research.md; сценарии US1-n — в spec.md; контракты — в contracts/.
- Ссылка вида «data-model.md `Entity.field`» означает: правила поля берутся из data-model.md и в задаче не
  повторяются.
- Коммит создаётся только по указанию пользователя.

### Цикл Red-Green-Refactor

- Работа идёт небольшими циклами по компонентам: тестовая задача, задача реализации того же компонента,
  рефакторинг. Следующий компонент начинается после зелёного прогона предыдущего.
- **Красный прогон** — тесты собраны и падают на проверке требуемого поведения. Ошибка сборки красным прогоном
  не считается: объявления без поведения, нужные для сборки, добавляются вместе с тестом.
- **Журнал** — `specs/001-wireproxy-manager-mvp/measurements/tdd-log.md`, одна строка на цикл: номера задач, команда, сколько тестов упало
  до реализации и сколько прошло после. Больше в журнал ничего не пишется.
- Задача реализации начинается только после красного прогона её теста; пометка [P] у соседних задач этого не
  отменяет.
- Приёмочные тесты, которые пишутся после циклов компонентов, записывают в журнал результат первого прогона.

### Требования, действующие с начала реализации

- Бюджеты SC-005 и SC-006, запрет телеметрии (FR-039) и ограничения на сеть и запись на диск действуют с первой
  задачи. С начала их охраняет `SourceRulesTests`; после сборки каждой истории выполняются короткий замер
  `Scripts/measure.sh quick` и прогон `StateInventoryTests`.
- Короткий замер — один прогон 120 секунд. Полные измерения, тест повторения, контрольный прогон телеметрии и
  продолжительный прогон остаются в фазе Polish.

### Ранние интеграционные проверки

- Ранние проверки не ждут необязательных для них компонентов: интерфейса, утилит, логов и проверки соединения.
- До готовности проверки конфигурации запуск допускается только в изолированном тестовом окружении: заглушка
  `FakeWireproxy`, искусственная конфигурация, временный каталог приложения, адреса на loopback.
- Эталонная сборка запускается только через полную последовательность запуска утверждённого плана: канонический
  снимок, предварительная проверка, проверка адресов, запись намерения.
- Задачи, помеченные как ворота, блокируют перечисленные после них задачи до записи результата.

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: пакет, каталоги, сборка `.app`, тестовые данные

- [X] T001 Создать `Package.swift`: цели `WireproxyCore`, `WireproxySystem`, `WireproxyManagerApp`, `wpm-measure`, `wpm-config-check`; тестовые цели `WireproxyCoreTests`, `WireproxySystemTests`, `AcceptanceTests`, `MeasurementTests`, `SourceRulesTests`; вспомогательные цели `TestSupport`, `FakeWireproxy`, `ProbeStubs`, `CrashHarness`; режим языка Swift 6, строгая проверка конкурентности, macOS 27, без сторонних зависимостей (R-01)
- [X] T002 Создать каталоги по дереву из plan.md и по одному файлу на цель: `Sources/<цель>/<Цель>.swift` с пустым объявлением для библиотек, `main.swift` для исполняемых целей, по одному пустому тесту в `Tests/<цель>/` для каждой тестовой цели; `swift build` и `swift test` должны завершаться успешно
- [X] T003 Создать `App/Info.plist`: `LSUIElement = YES`, идентификатор приложения, минимальная версия macOS 27 (R-02)
- [X] T004 [P] Создать `Scripts/make-app.sh`: собирает `build/WireproxyManager.app` из `swift build -c release`, подписывает с hardened runtime без entitlements (R-22) и печатает флаги подписи для ранней проверки 1
- [X] T005 [P] Создать `.gitignore` с `.build/` и `build/`
- [X] T006 [P] Создать тестовые конфигурации с искусственными секретами в `Tests/Fixtures/`: допустимые (с одним и с несколькими прокси, со связанным файлом, со ссылками на окружение) и по одной на каждый вид отказа из contracts/config-subset.md; `Tests/Fixtures/README.md` с указанием, что все секреты искусственные
- [X] T007 Ранняя проверка «туннель при минимальном окружении», часть 1 (quickstart.md, ранние проверки, шаг 5, R-06) — **выполняет пользователь** до циклов запуска процесса и окружения процесса (T041, T050); создать `specs/001-wireproxy-manager-mvp/measurements/early-checks.md` с шагами и местом для результата. Если проверка не проходит, R-06 пересматривается до продолжения работ

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: порты, сообщения приложения, настройки, единственный экземпляр, заглушка процесса, каркас приложения, ранняя проверка меню, утилита коротких замеров

**⚠️ CRITICAL**: ни одна история не начинается, пока фаза не завершена. Исключение — результат T026: он нужен только перед T083

**Основа тестирования**

- [X] T008 Объявить протоколы портов в `Sources/WireproxyCore/Ports/`: `Clock.swift`, `ProcessLauncher.swift`, `ProcessInspector.swift`, `SignalSender.swift`, `ConfigFileReader.swift`, `AddressProbe.swift`, `InstanceRecordStore.swift`, `SettingsStore.swift`, `InstanceLock.swift`, `ConnectivityProbe.swift`, `LogStore.swift`, `OutputConsumer.swift`, `MetricsReader.swift` (R-23)
- [X] T009 Создать подставные часы и подставные реализации портов в `Tests/TestSupport/` (`FakeClock.swift`, `FakeProcessLauncher.swift`, `FakeProcessInspector.swift`, `FakeSignalSender.swift`, `FakeFiles.swift`, `FakeStores.swift`, `FakeProbe.swift`), завершением операций которых управляет тест

**Цикл: каталог сообщений приложения**

- [X] T010 Написать тесты каталога сообщений в `Tests/WireproxyCoreTests/DiagnosticMessageTests.swift` (R-26, TR-005, data-model.md `DiagnosticMessage`): каждому виду соответствует текст из contracts/ui.md; поля только разрешённых типов; системная ошибка с искусственным секретом в тексте не попадает в сообщение; ошибка без кода даёт общее сообщение
- [X] T011 Реализовать `DiagnosticMessage` и каталог текстов в `Sources/WireproxyCore/Diagnostics/DiagnosticMessage.swift` и `Sources/WireproxyCore/Diagnostics/MessageCatalogue.swift`: закрытый перечень видов без свободных строк по data-model.md `DiagnosticMessage`; виды и тексты — по contracts/ui.md

**Цикл: настройки**

- [X] T012 [P] Написать тесты настроек в `Tests/WireproxyCoreTests/SettingsTests.swift` (FR-004, FR-043, FR-044): data-model.md `Settings.binaryPath`, `Settings.configPath`, `Settings.checkURL` — сохранение и восстановление, значение по умолчанию, отклонение некорректного адреса с сохранением прежнего
- [X] T013 Реализовать `Settings` и проверку адреса проверки в `Sources/WireproxyCore/Config/Settings.swift` по data-model.md `Settings.binaryPath`, `Settings.configPath`, `Settings.checkURL`
- [X] T014 Написать тесты адаптера настроек в `Tests/WireproxySystemTests/UserDefaultsSettingsStoreTests.swift` на отдельном домене настроек: запись, чтение после пересоздания хранилища, отсутствие значений
- [X] T015 Реализовать `Sources/WireproxySystem/Settings/UserDefaultsSettingsStore.swift` (R-20)

**Цикл: каталог приложения**

- [X] T016 [P] Написать тесты каталога приложения в `Tests/WireproxySystemTests/AppDirectoryTests.swift`: создание `~/Library/Application Support/WireproxyManager` во временном расположении с режимом 0700, файлы 0600 (contracts/storage.md)
- [X] T017 Реализовать `Sources/WireproxySystem/AppDirectory.swift`: создание каталога приложения и задание режимов; расположение передаётся параметром (R-14)

**Цикл: единственный экземпляр**

- [X] T018 Написать тесты блокировки единственного экземпляра в `Tests/WireproxySystemTests/InstanceLockTests.swift` (R-09, FR-042): блокировка получена; занята другим дескриптором — исход «занята»; операция открытия файла возвращает системную ошибку — исход «системная ошибка»; повторных попыток нет
- [X] T019 Реализовать `Sources/WireproxySystem/SingleInstance/InstanceLock.swift`: исключительная неблокирующая блокировка `instance.lock`, три исхода по R-09
- [X] T020 [P] Написать тесты решения при запуске приложения в `Tests/WireproxyCoreTests/StartupDecisionTests.swift` (US1-33, US1-53, TR-007): блокировка получена — продолжить; занята — завершиться без сообщения; системная ошибка — сообщение `Wireproxy Manager cannot start: single-instance check failed.` и завершение, запись экземпляра не читается, сигналов нет
- [X] T021 Реализовать `Sources/WireproxyCore/Supervisor/StartupDecision.swift` по R-09

**Инфраструктура**

- [X] T022 [P] Реализовать `Sources/WireproxySystem/SystemClock.swift` — системная реализация порта часов с таймерами без допуска на опоздание (R-12)
- [X] T023 Реализовать базовую заглушку `Tests/FakeWireproxy/main.swift` по разделу «Тестовая заглушка» contracts/process-launch.md: читает конфигурацию из stdin; записывает в журнал теста контрольную сумму, аргументы, окружение и время вызова; режим `-n` с заданным выводом, кодом, объёмом вывода и зависанием; завершение с заданным кодом или по сигналу; игнорирование `SIGINT`; замена себя через `exec`; простой HTTP-прокси на заданном loopback-адресе, чтобы тест мог проверить фактическое прохождение запроса
- [X] T024 [P] Написать `Tests/SourceRulesTests/SourceRulesTests.swift` (R-06, R-19): сетевые API только в `Sources/WireproxySystem/Probe/`; сокеты — только в `ProcessOutput/` и в пробе занятости адресов; запись на диск и в настройки — только в хранилищах настроек, логов и записи экземпляра; вызовов `kill(`, `Process.interrupt()`, `Process.terminate()` нет нигде
- [X] T025 Реализовать каркас приложения в `Sources/WireproxyManagerApp/AppDelegate.swift` и `Sources/WireproxyManagerApp/Composition.swift`: политика `.accessory`; блокировка единственного экземпляра до создания значка; при системной ошибке — окно с сообщением каталога и завершение; значок-заглушка в строке меню (R-02, R-09)

**Ранняя проверка 6 — ворота для реализации меню**

- [X] T026 Ранняя проверка 6 (quickstart.md, R-13): написать `Tests/MeasurementTests/MenuTrackingTests.swift` в сокращённом виде — открывает настоящее меню значка на 12 секунд; таймер через `SystemClock` в общих режимах цикла событий обновляет пункт меню; первое обновление не позже 2 секунд, следующие через 5 ± 0,5 секунды; запускается при `WPM_UI_TESTS=1`. Запуск — **выполняет пользователь** в сеансе с экраном; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`. Если обновления при открытом меню не приходят, способ доставки пересматривается до реализации меню (R-13)

**Утилита измерений для коротких проверок**

- [X] T027 Реализовать `Sources/wpm-measure/main.swift` и `Sources/wpm-measure/Sampler.swift`: процессорное время, physical footprint и счётчик максимума за время жизни процесса через `proc_pid_rusage`; ежесекундные значения; запись модели компьютера, версии системы и идентификатора сборки (R-17). Выделение всплесков активности с порогом 2 миллисекунды — отдельная функция в `Sampler.swift`; её тест `Tests/MeasurementTests/BurstDetectionTests.swift` пишется первым
- [X] T028 Реализовать `Scripts/measure.sh`: режимы `closed`, `open`, `flood` и профили `reproducible`, `acceptance`; три повтора; сравнение с предыдущим сохранённым замером; результат в `specs/001-wireproxy-manager-mvp/measurements/` (R-17); режим `quick` — один прогон 120 секунд с заглушкой при закрытом меню — для коротких промежуточных проверок; режимы `open` и `flood` проверяются прогоном в T152

**Checkpoint**: пакет собирается, тесты фазы проходят, приложение запускается значком в строке меню, тест ранней проверки 6 написан

---

## Phase 3: User Story 1 - Управление прокси из строки меню (Priority: P1) 🎯 MVP

**Goal**: указать исполняемый файл и конфигурацию, запускать, останавливать и перезапускать wireproxy из строки меню и видеть состояние процесса; управление сохраняется после аварийного завершения приложения

**Independent Test**: указать пути, выбрать Start — процесс работает, адреса прокси принимают соединения; выбрать Stop — процесса нет, адреса свободны (quickstart.md, «Позитивная интеграционная проверка», шаги 1 — 4, 8 — 10)

### Tests and Implementation for User Story 1 ⚠️

> В каждом цикле тест пишется первым и падает на проверке поведения до реализации

**Цикл: запись экземпляра и итог проверки принадлежности (R-08)**

- [X] T029 [P] [US1] Написать `Tests/WireproxyCoreTests/OwnershipCheckTests.swift` с подставным источником сведений о процессах: data-model.md `OwnershipCheck` и `InstanceRecord.state`, `InstanceRecord.bootSessionUUID`, `InstanceRecord.launchMarker`, `InstanceRecord.executablePath`, `InstanceRecord.pid`, `InstanceRecord.pidVersion`, `InstanceRecord.processStartTime` — четыре итога; под записанным PID экземпляр с другой версией PID; чужой процесс с тем же PID; процесс после `exec`; маркер у двух процессов; другой сеанс загрузки; сведения временно недоступны и затем возвращаются
- [X] T030 [US1] Реализовать `Sources/WireproxyCore/Supervisor/InstanceRecord.swift` и `Sources/WireproxyCore/Supervisor/OwnershipCheck.swift`: data-model.md `InstanceRecord.state`, `InstanceRecord.bootSessionUUID`, `InstanceRecord.launchMarker`, `InstanceRecord.executablePath`, `InstanceRecord.listeners`, `InstanceRecord.proxies`, `InstanceRecord.pid`, `InstanceRecord.pidVersion`, `InstanceRecord.processStartTime`; последовательность «токен — признаки — повторный токен» и четыре итога `OwnershipCheck` (R-08)

**Цикл: хранилище записи экземпляра**

- [X] T031 [US1] Написать `Tests/WireproxySystemTests/InstanceRecordFileStoreTests.swift` (contracts/storage.md): атомарное сохранение записей `launching` и `running`; data-model.md `InstanceRecord.listeners`, `InstanceRecord.proxies` — в файле только адреса и имена служебных переменных, значений искусственных секретов нет; система подтвердила отсутствие файла — «записи нет»; файл не читается либо не разбирается либо содержит имя переменной вне перечня — «сведения недоступны», файл не удалён и не изменён
- [X] T032 [US1] Реализовать `Sources/WireproxySystem/ProcessControl/InstanceRecordFileStore.swift`: атомарное сохранение; чтение с тремя исходами — запись, «записи нет», «сведения недоступны» (R-08, contracts/storage.md)

**Цикл: сведения о процессе и событие завершения**

- [X] T033 [P] [US1] Написать `Tests/WireproxySystemTests/ProcessInspectorTests.swift` на настоящих процессах заглушки: получение audit token; чтение маркера и служебных переменных из окружения, в том числе после того, как родителем стал PID 1; канонический путь исполняемого файла; время старта; отсутствующий процесс отличается от процесса другого пользователя. В той же задаче написать `Tests/WireproxySystemTests/ProcessExitMonitorTests.swift` (R-08): событие приходит после завершения процесса, родителем которого стал PID 1; подписка, созданная до завершения, событие не теряет; процесс уже завершён к моменту подписки; пока процесс жив, события нет
- [X] T034 [US1] Реализовать `Sources/WireproxySystem/ProcessInspection/ProcessInspector.swift`: audit token через порт имени задачи, окружение через `KERN_PROCARGS2`, канонический путь, время старта, перечень процессов пользователя (R-08)
- [X] T035 [US1] Реализовать `Sources/WireproxySystem/ProcessInspection/ProcessExitMonitor.swift`: событие ядра о завершении восстановленного процесса; подписка создаётся до подтверждения принадлежности (R-08). Начинается после красного прогона `ProcessExitMonitorTests` из T033

**Цикл: сигналы по audit token**

- [X] T036 [P] [US1] Написать `Tests/WireproxySystemTests/AuditTokenSignalSenderTests.swift`: сигнал по токену доходит до заглушки; сигнал с неверной версией PID получает отказ, а процесс продолжает работать; после завершения процесса — отказ «нет такого процесса»
- [X] T037 [US1] Реализовать `Sources/WireproxySystem/ProcessControl/AuditTokenSignalSender.swift`: `proc_signal_with_audittoken`; сигнал 0 не используется (R-08)
- [X] T038 [US1] Написать `Tests/WireproxySystemTests/ProcessIdentitySlowTests.swift` с настоящим повторным использованием PID; запускается только при `WPM_SLOW_TESTS=1` (quickstart.md); обязательный прогон перед приёмкой записывается в T157 (R-23)

**Цикл: пара сокетов вывода (R-07)**

- [X] T039 [P] [US1] Написать `Tests/WireproxySystemTests/OutputSocketPairTests.swift` (R-07): запрошенные и фактические размеры буферов; меньший фактический размер даёт сообщение `Process output buffer is smaller than requested.`; заглушка пишет при непрочитанной очереди и не ждёт; конец сокета приложения процессом не наследуется; чтение до опустошения после завершения процесса
- [X] T040 [US1] Реализовать `Sources/WireproxySystem/ProcessOutput/OutputSocketPair.swift` и `Sources/WireproxySystem/ProcessOutput/OutputReader.swift`: пара датаграммных сокетов, запрошенные и фактические размеры буферов, чтение по событию до опустошения, передача данных в порт `OutputConsumer`; до истории 3 потребитель отбрасывает данные (R-07)

**Цикл: запуск процесса (R-06)**

- [X] T041 [US1] Написать `Tests/WireproxySystemTests/ProcessLauncherTests.swift` с заглушкой: аргументы ровно `-c /dev/stdin`; контрольная сумма stdin равна сумме переданных байт; процесс получает только переданное окружение — `DYLD_INSERT_LIBRARIES`, `GODEBUG`, `WIREPROXY_ADMIN`, `HTTP_PROXY`, `PATH`, `HOME` из окружения теста до него не доходят; после запуска содержимое, права и время изменения исполняемого файла заглушки прежние (FR-005, TR-003)
- [X] T042 [US1] Реализовать `Sources/WireproxySystem/ProcessControl/ProcessLauncher.swift`: `Foundation.Process`, stdin со снимком, явное окружение, пара сокетов на stdout и stderr, рабочий каталог, причина завершения (R-06)

**Ранние проверки 1 и 2 — ворота для последовательности запуска и супервизора**

- [X] T043 [US1] Реализовать временную связку для ранних проверок в `Sources/WireproxyManagerApp/Composition.swift`: Start и Stop из меню-заглушки напрямую через адаптеры запуска, записи экземпляра, сведений о процессе и сигналов, без `Supervisor`. Связка запускает только заглушку `FakeWireproxy` с искусственной конфигурацией, во временном каталоге приложения и на loopback; пути берутся из отдельного тестового домена настроек. Связка только вызывает протестированные компоненты, собственной логики управления процессом не содержит и удаляется в T087; запуск эталонной сборки через неё запрещён до перевода на `LaunchSequence` в T068
- [X] T044 [US1] Ранние проверки 1 и 2 (quickstart.md, R-08) в изолированном тестовом окружении — **выполняет пользователь**: подтвердить hardened runtime у `build/WireproxyManager.app`; Start и Stop заглушки `FakeWireproxy` по audit token из собранного приложения; после аварийного завершения приложения заглушка найдена по маркеру в окружении и остановлена; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`. Если проверка 1 не проходит, R-08 пересматривается до продолжения работ. Случай с паролем прокси относится к истории 2

**Цикл: адрес прослушивания**

- [X] T045 [P] [US1] Написать `Tests/WireproxyCoreTests/BindAddressTests.swift` по таблице «Адрес прокси» contracts/config-subset.md: допустимы `127.x.y.z:порт` и `[::1]:порт`; отклоняются имя хоста, краткая форма, ведущие нули, `[::ffff:…]`, порт 0, именованный порт, ссылка на окружение, адреса вне loopback (FR-017)
- [X] T046 [US1] Реализовать `Sources/WireproxyCore/Config/BindAddress.swift`: разбор и нормальная форма адреса прослушивания (FR-017)

**Цикл: разбор подмножества (R-04)**

- [X] T047 [US1] Написать `Tests/WireproxyCoreTests/ConfigSubsetParserTests.swift`: каждая строка таблицы «Что отклоняется» из contracts/config-subset.md даёт свой вид отказа (data-model.md `ConfigRefusal`), включая `%(` в любом ключе обоих файлов и секцию `[DEFAULT]`; допустимые формы строк, секций и ключей принимаются; правила `WGConfig` и связанного файла
- [X] T048 [US1] Реализовать виды отказов в `Sources/WireproxyCore/Config/ConfigRefusal.swift` по data-model.md `ConfigRefusal` и contracts/config-subset.md
- [X] T049 [US1] Реализовать `Sources/WireproxyCore/Config/ConfigSubsetParser.swift`: строгое подмножество по contracts/config-subset.md, включая связанный файл `WGConfig`

**Цикл: окружение процесса и прокси (R-06)**

- [X] T050 [US1] Написать `Tests/WireproxyCoreTests/ChildEnvironmentTests.swift` (R-06): data-model.md `ConfigSnapshot.environment`, `ProxyEndpoint.kind`, `ProxyEndpoint.host`, `ProxyEndpoint.port`, `ProxyEndpoint.credentials`, `ProxyEndpoint.credentialVariables` — фиксированные имена служебных переменных, раздельные для HTTP и SOCKS5, номер по порядку секции; имя и пароль прокси всегда служебной ссылкой; ссылка на имя с началом `WIREPROXY_` в любом регистре, пустая переменная и ссылка вне трёх ключей — отказ; значение снимается один раз; `Password = $GODEBUG` даёт значение под служебным именем, а не под `GODEBUG`
- [X] T051 [US1] Реализовать `Sources/WireproxyCore/Config/ProxyEndpoint.swift` и `Sources/WireproxyCore/Config/ChildEnvironment.swift`: data-model.md `ProxyEndpoint.kind`, `ProxyEndpoint.host`, `ProxyEndpoint.port`, `ProxyEndpoint.credentials`, `ProxyEndpoint.credentialVariables`, `ConfigSnapshot.environment`; фиксированные служебные имена по R-06

**Цикл: канонический снимок (R-03)**

- [X] T052 [US1] Написать `Tests/WireproxyCoreTests/CanonicalSnapshotTests.swift`: data-model.md `ConfigSnapshot.canonicalText`, `ConfigSnapshot.digest`, `ConfigSnapshot.sources`, `ConfigSnapshot.listeners`, `ConfigSnapshot.proxies` — текст совпадает с ожидаемым байт в байт; строки `WGConfig` нет; нет `%(`; значение с `$` в начале — только служебная ссылка; повторный разбор снимка даёт те же данные; `ListenPort` секции `[Interface]` в адреса прослушивания не входит
- [X] T053 [US1] Реализовать `Sources/WireproxyCore/Config/ConfigSnapshot.swift`: запись канонической формы и data-model.md `ConfigSnapshot.canonicalText`, `ConfigSnapshot.digest`, `ConfigSnapshot.sources`, `ConfigSnapshot.listeners`, `ConfigSnapshot.proxies`; снимок только в памяти (R-03)

**Цикл: чтение файлов конфигурации (R-05)**

- [X] T054 [P] [US1] Написать `Tests/WireproxySystemTests/ConfigFileReaderTests.swift` (R-05): data-model.md `ConfigSource.path`, `ConfigSource.device`, `ConfigSource.inode`, `ConfigSource.contentDigest` — обычный файл; чужой владелец; биты группы и остальных; ACL; размер больше 1 МиБ; подмена цели символической ссылки; именованный канал и каталог по пути; изменение файла во время чтения; файлы пользователя и их права после теста не изменены
- [X] T055 [US1] Реализовать `Sources/WireproxySystem/ConfigFiles/ConfigFileReader.swift`: открытие без ожидания, проверки по дескриптору, чтение из того же дескриптора, data-model.md `ConfigSource.path`, `ConfigSource.device`, `ConfigSource.inode`, `ConfigSource.contentDigest` (R-05)

**Цикл: подготовка и сверка перед запуском**

- [X] T056 [US1] Написать `Tests/WireproxyCoreTests/ConfigPreparationTests.swift` (FR-064): сверка файлов перед запуском — изменены содержимое, права, ACL, цель ссылки, файл заменён переименованием, то же для связанного файла: снимок строится заново; три расхождения подряд — отказ; снимка на диске нет
- [X] T057 [US1] Реализовать `Sources/WireproxyCore/Config/ConfigPreparation.swift`: чтение, разбор, снимок и сверка файлов перед запуском с повтором до трёх раз (R-03, FR-064)

**Цикл: утилита проверки конфигурации**

- [X] T058 [US1] Написать тесты утилиты в `Tests/AcceptanceTests/ConfigCheckToolTests.swift`: печатает `configuration accepted` либо виды отказов и имена файлов без содержимого конфигурации; режим `--sockets` печатает только виды секций, адреса и порты (R-03, quickstart.md)
- [X] T059 [US1] Реализовать `Sources/wpm-config-check/main.swift` по тестам утилиты

**Цикл: занятость адресов (R-11)**

- [X] T060 [P] [US1] Написать `Tests/WireproxySystemTests/ListenAddressProbeTests.swift` (R-11): свободный адрес TCP и UDP; занятый адрес; все занятые адреса собраны; пробный сокет освобождён
- [X] T061 [US1] Реализовать `Sources/WireproxySystem/ProcessControl/ListenAddressProbe.swift` (R-11)

**Цикл: предварительная проверка (R-06)**

- [X] T062 [P] [US1] Написать `Tests/WireproxySystemTests/PreflightRunnerTests.swift` (R-06): аргументы ровно `-n -c /dev/stdin`; отдельный канал вывода; `Config OK` с кодом 0 — принято; лишняя строка, ненулевой код, пустой вывод — отказ; вывод 1 МБ не растит память и не останавливает процесс; зависший процесс завершается по токену через 10 секунд; текст заглушки с искусственным секретом не попадает ни в сообщения, ни в записи; содержимое, права и время изменения исполняемого файла заглушки после проверки прежние (FR-005, TR-003)
- [X] T063 [US1] Реализовать `Sources/WireproxySystem/ProcessControl/PreflightRunner.swift`: отдельный процесс и отдельный канал вывода, сравнение первых 64 байт с `Config OK`, предел 10 секунд, завершение по токену (R-06)

**Цикл: типы состояния и значка**

- [X] T064 [P] [US1] Написать `Tests/WireproxyCoreTests/IconStateTests.swift`: data-model.md `IconState` и `ConnectivityState` — порядок условий и таблица смешанных состояний, включая `checkUnavailable` у всех прокси (FR-003, US2-26, US2-33, US2-39)
- [X] T065 [US1] Реализовать `Sources/WireproxyCore/Supervisor/ProcessState.swift`, `Sources/WireproxyCore/Supervisor/OperationNotice.swift`, `Sources/WireproxyCore/Supervisor/PreflightResult.swift`, `Sources/WireproxyCore/Supervisor/ManagedProcess.swift` по data-model.md `ProcessState`, `OperationNotice`, `PreflightResult`, `ManagedProcess.identity`, `ManagedProcess.token`, `ManagedProcess.origin`, `ManagedProcess.startedAt`, `ManagedProcess.listeners`, `ManagedProcess.proxies`, `ManagedProcess.output`; типы `Sources/WireproxyCore/Connectivity/ConnectivityState.swift` и `Sources/WireproxyCore/Presentation/IconState.swift` по data-model.md `ConnectivityState`, `IconState`. В этой задаче — объявления типов и логика `IconState`; переходы `ProcessState` реализуются в T074

**Цикл: последовательность запуска**

- [X] T066 [US1] Написать `Tests/WireproxyCoreTests/LaunchSequenceTests.swift`: порядок девяти шагов contracts/process-launch.md; каждый итог data-model.md `PreflightResult` и его сообщение; занятые адреса — `Proxy address unavailable` со всеми адресами (FR-016); запись `launching` не сохранена — процесс не запускается, `Failed (launch error)`; data-model.md `ManagedProcess.identity`, `ManagedProcess.token`, `ManagedProcess.origin`, `ManagedProcess.startedAt`, `ManagedProcess.listeners`, `ManagedProcess.proxies`, `ManagedProcess.output` после успешного запуска; при успешной проверке записывается `Configuration validated`; процесс проверки и управляемый процесс получают одни и те же байты снимка; окружение процесса проверки — только служебные переменные, управляемого — они же и маркер; переменная, изменённая между проверкой и запуском, приходит со значением проверки
- [X] T067 [US1] Реализовать `Sources/WireproxyCore/Supervisor/LaunchSequence.swift`: девять шагов contracts/process-launch.md, запись намерения до запуска, подтверждение принадлежности после запуска

**Ранние проверки 3 — 5 и проверки конфигурации 7, 8, 10 с эталонной сборкой — ворота для супервизора**

- [X] T068 [US1] Ранние проверки 3, 4, вторая часть проверки 5 и проверка конфигурации 7 (quickstart.md, R-03, R-06, R-08) с эталонной сборкой и рабочей конфигурацией — **выполняет пользователь**. До прогона исполнитель переводит временную связку в `Sources/WireproxyManagerApp/Composition.swift` на `LaunchSequence`: эталонная сборка запускается только через полную последовательность запуска — канонический снимок, предварительная проверка, проверка адресов, запись намерения. Порядок: `wpm-config-check` — конфигурация укладывается в подмножество; Start и Stop — `SIGINT` по токену, процесса нет, адреса свободны; опознание эталонного процесса после аварийного завершения приложения; туннель при окружении из одних служебных переменных; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`
- [X] T069 [US1] Проверки конфигурации 8 и 10 из раздела «Ранние интеграционные проверки» quickstart.md на эталонном бинарнике с искусственными конфигурациями и адресами на loopback. Проверка 8 — **выполняет пользователь**: Start из меню через ту же связку с `LaunchSequence`, фактически слушающие адреса совпадают с ожидаемыми для каждой формы снимка. Проверка 10 — исполнитель: `experiments/interp-env/run.sh` даёт сохранённые результаты; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`

**Цикл: супервизор — состояния, остановка, перезапуск, выход (R-10, R-21)**

- [X] T070 [P] [US1] Написать `Tests/WireproxyCoreTests/SupervisorStateTests.swift`: переходы data-model.md `ProcessState` и значения `OperationNotice`; команда в переходном состоянии отклоняется без очереди (FR-011); причины сбоя `exit code`, `signal`, `unknown reason`, `launch error` (FR-021, FR-055); остановка по команде, включая принудительную, даёт `stopped` (FR-053); после аварийного завершения и после ошибки запуска новый процесс сам не запускается (FR-014, US1-13, US1-16); из `failed` команда Start заново проходит проверки перед запуском, при сохраняющейся причине показана актуальная ошибка, а Start остаётся доступной (FR-047, US1-11, US1-44)
- [X] T071 [P] [US1] Написать `Tests/WireproxyCoreTests/StopSequenceTests.swift` (FR-009, FR-057, SC-003, SC-017, SC-018): `SIGINT` по токену; через 5 секунд `SIGKILL`; через 6 секунд `Stop failed` и состояние `Running`; нет токена — сигнал не отправляется, `Stop failed`; отказ «нет такого процесса» — остановка успешна после подтверждения отсутствия; занятость прежних адресов другим процессом на успешность остановки не влияет — `Stopped` (US1-24)
- [X] T072 [P] [US1] Написать `Tests/WireproxyCoreTests/RestartSequenceTests.swift` (FR-010, R-03, SC-016 — SC-018): отказ разборщика и отказ предварительной проверки — прежний экземпляр работает, сигналов нет, `Running`; успешный перезапуск — вызов `-n` раньше `SIGINT`, проверка адресов и сверка файлов после завершения, запуск последним; после остановки адрес занят — `Stopped` и `Proxy address unavailable`; файл изменён после проверки — допустимое содержимое проверено заново и запущено, недопустимое — запуск заблокирован, прежний экземпляр не восстановлен; процесс проверки завис — через 10 секунд завершён, перезапуск отклонён; прежний экземпляр не завершился за 6 секунд — новый не запускается, `Stop failed` (US1-19)
- [X] T073 [P] [US1] Написать `Tests/WireproxyCoreTests/QuitTests.swift` (FR-012, FR-059, FR-066, SC-003, SC-017, SC-018): выход при работающем процессе останавливает его; неудавшаяся остановка отменяет выход по команде пользователя; завершение по инициативе системы — попытка остановки и согласие; выход во время запуска или перезапуска отменяет ожидающий запуск и завершает процесс проверки; занятость прежних адресов после остановки выходу не мешает (US1-23)
- [X] T074 [US1] Реализовать `Sources/WireproxyCore/Supervisor/Supervisor.swift` — актор с конечным автоматом: Start, Stop, Restart, отклонение команд в переходах, остановка по токену с порогами 5 и 6 секунд, перезапуск с подготовкой до остановки (R-10, FR-009 — FR-011). Реализовывать по одному набору тестов за цикл: состояния, остановка, перезапуск, выход

**Цикл: восстановление управления**

- [X] T075 [P] [US1] Написать `Tests/WireproxyCoreTests/RecoveryTests.swift` (FR-013, FR-067): сбой приложения на каждом из пяти этапов таблицы R-08 и последующее восстановление; свой процесс взят под управление с адресами из записи; итоги «сведения недоступны» и «неоднозначно» — процесс не взят, сигналов нет, Start отклонён сообщением `Previous wireproxy process cannot be verified.`; работающий прежний процесс, недоступная запись и свободные адреса новой конфигурации — Start отклонён, второй процесс не запущен; контрольный случай без файла записи и без прежнего процесса — Start разрешён
- [X] T076 [US1] Реализовать `Sources/WireproxyCore/Supervisor/Recovery.swift`: восстановление при запуске приложения по записи экземпляра, повтор при «сведения недоступны» до трёх раз с паузой 0,5 секунды и перед каждой командой Start (R-08)

**Приёмочные тесты истории (TR-005 — TR-007)**

- [X] T077 [P] [US1] Реализовать `Tests/CrashHarness/main.swift`: выполняет шаги 6 — 9 последовательности запуска и аварийно завершается на заданном этапе (contracts/process-launch.md)
- [X] T078 [P] [US1] Написать `Tests/AcceptanceTests/ConfigAcceptanceTests.swift` (TR-006, SC-019): wildcard-адрес и адрес вне loopback блокируют запуск; транспортный сокет туннеля вне loopback не блокирует (US1-49); небезопасные права связанного файла; неоднозначная конфигурация; изменение файла и цели ссылки между проверкой и запуском
- [X] T079 [P] [US1] Написать `Tests/AcceptanceTests/ProcessOwnershipAcceptanceTests.swift` (TR-007, SC-020) с заглушкой и `CrashHarness`: повторное использование PID; вторая копия приложения; изменение настроек при работающем процессе (US1-34, US1-35); выход во время перезапуска; сбой на каждом этапе запуска; системная ошибка блокировки единственного экземпляра (US1-53); на настоящих часах после Start, Stop, завершения сигналом и завершения с кодом состояние, опубликованное супервизором, совпадает с фактическим не позже 2 секунд (FR-020, SC-002, SC-013)
- [X] T080 [P] [US1] Написать `Tests/AcceptanceTests/LaunchSecretsAcceptanceTests.swift` (US1-50, TR-005): значений искусственных секретов нет в аргументах процесса проверки и управляемого процесса, в записи экземпляра и в сообщениях приложения об отказах

**Цикл: модель меню (FR-003, FR-011, FR-019)**

- [X] T081 [P] [US1] Написать `Tests/WireproxyCoreTests/MenuModelTests.swift`: таблица «Доступность команд» contracts/ui.md для каждого состояния; пока пути не заданы, Start недоступна; надписи состояний и ошибок операций; сообщение отказа проверки конфигурации с разрешёнными полями (FR-011, FR-016 — FR-018, FR-037)
- [X] T082 [US1] Реализовать `Sources/WireproxyCore/Presentation/MenuModel.swift`: состояние процесса, ошибка операции, доступность команд и тексты по contracts/ui.md

**Интерфейс и сборка истории**

- [X] T083 [US1] Реализовать `Sources/WireproxyManagerApp/StatusItem/StatusItemController.swift` и `Sources/WireproxyManagerApp/StatusItem/MenuBuilder.swift`: значок по `IconState` с символами и описаниями для VoiceOver из contracts/ui.md; меню и команды Start, Stop, Restart, Settings…, Quit
- [X] T084 [US1] Реализовать `Sources/WireproxyManagerApp/SettingsWindow/SettingsView.swift` и `Sources/WireproxyManagerApp/SettingsWindow/SettingsWindowController.swift`: выбор исполняемого файла и конфигурации; значка в Dock при открытом окне нет (FR-002, FR-004)
- [X] T085 [US1] Реализовать завершение приложения в `Sources/WireproxyManagerApp/AppDelegate.swift`: отложенное решение `applicationShouldTerminate`, различие выхода по команде и по инициативе системы (R-21)
- [X] T086 [US1] Написать `Tests/AcceptanceTests/StateInventoryTests.swift` (R-19, SC-023): обход всего состояния приложения средствами отражения после каждого события сценария; каждое хранимое значение есть в описи data-model.md; размеры коллекций в границах в каждой точке. В истории 1 сценарий охватывает запуск, остановку, сбой и выход; сценарий дополняется при сборке следующих историй. Если отражение не даёт полного перечня, использовать запасной способ из R-19 и записать это
- [X] T087 [US1] Собрать историю 1 в `Sources/WireproxyManagerApp/Composition.swift`: временная связка заменена на `Supervisor`; восстановление управления при запуске; передача состояния в меню. До истории 3 порт `LogStore` реализован отбрасывающей заглушкой, поэтому записи в логе (FR-052, FR-055, `Configuration validated`) подтверждаются в истории 3. После сборки: короткий замер `Scripts/measure.sh quick` со сравнением с SC-005 и SC-006 и прогон `StateInventoryTests`; по одной строке результата в `specs/001-wireproxy-manager-mvp/measurements/interim.md`

**Проверки конфигурации 9 и 11 на собранной истории**

- [X] T088 [US1] Проверки конфигурации 9 и 11 из раздела «Ранние интеграционные проверки» quickstart.md с рабочей конфигурацией — **выполняет пользователь**: параметры AmneziaWG 2.0 доходят через снимок — запросы стороннего клиента через оба прокси получают 204, показ `Available` подтверждается в T112 и T154; перезапуск с отклонённой конфигурацией оставляет процесс работать с прежним PID; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`

### UI Verification for User Story 1

- [X] T089 [US1] Составить и выполнить ручные сценарии в `specs/001-wireproxy-manager-mvp/manual-tests/us1-menu.md` — **выполняет пользователь**: значок без значка в Dock (US1-1); надписи на английском при неанглийском языке системы (US1-12); доступность команд в каждом состоянии (US1-41, US1-46); вторая копия не создаёт второго значка (US1-33); окно ошибки проверки единственности экземпляра (US1-53); запуск, остановка и перезапуск — не более двух действий из строки меню, без терминала (SC-001); записать дату, версию сборки и результат

**Checkpoint**: история 1 работает самостоятельно — запуск, остановка, перезапуск и восстановление управления из строки меню. Откладывается до следующих историй: записи в логе (FR-052, FR-055, `Configuration validated`) — до истории 3; показ и проверка адресов прокси из конфигурации (US1-40) и сценарии 51 и 52 — до истории 2; команда View Logs из US1-46 — до истории 3

---

## Phase 4: User Story 2 - Проверка фактической работоспособности прокси (Priority: P2)

**Goal**: отдельное от процесса состояние соединения для каждого прокси, автоматические и ручные проверки только через прокси

**Independent Test**: при запущенном процессе выполнить проверку — для HTTP и SOCKS5 показан результат; нарушить туннель при живом процессе — процесс `Running`, соединение `Unavailable` (quickstart.md, «Позитивная интеграционная проверка», шаги 3 — 5)

### Tests and Implementation for User Story 2 ⚠️

> В каждом цикле тест пишется первым и падает на проверке поведения до реализации

**Цикл: проба соединения (R-12)**

- [X] T090 [US2] Дополнить `Tests/FakeWireproxy/main.swift`: SOCKS5-прокси на заданном loopback-адресе; у обоих прокси — требование имени и пароля, молчание и закрытый порт по указанию теста; журнал каждого принятого и исходящего соединения и предъявленных учётных данных (contracts/process-launch.md)
- [X] T091 [P] [US2] Реализовать заглушку целевого сервера в `Tests/ProbeStubs/TargetServer.swift` и `Tests/ProbeStubs/TestCertificate.swift`: тестовый сертификат создаётся системной утилитой `openssl` во временном каталоге; ответы 204, 200, перенаправление, неверный сертификат; журнал принятых соединений и полученных запросов (R-12)
- [X] T092 [US2] Написать `Tests/WireproxySystemTests/ProbeMatrixTests.swift` по матрице R-12: HTTP и SOCKS5; без учётных данных, с верными и неверными; цель — имя узла, IPv4, IPv6; ответы 204, 200, перенаправление, неверный сертификат; прокси отвечает, закрыт, молчит. Результат и соединения у цели — отдельно для каждой строки таблицы «Что ожидается» R-12: при успешном ответе и неверном сертификате соединения у цели только от заглушки прокси; при перенаправлении исходная цель принимает запрос от заглушки прокси и возвращает перенаправление, а цель перенаправления не получает ни одного соединения; при неверных учётных данных, закрытом порте прокси и молчащем прокси у цели нет ни одного соединения. Передача имени вместо адреса проверяется только для цели, заданной именем узла, когда обращение к прокси состоялось. Адрес единственного соединения пробы — адрес прокси — проверяется там, где соединение с прокси установлено (FR-048 — FR-051, SC-014)
- [X] T093 [P] [US2] Написать `Tests/WireproxySystemTests/ProbeRequestContentTests.swift` (R-19): запрос — `GET` без тела, без cookie, без заголовков и параметров, добавленных приложением. В той же задаче дополнить `Tests/SourceRulesTests/SourceRulesTests.swift`: у модуля проверки соединения нет доступа к хранилищу логов и к состоянию приложения, кроме адреса проверки и параметров прокси (FR-072)
- [X] T094 [US2] Реализовать `Sources/WireproxySystem/Probe/TunnelProbe.swift` и `Sources/WireproxySystem/Probe/ProxyHandshake.swift` — запасной вариант R-12: одно соединение `NWConnection` с прокси, рукопожатие HTTP CONNECT либо SOCKS5 с учётными данными прокси под системным TLS, запрос `GET` без перенаправлений, политика доверия параметром, срок 5 секунд, соответствие ошибок четырём причинам FR-024 (R-12)

**Цикл: расписание проверок (R-12)**

- [X] T095 [P] [US2] Написать `Tests/WireproxyCoreTests/CheckSchedulerTests.swift` на подставных часах (R-12, TR-008, SC-021): data-model.md `CheckRun.generation`, `CheckRun.trigger`, `CheckRun.manualJoined`, `CheckRun.deadline`, `CheckSchedule.generation`, `CheckSchedule.startupWindowEnd`, `CheckSchedule.publishedInWindow`, `CheckSchedule.lastResult`, `CheckSchedule.nextStart` — все случаи таблицы «Тесты расписания проверок» quickstart.md, включая присоединение ручной проверки на 9,8-й секунде, отмену на границе окна, выход из сна, устаревшие результаты, ровно 65 секунд до `Unavailable` и не больше 10 периодических проверок за 10 минут
- [X] T096 [US2] Написать `Tests/WireproxyCoreTests/CheckUnavailableTests.swift` (FR-073, R-12): прокси в `checkUnavailable` не входит в проверку; состояние сохраняется при выходе из сна, смене адреса, периодической проверке и Check Now; нет времени, причины и записи о неудачной проверке; все прокси в этом состоянии — проба не вызывается, таймеров нет, Check Now недоступна; после Restart проверки возобновляются
- [X] T097 [US2] Реализовать `Sources/WireproxyCore/Connectivity/CheckRun.swift` по data-model.md `CheckRun.generation`, `CheckRun.trigger`, `CheckRun.manualJoined`, `CheckRun.deadline`; метка поколения — непрозрачное значение, не счётчик (R-19). Начинается после красного прогона `CheckSchedulerTests` из T095
- [X] T098 [US2] Реализовать `Sources/WireproxyCore/Connectivity/CheckScheduler.swift` — актор-планировщик по таблице правил data-model.md `CheckSchedule.generation`, `CheckSchedule.startupWindowEnd`, `CheckSchedule.publishedInWindow`, `CheckSchedule.lastResult`, `CheckSchedule.nextStart`; только проверяемые прокси (R-12)

**Цикл: параметры проверки и учётные данные восстановленного процесса (R-08)**

- [X] T099 [US2] Написать `Tests/WireproxyCoreTests/CredentialRecoveryTests.swift` (R-08, FR-067): учётные данные восстановленного процесса берутся из его окружения только при итоге «свой»; изменены пароль в файле, связанный файл, переменная окружения приложения, файл удалён — проверка успешна, новый пароль не предъявлялся; запись называет переменную, которой у процесса нет, — процесс взят под управление, прокси `Check unavailable`, остальные проверяются; у HTTP и SOCKS5 разные учётные данные — каждому свои
- [X] T100 [US2] Реализовать `Sources/WireproxyCore/Connectivity/CheckParameters.swift` и дополнить `Sources/WireproxyCore/Supervisor/Recovery.swift`: параметры проверки работающего экземпляра; учётные данные восстановленного процесса из его окружения только при итоге «свой»; при неудаче прокси получает `checkUnavailable` (R-08, FR-073)

**Цикл: отображение и настройки**

- [X] T101 [US2] Дополнить `Tests/WireproxyCoreTests/MenuModelTests.swift`: строки прокси с адресами из конфигурации, состоянием, временем последней проверки и причиной (FR-023, FR-024, US1-40); `Check unavailable` с пояснением без времени и причины; три случая доступности Check Now из contracts/ui.md
- [X] T102 [US2] Дополнить `Tests/WireproxyCoreTests/SettingsTests.swift`: смена адреса проверки при работающем процессе заменяет метку поколения и начинает проверку; возврат адреса по умолчанию (FR-043, US2-7, US2-9)
- [X] T103 [US2] Дополнить `Sources/WireproxyCore/Presentation/MenuModel.swift`: строки прокси, причина неудачи, пояснение `Proxy credentials could not be recovered. Restart wireproxy to resume connection checks.`, доступность Check Now
- [X] T104 [US2] Дополнить `Sources/WireproxyManagerApp/StatusItem/MenuBuilder.swift` строками прокси и командой Check Now; `Sources/WireproxyManagerApp/SettingsWindow/SettingsView.swift` — полем адреса проверки и кнопкой Restore Default (contracts/ui.md)
- [X] T105 [P] [US2] Реализовать `Sources/WireproxyManagerApp/WakeObserver.swift`: уведомление системы о пробуждении передаётся планировщику (FR-029)

**Приёмочные тесты и сборка истории**

- [X] T106 [P] [US2] Написать `Tests/AcceptanceTests/ConnectivityAcceptanceTests.swift` (TR-008, SC-004, SC-014, SC-021) с заглушками и подставными часами: пересечение ручной и автоматической проверки; одновременный тайм-аут обоих прокси; выход из сна при остановленном процессе; устаревшие результаты; конфигурация с одним прокси — проверяется только он (US2-27); сценарии US2-34 — US2-39
- [X] T107 [US2] Собрать историю 2 в `Sources/WireproxyManagerApp/Composition.swift`: планировщик получает события запуска, остановки, восстановления, пробуждения и смены адреса; записи о неудачных проверках передаются в порт `LogStore` (FR-052). После сборки: короткий замер `Scripts/measure.sh quick` и прогон `StateInventoryTests`, дополненного событиями проверок соединения; по одной строке результата в `specs/001-wireproxy-manager-mvp/measurements/interim.md`

**Инструменты проверки на собранном приложении**

- [X] T108 [P] [US2] Реализовать средства наблюдения в `Sources/wpm-measure` (R-12): `icon` (`IconWatch.swift`, `IconSearch.swift`) — описание значка для средств доступности, ожидание состояния, нажатие пункта меню (`--press`, `--expect`), чтение строк меню; `observe` (`ResultWatch.swift`, `ResultVerdict.swift`) — наблюдения значка и строк меню с монотонными отметками начала и конца, полный набор прокси записи экземпляра с причинами, общий бюджет средств доступности, вердикт PASS, FAIL либо NOT COUNTED; `suspend` и `keeper` (`Suspension.swift`, `InstanceAccess.swift`, `ProcessWatch.swift`, `EventLoop.swift`) — приостановка wireproxy только по записи экземпляра и audit token, сторож возобновления, команда восстановления `--recover`; `network-verdict`, `stamp`, `identity`, `clock` (`NetworkVerdict.swift`, `Observation.swift`). Тесты — `Tests/MeasurementTests` на заглушках. Если описание значка не читается, записать это в результат и использовать запасной способ из R-12
- [X] T109 [US2] Реализовать скрипты по quickstart.md: `Scripts/watch-network.sh` — три сборщика `nettop` (без отбора, loopback, внешние) через псевдотерминал с монотонными отметками строк, вердикт `wpm-measure network-verdict` по приращениям на общем подтверждённом интервале, вывод `all traffic of the application is on loopback`; `Scripts/check-loss-detection.sh` (66 с) и `Scripts/check-manual-result.sh` (6 с) с общим `Scripts/measure-common.sh` — подготовительные нажатия Check Now (в автоматическом замере — два с промежутком 6 секунд), приостановка через `wpm-measure suspend`, наблюдение `wpm-measure observe`, проверка фактических интервалов подготовки по монотонным отметкам, тот же экземпляр Manager, итог PASS, FAIL либо NOT COUNTED, сохранение каталога незачтённого замера (R-12)

### UI Verification for User Story 2

- [X] T110 [US2] Составить и выполнить ручные сценарии в `specs/001-wireproxy-manager-mvp/manual-tests/us2-connectivity.md` — **выполняет пользователь**: шесть состояний значка различимы (US2-26, US2-33); Check Now недоступна, когда все прокси `Check unavailable` (US2-37); после аварийного завершения приложения прокси заглушки с паролем показан `Available` — учётные данные прочитаны из окружения процесса (ранняя проверка 2 quickstart.md); записать дату, версию сборки и результат
- [X] T111 [US2] Проверка отсутствия прямых соединений и DNS-утечек по одноимённому разделу quickstart.md, шаги 2 — 5, на собранном приложении с эталонной сборкой — **выполняет пользователь**; результат записать в `specs/001-wireproxy-manager-mvp/measurements/network-checks.md`. Если проверка не проходит, применяется запасной вариант R-12. Первое выполнение 2026-12-02 по ревью подтверждено частично, его результаты сохранены в `network-checks.md`. Выполнено 2026-12-03 на основании совокупности автоматических тестов, инструментальных измерений и повторной приёмки шагов 2 и 3 с исправленным сборщиком (ревью US2, P1.7) — `watch-network.sh 600`: PASS, интервал 665,996 с, приращения без отбора и loopback совпали; для шагов 4 и 5 — прежние свидетельства, обоснование в `network-checks.md`
- [X] T112 [US2] Проверка сроков SC-004 на настоящих часах по разделу «Предел автоматического обнаружения потери соединения» quickstart.md — **выполняет пользователь**: смена значка не позже 66 секунд; новый результат ручной проверки не позже 6 секунд, начиная с подтверждённого `Available`; результат записать в `specs/001-wireproxy-manager-mvp/measurements/network-checks.md`. Первое выполнение 2026-12-02 по ревью неполно, его результаты сохранены в `network-checks.md`. Выполнено 2026-12-03 на основании совокупности автоматических тестов, инструментальных измерений и принятой владельцем ручной проверки: автоматическое обнаружение — PASS инструментальным замером (65,369 с при пределе 66 с); результат ручной проверки — PASS по решению владельца проекта (около 5,4 с по записи экрана), строгий инструментальный замер ручной проверки — NOT COUNTED, ограничение описано в `network-checks.md`

**Checkpoint**: истории 1 и 2 работают; состояние соединения показано отдельно от состояния процесса

---

## Phase 5: User Story 3 - Просмотр логов по запросу (Priority: P3)

**Goal**: вывод wireproxy и записи приложения сохраняются без фильтрации и показываются в окне по команде

**Independent Test**: запустить процесс, открыть логи — показаны последние строки вывода; запустить с заведомо неверной конфигурацией — в логах видно сообщение об ошибке (quickstart.md, «Позитивная интеграционная проверка», шаг 7)

### Tests and Implementation for User Story 3 ⚠️

> В каждом цикле тест пишется первым и падает на проверке поведения до реализации

**Заглушка**

- [X] T113 [US3] Дополнить `Tests/FakeWireproxy/main.swift`: строка одним или несколькими вызовами записи с пропуском частей; запись с искусственным секретом; записи длиннее транспортного предела; запись до ошибки переполнения очереди; файл с числом неудачных вызовов записи; заданный темп записи (contracts/process-launch.md)

**Цикл: сборка строк (R-14)**

- [X] T114 [P] [US3] Написать `Tests/WireproxyCoreTests/LineAssemblerTests.swift` (R-14): data-model.md `LineAssembler.pending`, `LineAssembler.skipping` — сборка строки из нескольких датаграмм; пропущенная часть; строка длиннее 65 536 байт заменяется одним сообщением; остаток при завершении процесса сохраняется; текст не изменяется
- [X] T115 [US3] Реализовать `Sources/WireproxyCore/Logs/LineAssembler.swift` по data-model.md `LineAssembler.pending`, `LineAssembler.skipping`

**Цикл: запись лога и состояние хранилища**

- [X] T116 [P] [US3] Написать `Tests/WireproxyCoreTests/LogRecordTests.swift` (FR-035, FR-054): data-model.md `LogRecord.timestamp`, `LogRecord.source`, `LogRecord.text` — размер после кодирования; запись ровно в лимит сохраняется, больше — заменяется с сохранением источника; строка не в UTF-8 хранится без изменения байтов; формат строки сегмента из contracts/storage.md
- [X] T117 [US3] Реализовать `Sources/WireproxyCore/Logs/LogRecord.swift` и `Sources/WireproxyCore/Logs/LogStoreState.swift` по data-model.md `LogRecord.timestamp`, `LogRecord.source`, `LogRecord.text`, `LogStoreState`; кодирование строки сегмента по contracts/storage.md

**Цикл: защита хранилища (FR-036)**

- [X] T118 [US3] Написать `Tests/WireproxySystemTests/StorageProtectionTests.swift` (FR-036, R-14) на временном хранилище с искусственными записями: data-model.md `LogStoreState` — режимы 0700 и 0600; наследуемый разрешающий список доступа не попадает в новый сегмент; заданный до запуска список удалён до первого чтения и записи; операция исправления прав каталога `Logs/` возвращает ошибку при доступных служебных файлах — чтений и записей нет, состояние `unavailable`
- [X] T119 [US3] Реализовать `Sources/WireproxySystem/LogStorage/StorageProtection.swift`: проверка владельца, битов и списка доступа каталога `Logs/` и сегментов по дескриптору, устранение несоответствия, исход `unavailable` при неудаче (R-14)

**Цикл: хранилище сегментов**

- [X] T120 [US3] Написать `Tests/WireproxySystemTests/SegmentedLogStoreTests.swift` (FR-033, FR-035): сегменты до 1 000 000 байт; суммарно до 10 000 000 байт с удалением старейшего сегмента; записи доступны после пересоздания хранилища; запись добавляется целиком или не добавляется
- [X] T121 [US3] Реализовать `Sources/WireproxySystem/LogStorage/SegmentedLogStore.swift`: сегменты JSONL, лимиты, удаление старейшего сегмента; чтение и запись только после успешной проверки защиты (R-14)

**Цикл: конвейер логов и записи приложения**

- [X] T122 [P] [US3] Написать `Tests/WireproxyCoreTests/ManagerRecordsTests.swift` (FR-052, FR-055, SC-015): запись о неудачной проверке с причиной; запись об ошибке запуска; `Configuration validated`; пояснение о невосстановленных учётных данных — один раз; при недоступном хранилище записи не сохраняются, а состояние и причина в меню показаны; вывод из порта `OutputConsumer` сохранён записью с источником `wireproxy` без изменения текста, а при недоступном хранилище прочитан и отброшен (FR-033)
- [X] T123 [US3] Реализовать `Sources/WireproxyCore/Logs/LogPipeline.swift`: датаграммы из порта `OutputConsumer` через сборщик строк в хранилище; записи приложения из каталога сообщений; при недоступном хранилище вывод читается и отбрасывается (R-14)

**Цикл: окно логов**

- [X] T124 [P] [US3] Написать `Tests/WireproxyCoreTests/LogWindowModelTests.swift` (FR-034, FR-070): последние 500 записей; дополнение новыми записями при открытом окне; строка `Wireproxy logs unavailable until process restart.` для восстановленного процесса и её исчезновение после перезапуска; при недоступном хранилище — только `Logs unavailable: log storage could not be secured.` без записей
- [X] T125 [US3] Реализовать `Sources/WireproxyCore/Presentation/LogWindowModel.swift`: буфер последних 500 записей и строки состояния окна логов
- [X] T126 [US3] Реализовать `Sources/WireproxyManagerApp/LogWindow/LogWindowView.swift` и `Sources/WireproxyManagerApp/LogWindow/LogWindowController.swift`: время, источник и текст каждой записи; строка состояния отдельно от списка; значка в Dock нет (FR-002, FR-054); команда View Logs в `Sources/WireproxyManagerApp/StatusItem/MenuBuilder.swift`

**Приёмочные тесты и сборка истории**

- [X] T127 [P] [US3] Написать `Tests/AcceptanceTests/LogLossAcceptanceTests.swift` (SC-024, US3-23): чтение приостановлено, заглушка пишет до ошибки переполнения, затем запись длиннее транспортного предела — запрос через прокси заглушки проходит во время переполнения и после него; процесс не остановлен и не перезапущен; следующая запись получена и сохранена
- [X] T128 [P] [US3] Написать `Tests/AcceptanceTests/LogSecretsAcceptanceTests.swift` (TR-005, SC-010): запись wireproxy с искусственным секретом в пределах лимита сохранена и показана без изменений; в записях приложения и сообщениях интерфейса значений искусственных секретов и текста системных ошибок нет
- [X] T129 [P] [US3] Написать `Tests/AcceptanceTests/LogStorageAcceptanceTests.swift` (US3-17, US3-28, US3-32, US3-33, SC-025): после прогона всех тестов в рабочем дереве репозитория нет файлов логов; отказ хранилища — окно логов показывает сообщение, запись экземпляра сохранена, запуск, остановка и перезапуск заглушки проходят, запрос теста через прокси заглушки проходит; Check Now выполняется, при контролируемой неудаче проверки состояние и причина показаны в меню, записи в логе нет — эта часть нужна для полной приёмки US3-33 и выполнима при собранной US2; восстановление управления — прежние записи видны, новых записей wireproxy нет (US3-21, US3-22)
- [X] T130 [P] [US3] Написать `Tests/WireproxySystemTests/OutputThroughputTests.swift` (R-25): 200 000 записей по 100 байт с темпом 20 000 записей в секунду — запись заглушки ни разу не ждала, запрос через прокси заглушки прошёл; доля полученных записей записывается в результат и на прохождение не влияет
- [X] T131 [US3] Собрать историю 3 в `Sources/WireproxyManagerApp/Composition.swift`: настоящий потребитель вывода и хранилище логов вместо отбрасывающих; проверка защиты хранилища при запуске приложения до первого обращения к логам. После сборки: короткий замер `Scripts/measure.sh quick` и прогон `StateInventoryTests`, дополненного событиями логов; по одной строке результата в `specs/001-wireproxy-manager-mvp/measurements/interim.md`
- [X] T132 [US3] Реализовать `Scripts/check-manager-records.sh`: сверяет форму записей с источником `manager` с каталогом сообщений и аргументы процесса, не печатая содержимое записей (quickstart.md)

### UI Verification for User Story 3

- [X] T133 [US3] Составить и выполнить ручные сценарии в `specs/001-wireproxy-manager-mvp/manual-tests/us3-logs.md` — **выполняет пользователь**: источник виден у каждой записи (US3-7); окно открывается без значка в Dock (US3-8); команда View Logs доступна в каждом состоянии (US1-46); разделы «Восстановление управления и логи» и «Проверка обращения с секретами и логами на рабочей конфигурации» quickstart.md; содержимое логов на экран не выводится в отчёт; записать дату, версию сборки и результат

**Checkpoint**: истории 1 — 3 работают; логи сохраняются между запусками и показываются по команде

---

## Phase 6: User Story 4 - Мониторинг ресурсов процесса (Priority: P4)

**Goal**: при открытом меню показаны загрузка CPU, память и время работы управляемого процесса

**Independent Test**: при запущенном процессе открыть меню и сравнить показанные память и время работы с системным монитором (quickstart.md, «Позитивная интеграционная проверка», шаг 6)

### Tests and Implementation for User Story 4 ⚠️

> В каждом цикле тест пишется первым и падает на проверке поведения до реализации

**Заглушка**

- [X] T134 [US4] Дополнить `Tests/FakeWireproxy/main.swift`: заданная доля одного логического ядра и удержание заданного объёма памяти (contracts/process-launch.md)

**Цикл: расчёт показателей**

- [X] T135 [P] [US4] Написать `Tests/WireproxyCoreTests/MetricsCalculatorTests.swift` (FR-030): data-model.md `ProcessMetrics.cpuPercent`, `ProcessMetrics.physicalFootprint`, `ProcessMetrics.uptime` — средняя загрузка за интервал, 100% — одно логическое ядро; пересчёт процессорного времени через коэффициенты времени системы; время работы от `startedAt`; значение относится к текущему интервалу измерения, а не к прошлому (US4-7)
- [X] T136 [US4] Реализовать `Sources/WireproxyCore/Metrics/ProcessMetrics.swift` и `Sources/WireproxyCore/Metrics/MetricsCalculator.swift` по data-model.md `ProcessMetrics.cpuPercent`, `ProcessMetrics.physicalFootprint`, `ProcessMetrics.uptime`

**Цикл: чтение показателей процесса (R-13)**

- [X] T137 [P] [US4] Написать `Tests/WireproxySystemTests/RusageReaderTests.swift` с заглушкой известной нагрузки: 0%, 50% и 100% ядра в пределах ±10 процентных пунктов; удержание 150 МБ в пределах 10% (R-17, R-18)
- [X] T138 [US4] Реализовать `Sources/WireproxySystem/ProcessInspection/RusageReader.swift`: процессорное время и physical footprint через `proc_pid_rusage` (R-13)

**Цикл: сбор при открытом меню**

- [X] T139 [P] [US4] Написать `Tests/WireproxyCoreTests/MetricsSessionTests.swift` на подставных часах (FR-030 — FR-032, FR-046, SC-012): при открытии меню два замера с интервалом 1 секунда и первое значение не позже 2 секунд; далее каждые 5 секунд; при закрытии сбор прекращается; при повторном открытии прежние значения не показываются; для остановленного процесса и сбоя показателей нет. В той же задаче дополнить `Tests/WireproxyCoreTests/MenuModelTests.swift`: строка `CPU`, `Memory`, `Uptime` и её скрытие, когда процесс не работает
- [X] T140 [US4] Реализовать `Sources/WireproxyCore/Metrics/MetricsSession.swift`: сбор только при открытом меню, таймер в общих режимах цикла событий (R-13)

**Сборка истории и повторная проверка меню**

- [X] T141 [US4] Дополнить `Sources/WireproxyCore/Presentation/MenuModel.swift` и `Sources/WireproxyManagerApp/StatusItem/MenuBuilder.swift` строкой `CPU`, `Memory`, `Uptime`; события открытия и закрытия меню из `NSMenuDelegate` в `Sources/WireproxyManagerApp/StatusItem/StatusItemController.swift`; строка скрыта, когда процесс не работает; подключить `RusageReader` в `Sources/WireproxyManagerApp/Composition.swift`. После сборки: короткий замер `Scripts/measure.sh quick` и прогон `StateInventoryTests`, дополненного открытием и закрытием меню; по одной строке результата в `specs/001-wireproxy-manager-mvp/measurements/interim.md`
- [X] T142 [US4] Дополнить `Tests/MeasurementTests/MenuTrackingTests.swift` значениями показателей: CPU, память и время работы заглушки с известной нагрузкой в пределах R-17 и R-18 (SC-009, SC-012). Запуск — **выполняет пользователь** в сеансе с экраном; результат записать в `specs/001-wireproxy-manager-mvp/measurements/early-checks.md`. Выполнено отдельным тестом `Tests/MeasurementTests/MenuMetricsTests.swift`; `MenuTrackingTests` не менялся

### UI Verification for User Story 4

- [X] T143 [US4] Составить и выполнить ручные сценарии в `specs/001-wireproxy-manager-mvp/manual-tests/us4-metrics.md` — **выполняет пользователь**: показатели видны при открытом меню и обновляются (US4-1); после перезапуска время работы отсчитывается заново (US4-3); сравнение памяти и времени работы с системным монитором (SC-009); записать дату, версию сборки и результат

**Checkpoint**: все четыре истории работают

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: полные измерения, проверка отсутствия телеметрии, продолжительный прогон, приёмка и независимое ревью

**Замечания, отложенные в Polish**:

- Низкая контрастность информационных строк меню — замечание владельца проекта по итогам ручной приёмки US4 (T143, 2026-12-04); см. `specs/001-wireproxy-manager-mvp/manual-tests/us4-metrics.md`, «Замечания ручной приёмки». Исправлено на этапе A: текст информационных строк — `labelColor`, пояснения — `secondaryLabelColor` (contracts/ui.md); визуальная проверка в светлом и тёмном оформлении — владелец.

**Решения владельца по плану Polish (2026-12-04)**:

- T150 и T159 — одно первоначальное независимое ревью фазы Polish; всего не больше трёх ревью на фазу, повторные — только при необходимости.
- Сигналы тестовым процессам US1 и тестам измерительных инструментов US2 — только по audit token, зафиксированному при запуске; запасного сигнала по PID нет; без токена тест не засчитывается.
- Ранее нестабильные тесты — пять целевых повторов каждого; исправление — только при воспроизведении конкретного дефекта.
- VoiceOver остаётся принятым ограничением; светлое и тёмное оформление проверяются вручную.
- Ранее принятые свидетельства US1 — US4 переиспользуются, если соответствующее поведение не изменилось.

- [X] T144 [P] Реализовать `Sources/wpm-measure/ReadyTimer.swift`: 10 запусков приложения, время от старта процесса до появления окна значка в списке окон системы (R-17); если окно так не видно, записать это и использовать запасной способ из R-17. Выполнено (этап A Polish, 2026-12-04): подкоманда `wpm-measure ready`; значок ищется в дереве средств доступности по PID (`IconSearch`) — способ согласован владельцем вместо списка окон, значок прежнего экземпляра в зачёт не идёт; после ревью Polish №1 — монотонный отсчёт от момента перед запуском и подтверждение токена после чтения значка; запуск замера — в T152
- [X] T145 [P] Реализовать `Sources/wpm-measure/Watch.swift`: события файловой системы в каталоге приложения, домене настроек, каталогах кеша, временных файлов и сохранённого состояния; состав памяти через `heap` с заданным интервалом (R-19). Выполнено (этап A Polish, 2026-12-04): подкоманда `wpm-measure watch` — FSEvents и системная утилита `heap`; на диск не пишет, вывод — только в новый приватный файл вне репозитория (проверяется по физическому пути); после ревью Polish №1 — проверка запуска потока, доставка событий перед остановкой, отметки разрывов и неудавшихся снимков `heap`, итог `observation=incomplete` не засчитывается; автоматического вердикта нет; запуск — в T153
- [X] T146 [P] Написать `Tests/MeasurementTests/LogWindowTimingTests.swift`: от команды View Logs до показанного окна при хранилище в 10 МБ — не более 1 секунды; запускается при `WPM_UI_TESTS=1` в релизной конфигурации (SC-008). Выполнено (этап A Polish, 2026-12-04): тест написан; после ревью Polish №1 — хранилище заполняется по фактическому размеру сегментов, замер идёт от команды пункта меню View Logs до окна с известной последней записью; запуск — пользователем в T152
- [X] T147 [P] Написать `Tests/MeasurementTests/OutputQueueFootprintTests.swift`: physical footprint при пустой и при заполненной очереди сокета; результат определяет, входит ли очередь в бюджет SC-006 (R-17). **Метод изменён** решением владельца проекта 2026-12-04: тест не пишется; SC-006 оценивается консервативно — измеренный пик physical footprint режима «меню закрыто» плюс вся очередь 4 194 304 байт, не больше 50 000 000 байт (research.md, R-17; quickstart.md, «Измерения»). Оценка применяется в T152 и не подтверждает, что очередь входит в footprint
- [X] T148 [P] Написать `Tests/AcceptanceTests/RepetitionTests.swift` (R-19): одно событие 10 и 1000 раз — команды меню, открытие и закрытие меню, проверки соединения, запуск и остановка, выход из сна; состав и размеры состояния совпадают; ни одно число не растёт с числом событий. Выполнено (этап A Polish, 2026-12-04): повторы 10, 100 и 1000 — открытие и закрытие меню, Check Now, окно логов, Stop и Start, Restart, выход из сна
- [X] T149 Проверить, что правила `Tests/SourceRulesTests/SourceRulesTests.swift` охватывают все каталоги `Sources/` итогового состава, включая хранилище логов и показатели; недостающие правила добавить (R-19, FR-072). Выполнено (этап A Polish, 2026-12-04): правила охватывают весь `Sources/`; подтверждающий тест `everySourceDirectoryIsScanned`
- [X] T150 Независимое ревью потоков данных — **выполняет Codex**, отдельная сессия, не участвовавшая в реализации: по таблице «Потоки данных» data-model.md, включая временные данные внутри обработчиков событий; результат записывается в `specs/001-wireproxy-manager-mvp/measurements/telemetry-review.md` (R-19). Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): принято — PASS по статическому ревью в ревью Polish №1 и №2; сводка — `measurements/telemetry-review.md`
- [X] T151 [P] Реализовать `Scripts/soak.sh`: пробный поток раз в секунду через каждый прокси, объёмная передача 1 МиБ/с, передача через сбой, сравнение адреса клиента через прокси и напрямую с `--noproxy '*'`, опрос PID и показателей раз в 10 секунд, подсказки ручных шагов (R-25). Выполнено (этап A Polish, 2026-12-04): скрипт только записывает свидетельства, сигналов Manager и wireproxy не шлёт и ничего не восстанавливает; после ревью Polish №1 — секундная шкала проб с отметками начала и конца, отметки ручных шагов и наблюдённых событий, wireproxy по подтверждённой записи экземпляра (`wpm-measure instance`), `curl -q`, остановка по Control-C, `different` только для двух корректных IP, каталог по физическому пути; запуск — в T156
- [X] T152 Измерения по разделу «Измерения» quickstart.md — **выполняет пользователь**: готовность, режимы «меню закрыто» и «меню открыто» в обоих профилях, поток вывода, замеры внутри тестов; сравнить с порогами SC-005 — SC-009 и SC-012; результаты в `specs/001-wireproxy-manager-mvp/measurements/`. Превышение порога — провал; неопределённый результат SC-006 в зачёт не идёт (R-17). В работе (2026-12-04): серия `closed reproducible` 20261204-225933 принята владельцем и стала первой базой воспроизводимого профиля, серия 20261204-191420 не засчитана (профиль не по R-17); методика SC-007 в R-17 уточнена — основное доказательство тесты расписания, опись таймеров и ревью, интервалы всплесков — диагностика; состояние серий и решения — `measurements/t152-measurements.md`. 2026-12-05: приняты серии `open reproducible` 20261204-234816 (PASS) и `flood` 20261205-115135 (отзывчивость меню под потоком — PASS; CPU и память — для сведения, как база сравнения непригодна); повторный запуск T146 — PASS, 131 мс; отклонения и ограничения доказательств — там же. Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): готовность (`wpm-measure ready`) — PASS, максимум 0,174 с; `MenuMetricsTests` — переиспользован T142; `open acceptance` принят по `open reproducible`; вместо `closed acceptance` — один 10-минутный замер при закрытом меню в сессии владельца (quickstart.md, «Сокращённая ручная сессия владельца», блок 5) — **ожидается**; серии приёмочного профиля по три прогона **отложены** после MVP и пройденными не считаются Итог 2026-12-05 (`measurements/acceptance.md`): замер приёмочного профиля при закрытом меню — PASS (CPU 0,065%, пиковый physical footprint с резервом 4 МиБ — 34 866 088 байт; `t152-measurements.md`, решение 6); все части утверждённого объёма выполнены; серии приёмочного профиля по три прогона остаются **отложенными**
- [X] T153 Контрольный прогон отсутствия телеметрии по разделу «Проверка отсутствия телеметрии» quickstart.md на отладочной сборке — **выполняет пользователь**; результат записать в `specs/001-wireproxy-manager-mvp/measurements/telemetry-run.md` (SC-023). Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): контрольный прогон `watch` + `heap` **отложен** после MVP и пройденным не считается; вместо него — опись файлов до и после в сессии владельца (блоки 1 и 6) — **ожидается**; результат записать в `measurements/acceptance.md` вместо `telemetry-run.md` Итог 2026-12-05 (`measurements/acceptance.md`): опись файлов до и после сессии сверена с contracts/storage.md — PASS; контрольный прогон `watch` + `heap` остаётся **отложенным**
- [X] T154 Позитивная интеграционная проверка и проверка адресов прослушивания по одноимённым разделам quickstart.md с эталонной сборкой и рабочей конфигурацией — **выполняет пользователь**; необъяснённых сокетов нет; результат записать в `specs/001-wireproxy-manager-mvp/measurements/acceptance.md` (SC-011, SC-022). Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): позитивные сценарии SC-022 приняты по T088, T111, T112, T133, T143 (механизмы после них не менялись); проверка адресов прослушивания — блок 4 сессии владельца — **ожидается** Итог 2026-12-05 (`measurements/acceptance.md`): адреса прослушивания — PASS: TCP только 127.0.0.1:8088 и 127.0.0.1:1080, совпадают с ожидаемыми; UDP — транспортные сокеты туннеля
- [X] T155 Проверка без прав администратора по сценарию 39 истории 1 под учётной записью без этих прав — **выполняет пользователь**; результат записать в `specs/001-wireproxy-manager-mvp/measurements/acceptance.md` (FR-040, FR-041). Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): FR-040 принят по статическим доказательствам, полный цикл под учётной записью без прав администратора **отложен** после MVP и пройденным не считается; неизменность файлов, маршрутов, DNS и прокси — снимки до и после в сессии владельца (блоки 1 и 6) — **ожидается** Итог 2026-12-05 (`measurements/acceptance.md`): снимки до и после — различий нет (хеши, права, списки доступа файлов; маршруты, DNS, прокси macOS) — PASS; полный цикл под учётной записью без прав администратора остаётся **отложенным**
- [ ] T156 Продолжительный прогон под нагрузкой по одноимённому разделу quickstart.md — **выполняет пользователь**: две фазы по 60 минут, условия прохождения R-25; результат записать в `specs/001-wireproxy-manager-mvp/measurements/soak.md`. Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): **отложено** на этап эксплуатации после MVP, пройденным не считается; имеющиеся доказательства и непроверенное — `measurements/acceptance.md`, «Отложенные проверки»
- [X] T157 Сверить выполнение каждого FR, SC и TR спецификации с результатами тестов и проверок по таблице покрытия spec.md и разделу «Покрытие сценариев» этого файла; непроверенные требования, отклонения и непрошедшие тесты перечислить в `specs/001-wireproxy-manager-mvp/measurements/acceptance.md`. Условие закрытия задачи — записанный там же успешный прогон `ProcessIdentitySlowTests` отдельной командой с `WPM_SLOW_TESTS=1` (T038, R-23). Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): черновик — `measurements/acceptance.md`; `ProcessIdentitySlowTests` переиспользован (прогоны Polish 82,5 и 84,1 с, код после них не менялся); закрывается после записи результатов сессии владельца Итог 2026-12-05 (`measurements/acceptance.md`): сверка выполнена, документ окончательный
- [X] T158 Обновить `specs/001-wireproxy-manager-mvp/quickstart.md`, если имена тестов, скриптов или команд при реализации отличаются от описанных. Частично (этап A Polish, 2026-12-04): обновлены имена тестов и команды `ready`, `watch`, `soak.sh`, завершение Manager по проверенному PID; окончательно — после T152 — T157. Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): quickstart.md обновлён под сокращённый объём (раздел «Сокращённая ручная сессия владельца», отметки об отложенных проверках); окончательно — после сессии Итог 2026-12-05 (`measurements/acceptance.md`): quickstart.md окончательно обновлён: итог сессии владельца, отложенные проверки отмечены
- [X] T159 Независимое ревью реализации на соответствие спецификации, плану и конституции — человек или отдельная сессия AI-агента, не участвовавшая в реализации; результат записать в `specs/001-wireproxy-manager-mvp/reviews/implementation-review.md`; критические замечания устранить до приёмки. Решение владельца проекта 2026-12-05 (сокращённый объём приёмки, `measurements/acceptance.md`): принято по трём ревью Polish (лимит конституции исчерпан; исторический вердикт ревью №3 BLOCKED сохраняется, его два дефекта `soak.sh` исправлены с регрессионными тестами); сводка — `reviews/implementation-review.md`

---

## Покрытие сценариев

Сценарии спецификации сгруппированы по задачам, которые их проверяют; текст сценариев не повторяется. Все
124 действующих сценария названы хотя бы в одной задаче. Сценарий 4 истории 3 относится к бюджету фонового
режима и проверяется измерениями. Отнесение сделано по содержанию задачи: номер сценария в её тексте может не
называться. Ручные и выполняемые пользователем проверки указаны там, где автоматический тест сценарий не закрывает
полностью.

| Задача | Что это | История 1 | История 2 | История 3 | История 4 |
|--------|---------|-----------|-----------|-----------|-----------|
| T010 | DiagnosticMessageTests | 12 | — | 30, 31 | — |
| T012 | SettingsTests | 38 | 28 | — | — |
| T014 | UserDefaultsSettingsStoreTests | 38 | — | — | — |
| T020 | StartupDecisionTests | 33, 53 | — | — | — |
| T029 | OwnershipCheckTests | 18, 31, 32 | — | — | — |
| T041 | ProcessLauncherTests | 39 | — | — | — |
| T045 | BindAddressTests | 8, 26, 45 | — | — | — |
| T047 | ConfigSubsetParserTests | 28, 43 | — | — | — |
| T052 | CanonicalSnapshotTests | 40 | — | — | — |
| T054 | ConfigFileReaderTests | 9, 27, 39, 43 | — | — | — |
| T056 | ConfigPreparationTests | 29, 30 | — | — | — |
| T064 | IconStateTests | — | 2, 6, 26, 33, 39 | — | — |
| T066 | LaunchSequenceTests | 7, 16, 43, 45 | — | — | — |
| T070 | SupervisorStateTests | 3, 6, 11, 13 — 16, 42, 44 | — | — | — |
| T071 | StopSequenceTests | 4, 20, 24, 32 | — | — | — |
| T072 | RestartSequenceTests | 5, 19, 21, 47, 48 | — | — | — |
| T073 | QuitTests | 10, 22, 23, 25, 36, 37 | — | — | — |
| T075 | RecoveryTests | 17, 18, 35 | — | — | — |
| T078 | ConfigAcceptanceTests | 8, 9, 26 — 30, 49 | — | — | — |
| T079 | ProcessOwnershipAcceptanceTests | 3, 4, 6, 17, 31, 33 — 35, 53 | — | — | — |
| T080 | LaunchSecretsAcceptanceTests | 50 | — | — | — |
| T081 | MenuModelTests | 2, 41, 42, 46 | — | — | — |
| T089 | us1-menu.md | 1, 12, 33, 41, 46, 53 | — | — | — |
| T092 | ProbeMatrixTests | — | 1, 2, 8, 10 — 16 | — | — |
| T093 | ProbeRequestContentTests, SourceRulesTests | — | — | 29 | — |
| T095 | CheckSchedulerTests | — | 3 — 5, 16 — 25, 29 — 32 | — | — |
| T096 | CheckUnavailableTests | 51, 52 | 34 — 38 | — | — |
| T099 | CredentialRecoveryTests | 51 | — | — | — |
| T101 | MenuModelTests | 40 | 1, 5, 6 | — | — |
| T102 | SettingsTests | — | 7, 9, 24 | — | — |
| T106 | ConnectivityAcceptanceTests | — | 19, 20, 27, 34 — 39 | — | — |
| T110 | us2-connectivity.md | — | 26, 33, 37 | — | — |
| T111 | проверка прямых соединений и DNS | — | 14 | 29 | — |
| T112 | проверка сроков SC-004 | — | 2 — 4 | — | — |
| T114 | LineAssemblerTests | — | — | 2, 3, 11 | — |
| T116 | LogRecordTests | — | — | 7, 11, 18 | — |
| T118 | StorageProtectionTests | — | — | 17, 32, 33 | — |
| T120 | SegmentedLogStoreTests | — | — | 9, 16 | — |
| T122 | ManagerRecordsTests | — | — | 5, 6, 33 | — |
| T124 | LogWindowModelTests | — | — | 1, 2, 19, 21, 22 | — |
| T127 | LogLossAcceptanceTests | — | — | 23 | — |
| T128 | LogSecretsAcceptanceTests | — | — | 26, 27, 30 | — |
| T129 | LogStorageAcceptanceTests | — | — | 17, 21, 22, 28, 32, 33 | — |
| T133 | us3-logs.md | 46 | — | 7, 8 | — |
| T135 | MetricsCalculatorTests | — | — | — | 3, 7 |
| T137 | RusageReaderTests | — | — | — | 6 |
| T139 | MetricsSessionTests | — | — | — | 1, 2, 4, 5 |
| T142 | MenuMetricsTests | — | — | — | 1, 6 |
| T143 | us4-metrics.md | — | — | — | 1, 3 |
| T146 | LogWindowTimingTests | — | — | 1 | — |
| T149 | SourceRulesTests | — | — | 29 | — |
| T152 | полные измерения | — | — | 4 | — |
| T154 | позитивная интеграционная проверка | — | — | 3 | — |
| T155 | проверка без прав администратора | 39 | — | — | — |

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (T001 — T007)**: без зависимостей. Ранняя проверка T007 выполняется до циклов запуска процесса и
  окружения процесса фазы 3.
- **Foundational (T008 — T028)**: после Setup; блокирует все истории.
- **US1 (T029 — T089)**: после Foundational.
- **US2 (T090 — T112)**: после US1 — проверка соединения относится к работающему процессу и использует запуск,
  восстановление управления и адреса прокси из снимка.
- **US3 (T113 — T133)**: после US1 — логи получаются от управляемого процесса. От US2 не зависит: прокси заглушки
  создаётся в T023, а тесты записей приложения подают сообщения каталога напрямую. Исключение: части
  сценариев US3-27 (T128) и US3-33 (T129) о проверках соединения выполнимы только при собранной US2. Это условие
  полной приёмки этих сценариев, а не реализации US3; при параллельной работе эти случаи добавляются после
  сборки обеих историй.
- **US4 (T134 — T143)**: после US1 — показатели относятся к управляемому процессу. От US2 и US3 не зависит.
- **Polish (T144 — T159)**: после всех историй.

### Ворота

| Задача | Что блокирует | Основание |
|--------|---------------|-----------|
| T007 — туннель при минимальном окружении, часть 1 | T041, T042 — запуск процесса; T050, T051 — окружение процесса | R-06 |
| T026 — обновления при открытом меню | T083 — реализация меню | R-13 |
| T044 — вызовы по audit token из собранного приложения | T067 — последовательность запуска, T074 — супервизор | R-08 |
| T068 — эталонная сборка: подмножество конфигурации, сигнал, восстановление, минимальное окружение | T074 — супервизор, T076 — восстановление | R-03, R-06, R-08 |

Для T044 хватает адаптеров принадлежности и минимального запуска заглушки; разбор конфигурации, интерфейс,
утилиты, логи и проверка соединения ему не нужны. Для T068 нужны разбор конфигурации, утилита проверки
конфигурации, предварительная проверка и последовательность запуска: эталонная сборка без них не запускается.
Супервизор, интерфейс, логи и проверка соединения для T068 и T069 не нужны. Проверки конфигурации 9
и 11 (T088) требуют команды Restart и поэтому идут после сборки истории.

### Зависимости между задачами вне порядка фаз

| Задача | Зависит от | Почему |
|--------|------------|--------|
| T087 — сборка истории 1 | T027, T028, T086 | Короткий замер и обход состояния после сборки |
| T107, T131, T141 — сборка историй 2 — 4 | T087 | Дополняют общую сборку и обход состояния |
| T099 — учётные данные восстановленного процесса | T076, T098 | Восстановление управления и расписание |
| T129 — приёмка хранения логов | T076, T123; для части с Check Now — T107 | Восстановление управления и конвейер логов; полная приёмка US3-33 |
| T127, T128, T130 — приёмка логов | T113, T123 | Возможности заглушки и конвейер |
| T142 — повторная проверка меню | T026, T141 | Дополняет ранний тест значениями показателей |
| T148 — тест повторения | T086, T107, T131, T141 | Нужны события всех историй |
| T152 — полные измерения | T144, T028, T146, T147, T142 | Инструменты и замеры внутри тестов |

### Проверка отсутствия циклов

Порядок номеров — порядок выполнения: задача зависит только от задач с меньшим номером. Полный перечень
зависимостей в файл не включён.

### User Story Dependencies

- **US1 (P1)**: самостоятельна; это минимальная версия.
- **US2 (P2)**: требует US1; проверяется самостоятельно на заглушках прокси и целевого сервера.
- **US3 (P3)**: требует US1; проверяется самостоятельно на заглушке процесса.
- **US4 (P4)**: требует US1; проверяется самостоятельно на заглушке с известной нагрузкой.

US2, US3 и US4 после US1 можно вести параллельно: они затрагивают разные каталоги. Общие файлы —
`Sources/WireproxyCore/Presentation/MenuModel.swift`, `Sources/WireproxyManagerApp/StatusItem/MenuBuilder.swift`, `Sources/WireproxyManagerApp/Composition.swift`,
`Tests/FakeWireproxy/main.swift` и `Tests/AcceptanceTests/StateInventoryTests.swift`; задачи, которые их
дополняют, выполняются последовательно.

### Within Each User Story

- Цикл компонента: тест, реализация, рефакторинг; запись в журнал TDD.
- Сначала типы и логика в `WireproxyCore`, затем адаптеры в `WireproxySystem`, затем интерфейс и сборка в
  `WireproxyManagerApp`. Исключение — US1: адаптеры принадлежности процесса и запуска идут первыми, чтобы ранние
  проверки не откладывались.
- Приёмочные тесты истории — после циклов её компонентов.
- Ручная проверка интерфейса — после реализации истории.

### Parallel Opportunities

- В Setup параллельны задачи с пометкой [P].
- Цикл, первая задача которого помечена [P], можно вести параллельно с предшествующими циклами: они лежат в
  разных файлах. Внутри цикла тест и его реализация идут последовательно.
- После US1 истории US2, US3 и US4 можно вести параллельно с учётом общих файлов.

---

## Parallel Example: User Story 1

```bash
# Циклы компонентов конфигурации независимы от циклов принадлежности процесса:
Task: "T045 BindAddressTests, затем T046 BindAddress"
Task: "T054 ConfigFileReaderTests, затем T055 ConfigFileReader"
Task: "T060 ListenAddressProbeTests, затем T061 ListenAddressProbe"

# Внутри цикла — последовательно:
Task: "T029 OwnershipCheckTests — красный прогон"
Task: "T030 InstanceRecord и OwnershipCheck — зелёный прогон"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Фаза 1: Setup, включая раннюю проверку туннеля при минимальном окружении (T007).
2. Фаза 2: Foundational, включая раннюю проверку меню (T026).
3. Фаза 3: US1 — циклы компонентов; ранние проверки T044 и T068 в отведённых местах.
4. **Остановиться и проверить**: независимый тест US1 и ручные сценарии.

### Incremental Delivery

1. Setup и Foundational — основа готова.
2. US1 — управление процессом из строки меню.
3. US2 — состояние соединения.
4. US3 — логи.
5. US4 — показатели процесса.
6. Polish — полные измерения, проверка отсутствия телеметрии, продолжительный прогон, приёмка, независимое ревью.

После сборки каждой истории выполняются короткий замер и обход состояния; автоматические тесты прежних историй
проходят после каждой следующей.

---

## Notes

- Конституция требует сообщать о допущениях, отклонениях от спецификации, непрошедших тестах и непроверенных
  требованиях: они записываются в `specs/001-wireproxy-manager-mvp/measurements/acceptance.md`.
- Предположения плана, которые проверяются первыми тестами и замерами, перечислены в research.md, раздел
  «Подтверждено и предположения». Если предположение не подтвердилось, применяется записанный там запасной
  способ, а отклонение фиксируется.
- Искусственные тестовые ключи хранятся в `Tests/Fixtures/`; TLS-ключ целевой заглушки создаётся при запуске
  тестов, как предусмотрено планом (R-12).
