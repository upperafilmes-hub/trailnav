import Foundation
import CoreLocation
import CoreGraphics
import UIKit
import MapLibre

/// Draws the heading-up navigation view onto the dash frame: the MapLibre basemap
/// (when available) with the route polyline, position chevron, next instruction,
/// distance-to-turn and ETA overlaid. Falls back to a line-only view (own
/// equirectangular projection) when there's no basemap snapshot yet / offline.
/// Thread-safe; updated from the location handler, drawn from the projection loop.
final class NavRenderer {
    weak var basemap: BasemapProvider?

    private let lock = NSLock()
    private var coords: [CLLocationCoordinate2D] = []
    private var center: CLLocationCoordinate2D?
    private var course: Double = -1            // < 0 → north-up
    private var zoomMeters: Double = 350       // metres across the frame width
    private var instruction = ""
    private var distanceToTurnM = 0
    private var etaHHMM = ""
    private var symbol = "arrow.up"
    private var speedKmh = 0
    private var radar: RadarService.Aviso?
    private lazy var moto = UIImage(named: "moto")

    var zoom: Double { lock.lock(); defer { lock.unlock() }; return zoomMeters }

    func update(coords: [CLLocationCoordinate2D], center: CLLocationCoordinate2D?, course: Double,
                instruction: String, distanceToTurnM: Int, eta: String,
                symbol: String, speedKmh: Int, radar: RadarService.Aviso?) {
        lock.lock()
        self.coords = coords; self.center = center; self.course = course
        self.instruction = instruction; self.distanceToTurnM = distanceToTurnM; self.etaHHMM = eta
        self.symbol = symbol; self.speedKmh = speedKmh; self.radar = radar
        lock.unlock()
    }

    func adjustZoom(_ factor: Double) {
        lock.lock(); zoomMeters = min(4000, max(80, zoomMeters * factor)); lock.unlock()
    }

    func draw(into ctx: CGContext, ptsMs: Int64) {
        lock.lock()
        let coords = self.coords, center = self.center, course = self.course, zoom = self.zoomMeters
        let instr = self.instruction, dToTurn = self.distanceToTurnM, eta = self.etaHHMM
        let symbol = self.symbol, speed = self.speedKmh, radar = self.radar
        lock.unlock()

        let cx = Double(DashFrame.width) / 2
        let cy = Double(DashFrame.height) / 2
        let snapshot = basemap?.current

        if let snapshot {
            // Basemap + overlays aligned via the snapshot's own projection.
            snapshot.image.draw(in: CGRect(origin: .zero, size: DashFrame.size))
            if !coords.isEmpty { strokeRoute(coords) { snapshot.point(for: $0) } }
            let markerPoint = center.map { snapshot.point(for: $0) } ?? CGPoint(x: cx, y: cy)
            drawMarker(at: markerPoint, course: course)
        } else {
            // Fallback: line-only heading-up view.
            UIColor(red: 0.07, green: 0.09, blue: 0.10, alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero, size: DashFrame.size))
            if let center, !coords.isEmpty {
                let pxPerM = Double(DashFrame.width) / zoom
                let mPerLat = 111_320.0
                let mPerLon = 111_320.0 * cos(center.latitude * .pi / 180)
                let phi = course >= 0 ? course * .pi / 180 : 0
                strokeRoute(coords) { c in
                    let east = (c.longitude - center.longitude) * mPerLon
                    let north = (c.latitude - center.latitude) * mPerLat
                    let rx = east * cos(phi) - north * sin(phi)
                    let ry = east * sin(phi) + north * cos(phi)
                    return CGPoint(x: cx + rx * pxPerM, y: cy - ry * pxPerM)
                }
                drawMarker(at: CGPoint(x: cx, y: cy), course: -1)
            }
        }

        // O painel é redondo: tudo fica centralizado, longe dos cantos.
        let w = Double(DashFrame.width), h = Double(DashFrame.height)

