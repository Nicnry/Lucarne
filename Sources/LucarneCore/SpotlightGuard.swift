import Foundation

/// Une app supprimée ne peut plus rien rétablir : launchd surveille donc son dossier à sa place.
/// Deux veilleurs, car l'index de Spotlight exige les droits administrateur et le raccourci appartient à la session.
/// Chacun se retire une fois son travail fait. Les scripts sont dans les plists : aucun autre fichier à protéger.
public enum SpotlightGuard {
    public static let agentLabel = "local.lucarne.shortcut-guard", daemonLabel = "local.lucarne.spotlight-guard"
    public static let daemonPath = "/Library/LaunchDaemons/\(daemonLabel).plist"
    static let volumes = "/ /System/Volumes/Data"

    /// Session. $1 app, $2 marqueur, $3 plist, $4 délai : une mise à jour retire aussi l'app, quelques instants.
    static let agentScript = """
    [ -d "$1" ] && exit 0
    sleep "$4"
    [ -d "$1" ] && exit 0
    rm -f "$2"
    /usr/bin/defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 64 '<dict><key>enabled</key><true/><key>value</key><dict><key>type</key><string>standard</string><key>parameters</key><array><integer>65535</integer><integer>49</integer><integer>1048576</integer></array></dict></dict>'
    /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
    rm -f "$3"
    /bin/launchctl bootout "gui/$(id -u)/\(agentLabel)"
    """

    /// Administrateur. Le marqueur est modifiable sans mot de passe, mais son absence ne sait que réactiver Spotlight.
    static let daemonScript = """
    if [ -e "$2" ]; then
      [ -d "$1" ] && exit 0
      sleep "$4"
      [ -d "$1" ] && [ -e "$2" ] && exit 0
    fi
    /usr/bin/mdutil -i on \(volumes) || exit 1
    rm -f "$3"
    /bin/launchctl bootout system/\(daemonLabel)
    """

    public static func agent(app: String, marker: String, plist: String) -> Data { job(agentLabel, agentScript, [app, marker, plist], watch: [app]) }
    public static func daemon(app: String, marker: String) -> Data { job(daemonLabel, daemonScript, [app, marker, daemonPath], watch: [app, marker]) }

    private static func job(_ label: String, _ script: String, _ paths: [String], watch: [String]) -> Data {
        let d: [String: Any] = ["Label": label, "ProgramArguments": ["/bin/sh", "-c", script, label] + paths + ["30"], "WatchPaths": watch,
                                "RunAtLoad": true, "ThrottleInterval": 1, "AssociatedBundleIdentifiers": ["local.lucarne.app"]]
        return try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    /// Commandes à exécuter en administrateur. Le veilleur d'abord : jamais d'index coupé sans moyen de le rétablir.
    public static func disableCommand(app: String, marker: String) -> String {
        let xml = String(decoding: daemon(app: app, marker: marker), as: UTF8.self)
        return """
        /bin/launchctl bootout system/\(daemonLabel) 2>/dev/null
        /usr/bin/printf '%s' \(quote(xml)) > \(daemonPath) && /usr/sbin/chown root:wheel \(daemonPath) && /bin/chmod 644 \(daemonPath) || exit 1
        for i in 1 2 3 4 5; do /bin/launchctl bootstrap system \(daemonPath) && break; sleep 1; done
        if /bin/launchctl print system/\(daemonLabel) >/dev/null 2>&1 && /usr/bin/mdutil -i off \(volumes); then exit 0; fi
        \(enableCommand)
        exit 1
        """
    }
    /// Secours, si le veilleur n'a pas répondu (par exemple désactivé dans Réglages Système > Ouverture).
    public static let enableCommand = """
    /usr/bin/mdutil -i on \(volumes) || exit 1
    /bin/rm -f \(daemonPath)
    /bin/launchctl bootout system/\(daemonLabel) 2>/dev/null || true
    """

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    public static func appleScript(_ command: String, prompt: String) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "do shell script \(q(command)) with prompt \(q(prompt)) with administrator privileges"
    }
}
