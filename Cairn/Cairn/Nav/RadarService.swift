import Foundation
import CoreLocation

/// Radar mais próximo à frente. Base: OpenStreetMap (ODbL) e ANTT (CC-BY), em radares.json.
/// Cada linha: [lat, lon, limite, sentido, eixo].
final class RadarService {
    struct Aviso { let id: String; let metros: Int; let limite: Int }

    private lazy var grade: [String: [[Double]]] = {
        struct Base: Decodable { let r: [[Double]] }
        guard let url = Bundle.main.url(forResource: "radares", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let base = try? JSONDecoder().decode(Base.self, from: data) else {
            DiagnosticsLog.shared.log("radar", "base não carregou")
            return [:]
        }
        var g: [String: [[Double]]] = [:]
        for r in base.r where r.count >= 5 {
            g["\(Int(floor(r[0] * 20))),\(Int(floor(r[1] * 20)))", default: []].append(r)
        }
        return g
    }()

    func ahead(of loc: CLLocation) -> Aviso? {
        guard loc.course >= 0, loc.speed > 2 else { return nil }
        let y = Int(floor(loc.coordinate.latitude * 20))
        let x = Int(floor(loc.coordinate.longitude * 20))
        let alcance = max(400.0, loc.speed * 20)
        var melhor: Aviso?
        var distancia = alcance
        for i in -1...1 {
            for j in -1...1 {
                for r in grade["\(y + i),\(x + j)"] ?? [] {
                    let d = loc.distance(from: CLLocation(latitude: r[0], longitude: r[1]))
                    if d > distancia { continue }
                    if d > 30, Self.diferenca(Self.rumo(loc.coordinate, r[0], r[1]), loc.course) > 60 { continue }
                    let sentido = r[3], eixo = r[4]
                    if sentido >= 0 {
                        if Self.diferenca(sentido, loc.course) > 50 { continue }
                    } else if eixo >= 0,
                              min(Self.diferenca(eixo, loc.course), Self.diferenca(eixo + 180, loc.course)) > 40 {
                        continue
                    }
                    distancia = d
                    melhor = Aviso(id: "\(r[0]),\(r[1])", metros: Int(d), limite: Int(r[2]))
                }
            }
        }
        return melhor
    }

    private static func rumo(_ a: CLLocationCoordinate2D, _ lat: Double, _ lon: Double) -> Double {
        let x = (lon - a.longitude) * cos((a.latitude + lat) * .pi / 360)
        let graus = atan2(x, lat - a.latitude) * 180 / .pi
        return graus < 0 ? graus + 360 : graus
    }

    private static func diferenca(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}
