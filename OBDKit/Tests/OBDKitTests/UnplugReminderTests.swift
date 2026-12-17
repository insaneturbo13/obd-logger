import XCTest
@testable import OBDKit

/// The end-of-trip reminder to unplug the adapter. `keyOff` follows what the 2010
/// Outback does in recorded trips: engine speed reads 0 for about 6 s after the key is turned
/// off, then nothing answers; the supply falls below 13 V within 2 s.
final class UnplugReminderTests: XCTestCase {
    /// Feeds readings to a reminder on a made-up clock, the way the poller would deliver them.
    private struct Car {
        var reminder = UnplugReminder()
        var clock = Date(timeIntervalSince1970: 1_790_000_000)
        var fires: [UnplugReminder.Fire] = []

        /// Engine speed every half second and supply voltage every `voltsEvery` seconds.
        /// `rpm` nil: the car doesn't answer, only the adapter does.
        mutating func run(_ seconds: Double, rpm: Double?, volts: Double?, voltsEvery: Double = 2) {
            if rpm == nil { reminder.carWentQuiet(at: clock) }
            for step in 0..<Int(seconds * 2) {
                var batch: [Sample] = []
                if let rpm { batch.append(Sample("rpm", rpm, clock)) }
                if let volts, (Double(step) / 2).truncatingRemainder(dividingBy: voltsEvery) == 0 {
                    batch.append(Sample(AdapterSignals.batteryVoltage, volts, clock))
                }
                if let fire = reminder.ingest(batch) { fires.append(fire) }
                clock += 0.5
            }
        }

        mutating func drive(_ seconds: Double) { run(seconds, rpm: 1800, volts: 14.1, voltsEvery: 15) }

        mutating func keyOff(quietFor seconds: Double = 24) {
            run(6, rpm: 0, volts: 12.5)
            run(seconds, rpm: nil, volts: 12.4)
        }
    }

    func testFiresOnceTenSecondsAfterTheEngineStops() throws {
        var car = Car()
        car.drive(300)
        let stopped = car.clock
        car.keyOff(quietFor: 120)
        XCTAssertEqual(car.fires.count, 1)
        let fire = try XCTUnwrap(car.fires.first)
        XCTAssertGreaterThanOrEqual(fire.time.timeIntervalSince(stopped), 10)
        XCTAssertLessThanOrEqual(fire.time.timeIntervalSince(stopped), 12.5)
        XCTAssertEqual(fire.volts, 12.4)
        XCTAssertEqual(fire.engineOffFor, fire.time.timeIntervalSince(stopped), accuracy: 0.01)
    }

    func testFiresWithTheKeyLeftOn() {
        var car = Car()
        car.drive(300)
        car.run(60, rpm: 0, volts: 12.2)
        XCTAssertEqual(car.fires.count, 1)
    }

    func testFiresWhenTheCarGoesQuietWithoutReportingZero() {
        var car = Car()
        car.drive(300)
        car.run(30, rpm: nil, volts: 12.4)
        XCTAssertEqual(car.fires.count, 1)
    }

    func testStopAtALightDoesNotFire() {
        var car = Car()
        car.drive(300)
        car.run(180, rpm: 680, volts: 13.9)
        // Even if the alternator lets the voltage sag at idle.
        car.run(180, rpm: 680, volts: 12.6)
        XCTAssertEqual(car.fires, [])
    }

    func testQuietCarWithChargingVoltageDoesNotFire() {
        var car = Car()
        car.drive(300)
        car.run(120, rpm: nil, volts: 14.0)
        XCTAssertEqual(car.fires, [])
    }

    func testThirteenVoltsIsNotBelowThirteen() {
        var car = Car()
        car.drive(300)
        car.run(60, rpm: 0, volts: 13.0)
        XCTAssertEqual(car.fires, [])
        car.run(8, rpm: 0, volts: 12.9)
        XCTAssertEqual(car.fires, [], "low voltage has to hold for 10 s too")
        car.run(6, rpm: 0, volts: 12.9)
        XCTAssertEqual(car.fires.count, 1)
    }

    func testVoltageComingBackStartsTheHoldAgain() {
        var car = Car()
        car.drive(300)
        car.run(8, rpm: 0, volts: 12.5)
        car.run(2, rpm: 0, volts: 13.4)
        car.run(8, rpm: 0, volts: 12.5)
        XCTAssertEqual(car.fires, [])
        car.run(6, rpm: 0, volts: 12.5)
        XCTAssertEqual(car.fires.count, 1)
    }

    func testRestartWithinTheHoldDoesNotFire() {
        var car = Car()
        car.drive(300)
        car.run(8, rpm: 0, volts: 12.4)
        car.drive(120)
        XCTAssertEqual(car.fires, [])
    }

    func testPluggingInWithTheEngineOffDoesNotFire() {
        var car = Car()
        car.run(300, rpm: 0, volts: 12.4)
        car.run(300, rpm: nil, volts: 12.4)
        XCTAssertEqual(car.fires, [])
    }

    func testNeedsAMinuteOfRunning() {
        var short = Car()
        short.drive(50)
        short.keyOff()
        XCTAssertEqual(short.fires, [])

        var long = Car()
        long.drive(62)
        long.keyOff()
        XCTAssertEqual(long.fires.count, 1)
    }

    func testTimeWithoutReadingsIsNotRunningTime() {
        var car = Car()
        car.drive(20)
        car.clock += 100
        car.drive(20)
        car.keyOff()
        XCTAssertEqual(car.fires, [])
    }

    func testRearmsWhenTheEngineRunsAgain() {
        var car = Car()
        car.drive(300)
        car.keyOff(quietFor: 60)
        XCTAssertEqual(car.fires.count, 1)
        // A restart within the same trip (moving the car): no second minute needed.
        car.drive(20)
        car.keyOff(quietFor: 60)
        XCTAssertEqual(car.fires.count, 2)
    }

