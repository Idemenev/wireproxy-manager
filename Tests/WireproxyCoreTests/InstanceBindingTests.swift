import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Привязка событий завершения и очистки записи к экземпляру процесса (R-08).
@Suite struct InstanceBindingTests {
    static let first = "6F1B2C3D-0000-4000-8000-00000000C001"
    static let second = "6F1B2C3D-0000-4000-8000-00000000C002"

    static func record(_ marker: String) -> InstanceRecord {
        .launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker,
            executablePath: "/Users/tester/awg-wireproxy/build/wireproxy", listeners: [], proxies: [])
    }

    static func token(_ pid: Int32, version: Int32) -> ProcessToken {
        ProcessToken(pid: pid, pidVersion: version, words: [0, 501, 20, 501, 20, UInt32(pid), 0, UInt32(version)])
    }

    @Test func endOfTheBoundInstanceClearsItAndRemovesItsRecord() {
        let store = FakeInstanceRecordStore()
        store.setContent(.record(Self.record(Self.first)))
        let binding = InstanceBinding(store: store)

        #expect(binding.begin(marker: Self.first))
        #expect(binding.marker == Self.first && binding.token == nil)
        #expect(binding.confirm(marker: Self.first, token: Self.token(4242, version: 11)))
        #expect(binding.token == Self.token(4242, version: 11))

        #expect(binding.end(marker: Self.first))
        #expect(binding.marker == nil && binding.token == nil)
        #expect(store.content == .absent)
    }

    @Test func lateEventOfThePreviousInstanceDoesNotTouchTheNewOne() {
        let store = FakeInstanceRecordStore()
        let binding = InstanceBinding(store: store)
        store.setContent(.record(Self.record(Self.first)))
        _ = binding.begin(marker: Self.first)
        _ = binding.confirm(marker: Self.first, token: Self.token(4242, version: 11))
        #expect(binding.end(marker: Self.first))

        // Новый экземпляр запущен и подтверждён.
        store.setContent(.record(Self.record(Self.second)))
        #expect(binding.begin(marker: Self.second))
        #expect(binding.confirm(marker: Self.second, token: Self.token(4343, version: 12)))

        // Запоздавшее событие завершения прежнего экземпляра.
        #expect(!binding.end(marker: Self.first))

        #expect(binding.marker == Self.second)
        #expect(binding.token == Self.token(4343, version: 12))
        #expect(store.content == .record(Self.record(Self.second)))
    }

    @Test func eventOfAnInstanceThatWasNotBoundChangesNothing() {
        // Запись есть, но принадлежность не подтверждена: экземпляр не привязан.
        let store = FakeInstanceRecordStore()
        store.setContent(.record(Self.record(Self.first)))
        let binding = InstanceBinding(store: store)

        #expect(!binding.end(marker: Self.first))
        #expect(store.content == .record(Self.record(Self.first)))
        #expect(!store.operations.contains(.remove))
    }

    @Test func anotherInstanceIsNotAcceptedWhileOneIsBound() {
        let binding = InstanceBinding(store: FakeInstanceRecordStore())
        #expect(binding.begin(marker: Self.first))
        #expect(binding.confirm(marker: Self.first, token: Self.token(4242, version: 11)))

        #expect(!binding.begin(marker: Self.second))
        #expect(!binding.confirm(marker: Self.second, token: Self.token(4343, version: 12)))

        #expect(binding.marker == Self.first)
        #expect(binding.token == Self.token(4242, version: 11))
    }

    @Test func endLeavesTheRecordOfAnotherInstanceInPlace() {
        let store = FakeInstanceRecordStore()
        store.setContent(.record(Self.record(Self.second)))
        let binding = InstanceBinding(store: store)
        _ = binding.begin(marker: Self.first)

        #expect(binding.end(marker: Self.first))
        #expect(binding.marker == nil)
        #expect(store.content == .record(Self.record(Self.second)))
    }

    @Test func recordIsRemovedOnlyForItsOwnMarker() throws {
        let store = FakeInstanceRecordStore()
        store.setContent(.record(Self.record(Self.first)))

        #expect(try !store.remove(ifLaunchMarkerIs: Self.second))
        #expect(store.content == .record(Self.record(Self.first)))

        // Запись, которую не удалось прочитать, не удаляется.
        store.setContent(.unavailable)
        #expect(try !store.remove(ifLaunchMarkerIs: Self.first))
        #expect(store.content == .unavailable)
        #expect(!store.operations.contains(.remove))

        store.setContent(.record(Self.record(Self.first)))
        #expect(try store.remove(ifLaunchMarkerIs: Self.first))
        #expect(store.content == .absent)
        #expect(try !store.remove(ifLaunchMarkerIs: Self.first))
    }
}
