import Foundation
import PDFKit

/// Extrait le texte d'un fichier joint, pour les IA à qui Lucarne ne donne aucun accès au disque.
public enum Attachment {
    public static let limit = 400_000

    public static func text(_ path: String) throws -> String {
        struct Unreadable: LocalizedError { let errorDescription: String? }
        let name = (path as NSString).lastPathComponent
        let t: String?
        if path.lowercased().hasSuffix(".pdf") { t = PDFDocument(url: URL(fileURLWithPath: path))?.string }
        else {
            guard (try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0) <= limit * 4 else { throw Unreadable(errorDescription: "« \(name) » est trop volumineux.") }
            t = String(data: try Data(contentsOf: URL(fileURLWithPath: path)), encoding: .utf8)
        }
        guard let t, !t.isEmpty else { throw Unreadable(errorDescription: "« \(name) » ne contient pas de texte lisible.") }
        guard t.utf8.count <= limit else { throw Unreadable(errorDescription: "« \(name) » est trop volumineux.") }
        return t
    }
}
