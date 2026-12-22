import SwiftUI

/// Show the build, public help and the license texts that travel with the app.
struct JournalAboutView: View {
    var body: some View {
        List {
            Section {
                Text("Every little world has a story.").font(.headline)
                Text("An independent companion for Petit Planet.")
                Text("Made by Wolfsblvt Works.").foregroundStyle(.secondary)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    LabeledContent("Version", value: "\(version) (\(build))")
                }
                Link("Source code on GitHub", destination: Self.sourceCode)
                license("Dear Little Planet · AGPL-3.0-or-later", file: "LICENSE")
            }
            Section("Help and privacy") {
                Link("Dear Little Planet support", destination: Self.documentation.appendingPathComponent("support.md"))
                Link("Privacy and data", destination: Self.documentation.appendingPathComponent("privacy.md"))
            }
            Section("Third-party licenses") {
                license("Shantell Sans", file: "shantell-sans", in: "OpenSourceNotices")
                license("Swift MCP SDK", file: "swift-sdk", in: "OpenSourceNotices")
                license("EventSource", file: "eventsource", in: "OpenSourceNotices")
                license("Swift Log", file: "swift-log", in: "OpenSourceNotices")
                license("Swift Log notices", file: "swift-log-notice", in: "OpenSourceNotices")
                license("Swift System", file: "swift-system", in: "OpenSourceNotices")
            }
        }
        .navigationTitle("About Dear Little Planet")
    }

    private static let documentation = URL(string: "https://github.com/Wolfsblvt/petit-mcp/blob/main/docs/planet-journal/")!

    private static let sourceCode: URL = {
        let repository = URL(string: "https://github.com/Wolfsblvt/petit-mcp")!
        guard let revision = Bundle.main.object(forInfoDictionaryKey: "PetitBuildSourceRevision") as? String,
              revision.range(of: #"\A[0-9a-f]{40}\z"#, options: .regularExpression) != nil else {
            return repository
        }
        return repository.appendingPathComponent("tree").appendingPathComponent(revision)
    }()

    private func license(_ title: String, file: String, in directory: String? = nil) -> some View {
        NavigationLink(title) {
            ScrollView {
                if let url = Bundle.main.url(forResource: file, withExtension: directory == nil ? nil : "txt", subdirectory: directory),
                   let contents = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: contents).textSelection(.enabled)
                        .frame(maxWidth: 700, alignment: .leading).padding()
                } else {
                    Text("This copy is unavailable in this build.").padding()
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        }
    }
}
