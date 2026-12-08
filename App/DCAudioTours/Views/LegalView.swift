import Observation
import SwiftUI
import TourKit

// MARK: - Bundled text

/// The Terms and Privacy Policy shipped in the app (Content/legal.json, generated from the web repo by
/// scripts/export-legal.py). Decoded once.
enum BundledLegal {
    static let content: LegalContent? = {
        guard let url = Bundle.main.url(forResource: "legal", withExtension: "json", subdirectory: "Content"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? LegalContent.decode(from: data)
    }()

    static let websiteURL = URL(string: "https://dcaudiotours.com")!
}

// MARK: - Reading screen

/// A scrollable Terms of Service or Privacy Policy, in the language chosen in the app.
/// Push it from a NavigationStack, or wrap it in `LegalSheet` to present it modally.
struct LegalDocumentView: View {
    let kind: LegalKind
    @Environment(AppModel.self) private var model

    private var document: LegalDocument? { BundledLegal.content?.document(kind, language: model.language) }

    var body: some View {
        ScrollView {
            if let document {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: document.title)
                            .font(EdFont.serif(28, relativeTo: .title, semibold: true))
                            .foregroundStyle(Ed.textStrong)
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: document.updated)
                            .font(.footnote)
                            .foregroundStyle(Ed.textMuted)
                    }

                    if document.isDraft, let notice = document.draftNotice {
                        Text(verbatim: notice)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Ed.textStrong)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Ed.surfaceAlt, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Ed.accent.opacity(0.6), lineWidth: 1))
                    }

                    ForEach(document.sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: section.title)
                                .font(.footnote.weight(.bold))
                                .textCase(.uppercase)
                                .tracking(1)
                                .foregroundStyle(section.id == "liability" ? Color.red : Ed.accentStrong)
                                .accessibilityAddTraits(.isHeader)
                            Text(verbatim: section.body)
                                .font(.callout)
                                .lineSpacing(5)
                                .foregroundStyle(Ed.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Link(destination: BundledLegal.websiteURL) {
                        Text("Terms and Privacy on the website")
                    }
                    .font(.callout.weight(.semibold))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 14) {
                    Text("The text could not be loaded. Please see dcaudiotours.com.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Ed.textMuted)
                    Link(destination: BundledLegal.websiteURL) { Text("Terms and Privacy on the website") }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Ed.bg.ignoresSafeArea())
        .navigationTitle(document?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// `LegalDocumentView` in its own navigation stack with a Done button, for presenting from a sheet.
struct LegalSheet: View {
    let kind: LegalKind
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LegalDocumentView(kind: kind)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .tint(Ed.accent)
    }
}

// MARK: - Settings section

/// The "Terms & Privacy" section of Settings. Must sit inside a NavigationStack.
struct LegalSettingsSection: View {
    var body: some View {
        Section("Terms & Privacy") {
            NavigationLink { LegalDocumentView(kind: .terms) } label: { Text("Terms of Service") }
            NavigationLink { LegalDocumentView(kind: .privacy) } label: { Text("Privacy Policy") }
            Link(destination: BundledLegal.websiteURL) { Text("Terms and Privacy on the website") }
        }
    }
}

// MARK: - Acceptance gate (for the purchase sheet)

/// Whether the listener has accepted the current Terms. One shared instance so every screen agrees; backed by
/// `LegalAcceptance` (UserDefaults key `tos_v1_accepted`, same record as the web).
@MainActor @Observable
final class LegalConsent {
    static let shared = LegalConsent()

    private let acceptance = LegalAcceptance()
    private(set) var isAccepted: Bool

    private init() { isAccepted = acceptance.isAccepted }

    /// `{accepted, acceptedAt, version}` to send to the server with a purchase, if it wants one.
    var record: LegalAcceptanceRecord? { acceptance.record }

    func setAccepted(_ accepted: Bool) {
        if accepted { acceptance.accept() } else { acceptance.reset() }
        isAccepted = acceptance.isAccepted
    }
}

/// The "I agree" checkbox with links to the full Terms and Privacy Policy. Put it above the Buy button and
/// disable the button with `.requiresLegalAcceptance()`. Once accepted the choice is remembered.
struct LegalGate: View {
    private let consent = LegalConsent.shared
    @Environment(AppModel.self) private var model
    @State private var presented: LegalKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { consent.isAccepted }, set: { consent.setAccepted($0) })) {
                Text(verbatim: agreeLabel)
                    .font(.footnote)
                    .foregroundStyle(Ed.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Button { presented = .terms } label: { Text("Terms of Service") }
                Button { presented = .privacy } label: { Text("Privacy Policy") }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Ed.accentStrong)

            if !consent.isAccepted {
                Text("Please agree to the Terms of Service to continue.")
                    .font(.footnote)
                    .foregroundStyle(Ed.textMuted)
            }
        }
        .sheet(item: $presented) { LegalSheet(kind: $0) }
    }

    private var agreeLabel: String {
        BundledLegal.content?.document(.terms, language: model.language)?.agreeLabel ?? "Terms of Service"
    }
}

private struct RequiresLegalAcceptance: ViewModifier {
    private let consent = LegalConsent.shared

    func body(content: Content) -> some View {
        content.disabled(!consent.isAccepted)
    }
}

extension View {
    /// Disables a purchase control until the listener has accepted the Terms (see `LegalGate`).
    func requiresLegalAcceptance() -> some View {
        modifier(RequiresLegalAcceptance())
    }
}
