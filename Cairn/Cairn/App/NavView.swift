import SwiftUI
import MapKit
import CoreLocation

/// Navigation UI with a parked/riding split (audit P0-3):
/// - Parked: search, pick a result, preview the route, confirm to start.
/// - Riding (`isNavigating`): giant glanceable guidance + ≥60 pt Stop behind a
///   confirmation dialog. Search/voice settings are unreachable while moving.
struct NavView: View {
    @EnvironmentObject var controller: DashController
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchedOnce = false
    @State private var searchError: String?
    @State private var pendingItem: MKMapItem?
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            Group {
                if controller.nav.isNavigating {
                    ridingView
                } else {
                    parkedView
                }
            }
            .navigationTitle("Rota")
            .onAppear { controller.location.refresh() }
        }
    }

    // ── Parked: search → preview → confirm ──────────────────────────────────
    private var parkedView: some View {
        Form {
            if let e = controller.navError {
                Section {
                    Label(e, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DesignTokens.Colour.error).font(DesignTokens.Typography.status)
                }
            }

            Section("Destino") {
                HStack {
                    TextField("Para onde vamos?", text: $query)
                        .onSubmit { search() }
                        .accessibilityLabel("Buscar destino")
                    Button("Buscar") { search() }.disabled(query.isEmpty)
                }
                if searching {
                    Label("Buscando…", systemImage: "magnifyingglass")
                        .font(DesignTokens.Typography.helper).foregroundStyle(.secondary)
                } else if let searchError {
                    Label(searchError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DesignTokens.Colour.error).font(DesignTokens.Typography.status)
                } else if searchedOnce && results.isEmpty {
                    Label("Nada encontrado. Tente o nome de uma cidade próxima.", systemImage: "magnifyingglass")
                        .font(DesignTokens.Typography.helper).foregroundStyle(.secondary)
                }
                ForEach(results, id: \.self) { item in
                    Button {
                        pendingItem = item
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.name ?? "Destino")
                            if let t = item.placemark.title {
                                Text(t).font(.caption).foregroundStyle(.secondary)
                            }
                            if let m = metersAway(item) {
                                Text("a \(dist(m))").font(.caption.bold())
                            }
                        }
                    }
                    .accessibilityLabel("Preview route to \(item.name ?? "destination")")
                }
            }

            Section("Voz") {
                Picker("Voz", selection: voiceBinding) {
                    ForEach(VoiceManager.Mode.allCases, id: \.self) { Text($0 == .off ? "Desligada" : $0 == .chime ? "Só bipe" : "Falada").tag($0) }
                }.pickerStyle(.segmented)
                .accessibilityLabel("Voice guidance mode")
            }

            Section {
                Text("Com a moto conectada, o mapa vai direto para o painel. "
                     + "O joystick aproxima e afasta.")
                    .font(DesignTokens.Typography.helper).foregroundStyle(.secondary)
            }
        }
        // A sheet, so it is visible from any row and the list keeps its place.
        .sheet(isPresented: Binding(get: { pendingItem != nil }, set: { if !$0 { pendingItem = nil } })) {
            if let item = pendingItem {
                RoutePreview(item: item, location: controller.location,
                             onStart: { start(item) }, onBack: { pendingItem = nil })
            }
        }
    }

    // ── Riding: glanceable only ─────────────────────────────────────────────
    private var ridingView: some View {
        VStack(spacing: DesignTokens.Spacing.large) {
            Text(controller.nav.instruction.isEmpty ? "Siga a rota" : controller.nav.instruction)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityLabel("Next instruction: \(controller.nav.instruction)")

            VStack(spacing: DesignTokens.Spacing.tight) {
                Text(dist(controller.nav.distanceToTurnM))
                    .font(.title2.bold())
                Text("faltam \(dist(controller.nav.remainingM)) · chegada \(prettyEta(controller.nav.etaHHMM))")
                    .font(.title3).foregroundStyle(.secondary)
            }

            if let e = controller.navError {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(DesignTokens.Colour.error).font(DesignTokens.Typography.status)
            }

            Spacer()

            Button(role: .destructive) { confirmStop = true } label: {
                Text("Encerrar rota")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Encerrar rota")
            Text("O mapa está no painel. Guarde o celular.")
                .font(DesignTokens.Typography.helper).foregroundStyle(.secondary)
        }
        .padding(DesignTokens.Spacing.screen)
        .confirmationDialog("Encerrar a rota?",
                            isPresented: $confirmStop,
                            titleVisibility: .visible) {
            Button("Encerrar", role: .destructive) { controller.stopNavigation() }
            Button("Continuar", role: .cancel) {}
        } message: {
            Text("O painel para de mostrar a rota.")
        }
    }

    private var voiceBinding: Binding<VoiceManager.Mode> {
        Binding(get: { controller.voice.mode }, set: { controller.voice.mode = $0 })
    }

    /// O Brasil inteiro.
    private static let brasil = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: -14.2, longitude: -51.9),
        span: MKCoordinateSpan(latitudeDelta: 39.0, longitudeDelta: 39.0))

    /// One search returns few places, so ask Google (when there's a key), Apple Maps around the
    /// rider, in the wider area and in the whole country, then OpenStreetMap; nearest first.
    private func search() {
        searching = true
        searchedOnce = true
        searchError = nil
        results = []
        let text = query
        controller.location.refresh()
        let here = controller.location.lastKnown?.coordinate
        searchTask?.cancel()
        searchTask = Task { @MainActor in
            var regions: [(MKCoordinateRegion, Bool)] = [(Self.brasil, true)]
            if let here {
                regions += [5_000, 50_000].map {
                    (MKCoordinateRegion(center: here, latitudinalMeters: $0, longitudinalMeters: $0), false)
                }
            }
            var counts: [Int] = [], failure: Error?
            do {
                let items = try await GooglePlacesSearch.places(text, near: here)
                guard !Task.isCancelled else { return }
                counts.append(items.count)
                merge(items)
            } catch { failure = error }
            for (region, strict) in regions {
                do {
                    let items = try await places(text, in: region, strict: strict)
                    guard !Task.isCancelled else { return }
                    counts.append(items.count)
                    merge(items)
                } catch { failure = error }
            }
            do {
                let items = try await PhotonSearch.places(text, near: here)
                guard !Task.isCancelled else { return }
                counts.append(items.count)
                merge(items)
            } catch { failure = error }
            guard !Task.isCancelled else { return }
            DiagnosticsLog.shared.log("search", "located=\(here != nil) perSource=\(counts) shown=\(results.count)")
            if results.isEmpty, let failure { searchError = "A busca falhou: \(failure.localizedDescription)" }
            searching = false
        }
    }

    /// Adds what isn't listed yet: within 150 m, a name that contains the other is the same place.
    private func merge(_ items: [MKMapItem]) {
        var all = results
        for item in items where !all.contains(where: { old in
            let a = old.placemark.coordinate, b = item.placemark.coordinate
            let x = PhotonSearch.fold(old.name ?? ""), y = PhotonSearch.fold(item.name ?? "")
            return (x.contains(y) || y.contains(x))
                && CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) < 150
        }) { all.append(item) }
        results = all.sorted { (metersAway($0) ?? 0) < (metersAway($1) ?? 0) }
    }

    private func metersAway(_ item: MKMapItem) -> Int? {
        guard let here = controller.location.lastKnown else { return nil }
        let c = item.placemark.coordinate
        return Int(here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)))
    }

    private func places(_ text: String, in region: MKCoordinateRegion, strict: Bool) async throws -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = region
        if strict, #available(iOS 18.0, *) { request.regionPriority = .required }
        do {
            return try await MKLocalSearch(request: request).start().mapItems
                .filter { $0.placemark.isoCountryCode == "BR" }
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        }
    }

    private func start(_ item: MKMapItem) {
        pendingItem = nil
        results = []
        query = ""
        controller.startNavigation(to: item.placemark.coordinate, name: item.name ?? "Destino")
    }

    private func dist(_ m: Int) -> String { m < 1000 ? "\(m) m" : String(format: "%.1f km", Double(m) / 1000) }
    private func prettyEta(_ s: String) -> String {
        guard s.count == 4 else { return s.isEmpty ? "—" : s }
        let i = s.index(s.startIndex, offsetBy: 2)
        return "\(s[..<i]):\(s[i...])"
    }
}

