//
//  OfficeServerReachTests.swift
//  ArgosTests
//

import Testing
@testable import Argos

struct OfficeServerReachTests {

    @Test func anIdleServerCanStillBeConnected() {
        #expect(OfficeServerReach.of([.loaded([]), .idle]) == .connect)
        #expect(OfficeServerReach.of([.idle, .verifying]) == .connect)
    }

    @Test func aServerOnItsWayIsAwaited() {
        #expect(OfficeServerReach.of([.loaded([]), .verifying]) == .connecting)
        #expect(OfficeServerReach.of([.failed("x"), .loading]) == .connecting)
        #expect(OfficeServerReach.of([.installing]) == .connecting)
        #expect(OfficeServerReach.of([.configuring]) == .connecting)
    }

    /// El fallo que se corrige: todos conectados y ninguno con la oficina. El botón no haría
    /// nada, así que la vista lo explica en vez de ofrecerlo.
    @Test func everyServerTriedLeavesNothingToConnect() {
        #expect(OfficeServerReach.of([.loaded([]), .loaded([])]) == .exhausted)
        #expect(OfficeServerReach.of([.loaded([]), .failed("x"), .tmuxMissing, .hostKeyChanged("x")]) == .exhausted)
        #expect(OfficeServerReach.of([]) == .exhausted)
    }
}
