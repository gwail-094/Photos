import SwiftUI

struct LoginView: View {
    @Environment(Session.self) private var session
    @AppStorage("serverURL") private var savedServer = ""
    @State private var server = ""
    @State private var apiKey = ""
    @State private var error: String?
    @State private var busy = false

    private var canSubmit: Bool { !server.isEmpty && !apiKey.isEmpty && !busy }

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 60))
                .foregroundStyle(.tint)
            Text("Sign in to Immich").font(.title.bold())
            Text("Your server's photos and the ones on this iPhone, in one library.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 0) {
                TextField("Server address", text: $server)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .padding()
                Divider().padding(.leading)
                SecureField("API key", text: $apiKey)
                    .padding()
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .background(.fill.tertiary, in: .rect(cornerRadius: 20))
            .padding(.top)

            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Spacer()

            Button(action: submit) {
                Group {
                    if busy { ProgressView() } else { Text("Sign In").bold() }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!canSubmit)
        }
        .padding(24)
        .onSubmit { if canSubmit { submit() } }
        .onAppear { if !savedServer.isEmpty { server = savedServer } }
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                try await session.logIn(server: server, apiKey: apiKey)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