/// The place and the road to it: the same router the guidance uses.
private struct RoutePreview: View {
    let item: MKMapItem
    let location: LocationProvider
    let onStart: () -> Void
    let onBack: () -> Void
    @State private var route: NavRoute?
    @State private var status = "Procurando sua posição…"

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.tight) {
            RouteMap(destination: item.placemark.coordinate, route: route?.coordinates ?? [])
                .accessibilityLabel("Map of the route to \(item.name ?? "destination")")
            Group {
                Text(item.name ?? "Destino").font(.headline)
                if let whereText = item.placemark.title {
                    Text(whereText).font(.caption).foregroundStyle(.secondary)
                }
                Text(status).font(.subheadline.bold())
                Button(action: onStart) {
                    Text("Ir").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                Button(action: onBack) {
                    Text("Voltar").frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.screen)
        }
        .task { await load() }
    }

    @MainActor private func load() async {
        do {
            while location.lastKnown == nil { try await Task.sleep(nanoseconds: 1_000_000_000) }
            guard let here = location.lastKnown?.coordinate else { return }
            status = "Calculando rota…"
            let r = try await OSRMRouter.route(from: here, to: item.placemark.coordinate)
            route = r
            let minutes = max(1, Int(r.totalDurationS / 60))
            let time = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
            status = String(format: "%.1f km · %@", r.totalDistanceM / 1000, time)
        } catch {
            if !Task.isCancelled { status = "Não consegui traçar a rota: \(error.localizedDescription)" }
        }
    }
}

/// MKMapView because SwiftUI's Map can't draw a line before iOS 17.
private struct RouteMap: UIViewRepresentable {
    let destination: CLLocationCoordinate2D
    let route: [CLLocationCoordinate2D]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        let pin = MKPointAnnotation()
        pin.coordinate = destination
        map.addAnnotation(pin)
        map.setRegion(MKCoordinateRegion(center: destination, latitudinalMeters: 1_000, longitudinalMeters: 1_000), animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        guard map.overlays.isEmpty, !route.isEmpty else { return }
        let line = MKPolyline(coordinates: route, count: route.count)
        map.addOverlay(line)
        map.setVisibleMapRect(line.boundingMapRect, edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 40, right: 40), animated: true)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let renderer = MKPolylineRenderer(overlay: overlay)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 6
            return renderer
        }
    }
}
