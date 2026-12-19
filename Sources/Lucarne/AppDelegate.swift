import AppKit
import Carbon.HIToolbox
import LucarneCore
import SwiftUI

final class Panel: NSPanel {
    var acceptsKeys = true   // faux pendant les captures : ne pas voler la frappe en cours
    override var canBecomeKey: Bool { acceptsKeys }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let model = Model()
    private var panel: Panel!
    private var status: NSStatusItem!
    private var hotKey: EventHotKeyRef?
    private var shortcutKeys: [(ref: EventHotKeyRef, id: String)] = []
    private var agentWindows: [(chat: Chat, window: NSWindow)] = []
    private var wasBusy: Set<ObjectIdentifier> = []
    private var quiet = false   // essais : ne rien afficher ni activer

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 500), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        let host = NSHostingView(rootView: RootView(model: model))
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = DropView(host, hover: { [weak self] in self?.model.dropping = $0 }, drop: { [weak self] paths in
            guard let self else { return }
            self.model.drop(paths, on: self.model.chat)
            self.show()
        })

        applyAppearance()
        Appearance.shared.changed = { [weak self] in self?.applyAppearance() }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu(); menu.delegate = self
        status.menu = menu
        updateStatus()

        installMenu()
        model.hide = { [weak self] in self?.panel.orderOut(nil) }
        model.show = { [weak self] in if self?.panel.isKeyWindow != true { self?.show() } }
        model.pickFolder = { [weak self] m, s, done in self?.pick(m, s, done) }
        model.attention = { [weak self] in self?.attention($0) }
        model.openAgent = { [weak self] in self?.openAgent($0) }
        model.focusAgent = { [weak self] in self?.focusAgent($0) }
        model.chooseDirectory = { [weak self] in self?.chooseDirectory() }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) == true ? nil : e }
        installHotKey()
        model.start()
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 3 {
            snapshot(CommandLine.arguments[i + 1], CommandLine.arguments[i + 2], CommandLine.arguments[i + 3])
        } else { show() }
    }

    func applicationWillTerminate(_ n: Notification) { for c in [model.chat] + model.agents { c.stop() } }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let last = agentWindows.last else { show(); return false }
        focusAgent(last.chat); return false
    }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let n = model.agents.filter(\.busy).count
        return quiet || n == 0 || confirm(n == 1 ? "Un agent travaille encore." : "\(n) agents travaillent encore.", "Quitter Lucarne les arrêtera.", "Quitter") ? .terminateNow : .terminateCancel
    }

    private func confirm(_ title: String, _ text: String, _ action: String) -> Bool {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        a.addButton(withTitle: action); a.addButton(withTitle: "Annuler")
        NSApp.activate()
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: Fenêtres des agents

    private func openAgent(_ c: Chat) {
        let size = NSSize(width: 820, height: 600)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true
        w.title = "\(c.provider.name) · \((c.directory as NSString).lastPathComponent)"
        w.delegate = self
        let host = NSHostingView(rootView: AgentRootView(model: model, chat: c))
        host.frame = NSRect(origin: .zero, size: size)
        w.contentView = DropView(host, hover: { _ in }, drop: { [weak self] in self?.model.drop($0, on: c) })
        agentWindows.append((c, w))
        applyAppearance()
        if quiet { w.setFrameOrigin(NSPoint(x: -6000, y: -6000)); w.orderFrontRegardless(); return }
        w.center()
        // Décalées, pour que deux agents ne se recouvrent pas exactement.
        let step = CGFloat((agentWindows.count - 1) % 6) * 28
        w.setFrameOrigin(NSPoint(x: w.frame.minX + step, y: w.frame.minY - step))
        NSApp.setActivationPolicy(.regular)   // présente dans le Dock et ⌘Tab tant qu'un agent est ouvert
        focusAgent(c)
    }

    private func focusAgent(_ c: Chat) {
        guard let w = agentWindows.first(where: { $0.chat === c })?.window else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard let c = agentWindows.first(where: { $0.window === w })?.chat, c.busy else { return true }
        return confirm("L'agent travaille encore.", "Fermer la fenêtre l'arrêtera.", "Arrêter et fermer")
    }
    func windowWillClose(_ n: Notification) {
        guard let i = agentWindows.firstIndex(where: { $0.window === n.object as? NSWindow }) else { return }
        let c = agentWindows.remove(at: i).chat
        model.closeAgent(c)
        if agentWindows.isEmpty, !quiet { NSApp.setActivationPolicy(.accessory) }
    }

    /// Une conversation a changé d'état : icône de la barre des menus, pastille et rebond du Dock.
    private func attention(_ c: Chat) {
        updateStatus()
        let id = ObjectIdentifier(c), finished = wasBusy.contains(id) && !c.busy
        if c.busy { wasBusy.insert(id) } else { wasBusy.remove(id) }
        let waiting = model.agents.filter { !$0.pending.isEmpty }.count
        NSApp.dockTile.badgeLabel = waiting == 0 ? nil : "\(waiting)"
        guard model.agents.contains(where: { $0 === c }) else { return }
        if !NSApp.isActive, !quiet {
            if !c.pending.isEmpty { NSApp.requestUserAttention(.criticalRequest) } else if finished { NSApp.requestUserAttention(.informationalRequest) }
        }
        if panel.isVisible, model.screen == .search, model.query.isEmpty { model.refresh() }
    }

    // MARK: Fenêtre

    private func applyAppearance() {
        let look = Appearance.shared, size = look.window.size, f = panel.frame
        panel.appearance = NSAppearance(named: look.isLight ? .aqua : .darkAqua)
        for (_, w) in agentWindows { w.appearance = panel.appearance; w.backgroundColor = NSColor(Theme.background) }
        if f.size != size { panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height), display: true) }
        if panel.isVisible, !quiet { place() }
        panel.invalidateShadow()
        model.refresh()   // les icônes portent la couleur d'accent
    }

    private func show() {
        if !panel.isVisible { place(); model.preview = false }
        panel.makeKeyAndOrderFront(nil)
        model.focusTick += 1
        if model.screen == .search { model.reloadSources() }
    }

    /// Sur l'écran de la souris, à l'endroit choisi par l'utilisateur : fractions de l'espace libre, valables sur tout écran.
    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let f = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else { return }
        let p = UserDefaults.standard.array(forKey: "panelPosition") as? [Double] ?? [0.5, 0.62], free = CGSize(width: f.width - panel.frame.width, height: f.height - panel.frame.height)
        panel.setFrameOrigin(NSPoint(x: (f.minX + free.width * min(1, max(0, p[0]))).rounded(), y: (f.minY + free.height * min(1, max(0, p[1]))).rounded()))
    }
    func windowDidMove(_ n: Notification) {
        // Bouton enfoncé : c'est l'utilisateur qui la déplace, pas nous.
        guard n.object as? NSWindow === panel, NSEvent.pressedMouseButtons & 1 == 1, let f = panel.screen?.visibleFrame else { return }
        let free = CGSize(width: f.width - panel.frame.width, height: f.height - panel.frame.height)
        guard free.width > 0, free.height > 0 else { return }
        UserDefaults.standard.set([(panel.frame.minX - f.minX) / free.width, (panel.frame.minY - f.minY) / free.height].map { min(1, max(0, Double($0))) }, forKey: "panelPosition")
    }

    func toggle() { panel.isVisible && panel.isKeyWindow ? panel.orderOut(nil) : show() }
    func windowDidResignKey(_ n: Notification) {
        guard n.object as? NSWindow === panel else { return }
        model.recordingInterrupted()
        if model.editor?.recording == true { model.stopRecordingShortcut(); model.editor?.problem = "macOS a intercepté la combinaison : essaies-en une autre." }
        if choosing { return }
        // Préparation d'un agent : on peut aller chercher un dossier dans le Finder et le déposer ici.
        if model.screen == .chat, model.chat.mode == .agent, !model.chat.started { return }
        if NSEvent.pressedMouseButtons == 0 { panel.orderOut(nil) } else { hideUnlessDropped() }
    }
    /// Un clic ailleurs commence peut-être un glisser vers Lucarne : on attend que le bouton soit relâché.
    private func hideUnlessDropped() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            if NSEvent.pressedMouseButtons != 0 { return hideUnlessDropped() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                if !panel.isKeyWindow, !choosing { model.dropping = false; panel.orderOut(nil) }
            }
        }
    }
    private var choosing = false

    private func chooseDirectory() {
        pick("Dossier dans lequel l'agent travaillera", model.chat.directory) { [self] path in
            model.setDirectory(path)
        }
    }

    private func pick(_ message: String, _ start: String?, _ done: (String) -> Void) {
        choosing = true
        defer { choosing = false; show() }
        let o = NSOpenPanel()
        o.canChooseDirectories = true; o.canChooseFiles = false
        if let start { o.directoryURL = URL(fileURLWithPath: start) }
        o.message = message
        NSApp.activate()
        if o.runModal() == .OK, let u = o.url { done(u.path) }
    }

    // MARK: Clavier

    private func key(_ e: NSEvent) -> Bool {
        if let a = agentWindows.first(where: { $0.window === e.window }) {
            if let t = a.window.firstResponder as? NSTextView, t.hasMarkedText() { return false }
            return chatKey(e, a.chat, in: a.window)
        }
        guard e.window === panel else { return false }
        if model.recording {
            if e.keyCode == kVK_Escape { model.stopRecording() } else if let k = HotKey(e) { model.set(k) } else { NSSound.beep() }
            return true
        }
        if let d = model.editor, d.recording {
            if e.keyCode == kVK_Escape { model.stopRecordingShortcut() } else if let k = HotKey(e) { model.record(k) } else { NSSound.beep() }
            return true
        }
        if let t = panel.firstResponder as? NSTextView, t.hasMarkedText() { return false }
        let m = e.modifierFlags.intersection([.command, .option, .control, .shift]), k = Int(e.keyCode)
        let ch = e.charactersIgnoringModifiers?.lowercased()
        if m == .command, ch == "q" { return true }   // Lucarne reste ouverte : « Quitter » est dans la barre des menus
        if model.screen == .editor {
            if k == kVK_Escape { model.closeEditor(); return true }
            if k == kVK_Tab, m.isEmpty || m == .shift { model.editor?.next(m.isEmpty ? 1 : -1); return true }
            if k == kVK_Return, m == .command || (m.isEmpty && (panel.firstResponder as? NSTextView)?.isFieldEditor == true) { model.saveEditor(); return true }
            return false
        }
        if m == .command, ch == "," { model.openSettings(); return true }
        if model.screen == .settings {
            if k == kVK_Escape { model.back(); return true }
            if m == .command, let i = digits.firstIndex(of: k), i < SettingsTab.allCases.count { model.settingsTab = SettingsTab.allCases[i]; return true }
            return false
        }
        if m == .command, ch == "n", model.hasAI { model.chat.reset(mode: model.chat.mode, directory: model.chat.directory); model.openChat(); return true }

        if model.screen == .chat { return chatKey(e, model.chat, in: panel) }

        switch k {
        case kVK_DownArrow: model.move(1); return true
        case kVK_Delete where m.isEmpty && model.query.isEmpty && model.filter != .all: model.filter = .all; return true
        case kVK_UpArrow: model.move(-1); return true
        case kVK_Escape:
            if model.confirming != nil { model.confirming = nil }
            else if model.preview, !model.showActions { model.preview = false }
            else if model.showActions { model.showActions = false }
            else if !model.query.isEmpty { model.query = "" }
            else if model.filter != .all { model.filter = .all }
            else { model.notice = nil; panel.orderOut(nil) }
            return true
        case kVK_Space where m.isEmpty && model.query.isEmpty && (model.preview || model.current?.preview != nil): model.preview.toggle(); return true
        case kVK_Tab where m.isEmpty:
            let q = model.query.trimmingCharacters(in: .whitespaces)
            q.isEmpty && model.hasAI ? model.openChat() : model.ask(q)
            return true
        case kVK_Return:
            if let c = model.confirming { model.confirming = nil; panel.orderOut(nil); model.query = ""; model.filter = .all; c.run(); return true }
            model.perform(model.showActions ? model.actionIndex : (m == .command ? 1 : 0)); return true
        default: break
        }
        if m == .command, let i = digits.firstIndex(of: k), let f = SearchFilter(rawValue: i) { model.filter = f; return true }
        if m == .command, ch == "y" { if model.preview || model.current?.preview != nil { model.preview.toggle() }; return true }
        if m == .command, ch == "k" { model.actionIndex = 0; model.showActions.toggle(); return true }
        return false
    }

    private func chatKey(_ e: NSEvent, _ chat: Chat, in window: NSWindow) -> Bool {
        let m = e.modifierFlags.intersection([.command, .option, .control, .shift]), k = Int(e.keyCode), ch = e.charactersIgnoringModifiers?.lowercased()
        let main = window === panel
        if m.isEmpty, let choice = chat.highlighted {
            let n = chat.suggestions.count, at = min(chat.commandIndex, n - 1)
            switch k {
            case kVK_DownArrow: chat.commandIndex = (at + 1) % n; return true
            case kVK_UpArrow: chat.commandIndex = (at + n - 1) % n; return true
            case kVK_Tab: model.choose(choice, chat, run: false); return true
            case kVK_Return: model.choose(choice, chat, run: true); return true
            case kVK_Escape: chat.commandsHidden = true; return true
            default: break
            }
        }
        switch k {
        case kVK_Escape: if chat.showLedger { chat.showLedger = false } else if main { model.back() }; return true
        case kVK_Return where m == .command && !chat.pending.isEmpty: chat.answer(allow: true); return true
        case kVK_Return where m == .command && main && model.canReplace: model.replaceSelection(); return true
        case kVK_Delete where m == .command && !chat.pending.isEmpty: chat.answer(allow: false); return true
        case kVK_Return where m.isEmpty: model.send(chat); return true
        default: break
        }
        guard m == .command else { return false }
        switch ch {
        case ".": chat.interrupt(); return true
        case "o" where main && chat.provider.supportsAgent: chooseDirectory(); return true
        case "i": chat.showLedger.toggle(); return true
        case "c" where (window.firstResponder as? NSTextView)?.selectedRange().length ?? 0 == 0:
            if let a = chat.lastAnswer { copyToClipboard(a) }
            return true
        default: return false
        }
    }

    /// Touches 1 à 9 par position : sur un clavier AZERTY elles donnent &, é, "…
    private let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// Sans menu principal, ⌘C/⌘V/⌘A ne fonctionnent pas dans le champ de texte.
    private func installMenu() {
        let main = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "Édition")
        // Visibles quand la fenêtre d'un agent est active.
        let appItem = NSMenuItem(), appMenu = NSMenu(title: "Lucarne"), windowItem = NSMenuItem(), windows = NSMenu(title: "Fenêtre")
        appMenu.addItem(withTitle: "Réglages…", action: #selector(settings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Masquer Lucarne", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quitter Lucarne", action: #selector(quit), keyEquivalent: "q").target = self
        windows.addItem(withTitle: "Réduire", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appItem.submenu = appMenu; windowItem.submenu = windows; main.addItem(appItem)
        edit.addItem(withTitle: "Annuler", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        item.submenu = edit; main.addItem(item); main.addItem(windowItem); NSApp.mainMenu = main
    }

    // MARK: Raccourci global (Carbon : aucune permission Accessibilité requise)

    private func installHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, info in
            let me = Unmanaged<AppDelegate>.fromOpaque(info!).takeUnretainedValue()
            var k = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &k)
            if k.id == 1 { me.toggle() } else if me.shortcutKeys.indices.contains(Int(k.id) - 2) { me.model.launch(me.shortcutKeys[Int(k.id) - 2].id) }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        model.applyHotKey = { [weak self] k in self?.register(k) ?? false }
        model.set(model.hotKey)
        model.applyShortcuts = { [weak self] in self?.register($0) ?? [] }
    }

    /// Renvoie les éléments dont la combinaison est déjà prise par une autre app.
    private func register(_ keys: [String: Shortcut.Key]) -> Set<String> {
        shortcutKeys.forEach { UnregisterEventHotKey($0.ref) }
        shortcutKeys = []
        if CommandLine.arguments.contains("--snapshot"), !CommandLine.arguments.contains("launch") { return [] }   // essais : laisser le clavier tranquille
        var failed = Set<String>()
        for (id, k) in keys {
            var ref: EventHotKeyRef?
            let number = EventHotKeyID(signature: 0x4C55_4341, id: UInt32(shortcutKeys.count + 2))
            if RegisterEventHotKey(UInt32(k.code), UInt32(k.modifiers), number, GetApplicationEventTarget(), 0, &ref) == noErr, let ref { shortcutKeys.append((ref, id)) } else { failed.insert(id) }
        }
        return failed
    }

    private func register(_ k: HotKey?) -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        guard let k else { return true }
        return RegisterEventHotKey(UInt32(k.code), UInt32(k.modifiers), EventHotKeyID(signature: 0x4C55_4341, id: 1), GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    // MARK: Barre des menus

    private func updateStatus() {
        let all = [model.chat] + model.agents
        let symbol: String? = all.contains { !$0.pending.isEmpty } ? "exclamationmark.bubble.fill" : all.contains(where: \.busy) ? "ellipsis.bubble" : nil
        status.button?.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Lucarne") } ?? Self.mark
    }

    /// Le signe de l'icône, en monochrome : macOS le teinte selon la barre.
    static let mark: NSImage = {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            func shape(_ p: [(CGFloat, CGFloat)], _ alpha: CGFloat) {
                let m = CGMutablePath(), q = p.map { CGPoint(x: $0.0, y: $0.1) }, n = q.count
                m.move(to: CGPoint(x: (q[n - 1].x + q[0].x) / 2, y: (q[n - 1].y + q[0].y) / 2))
                for i in 0..<n { m.addArc(tangent1End: q[i], tangent2End: q[(i + 1) % n], radius: 0.9) }
                m.closeSubpath()
                let c = NSGraphicsContext.current!.cgContext
                c.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor); c.addPath(m); c.fillPath()
            }
            shape([(1.5, 16.5), (7.5, 16.5), (7.5, 9), (1.5, 3)], 1)
            shape([(2, 1.5), (8, 7.5), (17, 7.5), (11, 1.5)], 0.6)
            return true
        }
        i.isTemplate = true; i.accessibilityDescription = "Lucarne"
        return i
    }()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ s: Selector?, to m: NSMenu, tag: Int = 0, on: Bool = false) {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = self; i.tag = tag; i.state = on ? .on : .off; m.addItem(i)
        }
        add("Ouvrir Lucarne (\(model.hotKey.label))", #selector(open), to: menu)
        add("Réglages…", #selector(settings), to: menu)
        if !model.agents.isEmpty {
            menu.addItem(.separator())
            for (i, c) in model.agents.enumerated() { add("\(c.title.prefix(40)) · \(c.state)", #selector(showAgent(_:)), to: menu, tag: i) }
        }
        menu.addItem(.separator())
        add("Quitter Lucarne", #selector(quit), to: menu)
    }

    @objc private func open() { show() }
    @objc private func showAgent(_ i: NSMenuItem) { if model.agents.indices.contains(i.tag) { focusAgent(model.agents[i.tag]) } }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func settings() { model.openSettings(); show() }

    // MARK: Développement : `Lucarne --snapshot sortie.png search|ask|agent|keys "texte"`

    private func snapshot(_ path: String, _ kind: String, _ text: String) {
        quiet = true
        panel.acceptsKeys = kind == "keys"
        panel.setFrameOrigin(NSPoint(x: -5000, y: -5000)); panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            let start = Date()
            switch kind {
            case "ask": model.ask(text)
            case "agent": for t in text.components(separatedBy: "||") { model.agent(directory: FileManager.default.currentDirectoryPath); model.chat.draft = t; model.send(model.chat) }
            case "slash":   // « texte|touches » : tape dans l'agent, sans rien envoyer d'autre
                panel.acceptsKeys = true; model.agent(directory: FileManager.default.currentDirectoryPath); show(); type(text)
            case "clip":   // « chemin d'image » : copiée dans un presse-papiers d'essai, avec un texte
                let pb = NSPasteboard(name: .init("lucarne.essai.\(getpid())")); model.clipboard.board = pb; model.clipboard.apply()
                func put(_ f: () -> Void) { pb.clearContents(); f() }
                put { pb.setData(FileManager.default.contents(atPath: text)!, forType: .png) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { put { pb.setString("texte copié ensuite", forType: .string) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [self] in
                    put { pb.setString("secret", forType: .string); pb.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
                    model.filter = .clipboard; model.preview = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.7) { [self] in model.selected = model.items.last?.id }
            case "shortcut":   // éditeur de Notes, enregistrement en cours
                if text == "fenêtres" { print("fenêtres :", model.addWindowKeys() ?? "ok", model.library.shortcuts.filter { $0.key.hasPrefix("win.") }.compactMap(\.value.key?.label).sorted()); model.openSettings(); model.settingsTab = .shortcuts; break }
                panel.acceptsKeys = true; show(); model.editShortcut("app:/System/Applications/Notes.app", "Notes"); model.recordShortcut(); type(text)
            case "launch":   // simule l'appui sur le raccourci global de l'élément
                print("refusés :", model.failedKeys, "· enregistrés :", shortcutKeys.map(\.id))
                var e: EventRef?, k = EventHotKeyID(signature: 0x4C55_4341, id: UInt32((shortcutKeys.firstIndex { $0.id == text } ?? -3) + 2))
                CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &e)
                SetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &k)
                SendEventToEventTarget(e, GetApplicationEventTarget())
            case "render": model.openChat(); model.chat.messages = [Message(role: .user, text: "Montre-moi"), Message(role: .assistant, text: (try? String(contentsOfFile: text, encoding: .utf8)) ?? "")]
            case "setup": model.agent(directory: text)
            case "drop":
                for s in [Model.Screen.search, .chat] {
                    model.screen = s; model.drop([text], on: model.chat)
                    print("déposé depuis \(s) :", model.screen, model.chat.mode, model.chat.directory == text, model.chat.attachments.count)
                    model.chat.reset()
                }
                model.agent(directory: text)
            case "grab":   // quelles zones déplacent la fenêtre
                let v = panel.contentView!, h = v.bounds.height
                for (n, x, y) in [("champ, marge", 8.0, 30.0), ("champ, texte", 200, 30), ("filtres, bord", 4, 75), ("pastille", 40, 75), ("liste", 300, 200), ("pied, vide", 250, h - 20)] {
                    print(n, ":", v.hitTest(v.convert(NSPoint(x: x, y: h - y), to: v.superview)).map { String(describing: Swift.type(of: $0)) } ?? "-")
                }
            case "keys": show(); type(text)
            case "settings": model.openSettings(); model.settingsTab = SettingsTab(rawValue: text.replacingOccurrences(of: "+", with: "")) ?? .general; if text.hasSuffix("+") { AICatalog.shared.loadOlder() }
            case "spotlight":   // essai aller-retour : l'état de départ est rétabli
                let before = HotKey.commandSpace.usedBySystem
                model.replaceSpotlight(); print("remplacé :", model.hotKey.label, "· Spotlight actif :", HotKey.commandSpace.usedBySystem, model.hotKeyProblem ?? "")
                model.giveBackToSpotlight(); print("rendu :", model.hotKey.label, "· Spotlight actif :", HotKey.commandSpace.usedBySystem, "(avant :", before, ")")
                model.openSettings()
            case "interrupt":
                panel.acceptsKeys = true; show(); model.openSettings(); model.record()
                windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)); print("enregistrement :", model.recording, "· actif :", hotKey != nil, model.hotKeyProblem ?? "")
            case "replace": model.ask("Corrige, réponds uniquement avec le texte corrigé :\n\n" + text); model.source = SelectionSource(app: .current, text: text)
            case "desktop": DesktopCheck.run(model)   // vraie fenêtre et vrai texte, dans ce même processus : aucune autorisation requise
            case "record": panel.acceptsKeys = true; show(); model.openSettings(); model.record(); type(text)
            case "file": model.attach(text); model.chat.draft = "Quel est le code ?"; model.send(model.chat)
            default: model.query = text
            }
            func capture() {
                let chat = model.agents.first ?? model.chat
                print("agents=\(model.agents.count) écran=\(model.screen) principal-vide=\(model.chat.isEmpty) état=\(chat.state)")
                if CommandLine.arguments.contains("--ledger") { chat.showLedger = true; RunLoop.main.run(until: Date() + 0.5) }
                let v = (agentWindows.first?.window ?? panel).contentView!, rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("query=\(model.query) filter=\(model.filter) notice=\(model.notice ?? "-") draft=\(model.chat.draft) screen=\(model.screen) selected=\(model.selected ?? "-") confirme=\(model.confirming?.title ?? "-") éditeur=\(model.editor.map { "\($0.name)|\($0.body)|\($0.alias)|\($0.key?.label ?? "-")|\($0.problem ?? "-")" } ?? "-") aperçu=\(model.preview) actions=\(model.showActions)/\(model.actionIndex) hotkey=\(model.hotKey.label) \(model.hotKeyProblem ?? "ok") ia=\(model.chat.provider) \(model.installed.map { $0.map(\.name).sorted().joined(separator: "+") } ?? "?")")
                for a in model.agents { print("agent :", a.title, "|", a.state, "|", a.lastAnswer ?? "-") }
                if kind == "slash" { print("brouillon:", chat.draft, "| suggestions:", chat.suggestions.map(\.name)); for m in chat.messages { print("[\(m.role)]", m.text.prefix(600)) } }
                for d in chat.ledger { print("ENVOYÉ", d.kind, d.bytes, d.title) }
                print("items=\(model.items.count) files=\(model.files.count) pending=\(chat.pending.count) messages=\(chat.messages.count) t=\(Date().timeIntervalSince(start))")
                if kind == "settings" { print((model.chat.catalogs[.claude] ?? []).map { $0.name + ($0.older ? "*" : "") }) }
                for i in model.items { print(i.score, i.section, "|", i.title, "|", i.kind) }
                NSApp.terminate(nil)
            }
            Timer.scheduledTimer(withTimeInterval: kind == "slash" ? 6 : kind == "clip" ? 3 : max(1.2, Double(kind == "keys" ? text.count : 0) * 0.07 + 0.9), repeats: true) { [self] t in
                // « --lecture » : accepte les lectures, pour arriver jusqu'à la demande de modification.
                if CommandLine.arguments.contains("--lecture"), let c = model.agents.first, c.pending.first?.tool == "Read" { c.answer(allow: true); return }
                if ["search", "keys", "record", "spotlight", "interrupt", "desktop", "setup", "slash", "clip", "launch", "shortcut", "drop", "grab"].contains(kind) || (kind == "settings" && model.statuses.count == 3 && (text != "ai" || UsageCenter.shared.loading.isEmpty) && (!text.hasSuffix("+") || !AICatalog.shared.loadingOlder)) || (kind != "settings" && !([model.chat] + model.agents).contains(where: \.busy)) || ([model.chat] + model.agents).contains { !$0.pending.isEmpty } || Date().timeIntervalSince(start) > 60 { t.invalidate(); capture() }
            }
        }
    }

    /// Envoie de vrais événements clavier à la fenêtre. Ⓚ = ⌘K, Ⓥ = ⌘V, Ⓢ = ⌘, ␣ = ⌘Espace, Ⓙ = ⌘J.
    private func type(_ text: String) {
        let special: [Character: (Int, String)] = ["⏎": (kVK_Return, "\r"), "②": (kVK_ANSI_2, "é"), "③": (kVK_ANSI_3, "\""), "⌫": (kVK_Delete, "\u{7F}"), "␣": (kVK_Space, " "), "Ⓙ": (kVK_ANSI_J, "j"), "Ⓛ": (kVK_ANSI_L, "l"), "Ⓢ": (kVK_ANSI_Comma, ","), "↓": (kVK_DownArrow, "\u{F701}"), "↑": (kVK_UpArrow, "\u{F700}"), "⇥": (kVK_Tab, "\t"),
                                                   "⎋": (kVK_Escape, "\u{1B}"), "Ⓚ": (kVK_ANSI_K, "k"), "Ⓥ": (kVK_ANSI_V, "v"), "Ⓨ": (kVK_ANSI_Y, "y"), "⏏": (kVK_Return, "\r")]
        for (i, c) in text.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 + Double(i) * 0.06) { [self] in
                let (code, chars) = special[c] ?? (0, String(c))
                for t in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: c == "Ⓛ" ? [.control, .option] : "ⓀⓋⓈ␣Ⓙ②③Ⓨ⏏".contains(c) ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        }
    }
}
