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

    /// The private API surface, as Swift closures so the checks can drive
    /// every degraded path (no client, no services, unnamed or silent sensors).
    struct API {
        var createClient: () -> CFTypeRef?
        var setMatching: (CFTypeRef, CFDictionary) -> Void
        var copyServices: (CFTypeRef) -> [CFTypeRef]?
        var productName: (CFTypeRef) -> String?
        var copyEvent: (CFTypeRef) -> CFTypeRef?
        var temperature: (CFTypeRef) -> Double
    }

    static let defaultLibrary = "/System/Library/Frameworks/IOKit.framework/IOKit"
    private static let temperatureEventType: Int64 = 15
    private static let temperatureField: Int32 = Int32(15 << 16)

    private let api: API
    private let client: CFTypeRef
    private var services: [(name: String, ref: CFTypeRef)] = []

    /// Resolves the IOHIDEventSystem symbols from `library`; nil when any is missing.
    static func loadAPI(library: String = defaultLibrary) -> API? {
        guard
            let handle = dlopen(library, RTLD_NOW),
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
        let copyEvent = unsafeBitCast(eventSym, to: CopyEventFn.self)
        let getFloat = unsafeBitCast(floatSym, to: GetFloatFn.self)
        return API(
            createClient: { create(kCFAllocatorDefault)?.takeRetainedValue() },
            setMatching: { _ = setMatching($0, $1) },
            copyServices: { copyServices($0)?.takeRetainedValue() as? [CFTypeRef] },
            productName: { copyProperty($0, "Product" as CFString)?.takeRetainedValue() as? String },
            copyEvent: { copyEvent($0, temperatureEventType, 0, 0)?.takeRetainedValue() },
            temperature: { getFloat($0, temperatureField) }
        )
    }

    public convenience init?() {
        self.init(library: Self.defaultLibrary)
    }

    convenience init?(library: String) {
        guard let api = Self.loadAPI(library: library) else { return nil }
        self.init(api: api)
    }

    init?(api: API) {
        guard let c = api.createClient() else { return nil }
        self.api = api
        client = c
        // PrimaryUsagePage 0xff00 / PrimaryUsage 5 = Apple vendor temperature sensors.
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        api.setMatching(client, matching)

        guard let array = api.copyServices(client) else { return }
        for service in array {
            services.append((api.productName(service) ?? "Unknown", service))
        }
    }

    /// Current readings keyed by sensor name. Duplicate names are averaged.
    /// Reads every sensor, or only those whose name passes `include`.
    /// Each sensor is a separate IPC round trip, so filtering by name first
    /// is what keeps summary-only monitoring cheap.
    public func read(where include: ((String) -> Bool)? = nil) -> [String: Double] {
        var sums: [String: (Double, Int)] = [:]
        for s in services where include?(s.name) ?? true {
            guard let event = api.copyEvent(s.ref) else { continue }
            let value = api.temperature(event)
            // Sensors that are powered down report 0 or nonsense; drop them.
            guard value > 1, value < 130 else { continue }
            let prev = sums[s.name] ?? (0, 0)
            sums[s.name] = (prev.0 + value, prev.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }
}
