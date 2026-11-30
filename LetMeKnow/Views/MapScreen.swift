import CoreLocation
import SwiftUI

/// The home screen: map, live reports, glows, search, safer routes, and reporting.
struct MapScreen: View {
    @State private var reportsStore = ReportsStore()
    @State private var campusStore = CampusStore()
    @Environment(AuthModel.self) private var auth
    @State private var population = PopulationStore()
    @State private var location = LocationManager()
    @State private var navigator = Navigator()
    @State private var routeShare = RouteShare()
    @State private var transitInfo = TransitInfo()
    /// The bus or train the student is riding now, with a random id for its anonymous pings.
    @State private var riding: (ride: Ride, id: UUID, since: Date, lastPing: Date)?
    /// Rides already asked about, so the rating card shows once per ride.
    @State private var askedAboutRides: Set<UUID> = []
    @State private var ratingRide: Ride?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// During navigation the camera follows the student until they move the map themselves.
    @State private var isFollowing = true

    @AppStorage(PreferenceKey.avoidIncidents) private var avoidIncidents = true
    @AppStorage(PreferenceKey.avoidPoorLighting) private var avoidPoorLighting = true
    @AppStorage(PreferenceKey.preferBusierStreets) private var preferBusierStreets = true
    @AppStorage(PreferenceKey.shareLocation) private var shareLocation = false
    @AppStorage(PreferenceKey.showReports) private var showReports = true
    @AppStorage(PreferenceKey.showLightGlow) private var showLightGlow = true
    @AppStorage(PreferenceKey.showPopulationGlow) private var showPopulationGlow = true

    @State private var cameraCenter = GoogleMapView.berkeley
    @State private var focus: CLLocationCoordinate2D?
    @State private var focusToken = 0

    /// The reports being read: one, or several that are probably the same incident.
    @State private var selectedReports: [Report]?
    @State private var isPlacingReport = false
    @State private var isWritingReport = false
    @State private var reportCoordinate = GoogleMapView.berkeley
    @State private var isSearching = false
    @State private var isSearchingReportPlace = false
    @State private var isShowingSettings = false

    /// The trip's stops in order; the last one is the destination.
    @State private var stops: [SearchSheet.Destination] = []
    @State private var isAddingStop = false
    @State private var travelMode: TravelMode = .walk
    /// The link being sent to a friend through the share sheet.
    @State private var sharingLink: SharedLink?
    @State private var routes: [SafeRoute] = []
    @State private var selectedRouteID: SafeRoute.ID?
    @State private var isRouting = false
    @State private var routeError: String?
    @State private var banner: String?
    /// The report that last made the route re-plan, shown until the student closes or opens it.
    @State private var rerouteReport: Report?

    private var destination: SearchSheet.Destination? { stops.last }

    private var preferences: RoutePreferences {
        RoutePreferences(avoidIncidents: avoidIncidents, avoidPoorLighting: avoidPoorLighting, preferBusierStreets: preferBusierStreets)
    }

    /// Room kept clear under the map's camera target for the cards at the bottom.
    private var mapBottomPadding: CGFloat {
        navigator.isActive ? 170 : destination == nil ? 110 : 430 + CGFloat(stops.count - 1) * 40
    }

