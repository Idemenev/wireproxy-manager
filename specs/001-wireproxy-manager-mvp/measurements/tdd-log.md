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
