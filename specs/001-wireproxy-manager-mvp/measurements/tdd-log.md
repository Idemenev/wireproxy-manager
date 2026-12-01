# Журнал TDD

Одна строка на цикл: задачи, команда, сколько тестов упало до реализации и
сколько прошло после. Красный прогон — тесты собраны и падают на проверке
поведения.

| Задачи | Команда | Упало до реализации | Прошло после |
|--------|---------|---------------------|--------------|
| T010, T011 | `swift test --filter DiagnosticMessageTests` | 7 из 7 | 7 из 7 |
| T012, T013 | `swift test --filter SettingsTests` | 4 из 7 | 7 из 7 |
| T014, T015 | `swift test --filter UserDefaultsSettingsStoreTests` | 3 из 3 | 3 из 3 |
| T016, T017 | `swift test --filter AppDirectoryTests` | 7 из 7 | 7 из 7 |
| T018, T019 | `swift test --filter InstanceLockTests` | 6 из 6 | 6 из 6 |
| T020, T021 | `swift test --filter StartupDecisionTests` | 5 из 6 | 6 из 6 |
| T022 | `swift test --filter SystemClockTests` | 3 из 4 | 4 из 4 |
| T019, T025 (блокировка приложения с созданием каталога) | `swift test --filter InstanceLockTests` | 1 из 8 | 8 из 8 |
| T027 | `swift test --filter 'BurstDetectionTests\|SamplerTests'` | 7 из 9 | 9 из 9 |
| T024 (ревью Phase 2: пробел перед скобкой) | `swift test --filter SourceRulesTests` | 3 из 7 | 7 из 7 |
| T025 (ревью Phase 2: обнаружение подмены каталога вне тестовой сборки) | `swift test --filter SourceRulesTests` | 2 из 11 | 10 из 11 |
| T025 (ревью Phase 2: подмена каталога убрана из обычной сборки) | `swift test --filter SourceRulesTests` | 1 из 11 | 11 из 11 |
| T028 (ревью Phase 2: quick без автоматической регрессии, пометка в отчёте flood) | `swift test --filter MeasureScriptTests` | 5 из 10 | 10 из 10 |
| T029, T030 | `swift test --filter OwnershipCheckTests` | 15 из 17 | 17 из 17 |
| T031, T032 | `swift test --filter InstanceRecordFileStoreTests` | 6 из 8 | 8 из 8 |
| T033, T034 | `swift test --filter ProcessInspectorTests` | 8 из 8 | 8 из 8 |
| T033, T035 | `swift test --filter ProcessExitMonitorTests` | 3 из 4 | 4 из 4 |
| T036, T037 | `swift test --filter AuditTokenSignalSenderTests` | 5 из 6 | 6 из 6 |
| T039, T040 | `swift test --filter OutputSocketPairTests` | 6 из 6 | 6 из 6 |
| T041, T042 | `swift test --filter ProcessLauncherTests` | 8 из 8 | 8 из 8 |
| T033, T034 (ревью US1-A, замечание 1: неполный поиск кандидатов — «сведения недоступны») | `swift test --filter ProcessInspectorTests` | 4 из 13 | 13 из 13 |
| T033, T035 (ревью US1-A, замечание 2: отказ дать сведения не подтверждает завершение) | `swift test --filter ProcessExitMonitorTests` | 2 из 6 | 6 из 6 |
| T043 (ревью US1-A, замечание 2: событие завершения и очистка записи привязаны к экземпляру) | `swift test --filter InstanceBindingTests` | 4 из 6 | 6 из 6 |
| T031, T032 (ревью US1-A, замечание 3: ошибки открытия и сброса каталога) | `swift test --filter InstanceRecordFileStoreTests` | 1 из 9 | 9 из 9 |
| T043 (ревью US1-A, замечание 4: каталог тестовой сборки, известные заглушка и конфигурация) | `swift test --filter TestBuildIsolationTests` | 9 из 11 | 11 из 11 |
| T039, T040 (ревью US1-A, замечание 5: отказ `FD_CLOEXEC` закрывает оба дескриптора) | `swift test --filter OutputSocketPairTests` | 1 из 7 | 7 из 7 |
| T019, T025 (контрольное ревью US1-A, T043: ссылка на месте `instance.lock`) | `swift test --filter InstanceLockTests` | 2 из 10 | 10 из 10 |
| T031, T032 (контрольное ревью US1-A, T043: ссылка на месте `instance.json` и `instance.json.tmp`) | `swift test --filter InstanceRecordFileStoreTests` | 3 из 13 | 13 из 13 |
| T045, T046 | `swift test --filter BindAddressTests` | 5 из 6 | 6 из 6 |
| T047 — T049 | `swift test --filter ConfigSubsetParserTests` | 17 из 19 | 19 из 19 |
| T050, T051 | `swift test --filter ChildEnvironmentTests` | 7 из 8 | 8 из 8 |
| T052, T053 | `swift test --filter CanonicalSnapshotTests` | 8 из 8 | 8 из 8 |
| T054, T055 | `swift test --filter ConfigFileReaderTests` | 9 из 9 | 9 из 9 |
| T056, T057 | `swift test --filter ConfigPreparationTests` | 13 из 13 | 13 из 13 |
| T058, T059 | `swift test --filter ConfigCheckToolTests` | 8 из 8 | 8 из 8 |
| T060, T061 | `swift test --filter ListenAddressProbeTests` | 3 из 5 | 5 из 5 |
| T062, T063 | `swift test --filter PreflightRunnerTests` | 6 из 7 | 7 из 7 |
| T064, T065 | `swift test --filter IconStateTests` | 6 из 7 | 7 из 7 |
| T066, T067 | `swift test --filter LaunchSequenceTests` | 18 из 19 | 19 из 19 |
| Заглушка `FakeWireproxy`: запись в журнале появлялась раньше готовности к `SIGINT` (нестабильность выявлена полным прогоном Release) | `swift test -c release` | 1 из 285 в одном прогоне | 285 из 285 в трёх прогонах подряд |
| T047 — T049 (обязательные ключи: один вид отказа с секцией и именем ключа) | `swift test --filter 'ConfigSubsetParserTests\|ConfigPreparationTests\|DiagnosticMessageTests'` | 4 из 43 | 43 из 43 |
| T062, T063 (ревью US1-B, замечание 1: контроль над процессом проверки до подтверждённого завершения, сигнал только по подтверждённому токену) | `swift test --filter PreflightRunnerTests` | 2 из 12 | 12 из 12 |
| T062, T063 (ревью US1-B, замечание 5: в памяти остаются только первые 64 байта вывода) | `swift test --filter PreflightRunnerTests` | 1 из 12 | 12 из 12 |
| T054, T055 (ревью US1-B, замечание 2: владелец, права и ACL проверяются повторно после чтения) | `swift test --filter ConfigFileReaderTests` | 2 из 12 | 12 из 12 |
| T066, T067 (ревью US1-B, замечание 3: событие завершения откладывается до конца последовательности запуска) | `swift test --filter LaunchSequenceTests` | 1 из 22 | 22 из 22 |
| T047 — T049 (ревью US1-B, замечание 4: `WGConfig` внутри секций отклоняется) | `swift test --filter ConfigSubsetParserTests` | 1 из 24 | 24 из 24 |
| T062, T063, T068 (контрольное ревью US1-B, замечание 1: одна предварительная проверка на все команды Start) | `swift test --filter LaunchSequenceFactoryTests` | 1 из 1 | 1 из 1 |