    var body: some View {
        ZStack {
            GoogleMapView(
                reports: reportsStore.reports,
                populationCells: population.cells,
                streetlightsVersion: campusStore.streetlightsVersion,
                showReports: showReports,
                showLightGlow: showLightGlow,
                showPopulationGlow: showPopulationGlow,
                routes: navigator.route.map { [$0] } ?? routes,
                selectedRouteID: navigator.route?.id ?? selectedRouteID,
                stops: stops.map(\.coordinate),
                focus: focus,
                focusToken: focusToken,
                follow: navigator.isActive && isFollowing ? location.coordinate.map { ($0, location.course, location.updateCount) } : nil,
                isNavigating: navigator.isActive,
                bottomPadding: mapBottomPadding,
                onCameraIdle: { cameraCenter = $0 },
                onUserGesture: { if navigator.isActive { isFollowing = false } },
                onSelectReport: { selectedReports = $0 },
                onSelectRoute: { selectedRouteID = $0 }
            )
            .ignoresSafeArea()

            if isPlacingReport {
                // The pin's tip marks the camera target, which the map's padding (70 top, more at the
                // bottom) moves above the middle of the screen.
                Image(systemName: "mappin")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.red)
                    .shadow(radius: 4)
                    .offset(y: -22 + (GoogleMapView.topPadding - mapBottomPadding) / 2)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 10) {
                if navigator.isActive {
                    TurnBanner(maneuver: navigator.nextManeuver, meters: navigator.metersToManeuver, hasArrived: navigator.hasArrived)
                } else {
                    topBar
                    if destination == nil { legend }
                }
                if let banner {
                    Label(banner, systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular.tint(.orange.opacity(0.35)), in: .capsule)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let ride = ratingRide {
                    RideRatingCard(ride: ride) { crowdedness, cleanliness in
                        try await transitInfo.rate(ride, crowdedness: crowdedness, cleanliness: cleanliness)
                        ratingRide = nil
                        showBanner("Thanks for rating \(ride.name).")
                    } onClose: {
                        ratingRide = nil
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let report = rerouteReport {
                    RerouteAlert(report: report) {
                        selectedReports = [report]
                        rerouteReport = nil
                    } onClose: {
                        rerouteReport = nil
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let message = reportsStore.errorMessage ?? routeError {
                    Text(message)
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular.tint(.red.opacity(0.25)), in: .capsule)
                }
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .animation(.snappy, value: banner)
            .animation(.snappy, value: rerouteReport?.id)
            .animation(.snappy, value: ratingRide?.key)
            .animation(.snappy, value: isFollowing)

            if let reports = selectedReports {
                ReportDetailView(reports: reports) { selectedReports = nil }
            }
            if isWritingReport {
                ReportFormView { title, text, media in
                    try await reportsStore.submit(title: title, description: text, at: reportCoordinate, media: media)
                    isPlacingReport = false
                } onClose: {
                    isWritingReport = false
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: selectedReports?.first?.id)
        .animation(.snappy(duration: 0.25), value: isWritingReport)
        .sheet(isPresented: $isSearching) {
            SearchSheet(near: location.coordinate ?? cameraCenter) { picked in
                stops = [picked]
            }
        }
        .sheet(isPresented: $isAddingStop) {
            SearchSheet(title: "Add a Stop", near: location.coordinate ?? cameraCenter) { picked in
                stops.append(picked)
            }
        }
        .sheet(item: $sharingLink) { link in
            // One message, so Copy and every app get the link along with the text.
            ShareSheet(items: ["Follow my trip live on Let Me Know: \(link.url.absoluteString)"])
                .presentationDetents([.medium, .large])
        }
        // A new destination, an added or removed stop, or a new order: plan the trip again.
        .onChange(of: stops.map(\.id)) {
            if !stops.isEmpty { Task { await planRoute() } }
        }
        // Tapping a bus or train route shows riders' scores, and live positions while it's picked.
        .task(id: selectedRouteID) {
            guard !navigator.isActive, let rides = routes.first(where: { $0.id == selectedRouteID })?.rides, !rides.isEmpty else { return }
            await transitInfo.loadScores(for: rides)
            while !Task.isCancelled {
                for ride in rides { await transitInfo.loadLive(for: ride) }
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .onChange(of: travelMode) {
            if !stops.isEmpty { Task { await planRoute() } }
        }
        .sheet(isPresented: $isShowingSettings) { SettingsView().environment(campusStore) }
        .task { location.start() }
        .task(id: auth.email) { await campusStore.load(for: auth.email) }
        // Without the student's location yet, start the map on their campus.
        .onChange(of: campusStore.campus?.status) {
            guard location.coordinate == nil, let center = campusStore.campus?.center else { return }
            focus = center
            focusToken += 1
        }
        // Reports from every student arrive live; reloading on return to the app and once a minute
        // catches anything filed while the phone slept and drops reports older than 24 hours.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await reportsStore.load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task { await reportsStore.listen() }
        .task { await population.keepFresh() }
        .task(id: shareLocation) {
            if shareLocation { await population.sharePings(from: location) }
        }
        .onChange(of: location.updateCount) {
            guard let here = location.coordinate else { return }
            if routeShare.isSharing { Task { await routeShare.update(location: here) } }
            trackRide(at: here)
            guard navigator.isActive else { return }
            if navigator.update(location: here) {
                Task {
                    await planRoute()
                    showBanner("Off route. Found a new safer route.")
                }
            }
        }
        .onChange(of: reportsStore.latestLiveReport) { _, report in
            guard let report else { return }
            rerouteIfNeeded(for: report)
        }
        .onChange(of: [avoidIncidents, avoidPoorLighting, preferBusierStreets]) {
            if destination != nil { Task { await planRoute() } }
        }
    }

    // MARK: - Bars

    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    isSearching = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                        Text(destination?.name ?? "Where to?")
                            .foregroundStyle(destination == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 50)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                Menu {
                    Toggle("Reports", systemImage: "exclamationmark.triangle", isOn: $showReports)
                    Toggle("Streetlights", systemImage: "lightbulb", isOn: $showLightGlow)
                    Toggle("Students", systemImage: "person.3", isOn: $showPopulationGlow)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.title3)
                        .frame(width: 50, height: 50)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
            }
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if isPlacingReport {
            VStack(spacing: 12) {
                Text("Where did it happen? Drag the map to move the pin, or:")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button {
                        guard let here = location.coordinate else { return }
                        focus = here
                        focusToken += 1
                    } label: {
                        Label("My Location", systemImage: "location.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(location.coordinate == nil)
                    Button {
                        isSearchingReportPlace = true
                    } label: {
                        Label("Type a Place", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.glass)
                .font(.subheadline.weight(.semibold))
                HStack {
                    Button("Cancel") { isPlacingReport = false }
                        .buttonStyle(.glass)
                    Spacer()
                    Button("Next") {
                        reportCoordinate = cameraCenter
                        isWritingReport = true
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                }
                .controlSize(.large)
            }
            .padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .sheet(isPresented: $isSearchingReportPlace) {
                SearchSheet(title: "Where did it happen?", near: location.coordinate ?? cameraCenter) { picked in
                    focus = picked.coordinate
                    focusToken += 1
                }
            }
        } else if navigator.isActive {
            HStack {
                if !isFollowing {
                    Button {
                        isFollowing = true
                    } label: {
                        Label("Re-center", systemImage: "location.north.fill")
                            .font(.headline)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                    .transition(.scale.combined(with: .opacity))
                }
                Spacer()
                if routeShare.isSharing {
                    Menu {
                        Button("Send Link Again", systemImage: "square.and.arrow.up", action: shareRoute)
                        Button("Stop Sharing", systemImage: "xmark.circle", role: .destructive) {
                            Task { await routeShare.stop() }
                        }
                    } label: {
                        Label("Sharing Live", systemImage: "person.wave.2.fill")
                            .font(.headline)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                    .tint(.green)
                } else {
                    Button(action: shareRoute) {
                        Label("Share Live Route", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                }
            }
            NavigationBar(
                remainingSeconds: navigator.remainingSeconds,
                remainingMeters: navigator.remainingMeters,
                isMuted: $navigator.isMuted,
                onReport: { isPlacingReport = true },
                onEnd: endRoute
            )
        } else if destination != nil {
            // The card stays up while planning and when no route is found, so the stops or mode can be changed.
            // Reporting stays available mid-route; the student is most likely to see something while walking.
            VStack(alignment: .trailing, spacing: 10) {
                actionFab
                RouteCard(
                    stops: $stops,
                    mode: $travelMode,
                    routes: routes,
                    isRouting: isRouting,
                    selectedID: $selectedRouteID,
                    isSharing: routeShare.isSharing,
                    transitInfo: transitInfo,
                    onAddStop: { isAddingStop = true },
                    onShare: shareRoute,
                    onStart: startNavigation,
                    onClose: endRoute
                )
            }
        } else {
            GlassEffectContainer(spacing: 16) {
                // Left side stays clear of the + button's Report / campus police / 911 fan.
                HStack(alignment: .bottom, spacing: 12) {
                    Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(width: 50, height: 50)
                        .glassEffect(.regular.interactive(), in: .circle)

                    Button("My Location", systemImage: "location.fill") {
                        focus = location.coordinate ?? campusStore.campus?.center ?? GoogleMapView.berkeley
                        focusToken += 1
                    }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 50, height: 50)
                    .glassEffect(.regular.interactive(), in: .circle)

                    Spacer()

                    actionFab
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Hold the + button and slide to Report, campus police, or 911.
    private var actionFab: some View {
        ActionFab(policeName: campusStore.campus?.policePhone == nil ? nil : campusStore.campus?.policeName) { action in
            switch action {
            case .report: isPlacingReport = true
            case .campusPolice:
                if let phone = campusStore.campus?.policePhone, let url = URL(string: "tel://\(phone)") { openURL(url) }
            case .emergency: openURL(emergencyPhone)
            }
        }
    }

    @ViewBuilder
    private var legend: some View {
        if showLightGlow || showPopulationGlow {
            HStack(spacing: 14) {
                if showLightGlow { legendItem("Streetlights", color: Color(GoogleMapView.lightYellow)) }
                if showPopulationGlow { legendItem("Students", color: Color(GoogleMapView.populationBlue)) }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func legendItem(_ title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 10, height: 10).shadow(color: color, radius: 4)
            Text(title)
        }
    }

    // MARK: - Routing (F6, F8)

    private var selectedRoute: SafeRoute? {
        navigator.route ?? routes.first(where: { $0.id == selectedRouteID })
    }

    private func planRoute() async {
        guard !stops.isEmpty else { return }
        guard let origin = location.coordinate else {
            routeError = "Turn on location to plan a route."
            return
        }
        isRouting = true
        routeError = nil
        defer { isRouting = false }
        do {
            routes = try await RouteService.routes(
                from: origin,
                via: stops.map(\.coordinate),
                mode: travelMode,
                reports: reportsStore.reports,
                crowdLevel: { population.crowdLevel(near: $0) },
                preferences: preferences
            )
            selectedRouteID = routes.first?.id
            // Mid-walk re-plans (new report or off route) continue guidance on the new route.
            if let best = routes.first {
                navigator.replace(with: best)
                await routeShare.update(route: best, stops: stops, at: location.coordinate)
            }
        } catch {
            routes = []
            routeError = error.localizedDescription
        }
    }

    /// Routes self-correct when a new report lands near the route being shown.
    private func rerouteIfNeeded(for report: Report) {
        guard destination != nil,
              let current = navigator.route ?? routes.first(where: { $0.id == selectedRouteID }),
              current.passes(near: report.coordinate, within: 75)
        else { return }
        Task {
            await planRoute()
            if destination != nil { rerouteReport = report }
        }
    }

    /// On a bus or train: sends its position anonymously every 15 seconds (when location sharing
    /// is on), and after a minute on board offers the optional rating card once.
    private func trackRide(at here: CLLocationCoordinate2D) {
        let ride = navigator.route?.rides.first { $0.maneuverIndex == navigator.currentStep }
        guard let ride else {
            riding = nil
            return
        }
        if riding?.ride != ride { riding = (ride, UUID(), Date(), .distantPast) }
        guard let current = riding else { return }
        if shareLocation, Date().timeIntervalSince(current.lastPing) >= 15 {
            riding?.lastPing = Date()
            Task { await transitInfo.ping(ride, rideID: current.id, at: here) }
        }
        if Date().timeIntervalSince(current.since) > 60, !askedAboutRides.contains(current.id) {
            askedAboutRides.insert(current.id)
            ratingRide = ride
        }
    }

    private func showBanner(_ text: String) {
        banner = text
        Task {
            try? await Task.sleep(for: .seconds(5))
            if banner == text { banner = nil }
        }
    }

    private func startNavigation() {
        guard let route = routes.first(where: { $0.id == selectedRouteID }) else { return }
        isFollowing = true
        navigator.start(route)
    }

    /// Starts sharing the route with a friend, then opens the share sheet (Messages, etc.) with the link.
    private func shareRoute() {
        guard let route = selectedRoute else { return }
        Task {
            do {
                let url = try await routeShare.start(route: route, stops: stops, from: location.coordinate)
                sharingLink = SharedLink(url: url)
            } catch {
                routeError = "Couldn't share your route: \(error.localizedDescription)"
            }
        }
    }

    private func endRoute() {
        navigator.stop()
        Task { await routeShare.stop() }
        rerouteReport = nil
        stops = []
        routes = []
        selectedRouteID = nil
        routeError = nil
    }
}

/// The link handed to the share sheet.
private struct SharedLink: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet, so the student can text the link to a friend from their own phone.
private struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
