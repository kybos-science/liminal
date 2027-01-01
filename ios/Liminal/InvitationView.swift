import SwiftUI

struct InvitationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var error: String?
    @State private var saving = false
    @State private var confirming = false
    let currentHost: String?
    let onChange: (String?) -> Void

    init(link: String, currentHost: String?, onChange: @escaping (String?) -> Void) {
        _draft = State(initialValue: link)
        self.currentHost = currentHost
        self.onChange = onChange
    }

    private var invitation: Invitation? { try? Invitation(draft) }

    private var invitationError: String {
        guard !SharedKybos.configuredHost.isEmpty else { return "Remote draws are disabled in this build." }
        do { _ = try Invitation(draft); return "" }
        catch { return error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            List {
                if let currentHost {
                    Section("On this iPhone") {
                        Label(currentHost, systemImage: "checkmark.shield.fill")
                        Button("Forget Remote access", role: .destructive) { confirming = true }
                    }
                }
                Section {
                    SecureField("Paste invitation link", text: $draft)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                    PasteButton(payloadType: String.self) { values in draft = values.first ?? "" }
                } header: {
                    Text("One-time link")
                } footer: {
                    Text("Keep the full link private. Accept only if you know who sent it.")
                }
                if let invitation {
                    Section("Check the server") {
                        Label(invitation.host, systemImage: "server.rack")
                            .font(.headline).textSelection(.enabled)
                        Text("Kybos sends random numbers. Your iPhone uses your location to turn them into a destination. Friends & Family gives this iPhone lifetime access until the host revokes it or you forget it.")
                        if currentHost != nil {
                            Text("Accepting replaces your existing access on this iPhone.")
                                .foregroundStyle(.orange)
                        }
                        Button {
                            saving = true
                            error = nil
                            Task { @MainActor in
                                defer { saving = false }
                                do {
                                    let membership = try await SharedKybos.redeem(invitation)
                                    try MembershipStore.save(membership)
                                    onChange(membership.host)
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        } label: {
                            if saving { ProgressView("Joining…") }
                            else { Label("Accept invitation", systemImage: "checkmark.circle.fill") }
                        }
                    }
                } else if !draft.isEmpty {
                    Text(invitationError)
                        .foregroundStyle(.orange)
                }
                if let error { Text(error).foregroundStyle(.orange) }
            }
            .disabled(saving)
            .onChange(of: draft) { error = nil }
            .interactiveDismissDisabled(saving)
            .navigationTitle("Invitation")
            .toolbar { Button("Close") { dismiss() }.disabled(saving) }
            .confirmationDialog("Forget Remote access?", isPresented: $confirming) {
                Button("Forget on this iPhone", role: .destructive) {
                    do {
                        try MembershipStore.forget()
                        onChange(nil)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            } message: {
                Text("You can still use free draws. To restore invited access you’ll need a new invitation. Ask your host to revoke the old access on the server.")
            }
        }
        .preferredColorScheme(.dark)
    }
}
