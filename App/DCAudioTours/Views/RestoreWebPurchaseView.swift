import SwiftUI
import TourKit

extension RestoreError {
    var message: LocalizedStringKey {
        switch self {
        case .invalidEmail: "Enter a valid email address."
        case .invalidCode: "That code is wrong or has expired. Check it or request a new one."
        case .tooManyRequests: "Too many attempts. Please wait a few minutes and try again."
        case .offline: "You appear to be offline. Check your connection and try again."
        case .server: "Something went wrong on our side. Please try again later."
        }
    }
}

/// Unlocks tours bought on dcaudiotours.com: the listener proves their email with a 6-digit code.
/// Pushed inside a NavigationStack (from the purchase sheet and from Settings).
struct RestoreWebPurchaseView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step { case email, code, done }
    private enum Field { case email, code }

    @State private var step: Step = .email
    @State private var email = ""
    @State private var code = ""
    @State private var isWorking = false
    @State private var error: RestoreError?
    @State private var codeSentNotice = false
    @State private var cooldown = ResendCooldown()
    @State private var unlockedIds: [String] = []
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch step {
                case .email: emailStep
                case .code: codeStep
                case .done: doneStep
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Ed.bg.ignoresSafeArea())
        .navigationTitle("Restore from website purchase")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Ed.accent)
    }

    // MARK: Step 1 — email

    private var emailValid: Bool { EmailValidator.isValid(email) }

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Enter the email you used on dcaudiotours.com. We’ll send you a 6-digit code.")
                .font(.system(size: 15)).foregroundStyle(Ed.textMuted)
            TextField("Email address", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($focus, equals: .email)
                .onSubmit { if emailValid { Task { await sendCode() } } }
                .padding(14)
                .background(Ed.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Ed.border, lineWidth: 1))
            errorLabel
            Button {
                Task { await sendCode() }
            } label: {
                HStack(spacing: 10) {
                    if isWorking { ProgressView() }
                    Text("Send code")
                }
            }
            .buttonStyle(.editorial(fill: Ed.accent, ink: Ed.onAccent, fullWidth: true))
            .disabled(!emailValid || isWorking)
        }
        .onAppear { if email.isEmpty { focus = .email } }
    }

    // MARK: Step 2 — code

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Enter the 6-digit code we sent to \(EmailValidator.normalized(email)). It expires in 10 minutes.")
                .font(.system(size: 15)).foregroundStyle(Ed.textMuted)
            if codeSentNotice && error == nil {
                Label("Code sent. Check your inbox and spam folder.", systemImage: "envelope")
                    .font(.system(size: 14)).foregroundStyle(Ed.text)
            }
            TextField("6-digit code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .focused($focus, equals: .code)
                .padding(14)
                .background(Ed.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Ed.border, lineWidth: 1))
                .onChange(of: code) { _, new in
                    let clean = RestoreCode.sanitize(new)
                    if clean != new { code = clean }
                }
            errorLabel
            Button {
                Task { await confirm() }
            } label: {
                HStack(spacing: 10) {
                    if isWorking { ProgressView() }
                    Text("Unlock")
                }
            }
            .buttonStyle(.editorial(fill: Ed.accent, ink: Ed.onAccent, fullWidth: true))
            .disabled(!RestoreCode.isComplete(code) || isWorking)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = cooldown.remaining(at: context.date)
                Button {
                    Task { await sendCode() }
                } label: {
                    if remaining > 0 {
                        Text("Resend code in \(remaining) s")
                    } else {
                        Text("Resend code")
                    }
                }
                .buttonStyle(.ghost)
                .disabled(remaining > 0 || isWorking)
            }

            Button("Use a different email") {
                code = ""; error = nil; codeSentNotice = false
                step = .email
                focus = .email
            }
            .font(.system(size: 14, weight: .medium))
            .disabled(isWorking)
        }
        .onAppear { focus = .code }
    }

    // MARK: Step 3 — done

    private var unlockedNames: [String] {
        unlockedIds.compactMap { model.tour(id: $0)?.title[model.language] }
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            if unlockedNames.isEmpty {
                Label("No purchases were found for this email. Make sure it’s the one you used at checkout.",
                      systemImage: "info.circle")
                    .font(.system(size: 15)).foregroundStyle(Ed.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            } else {
                Label("Tours unlocked", systemImage: "checkmark.circle.fill")
                    .font(EdFont.serif(24, relativeTo: .title2)).foregroundStyle(Ed.success)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(unlockedNames, id: \.self) { name in
                        Text(verbatim: "•  " + name)
                            .font(.system(size: 16)).foregroundStyle(Ed.textStrong)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            Button("Done") { dismiss() }
                .buttonStyle(.editorial(fill: Ed.textStrong, ink: Ed.bg, fullWidth: true))
        }
    }

    // MARK: Shared

    @ViewBuilder private var errorLabel: some View {
        if let error {
            Label(error.message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 14)).foregroundStyle(Ed.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Actions

    private func sendCode() async {
        guard !isWorking, emailValid, cooldown.canResend() else { return }
        isWorking = true; error = nil
        defer { isWorking = false }
        do {
            try await model.store.requestRestoreCode(email: email, language: model.language)
            cooldown.markSent()
            codeSentNotice = true
            code = ""
            step = .code
        } catch let failure as RestoreError {
            error = failure
        } catch {
            self.error = .server
        }
    }

    private func confirm() async {
        guard !isWorking, RestoreCode.isComplete(code) else { return }
        isWorking = true; error = nil
        defer { isWorking = false }
        do {
            unlockedIds = try await model.store.confirmRestore(email: email, code: code)
            step = .done
        } catch let failure as RestoreError {
            error = failure
        } catch {
            self.error = .server
        }
    }
}
