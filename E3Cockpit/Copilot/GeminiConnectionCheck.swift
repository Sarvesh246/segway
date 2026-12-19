import Foundation

/// Sends one real request, tools included, so a bad key, model or tool definition shows up as words
/// in Settings instead of a silent chat.
@MainActor
enum GeminiConnectionCheck {
    static func run(apiKey: String, transport: any GeminiHTTPTransport = URLSessionGeminiTransport()) async -> String {
        let model = MobilityCopilotService.defaultModelID
        let base = "https://generativelanguage.googleapis.com/v1beta/models/"
        guard let url = URL(string: base + model + ":generateContent") else { return "Invalid model name." }
        let started = ContinuousClock.now
        do {
            let tools = try JSONEncoder().encode(
                CopilotToolRegistry.allDeclarations + CopilotToolRegistry.agentDeclarations)
            let body: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": "Reply with OK."]]]],
                "tools": [["functionDeclarations": try JSONSerialization.jsonObject(with: tools)]]
            ]
            var request = URLRequest(url: url, timeoutInterval: MobilityCopilotService.requestTimeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            if let bundleID = Bundle.main.bundleIdentifier {
                request.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await transport.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let message = (json?["error"] as? [String: Any])?["message"] as? String
                return "Failed (HTTP \(status)): \(message ?? "no details")"
            }
            let seconds = started.duration(to: .now).components.seconds
            return "Working. \(model) answered in \(max(1, seconds))s."
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }
}
