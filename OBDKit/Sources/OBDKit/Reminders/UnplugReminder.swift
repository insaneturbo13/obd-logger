import Foundation

/// Decides when to remind the driver to unplug the adapter: the engine has stopped and the
/// adapter is still connected. Losing the Bluetooth link says nothing, since the adapter stays
/// in range well after the driver has walked away.
///
/// The engine counts as off while engine speed reads 0 or the car has stopped answering, *and*
/// the adapter's supply voltage is below what a running alternator gives. Both have to hold for
/// a while, so a stop at a light, a stall or a moment of silence on the bus doesn't count.
///
/// It works on the readings' own timestamps and keeps no timer. Voltage is what decides it, so
/// it can only fire when a voltage reading arrives.
public struct UnplugReminder: Sendable {
    public struct Rules: Sendable, Equatable {
        /// Charging is about 13.8–14.4 V; a battery on its own is below this within seconds.
        public var belowVolts: Double
        /// How long the engine and the voltage must both have been down, seconds.
        public var hold: TimeInterval
        /// The engine must have run this long in the trip first, so plugging the adapter in
        /// with the engine off doesn't set it off.
        public var minRunning: TimeInterval
        /// An engine start later than this after the engine last ran is a new trip.
        public var tripGap: TimeInterval

        public init(belowVolts: Double = 13.0, hold: TimeInterval = 10, minRunning: TimeInterval = 60,
                    tripGap: TimeInterval = 180) {
            self.belowVolts = belowVolts
            self.hold = hold
            self.minRunning = minRunning
            self.tripGap = tripGap
        }
    }

    public struct Fire: Sendable, Equatable {
        public let time: Date
        public let volts: Double
        /// Seconds since the engine was first seen stopped.
        public let engineOffFor: TimeInterval
    }

    public var rules: Rules
    /// Engine running time in this trip, seconds.
    private var running: TimeInterval = 0
    private var lastRan: Date?
    private var offSince: Date?
    private var lowSince: Date?
    private var fired = false
    /// Two engine-speed readings further apart than this don't count as running in between.
    private static let longestStep: TimeInterval = 5

    public init(rules: Rules = Rules()) { self.rules = rules }

    /// Takes readings as they arrive. Returns a value once per engine stop, when it's time to remind.
    public mutating func ingest(_ samples: [Sample]) -> Fire? {
        var fire: Fire?
        for s in samples {
            if s.signal == "rpm" {
                if s.value > 0 { engineRan(at: s.time) } else { engineStopped(at: s.time) }
            } else if s.signal == AdapterSignals.batteryVoltage {
                fire = voltage(s.value, at: s.time) ?? fire
            }
        }
        return fire
    }

    /// The car stopped answering (the adapter still does).
    public mutating func carWentQuiet(at time: Date) { engineStopped(at: time) }

    /// The adapter's connection ended, so nothing is known about the engine or the voltage until
    /// it's back. The running time stays: a short drop mid-trip is still the same trip.
    public mutating func disconnected() {
        offSince = nil
        lowSince = nil
    }

    private mutating func engineRan(at time: Date) {
        if let last = lastRan {
            let dt = time.timeIntervalSince(last)
            if dt > rules.tripGap {
                running = 0
            } else if dt > 0 && dt <= Self.longestStep && offSince == nil {
                running += dt
            }
        }
        lastRan = time
        offSince = nil
        fired = false
    }

    private mutating func engineStopped(at time: Date) {
        guard offSince == nil else { return }
        // First seen stopped long after it last ran: that was an earlier trip.
        if let last = lastRan, time.timeIntervalSince(last) > rules.tripGap { running = 0 }
        offSince = time
    }

    private mutating func voltage(_ volts: Double, at time: Date) -> Fire? {
        guard volts < rules.belowVolts else {
            lowSince = nil
            return nil
        }
        let low = lowSince ?? time
        lowSince = low
        guard !fired, running >= rules.minRunning, let off = offSince,
              time.timeIntervalSince(off) >= rules.hold, time.timeIntervalSince(low) >= rules.hold else { return nil }
        fired = true
        return Fire(time: time, volts: volts, engineOffFor: time.timeIntervalSince(off))
    }
}
