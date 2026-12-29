import PlanetCore
import SwiftUI

/// Show the build, public help and the license texts that travel with the app.
struct JournalAboutView: View {
    var body: some View {
        let appLanguage = PlayerLanguage.identifier
        let helpLanguage = String(localized: "help-page-language", defaultValue: "en")
        let usesLocalizedHelp = appLanguage != "en" && helpLanguage == appLanguage
        let usesEnglishFallback = appLanguage != "en" && !usesLocalizedHelp
        let helpPages = usesLocalizedHelp ? Self.documentation.appendingPathComponent(appLanguage) : Self.documentation
        GuideRoom {
            Section {
                Text("Every little world has a story.").font(.headline)
                Text("An independent fan project for Petit Planet, made by Wolfsblvt Works. HoYoverse hasn’t made or approved it.")
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    LabeledContent("Version", value: "\(version) (\(build))")
                }
                Link("Source code on GitHub", destination: Self.sourceCode)
                license("Dear Little Planet · AGPL-3.0-or-later", file: "LICENSE") // localization-verbatim: Product name and SPDX identifier.
            }
            GuideSection("What happens to what you write") {
                Text("Your pages, pictures, plans and bag are kept on this device. Your device’s own backups can include them. The app has no account of its own, no advertising and no analytics.")
                Text("If you choose an online model for Ask, its provider receives your questions and what it needs to answer them. Pages marked Just for you stay out.")
                Text("Signing in to the game is your choice and happens on the game’s own pages.")
                Link(usesEnglishFallback ? String(localized: "Privacy and data (in English)") : String(localized: "Privacy and data"),
                     destination: helpPages.appendingPathComponent("privacy.md"))
            }
            GuideSection("Help") {
                Link(usesEnglishFallback ? String(localized: "Dear Little Planet support (in English)") : String(localized: "Dear Little Planet support"),
                     destination: helpPages.appendingPathComponent("support.md"))
            }
            GuideSection("Quick actions") {
                Text("Touch and hold Dear Planet on your Home Screen, then choose Add Screenshots, Write a Page, or Catch Now.")
                if #available(iOS 18.0, *) {
                    Text("In Control Center, tap Add a Control in edit mode and find Dear Planet. To add one on the Lock Screen, touch and hold the screen and choose Customize, or go to Settings → Action Button → Controls on an iPhone with an Action button.")
                }
            }
            GuideSection("Third-party licenses") {
                license("Shantell Sans", file: "shantell-sans", in: "OpenSourceNotices") // localization-verbatim: Typeface name in its license.
                license("Swift MCP SDK", file: "swift-sdk", in: "OpenSourceNotices") // localization-verbatim: Upstream project name.
                license("EventSource", file: "eventsource", in: "OpenSourceNotices") // localization-verbatim: Upstream project name.
                license("Swift Log", file: "swift-log", in: "OpenSourceNotices") // localization-verbatim: Upstream project name.
                license(String(localized: "Swift Log notices"), file: "swift-log-notice", in: "OpenSourceNotices")
                license("Swift System", file: "swift-system", in: "OpenSourceNotices") // localization-verbatim: Upstream project name.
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
