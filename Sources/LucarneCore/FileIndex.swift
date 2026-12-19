import CLucarne
import CoreServices
import Foundation

public struct FileHit: Sendable {
    public let path: String
    public let isDirectory: Bool
    public let score: Int
}

/// Valeurs partagées avec `Kind` dans core/src/index.rs.
public enum FileKind: UInt8, Sendable {
    case any = 0, document, image, folder
    public init(fileName: String) {
        var n = fileName
        self = n.withUTF8 { FileKind(rawValue: lucarne_kind($0.baseAddress, $0.count)) } ?? .any
    }
}

/// Façade du moteur Rust (core/src/index.rs) ; Swift ne fait que relayer les changements vus par macOS.
public final class FileIndex: @unchecked Sendable {
    public let roots: [String]
    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "lucarne.files", qos: .utility)
    private var stream: FSEventStreamRef?

    public init(roots: [String]) {
        self.roots = roots
        var list = roots.joined(separator: "\0"), home = NSHomeDirectory()
        handle = list.withUTF8 { r in home.withUTF8 { h in lucarne_index_new(r.baseAddress, r.count, h.baseAddress, h.count) } }
    }

    deinit {
        stop()
        lucarne_index_free(handle)
    }

    /// Arrête le suivi des changements, avant de remplacer l'index.
    public func stop() {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
    }

    /// Dossiers visibles du dossier personnel. Musique, films et photos sont exclus :
    /// macOS demande une autorisation distincte pour chacun.
    public static func defaultRoots() -> [String] {
        let home = NSHomeDirectory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { !$0.hasPrefix(".") && !["Library", "Applications", "Music", "Movies", "Pictures"].contains($0) }
            .map { home + "/" + $0 }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
            + [home + "/Library/Mobile Documents/com~apple~CloudDocs"].filter { FileManager.default.fileExists(atPath: $0) }
    }

    public var count: Int { lucarne_index_count(handle) }

    private final class Callback { let run: @Sendable () -> Void; init(_ r: @escaping @Sendable () -> Void) { run = r } }

    /// `progress` est appelé une fois par dossier racine indexé, sur un fil quelconque.
    public func start(progress: @escaping @Sendable () -> Void = {}) {
        watch()
        // Jamais libéré : un dossier en attente d'autorisation peut répondre bien plus tard.
        let ctx = Unmanaged.passRetained(Callback(progress)).toOpaque()
        lucarne_index_scan(handle, ctx) { Unmanaged<Callback>.fromOpaque($0!).takeUnretainedValue().run() }
    }

    private func watch() {
        guard !roots.isEmpty, stream == nil else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            let index = Unmanaged<FileIndex>.fromOpaque(info!).takeUnretainedValue()
            if (0..<n).contains(where: { flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }) {
                return lucarne_index_scan(index.handle, nil) { _ in }
            }
            var list = Set(unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).joined(separator: "\0")
            list.withUTF8 { lucarne_index_changed(index.handle, $0.baseAddress, $0.count) }
        }
        stream = FSEventStreamCreate(nil, callback, &ctx, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    public func search(_ query: String, limit: Int, kind: FileKind = .any) -> [FileHit] {
        var query = query, hits: [FileHit] = []
        query.withUTF8 { q in
            withUnsafeMutablePointer(to: &hits) { out in
                lucarne_index_search(handle, q.baseAddress, q.count, limit, kind.rawValue, out) { ctx, path, len, isDir, score in
                    let s = String(decoding: UnsafeBufferPointer(start: path, count: len), as: UTF8.self)
                    ctx!.assumingMemoryBound(to: [FileHit].self).pointee.append(FileHit(path: s, isDirectory: isDir, score: Int(score)))
                }
            }
        }
        return hits
    }
}
