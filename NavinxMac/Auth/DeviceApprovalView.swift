import AppCore
import DeviceIdentity
import SwiftUI

/// The iPhone's device approval (`Navinx/Auth/DeviceApprovalView.swift`, C45) over the whole window: the invite's
/// code and the device's name, then four words to read to the server's owner, then the app; the same flow
/// (`DeviceEnrolment`) and texts. The first device name is "Mac" (`DeviceFacts`, M3).
struct DeviceApprovalView: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var flow: DeviceEnrolment
    @FocusState private var focus: Field?

    private enum Field: Hashable { case code, name }

    private var isWaiting: Bool {
        if case .waiting = flow.step { true } else { false }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    leaveButton
                    Spacer()
                }
                Image(systemName: "lock.shield")
                    .font(.system(size: 48))
                    .foregroundStyle(Palette.accent)
                Text("This server approves each device.")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                content
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        // Waiting: asks now and every few seconds; leaving keeps the request, coming back asks again.
        .task(id: isWaiting) {
            if isWaiting { await flow.waitForApproval() }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, isWaiting { Task { await flow.poll() } }
        }
    }

    @ViewBuilder private var leaveButton: some View {
        if flow.rule == .optional {
            Button("Not Now") { Task { await account.skipApproval() } }
        } else {
            Button("Cancel", role: .cancel) { account.cancelApproval() }
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var content: some View {
        switch flow.step {
        case .checking, .sending, .approved:
            ProgressView().controlSize(.large).padding(.top, 16)
        case .noInvite:
            message("Ask the server's owner for an invite.")
            checkAgainButton("Check Again")
        case .enterCode(let sentTo):
            codeForm(sentTo: sentTo)
        case .waiting(let words):
            waiting(words)
        case .denied:
            message("The server's owner didn't approve this device.")
            Button("Done") { account.cancelApproval() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .expired:
            message("This invite has expired. Ask the server's owner for a new one.")
            checkAgainButton("Check Again")
        case .unreachable:
            message("Can't reach the server. Check your connection and try again.")
            checkAgainButton("Try Again")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private func checkAgainButton(_ title: String) -> some View {
        Button {
            Task { await flow.checkAgain() }
        } label: {
            Label(title, systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private func codeForm(sentTo: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(sentTo.map { "Enter the code sent to \($0)" } ?? "Enter the code from your invite.")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 6) {
                Text("Code").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                TextField("XXXX-XXXX", text: $flow.code)
                    .textFieldStyle(.plain)
                    .font(.title3.monospaced())
                    .autocorrectionDisabled()
                    .textContentType(.oneTimeCode)
                    .focused($focus, equals: .code)
                    .onSubmit { focus = .name }
                    .padding(10)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Device Name").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                TextField("Device Name", text: $flow.deviceName)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .name)
                    .onSubmit(send)
                    .padding(10)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 10))
                // What `EnrollApplication` sends besides the code and the keys (C54); the iPhone's line, said of a Mac.
                Text("Sent to your server for approval: this name, your Mac's model and macOS version, the app's version and an ID made for this installation.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = flow.notice {
                Label(Self.text(for: notice), systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.accentRed)
            }
            Button(action: send) {
                Text("Send").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!flow.canSend)
        }
        .onAppear { focus = .code }
    }

    private func send() {
        guard flow.canSend else { return }
        focus = nil
        Task { await flow.send() }
    }

    private func waiting(_ words: [String]) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 10) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    Text(word).font(.system(size: 28, weight: .bold, design: .rounded))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(.fill.tertiary, in: .rect(cornerRadius: 20))
            .accessibilityElement(children: .combine)
            message("Read these words to the server's owner. This screen moves on when they approve.")
            ProgressView()
        }
    }

    static func text(for notice: DeviceEnrolment.Notice) -> String {
        switch notice {
        case .wrongCode(let triesLeft?):
            triesLeft == 1 ? "That code isn't right. 1 try left." : "That code isn't right. \(triesLeft) tries left."
        case .wrongCode(nil): "That code isn't right."
        case .wrongPlace: "This invite can't be used on this network."
        case .notAccepted: "The server didn't take this request. Try again."
        case .unreachable: "Can't reach the server. Check the code and try again."
        }
    }
}