    func testANewTripNeedsItsOwnMinute() {
        var car = Car()
        car.drive(300)
        car.keyOff(quietFor: 3600)
        car.drive(20)
        car.keyOff()
        XCTAssertEqual(car.fires.count, 1)
    }

    func testLosingTheAdapterDoesNotFire() {
        var car = Car()
        car.drive(300)
        car.run(6, rpm: 0, volts: 12.5)
        car.reminder.disconnected()
        car.clock += 20
        XCTAssertEqual(car.fires, [])
        // Next morning: key on, engine not started yet.
        car.clock += 12 * 3600
        car.run(60, rpm: 0, volts: 12.2)
        XCTAssertEqual(car.fires, [], "yesterday's drive doesn't count")
    }

    func testADroppedConnectionMidTripKeepsTheRunningTime() {
        var car = Car()
        car.drive(300)
        car.reminder.disconnected()
        car.clock += 15
        car.drive(20)
        car.keyOff()
        XCTAssertEqual(car.fires.count, 1)
    }

    func testWorksWithVoltageEveryFifteenSeconds() {
        var car = Car()
        car.drive(300)
        car.run(60, rpm: nil, volts: 12.4, voltsEvery: 15)
        XCTAssertEqual(car.fires.count, 1)
    }

    /// Through the real poller, with the hold and the minute shortened: the adapter is the only
    /// thing answering once the key is off, and its voltage has to keep coming.
    func testPollerKeepsReadingVoltageAfterTheCarGoesQuiet() async throws {
        let sim = SimulatedAdapter(latency: 0.02)
        let session = ELMSession(transport: sim)
        let info = try await AdapterSetup.initialize(session, readIdentity: false)
        let plan = PollPlan.build(supported: info.supportedPIDs(responder: 0x7E8), profile: nil)
        let poller = Poller(session: session, plan: plan, capability: CapabilityMap(fingerprint: info.fingerprint))
        let runTask = Task { await poller.run() }
        let watcher = Task { () -> (fires: [UnplugReminder.Fire], quietVolts: [Double]) in
            var reminder = UnplugReminder(rules: .init(hold: 3, minRunning: 0.5))
            var fires: [UnplugReminder.Fire] = []
            var quiet = false
            var volts: [Double] = []
            for await e in poller.events {
                switch e {
                case .samples(let s):
                    if quiet { volts += s.filter { $0.signal == AdapterSignals.batteryVoltage }.map(\.value) }
                    if let f = reminder.ingest(s) { fires.append(f) }
                case .vehicle(.offline):
                    quiet = true
                    reminder.carWentQuiet(at: Date())
                default: break
                }
            }
            return (fires, volts)
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        sim.setIgnition(on: false, engineRunning: false)
        try await Task.sleep(nanoseconds: 9_000_000_000)
        await poller.stop()
        await runTask.value
        let (fires, quietVolts) = await watcher.value
        XCTAssertGreaterThanOrEqual(quietVolts.count, 3)
        XCTAssertEqual(Set(quietVolts), [12.4])
        XCTAssertEqual(fires.count, 1)
        for cmd in sim.received { XCTAssertNoThrow(try ReadOnlyGuard.check(cmd), cmd) }
    }

    /// With the key on and the engine just stopped, voltage is read every couple of seconds
    /// instead of every 15; while the engine runs it stays at 15.
    func testPollerReadsVoltageFasterOnceTheEngineStops() async throws {
        let sim = SimulatedAdapter(latency: 0.02)
        let session = ELMSession(transport: sim)
        let info = try await AdapterSetup.initialize(session, readIdentity: false)
        let plan = PollPlan.build(supported: info.supportedPIDs(responder: 0x7E8), profile: nil)
        let poller = Poller(session: session, plan: plan, capability: CapabilityMap(fingerprint: info.fingerprint))
        let duringSetup = sim.received.filter { $0 == "ATRV" }.count
        let runTask = Task { await poller.run() }
        func voltageReads() -> Int { sim.received.filter { $0 == "ATRV" }.count - duringSetup }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let whileRunning = voltageReads()
        sim.setIgnition(on: true, engineRunning: false)
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let afterStop = voltageReads()
        await poller.stop()
        await runTask.value
        XCTAssertLessThanOrEqual(whileRunning, 1)
        XCTAssertGreaterThanOrEqual(afterStop - whileRunning, 2)
        XCTAssertLessThanOrEqual(afterStop - whileRunning, 4)
    }

    /// The trip can be closed before the reminder fires (the Stop button, then the key).
    func testReminderIsLoggedInATripThatHasAlreadyEnded() throws {
        let root = try Fixtures.tempDirectory()
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        let rec = try TripRecorder.start(root: root, meta: TripMeta(id: "trip", startedAt: t0, appVersion: "test"), traceEnabled: false)
        rec.event("trip_end", "ended by user", at: t0.addingTimeInterval(60))
        rec.finish(at: t0.addingTimeInterval(60))
        try TripFiles.appendEvent("unplug_reminder", "12.4 V; engine off \"10\" s", at: t0.addingTimeInterval(75), to: rec.directory)
        let trip = try TripData.load(rec.directory)
        XCTAssertEqual(trip.events.map(\.kind), ["trip_end", "unplug_reminder"])
        XCTAssertEqual(trip.events.last?.detail, "12.4 V; engine off '10' s")
        XCTAssertEqual(trip.events.last?.time, t0.addingTimeInterval(75))
        XCTAssertEqual(trip.meta.endedAt, t0.addingTimeInterval(60))
    }
}