        if !instr.isEmpty {
            pill(CGRect(x: 103, y: 6, width: w - 206, height: 62))
            let cfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .heavy)
            UIImage(systemName: symbol, withConfiguration: cfg)?
                .withTintColor(Self.amarelo, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 118, y: 19, width: 36, height: 36))
            label(Self.formatDist(dToTurn), in: CGRect(x: 164, y: 8, width: w - 280, height: 32), size: 27, color: .white)
            label(instr, in: CGRect(x: 164, y: 42, width: w - 280, height: 22), size: 15, color: .lightGray)
        }

        // velocidade à esquerda e radar à direita, na altura do meio
        let over = (radar?.limite ?? 0) > 0 && speed > (radar?.limite ?? 0)
        let vel = CGRect(x: 40, y: h / 2 + 22, width: 78, height: 60)
        pill(vel, color: over ? UIColor(red: 0.75, green: 0.05, blue: 0.03, alpha: 0.95) : nil)
        label("\(speed)", in: CGRect(x: vel.minX, y: vel.minY + 2, width: vel.width, height: 36), size: 32, color: .white, center: true)
        label("km/h", in: CGRect(x: vel.minX, y: vel.minY + 38, width: vel.width, height: 18), size: 13, color: .lightGray, center: true)

        if let radar {
            if radar.limite > 0 {
                let placa = CGRect(x: w - 106, y: h / 2 + 18, width: 58, height: 58)
                UIColor.white.setFill(); UIBezierPath(ovalIn: placa).fill()
                let aro = UIBezierPath(ovalIn: placa.insetBy(dx: 3, dy: 3))
                aro.lineWidth = 6; UIColor.systemRed.setStroke(); aro.stroke()
                label("\(radar.limite)", in: CGRect(x: placa.minX, y: placa.minY + 16, width: placa.width, height: 28), size: 21, color: .black, center: true)
            }
            let aviso = CGRect(x: w - 134, y: h / 2 - 22, width: 112, height: 32)
            pill(aviso, color: UIColor(red: 0.85, green: 0.18, blue: 0.12, alpha: 0.95))
            label("Radar \(radar.metros) m", in: aviso.insetBy(dx: 4, dy: 6), size: 15, color: .white, center: true)
        }

        if !eta.isEmpty {
            let rodape = CGRect(x: 168, y: h - 42, width: w - 336, height: 34)
            pill(rodape)
            label("Chega \(Self.prettyEta(eta))", in: rodape.insetBy(dx: 6, dy: 6), size: 17, color: .white, center: true)
        }
    }

    private static let amarelo = UIColor(red: 1.0, green: 0.71, blue: 0.0, alpha: 1)

    private func pill(_ rect: CGRect, color: UIColor? = nil) {
        (color ?? UIColor(red: 0.07, green: 0.08, blue: 0.1, alpha: 0.92)).setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 16).fill()
    }

    private func label(_ text: String, in rect: CGRect, size: CGFloat, color: UIColor, center: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = center ? .center : .left
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: UIFont.systemFont(ofSize: size, weight: .bold),
                                             .foregroundColor: color, .paragraphStyle: style],
                                context: nil)
    }

    private func strokeRoute(_ coords: [CLLocationCoordinate2D], project: (CLLocationCoordinate2D) -> CGPoint) {
        let path = UIBezierPath()
        for (i, c) in coords.enumerated() {
            let p = project(c)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.lineWidth = 6; path.lineJoinStyle = .round; path.lineCapStyle = .round
        UIColor(red: 0.09, green: 0.41, blue: 1.0, alpha: 1).setStroke()
        path.stroke()
    }

    /// Moto trail 3D vista de trás. O mapa gira com o rumo, então ela sempre aponta para cima.
    private func drawMarker(at p: CGPoint, course: Double) {
        if let moto {
            moto.draw(in: CGRect(x: p.x - 48, y: p.y - 52, width: 96, height: 96))
        } else {
            Self.amarelo.setFill()
            UIBezierPath(ovalIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)).fill()
        }
    }

    private static func formatDist(_ m: Int) -> String {
        m < 1000 ? "\(m) m" : String(format: "%.1f km", Double(m) / 1000).replacingOccurrences(of: ".", with: ",")
    }

    private static func prettyEta(_ hhmm: String) -> String {
        guard hhmm.count == 4 else { return hhmm }
        let i = hhmm.index(hhmm.startIndex, offsetBy: 2)
        return "\(hhmm[..<i]):\(hhmm[i...])"
    }
}
