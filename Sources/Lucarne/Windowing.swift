import AppKit
import SwiftUI

/// Zone vide par laquelle on déplace la fenêtre.
struct DragArea: NSViewRepresentable {
    final class Area: NSView {
        override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ v: Area, context: Context) {}
}

/// Reçoit les fichiers et dossiers déposés n'importe où dans la fenêtre.
final class DropView: NSView {
    private let hover: (Bool) -> Void, drop: ([String]) -> Void
    init(_ content: NSView, hover: @escaping (Bool) -> Void, drop: @escaping ([String]) -> Void) {
        self.hover = hover; self.drop = drop
        super.init(frame: content.frame)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    static func paths(_ pb: NSPasteboard) -> [String] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { hover(true); return .generic }
    override func draggingExited(_ s: NSDraggingInfo?) { hover(false) }
    override func draggingEnded(_ s: NSDraggingInfo) { hover(false) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let p = Self.paths(s.draggingPasteboard)
        drop(p)
        return !p.isEmpty
    }
}

func isFolder(_ path: String) -> Bool {
    var d: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)
}

/// Contenu de la fenêtre d'un agent.
struct AgentRootView: View {
    let model: Model, chat: Chat
    private let look = Appearance.shared
    var body: some View {
        ChatView(model: model, chat: chat, detached: true)
            .frame(minWidth: 560, maxWidth: .infinity, minHeight: 380, maxHeight: .infinity)
            .foregroundStyle(Theme.text, Theme.muted).background(Surface()).tint(Theme.accent)
            .environment(\.colorScheme, look.isLight ? .light : .dark)
    }
}
