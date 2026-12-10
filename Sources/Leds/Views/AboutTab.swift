import SwiftUI

/// Name, author, copyright and repository link. Values come from the bundle
/// when running as Mac Leds.app; `swift run` has no Info.plist, so fall back.
struct AboutTab: View {
    static let author = "SupremeTech"
    static let repository = URL(string: "https://github.com/stvn-foss/mac-leds")!

    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mac Leds" }
    private var version: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
    private var copyright: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "Copyright © 2026 \(Self.author)"
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
            Text(name).font(.title2.bold())
            if let version { Text("Version \(version)").foregroundStyle(.secondary) }
            Text("by \(Self.author)")
            Text(copyright).foregroundStyle(.secondary)
            Link(Self.repository.absoluteString, destination: Self.repository)
            Text("Source-available under PolyForm Shield 1.0.0")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
