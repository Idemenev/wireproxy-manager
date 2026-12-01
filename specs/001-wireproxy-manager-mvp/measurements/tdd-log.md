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
