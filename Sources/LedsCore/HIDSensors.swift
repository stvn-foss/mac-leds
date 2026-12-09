import Foundation
import IOKit

/// Temperature sensors exposed through the private IOHIDEventSystem API.
/// On Apple Silicon this is the only unprivileged source for named die,
/// NAND and battery sensors. Symbols are resolved with dlsym so a missing
/// symbol degrades to "no sensors" instead of a launch crash.
public final class HIDTemperatureSensors: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private static let temperatureEventType: Int64 = 15
    private static let temperatureField: Int32 = Int32(15 << 16)

    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private let client: CFTypeRef
    private var services: [(name: String, ref: CFTypeRef)] = []

    public init?() {
        guard
            let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
            let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
            let matchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
            let servicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
            let propSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
            let eventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
            let floatSym = dlsym(handle, "IOHIDEventGetFloatValue")
        else { return nil }

        let create = unsafeBitCast(createSym, to: CreateFn.self)
        let setMatching = unsafeBitCast(matchSym, to: SetMatchingFn.self)
        let copyServices = unsafeBitCast(servicesSym, to: CopyServicesFn.self)
        let copyProperty = unsafeBitCast(propSym, to: CopyPropertyFn.self)
        copyEvent = unsafeBitCast(eventSym, to: CopyEventFn.self)
        getFloat = unsafeBitCast(floatSym, to: GetFloatFn.self)

        guard let c = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        client = c
        // PrimaryUsagePage 0xff00 / PrimaryUsage 5 = Apple vendor temperature sensors.
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = setMatching(client, matching)

        guard let array = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for service in array {
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String
            services.append((name ?? "Unknown", service))
        }
    }

    /// Current readings keyed by sensor name. Duplicate names are averaged.
    /// Reads every sensor, or only those whose name passes `include`.
    /// Each sensor is a separate IPC round trip, so filtering by name first
    /// is what keeps summary-only monitoring cheap.
    public func read(where include: ((String) -> Bool)? = nil) -> [String: Double] {
        var sums: [String: (Double, Int)] = [:]
        for s in services where include?(s.name) ?? true {
            guard let event = copyEvent(s.ref, Self.temperatureEventType, 0, 0)?.takeRetainedValue() else { continue }
            let value = getFloat(event, Self.temperatureField)
            // Sensors that are powered down report 0 or nonsense; drop them.
            guard value > 1, value < 130 else { continue }
            let prev = sums[s.name] ?? (0, 0)
            sums[s.name] = (prev.0 + value, prev.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }
}
