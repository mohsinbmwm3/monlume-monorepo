import SwiftUI

enum Brand {
    static let name = "MonLume"
    static let wordmark = "monlume."
    static let tagline = "See your money clearly."
    static let descriptor = "Personal financial intelligence"
}

/// In-app identity: full-colour mark plus a native-text wordmark (never a rasterised wordmark).
struct MonLumeWordmark: View {
    var markSize: CGFloat = 44
    var font: Font = .system(size: 34, weight: .semibold, design: .rounded)
    var body: some View {
        HStack(spacing: 8) {
            Image("BrandMark")
                .resizable().renderingMode(.original).scaledToFit()
                .frame(width: markSize, height: markSize)
                .accessibilityHidden(true)
            Text(Brand.wordmark).font(font).foregroundStyle(.primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Brand.name)
    }
}

/// Small assistant identity.
struct AssistantAvatar: View {
    var size: CGFloat = 28
    var body: some View {
        Image("BrandMark").resizable().renderingMode(.original).scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct AboutView: View {
    private var version: String { Bundle.main.infoDictionaryValue("CFBundleShortVersionString") }
    private var build: String { Bundle.main.infoDictionaryValue("CFBundleVersion") }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("BrandIcon").resizable().scaledToFit().frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityHidden(true)
                    Text(Brand.name).font(.title2.weight(.semibold))
                    Text(Brand.tagline).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    Text(Brand.descriptor).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("Version", value: version)
                LabeledContent("Build", value: build)
            }
            Section("Privacy") {
                Text("MonLume works offline. No account, no cloud sync, and no bank connection is configured. Nothing leaves this device.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.canvas)
        .navigationTitle("About").navigationBarTitleDisplayMode(.inline)
    }
}

private extension Bundle {
    func infoDictionaryValue(_ key: String) -> String { object(forInfoDictionaryKey: key) as? String ?? "n/a" }
}
