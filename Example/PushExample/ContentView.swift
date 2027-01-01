import Pushroute
import SwiftUI

struct ContentView: View {
    // Drawn again whenever the SDK's state changes (iOS 17). On iOS 15 and 16
    // use `Push.addObserver` and keep the state in your own model.
    private var push = Push.observable
    private var inbox = Inbox.shared
    @State private var userId = "user-1"
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Notifications") {
                    LabeledContent("Permission", value: push.permission.rawValue)
                    if push.permission == .notAsked {
                        // Asked when the person taps, never at launch.
                        Button("Turn on notifications") { Task { await Push.Notifications.requestPermission() } }
                    }
                    Toggle("Receive notifications", isOn: Binding(
                        get: { push.isOptedIn }, set: { $0 ? Push.optIn() : Push.optOut() }))
                }
                Section("Groups") {
                    ForEach(["offers", "news"], id: \.self) { group in
                        Toggle(group, isOn: Binding(
                            get: { push.groups.contains(group) },
                            set: { $0 ? Push.User.joinGroup(group) : Push.User.leaveGroup(group) }))
                    }
                }
                Section("Tags") {
                    Button("plan = pro") { Push.User.addTag("plan", "pro") }
                    Button("level = 3, beta = true") { Push.User.addTags(["level": 3, "beta": true]) }
                    Button("Remove plan") { Push.User.removeTags(["plan"]) }
                    Text(push.tags.keys.sorted().map { "\($0): \(describe(push.tags[$0]))" }.joined(separator: "\n"))
                        .font(.footnote.monospaced())
                }
                Section("Outcomes") {
                    // Credited to the last notification opened in the last 24 hours.
                    Button("Purchase of 9.99") { Push.trackOutcome("purchase", value: 9.99, id: UUID().uuidString) }
                    Button("Signup") { Push.trackOutcome("signup") }
                }
                Section("Events") {
                    // For the journeys of the platform, once its name is declared there.
                    Button("The cart changed") { Push.track("cart_updated", properties: ["items": 2, "gift": true]) }
                }
                Section("Messages inside the app") {
                    // One that waits for the event "cart" shows now. The ones for "the app opens" need no code.
                    Button("Event: cart") { Push.InApp.trigger("cart") }
                    Button("Look for messages now") { Push.InApp.refresh() }
                }
                Section("From the notifications") {
                    if inbox.lines.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
                    ForEach(Array(inbox.lines.enumerated()), id: \.offset) { Text($0.element) }
                }
                Section("Account") {
                    TextField("User id", text: $userId)
                    LabeledContent("Login", value: push.state.loginStatus.rawValue)
                    Button("Log in") {
                        Task {
                            guard let proof = await Backend.loginProof(for: userId) else {
                                problem = "The backend gave no proof."
                                return
                            }
                            Push.login(userId: userId, proof: proof)
                        }
                    }
                    Button("Log out") { Push.logout() }
                }
                Section("Support") {
                    LabeledContent("Device", value: push.deviceId ?? "none")
                    LabeledContent("Waiting to be sent", value: push.state.hasPendingChanges ? "yes" : "no")
                    Button("Erase my data", role: .destructive) {
                        Task {
                            do { try await Push.eraseData() } catch { problem = "Could not erase now: try again with a connection." }
                        }
                    }
                }
            }
            .navigationTitle("Push example")
            .alert("Something failed", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") {}
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func describe(_ value: PushTagValue?) -> String {
        switch value {
        case let .string(text): return text
        case let .number(number): return String(number)
        case let .bool(flag): return String(flag)
        case let .list(list): return list.joined(separator: ", ")
        case nil: return ""
        }
    }
}
