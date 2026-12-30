import Foundation

/// Your own backend, which knows who is signed in and holds the private login
/// key of the app. The app never holds that key.
enum Backend {
    /// Stands for an endpoint of yours that answers `{"proof": "..."}` to the
    /// signed-in person. See "The login proof" in the SDK's README.
    static let proofURL = URL(string: "https://backend.example.com/push/proof")!

    static func loginProof(for userId: String) async -> String? {
        var request = URLRequest(url: proofURL)
        request.httpMethod = "POST"
        // Here goes your own session, so the backend signs only for who is signed in.
        request.setValue("Bearer <the person's session>", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let answer = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return answer["proof"]
    }
}
