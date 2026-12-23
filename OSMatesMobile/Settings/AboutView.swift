import OSMatesMobilePresentation
import SwiftUI

struct AboutView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Version") { Text(verbatim: AppVersion.current) }
            }
            Section {
                Link("Help and Contact", destination: Links.help)
                Link("Privacy Policy", destination: Links.privacy)
                NavigationLink("Licenses", value: Route.licenses)
            }
        }
        .navigationTitle("About OSMates")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LicensesView: View {
    @State private var licenses: [License] = []

    var body: some View {
        List(licenses) { license in
            NavigationLink(value: Route.license(license.name)) { Text(verbatim: license.name) }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { licenses = License.all() }
    }
}

struct LicenseView: View {
    let name: String
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(Text(verbatim: name))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { text = License.all().first { $0.name == name }?.text ?? "" }
    }
}

// scripts/build/copy-mobile-licenses.sh puts OSMates' own license and those of what the app links in Licenses.
struct License: Identifiable, Hashable {
    var name: String
    var text: String

    var id: String { name }

    static func all(in bundle: Bundle = .main) -> [License] {
        let files = bundle.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? []
        return files.compactMap { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return License(name: file.deletingPathExtension().lastPathComponent, text: text)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
