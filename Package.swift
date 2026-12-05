// swift-tools-version: 6.2

import PackageDescription

// Wireproxy Manager MVP: один пакет, три цели продукта и две утилиты (plan.md, R-01).
// Сторонних зависимостей нет. Режим языка Swift 6 включает строгую проверку конкурентности.
let package = Package(
    name: "WireproxyManager",
    platforms: [
        .macOS("27.0")
    ],
    targets: [
        // Логика без обращений к системе.
        .target(
            name: "WireproxyCore",
            path: "Sources/WireproxyCore"
        ),
        // Реализации протоколов поверх macOS.
        .target(
            name: "WireproxySystem",
            dependencies: ["WireproxyCore"],
            path: "Sources/WireproxySystem"
        ),
        // Исполняемая цель: композиция и интерфейс.
        .executableTarget(
            name: "WireproxyManagerApp",
            dependencies: ["WireproxyCore", "WireproxySystem"],
            path: "Sources/WireproxyManagerApp"
        ),
        // Измерения (R-17) и наблюдение за файлами и памятью (R-19).
        .executableTarget(
            name: "wpm-measure",
            // Принадлежность процесса и audit token — механизм приложения (R-08), не своя копия.
            dependencies: ["WireproxyCore", "WireproxySystem"],
            path: "Sources/wpm-measure"
        ),
        // Проверка конфигурации без вывода её содержимого (R-03).
        .executableTarget(
            name: "wpm-config-check",
            dependencies: ["WireproxyCore", "WireproxySystem"],
            path: "Sources/wpm-config-check"
        ),

        // Вспомогательные цели тестов; в состав приложения не входят.
        .target(
            name: "TestSupport",
            dependencies: ["WireproxyCore"],
            path: "Tests/TestSupport"
        ),
        .executableTarget(
            name: "FakeWireproxy",
            path: "Tests/FakeWireproxy"
        ),
        .target(
            name: "ProbeStubs",
            path: "Tests/ProbeStubs"
        ),
        .executableTarget(
            name: "CrashHarness",
            dependencies: ["WireproxyCore", "WireproxySystem"],
            path: "Tests/CrashHarness"
        ),

        // Тестовые цели.
        .testTarget(
            name: "WireproxyCoreTests",
            dependencies: ["WireproxyCore", "TestSupport"],
            path: "Tests/WireproxyCoreTests"
        ),
        .testTarget(
            name: "WireproxySystemTests",
            dependencies: ["WireproxyCore", "WireproxySystem", "TestSupport", "FakeWireproxy", "ProbeStubs"],
            path: "Tests/WireproxySystemTests"
        ),
        .testTarget(
            name: "AcceptanceTests",
            dependencies: [
                "WireproxyCore", "WireproxySystem", "WireproxyManagerApp", "TestSupport",
                "FakeWireproxy", "ProbeStubs", "CrashHarness", "wpm-config-check",
            ],
            path: "Tests/AcceptanceTests"
        ),
        .testTarget(
            name: "MeasurementTests",
            dependencies: ["WireproxyCore", "WireproxySystem", "WireproxyManagerApp", "TestSupport", "FakeWireproxy", "wpm-measure"],
            path: "Tests/MeasurementTests"
        ),
        .testTarget(
            name: "SourceRulesTests",
            path: "Tests/SourceRulesTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
