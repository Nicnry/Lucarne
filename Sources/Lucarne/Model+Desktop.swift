import AppKit
import Carbon.HIToolbox
import LucarneCore

extension Model {
    /// Lucarne ne s'active pas en s'ouvrant : l'app utilisée juste avant reste au premier plan.
    var targetApp: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        return front?.processIdentifier == getpid() ? lastApp : front
    }

    func trackApps() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a.processIdentifier != getpid() { self?.lastApp = a }
        }
    }

    /// La demande de macOS remplace la fenêtre de Lucarne : la commande est à relancer ensuite.
    private func allowed() -> Bool {
        if Desktop.trusted { return true }
        hide()
        Desktop.requestAccess()
        return false
    }

    private func fail(_ text: String) { screen = .search; show(); notice = text }

    // MARK: Fenêtres

    var windowCommands: [Command] {
        func command(_ id: String, _ title: String, _ symbol: String, _ keywords: String = "", _ run: @escaping () -> Void) -> Command {
            Command(id: "win." + id, title: "Fenêtre : " + title.prefix(1).lowercased() + title.dropFirst(), symbol: symbol, keywords: keywords + " window ranger", run: run)
        }
        var out = WindowLayout.allCases.map { l in
            command(l.rawValue, l.title, l.symbol, [.leftHalf: "gauche", .rightHalf: "droite", .topHalf: "haut", .bottomHalf: "bas", .maximize: "maximiser plein"][l] ?? "") { [weak self] in self?.arrange(l) }
        }
        if NSScreen.screens.count > 1 { out.append(command("screen", "Écran suivant", "display.2", "moniteur") { [weak self] in self?.arrange(nil) }) }
        if previousFrame != nil { out.append(command("undo", "Rétablir la position précédente", "arrow.uturn.backward", "annuler") { [weak self] in self?.undoArrange() }) }
        return out
    }

    /// `nil` : envoyer sur l'écran suivant.
    func arrange(_ layout: WindowLayout?, pid: pid_t? = nil) {
        guard pid != nil || allowed() else { return }
        let app = targetApp
        guard let pid = pid ?? app?.processIdentifier, let w = Desktop.window(of: pid), let f = Desktop.frame(w) else {
            return fail("Aucune fenêtre à déplacer" + (app?.localizedName.map { " dans \($0)." } ?? "."))
        }
        if Desktop.isFullScreen(w) { return fail("Cette fenêtre est en plein écran : quitte d'abord le plein écran.") }
        let areas = Desktop.areas
        guard let i = Desktop.screen(for: f, in: areas) else { return }
        let next = areas[(i + 1) % areas.count]
        let target = layout?.frame(in: areas[i], current: f.size) ?? WindowLayout.transfer(f, from: areas[i], to: next)
        if Desktop.move(w, to: target, within: layout == nil ? next : areas[i]) { previousFrame = (w, f) } else { fail("Cette fenêtre ne peut pas être déplacée.") }
    }

    func undoArrange() {
        guard let (w, f) = previousFrame else { return }
        previousFrame = nil
        if !Desktop.move(w, to: f, within: nil) { fail("Cette fenêtre n'existe plus.") }
    }

    // MARK: Texte sélectionné

    var selectionCommands: [Command] {
        func command(_ id: String, _ title: String, _ symbol: String, _ keywords: String, replace: Bool, _ instruction: String) -> Command {
            Command(id: "ai.sel." + id, title: title, symbol: symbol, keywords: "texte selectionne ia " + keywords, keepsOpen: true) { [weak self] in
                self?.askAboutSelection(instruction, replace: replace)
            }
        }
        let only = "Réponds uniquement avec le texte obtenu, sans commentaire ni guillemets :"
        return [
            command("corriger", "Corriger la sélection", "checkmark.circle", "orthographe grammaire", replace: true, "Corrige l'orthographe et la grammaire, dans la langue d'origine et sans changer le style. " + only),
            command("reformuler", "Reformuler la sélection", "pencil.line", "ameliorer reecrire", replace: true, "Reformule ce texte pour le rendre plus clair et fluide, dans la langue d'origine et sans changer le sens. " + only),
            command("traduire", "Traduire la sélection", "character.bubble", "anglais francais", replace: true, "Traduis en français, ou en anglais si le texte est déjà en français. " + only),
            command("resumer", "Résumer la sélection", "text.alignleft", "synthese", replace: false, "Résume ce texte en français, en quelques points :"),
            command("expliquer", "Expliquer la sélection", "questionmark.bubble", "comprendre", replace: false, "Explique ce texte simplement, en français :"),
        ]
    }

    func askAboutSelection(_ instruction: String, replace: Bool) {
        guard hasAI else { return openSettings() }
        readSelection { [weak self] s in
            guard let self else { return }
            self.show()
            self.ask(instruction + "\n\n" + s.text)
            self.source = replace ? s : nil
        }
    }

    private func readSelection(_ done: @escaping (SelectionSource) -> Void) {
        guard allowed() else { return }
        guard let app = targetApp else { return fail("Aucune app au premier plan.") }
        let name = app.localizedName ?? "cette app"
        switch Desktop.selection(of: app.processIdentifier) {
        case .text(let s): done(SelectionSource(app: app, text: s))
        case .none: fail("Aucun texte sélectionné dans \(name).")
        case .protected: fail("C'est un champ de mot de passe : Lucarne ne le lit pas.")
        case .unknown:
            // L'app ne publie pas sa sélection : on passe par ⌘C, puis on rend le presse-papiers.
            let pb = NSPasteboard.general, backup = PasteboardBackup(), before = pb.changeCount
            clipboard.paused = true
            hide()
            if NSApp.isActive { app.activate() }   // une fenêtre d'agent était devant
            onceFrontmost(app) { ok in
                guard ok else { self.clipboard.paused = false; return self.fail("\(name) n'est plus au premier plan.") }
                Desktop.press(kVK_ANSI_C)
                self.wait(until: { pb.changeCount != before }, tries: 24) { copied in
                    let text = copied ? pb.string(forType: .string) : nil
                    if copied { backup.restore() }
                    self.clipboard.paused = false
                    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return self.fail("Aucun texte sélectionné dans \(name).") }
                    done(SelectionSource(app: app, text: text))
                }
            }
        }
    }

    var canReplace: Bool { source != nil && !chat.busy && chat.pending.isEmpty && chat.lastAnswer != nil }

    /// Colle la réponse à la place de la sélection. ⌘Z dans l'app annule, comme pour un collage ordinaire.
    func replaceSelection() {
        guard canReplace, let s = source, let answer = chat.lastAnswer else { return }
        let text = s.dressed(answer), name = s.app.localizedName ?? "L'app"
        func giveUp(_ why: String) {
            copyToClipboard(text)
            show()
            chat.messages.append(Message(role: .error, text: why + " Le texte est copié : colle-le avec ⌘V."))
        }
        hide()
        guard !s.app.isTerminated else { return giveUp("\(name) a été quittée.") }
        s.app.activate()
        onceFrontmost(s.app) { ok in
            guard ok else { return giveUp("\(name) n'est pas revenue au premier plan.") }
            // Ne pas coller ailleurs si la sélection a changé entre-temps.
            switch Desktop.selection(of: s.app.processIdentifier) {
            case .text(s.text), .unknown: break
            default: return giveUp("La sélection a changé dans \(name).")
            }
            self.source = nil
            self.press { $0.setString(text, forType: .string) }
        }
    }

    /// Ramène l'app au premier plan et y colle un contenu, puis rend le presse-papiers.
    func paste(into app: NSRunningApplication, _ fill: @escaping (NSPasteboardItem) -> Void, orElse giveUp: @escaping (String) -> Void) {
        let name = app.localizedName ?? "L'app"
        hide()
        guard !app.isTerminated else { return giveUp("\(name) a été quittée.") }
        app.activate()
        onceFrontmost(app) { ok in
            guard ok else { return giveUp("\(name) n'est pas revenue au premier plan.") }
            self.press(fill)
        }
    }

    private func press(_ fill: (NSPasteboardItem) -> Void) {
        let pb = NSPasteboard.general, backup = PasteboardBackup()
        clipboard.paused = true
        pb.clearContents()
        let item = NSPasteboardItem()
        fill(item)
        item.setString("", forType: .init("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let mine = pb.changeCount
        Desktop.press(kVK_ANSI_V)
        // L'app lit le presse-papiers un peu après la touche.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if pb.changeCount == mine { backup.restore() }
            self.clipboard.paused = false
        }
    }

    private func onceFrontmost(_ app: NSRunningApplication, _ done: @escaping (Bool) -> Void) {
        wait(until: { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }, tries: 30) { ok in
            // Le temps que sa fenêtre reprenne le clavier.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { done(ok) }
        }
    }

    private func wait(until test: @escaping () -> Bool, tries: Int, _ done: @escaping (Bool) -> Void) {
        if test() { return done(true) }
        guard tries > 0 else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.wait(until: test, tries: tries - 1, done) }
    }
}
