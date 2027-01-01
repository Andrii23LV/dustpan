import SwiftUI

/// The documents the user agrees to. They are files, so the repository shows the same text as the app (TERMS-006).
nonisolated enum TermsDocument: String, CaseIterable {
    case access = "Access"
    case terms = "Terms"

    /// A new number makes the app ask everyone again (TERMS-004). It is written in the documents too.
    static let version = 1

    var title: LocalizedStringResource {
        switch self {
        case .access: "What Dustpan Can Access"
        case .terms: "Terms of Use"
        }
    }

    enum Block: Hashable {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    /// - Parameter language: `nil` for the language of the interface.
    func blocks(language: String? = nil) -> [Block] {
        let url =
            language.map {
                Bundle.main.url(forResource: rawValue, withExtension: "md", subdirectory: nil, localization: $0)
            }
            ?? Bundle.main.url(forResource: rawValue, withExtension: "md")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { line in
            if line.hasPrefix("#") { return .heading(String(line.drop { $0 == "#" || $0 == " " })) }
            return line.hasPrefix("- ") ? .bullet(String(line.dropFirst(2))) : .paragraph(String(line))
        }
    }
}

/// Before everything else, also for those who agreed to an older version (TERMS-001).
struct ConsentView: View {
    let model: CleaningModel
    @State private var isAgreed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                    Text("Before you start").font(.largeTitle.weight(.semibold))
                }
                Panel {
                    point(
                        "hand.point.up.left",
                        "You decide",
                        "Dustpan only suggests. It can be wrong: a file that looks unneeded may be important. Check the list before you confirm."
                    )
                    Divider()
                    point(
                        "arrow.uturn.backward",
                        "Not everything can be undone",
                        "Files go to the Trash and can be put back until you empty it. Docker containers and volumes are deleted for good."
                    )
                    Divider()
                    point("externaldrive.badge.timemachine", "Keep a backup", "Dustpan doesn't replace one.")
                    Divider()
                    point(
                        "lock",
                        "Everything stays on your Mac",
                        "Dustpan collects no data about you and sends nothing. No accounts, analytics, or ads. Your history is stored only here, and you can erase it."
                    )
                    Divider()
                    point(
                        "exclamationmark.shield",
                        "No warranty",
                        "The app is free and provided “as is”. To the extent the law allows, the author isn't liable for lost data or other damage caused by using it."
                    )
                }
                HStack { TermsButtons() }
                Toggle("I have read the terms and agree to them", isOn: $isAgreed)
                    .toggleStyle(.checkbox)
                    .pointerStyle(.link)
                HStack {
                    Spacer()
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                        .pointerStyle(.link)
                    Button("Agree and Continue", systemImage: "checkmark") { model.acceptTerms() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isAgreed)
                        .pointerStyle(.link)
                }
                .buttonBorderShape(.roundedRectangle(radius: 7))
                .controlSize(.large)
            }
            .frame(maxWidth: 560)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SymbolIcon(name: symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Opens the documents: on the first screen, in the settings and in the Help menu (TERMS-005).
struct TermsButtons: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(TermsDocument.allCases, id: \.self) { document in
            Button {
                openWindow(id: document.rawValue)
            } label: {
                Label {
                    Text(document.title)
                } icon: {
                    Image(systemName: document == .access ? "folder.badge.gearshape" : "doc.text")
                }
            }
            .pointerStyle(.link)
        }
    }
}

struct TermsDocumentView: View {
    let document: TermsDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(document.blocks().enumerated()), id: \.offset) { index, block in
                    switch block {
                    case .heading(let text):
                        Text(text)
                            .font(index == 0 ? .title2.weight(.semibold) : .headline)
                            .padding(.top, index == 0 ? 0 : 8)
                            .accessibilityAddTraits(.isHeader)
                    case .bullet(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•").foregroundStyle(.quiet).accessibilityHidden(true)
                            Text(formatted(text))
                        }
                    case .paragraph(let text): Text(formatted(text))
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .frame(minWidth: 420, idealWidth: 560, minHeight: 360, idealHeight: 640)
    }

    private func formatted(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
