import Foundation

/// Modèles locaux servis par Ollama. Seul code réseau de Lucarne, limité à cette machine (127.0.0.1).
public final class OllamaChat: AIProcess {
    static let base = URL(string: "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["LUCARNE_OLLAMA_PORT"] ?? "11434"))!
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 600   // le premier chargement d'un gros modèle est long
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    private var messages: [[String: String]]
    private let model: String?
    private let onEvent: (AIEvent) -> Void
    private var task: Task<Void, Never>?

    init(model: String?, instructions: String?, history: [(isUser: Bool, text: String)], onEvent: @escaping (AIEvent) -> Void) {
        self.model = model; self.onEvent = onEvent
        messages = (instructions.map { [["role": "system", "content": $0]] } ?? []) + history.map { ["role": $0.isUser ? "user" : "assistant", "content": $0.text] }
    }

    /// Modèles présents sur le disque ; `nil` si Ollama ne répond pas. Les modèles « cloud » sont écartés.
    public static func models() -> [String]? {
        let done = DispatchSemaphore(value: 0)
        var out: [String]?
        var r = URLRequest(url: base.appendingPathComponent("api/tags")); r.timeoutInterval = 2
        session.dataTask(with: r) { d, _, _ in out = d.flatMap(parseModels); done.signal() }.resume()
        done.wait()
        return out
    }

    static func parseModels(_ d: Data) -> [String]? {
        guard let list = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["models"] as? [[String: Any]] else { return nil }
        return list.filter { ($0["remote_host"] as? String ?? "").isEmpty && ($0["remote_model"] as? String ?? "").isEmpty }
            .compactMap { $0["name"] as? String }.filter { !$0.hasSuffix("cloud") }
    }

    public func send(text: String) {
        messages.append(["role": "user", "content": text])
        let history = messages, wanted = model
        task = Task.detached { [weak self] in
            var answer = "", failure: String?
            do {
                guard let available = Self.models() else { throw Failure("Ollama ne répond pas. Lance l'application Ollama, puis réessaie.") }
                guard let model = wanted.flatMap({ available.contains($0) ? $0 : nil }) ?? available.first else {
                    throw Failure("Aucun modèle local. Télécharge-en un, par exemple avec `ollama pull` dans un terminal.")
                }
                await self?.emit([.ready(session: "", model: model), .models(AIModel.ollama(available)), .textStart])
                var r = URLRequest(url: Self.base.appendingPathComponent("api/chat"))
                r.httpMethod = "POST"
                r.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": history, "stream": true] as [String: Any])
                let (bytes, _) = try await Self.session.bytes(for: r)
                for try await line in bytes.lines {
                    guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                    if o["done"] as? Bool == true {
                        await self?.emit([.usage([TurnUsage(model: model, input: o["prompt_eval_count"] as? Int ?? 0, output: o["eval_count"] as? Int ?? 0)])])
                    }
                    if let e = o["error"] as? String { throw Failure(e) }
                    if let t = (o["message"] as? [String: Any])?["content"] as? String, !t.isEmpty { answer += t; await self?.emit([.text(t)]) }
                }
            } catch is CancellationError {} catch let e as URLError where e.code == .cancelled {} catch { failure = error.localizedDescription }
            await self?.finish(answer, failure)
        }
    }

    struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    @MainActor private func emit(_ e: [AIEvent]) { e.forEach(onEvent) }
    @MainActor private func finish(_ answer: String, _ failure: String?) {
        if !answer.isEmpty { messages.append(["role": "assistant", "content": answer]) }
        onEvent(.turnEnded(error: failure))
    }

    public func interrupt() { task?.cancel() }
    public func answer(_ request: PermissionRequest, allow: Bool) {}
    public func stop() { task?.cancel() }
}
