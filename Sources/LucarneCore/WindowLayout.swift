import CoreGraphics

/// Emplacements de fenêtre. Calcul pur : coordonnées avec l'origine en haut à gauche, comme l'API Accessibilité.
public enum WindowLayout: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf, maximize, center
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds

    public var title: String {
        switch self {
        case .leftHalf: "Moitié gauche"; case .rightHalf: "Moitié droite"; case .topHalf: "Moitié haute"; case .bottomHalf: "Moitié basse"
        case .maximize: "Agrandir"; case .center: "Centrer"
        case .topLeft: "Quart en haut à gauche"; case .topRight: "Quart en haut à droite"
        case .bottomLeft: "Quart en bas à gauche"; case .bottomRight: "Quart en bas à droite"
        case .leftThird: "Tiers gauche"; case .centerThird: "Tiers central"; case .rightThird: "Tiers droit"
        case .leftTwoThirds: "Deux tiers à gauche"; case .rightTwoThirds: "Deux tiers à droite"
        }
    }

    public var symbol: String {
        switch self {
        case .leftHalf, .leftTwoThirds: "rectangle.lefthalf.filled"; case .rightHalf, .rightTwoThirds: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"; case .bottomHalf: "rectangle.bottomhalf.filled"
        case .maximize: "rectangle.inset.filled"; case .center: "rectangle.center.inset.filled"
        case .topLeft: "rectangle.inset.topleft.filled"; case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"; case .bottomRight: "rectangle.inset.bottomright.filled"
        case .leftThird: "rectangle.leftthird.inset.filled"; case .centerThird: "rectangle.center.inset.filled"; case .rightThird: "rectangle.rightthird.inset.filled"
        }
    }

    /// Cadre visé dans `area`, la zone utile de l'écran (sans barre des menus ni Dock).
    public func frame(in area: CGRect, current: CGSize) -> CGRect {
        func part(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            // On arrondit les bords, pas les tailles : deux voisins se touchent sans trou ni chevauchement.
            let x0 = (area.minX + area.width * x).rounded(), x1 = (area.minX + area.width * (x + w)).rounded()
            let y0 = (area.minY + area.height * y).rounded(), y1 = (area.minY + area.height * (y + h)).rounded()
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        switch self {
        case .leftHalf: return part(0, 0, 0.5, 1)
        case .rightHalf: return part(0.5, 0, 0.5, 1)
        case .topHalf: return part(0, 0, 1, 0.5)
        case .bottomHalf: return part(0, 0.5, 1, 0.5)
        case .maximize: return part(0, 0, 1, 1)
        case .topLeft: return part(0, 0, 0.5, 0.5)
        case .topRight: return part(0.5, 0, 0.5, 0.5)
        case .bottomLeft: return part(0, 0.5, 0.5, 0.5)
        case .bottomRight: return part(0.5, 0.5, 0.5, 0.5)
        case .leftThird: return part(0, 0, 1 / 3, 1)
        case .centerThird: return part(1 / 3, 0, 1 / 3, 1)
        case .rightThird: return part(2 / 3, 0, 1 / 3, 1)
        case .leftTwoThirds: return part(0, 0, 2 / 3, 1)
        case .rightTwoThirds: return part(1 / 3, 0, 2 / 3, 1)
        case .center:
            let w = min(current.width, area.width), h = min(current.height, area.height)
            return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h)
        }
    }

    /// Même position relative sur un autre écran.
    public static func transfer(_ w: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let size = CGSize(width: min(w.width, b.width), height: min(w.height, b.height))
        func place(_ v: CGFloat, _ aMin: CGFloat, _ aFree: CGFloat, _ bMin: CGFloat, _ bFree: CGFloat) -> CGFloat {
            (bMin + (aFree > 0 ? min(1, max(0, (v - aMin) / aFree)) : 0.5) * bFree).rounded()
        }
        return CGRect(x: place(w.minX, a.minX, a.width - w.width, b.minX, b.width - size.width),
                      y: place(w.minY, a.minY, a.height - w.height, b.minY, b.height - size.height), width: size.width, height: size.height)
    }
}
