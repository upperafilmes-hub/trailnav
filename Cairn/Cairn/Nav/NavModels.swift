import CoreLocation

/// A single guidance step from the router.
struct NavStep {
    let location: CLLocationCoordinate2D
    let type: String          // OSRM maneuver type (turn, merge, roundabout, arrive…)
    let modifier: String      // left / right / slight left …
    let name: String          // road name
    let distanceM: Double

    var instruction: String { ManeuverText.make(type: type, modifier: modifier, name: name) }
}

/// A computed route: full geometry + steps + totals.
struct NavRoute {
    let coordinates: [CLLocationCoordinate2D]
    let steps: [NavStep]
    let totalDistanceM: Double
    let totalDurationS: Double
}

/// Texto da manobra em português, a partir dos campos do OSRM.
enum ManeuverText {
    static func make(type: String, modifier: String, name: String) -> String {
        let via = name.isEmpty ? "" : " para \(name)"
        let lado: String
        switch modifier {
        case "left": lado = "à esquerda"
        case "right": lado = "à direita"
        case "slight left": lado = "levemente à esquerda"
        case "slight right": lado = "levemente à direita"
        case "sharp left": lado = "fechado à esquerda"
        case "sharp right": lado = "fechado à direita"
        default: lado = "em frente"
        }
        if modifier == "uturn" { return "Faça o retorno\(via)" }
        switch type {
        case "depart": return name.isEmpty ? "Siga a rota" : "Siga por \(name)"
        case "arrive": return "Você chegou ao destino"
        case "roundabout", "rotary": return "Entre na rotatória\(via)"
        case "merge": return "Entre na via\(via)"
        case "fork": return "Mantenha-se \(lado)\(via)"
        case "on ramp": return "Pegue o acesso \(lado)\(via)"
        case "off ramp": return "Pegue a saída \(lado)\(via)"
        case "continue", "new name": return modifier.isEmpty || modifier == "straight" ? "Siga\(via)" : "Vire \(lado)\(via)"
        default: return modifier.isEmpty || modifier == "straight" ? "Siga em frente\(via)" : "Vire \(lado)\(via)"
        }
    }

    /// Símbolo do iOS para a seta desenhada no painel.
    static func symbol(type: String, modifier: String) -> String {
        if type == "arrive" { return "flag.checkered" }
        if type == "roundabout" || type == "rotary" { return "arrow.triangle.2.circlepath" }
        switch modifier {
        case "uturn": return "arrow.uturn.down"
        case "left", "sharp left": return "arrow.turn.up.left"
        case "right", "sharp right": return "arrow.turn.up.right"
        case "slight left": return "arrow.up.left"
        case "slight right": return "arrow.up.right"
        default: return "arrow.up"
        }
    }
}

/// Seta usada no cartão nativo do painel.
/// Só o código "seguir" é confirmado no protocolo; a seta certa é desenhada no vídeo.
enum ManeuverGlyph {
    static func code(type: String, modifier: String) -> Int {
        return DashCommands.navManeuverContinue
    }
}
