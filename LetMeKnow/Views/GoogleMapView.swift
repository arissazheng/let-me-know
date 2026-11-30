import GoogleMaps
import GoogleMapsUtils
import SwiftUI

/// Google map with report pins (F3), the streetlight (yellow) and population (blue) glows,
/// and route polylines (F6).
struct GoogleMapView: UIViewRepresentable {
    var reports: [Report]
    var populationCells: [PopulationStore.Cell]
    /// Changes when the campus's streetlights load, to redraw the yellow glow.
    var streetlightsVersion: Int
    var showReports: Bool
    var showLightGlow: Bool
    var showPopulationGlow: Bool
    var routes: [SafeRoute]
    var selectedRouteID: SafeRoute.ID?
    /// The trip's stops in order; the last one is the destination.
    var stops: [CLLocationCoordinate2D]
    /// Bump to move the camera to `focus`.
    var focus: CLLocationCoordinate2D?
    var focusToken: Int
    /// While navigating and following: keep the camera on the student, pointed along their direction of travel.
    var follow: (coordinate: CLLocationCoordinate2D, bearing: Double?, token: Int)?
    var isNavigating: Bool
    var bottomPadding: CGFloat
    var onCameraIdle: (CLLocationCoordinate2D) -> Void
    /// The student panned, zoomed, rotated, or tilted the map themselves.
    var onUserGesture: () -> Void
    /// The reports under a tapped pin (several when they're probably the same incident).
    var onSelectReport: ([Report]) -> Void
    var onSelectRoute: (SafeRoute.ID) -> Void

    static let berkeley = CLLocationCoordinate2D(latitude: 37.8690, longitude: -122.2595)
    /// Room kept clear above the camera target for the search bar.
    static let topPadding: CGFloat = 70
    static let lightYellow = UIColor(red: 1.0, green: 0.80, blue: 0.0, alpha: 1)
    static let populationBlue = UIColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1)
    static let safeGreen = UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> GMSMapView {
        let options = GMSMapViewOptions()
        options.camera = GMSCameraPosition(latitude: Self.berkeley.latitude, longitude: Self.berkeley.longitude, zoom: 15.5)
        let map = GMSMapView(options: options)
        map.isMyLocationEnabled = true
        map.settings.compassButton = false
        map.delegate = context.coordinator

        return map
    }

    func updateUIView(_ map: GMSMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        map.padding = UIEdgeInsets(top: Self.topPadding, left: 0, bottom: bottomPadding, right: 0)

        if coordinator.drawnStreetlights != streetlightsVersion {
            coordinator.drawnStreetlights = streetlightsVersion
            coordinator.lightLayer.weightedData = StreetlightIndex.shared.lights.map {
                GMUWeightedLatLng(coordinate: $0.coordinate, intensity: Float(max($0.wattage, 20)) / 50)
            }
            coordinator.lightLayer.clearTileCache()
        }
        coordinator.lightLayer.map = showLightGlow && StreetlightIndex.shared.hasData ? map : nil

        coordinator.updatePopulation(populationCells, visible: showPopulationGlow, on: map)
        coordinator.updateReports(showReports ? reports : [], on: map)
        coordinator.updateRoutes(routes, selected: selectedRouteID, stops: stops, on: map)

        if focusToken != coordinator.lastFocusToken, let focus {
            coordinator.lastFocusToken = focusToken
            map.animate(toLocation: focus)
        }

        if let follow {
            let resuming = !coordinator.isFollowing
            if resuming || follow.token != coordinator.lastFollowToken {
                coordinator.lastFollowToken = follow.token
                coordinator.isFollowing = true
                // Starting or re-centering snaps to a street-level, tilted view; later fixes keep the
                // student's own zoom and tilt and only move and turn the camera.
                map.animate(to: GMSCameraPosition(
                    target: follow.coordinate,
                    zoom: resuming ? 18 : map.camera.zoom,
                    bearing: follow.bearing ?? map.camera.bearing,
                    viewingAngle: resuming ? 45 : map.camera.viewingAngle
                ))
            }
        } else {
            coordinator.isFollowing = false
        }

        if coordinator.wasNavigating, !isNavigating {
            map.animate(to: GMSCameraPosition(target: map.camera.target, zoom: 16, bearing: 0, viewingAngle: 0))
        }
        coordinator.wasNavigating = isNavigating
    }

    final class Coordinator: NSObject, GMSMapViewDelegate {
        var parent: GoogleMapView
        var lastFocusToken = 0
        var lastFollowToken = -1
        var isFollowing = false
        var wasNavigating = false
        var drawnStreetlights = -1
        let lightLayer = Coordinator.glowLayer(color: GoogleMapView.lightYellow, radius: 50)
        let populationLayer: GMUHeatmapTileLayer = {
            let layer = Coordinator.glowLayer(color: GoogleMapView.populationBlue, radius: 50)
            layer.zIndex = 1  // draw students above streetlights
            return layer
        }()

        private var reportMarkers: [String: GMSMarker] = [:]
        private var reportGroups: [String: ReportGroup] = [:]
        private var routeLines: [GMSPolyline] = []
        private var stopMarkers: [GMSMarker] = []
        private var drawnRoutes: [SafeRoute.ID] = []
        private var drawnSelection: SafeRoute.ID?
        private var populationCount = -1

        init(_ parent: GoogleMapView) { self.parent = parent }

        /// A heat map that fades from transparent to `color` — the "glow".
        static func glowLayer(color: UIColor, radius: UInt) -> GMUHeatmapTileLayer {
            let layer = GMUHeatmapTileLayer()
            layer.radius = radius
            layer.opacity = 0.85
            // Normalize against street-level zooms. The default (zoom 5–10) measures against
            // citywide clusters, which leaves single blocks too faint to see at zoom 15+.
            layer.minimumZoomIntensity = 16
            layer.maximumZoomIntensity = 18
            // Opacity rises steadily with density: sparse areas stay see-through with soft
            // edges, and only the densest clusters reach the fully saturated color.
            layer.gradient = GMUGradient(
                colors: [
                    color.withAlphaComponent(0.08),
                    color.withAlphaComponent(0.35),
                    color.withAlphaComponent(0.7),
                    color,
                ],
                startPoints: [0.02, 0.15, 0.4, 0.8],
                colorMapSize: 256
            )
            return layer
        }

        func updatePopulation(_ cells: [PopulationStore.Cell], visible: Bool, on map: GMSMapView) {
            if cells.count != populationCount {
                populationCount = cells.count
                populationLayer.weightedData = cells.map {
                    GMUWeightedLatLng(coordinate: $0.coordinate, intensity: Float($0.weight))
                }
                populationLayer.clearTileCache()
            }
            populationLayer.map = visible && !cells.isEmpty ? map : nil
        }

        /// One red pin per incident; reports that are probably the same incident share a pin with a count.
        func updateReports(_ reports: [Report], on map: GMSMapView) {
            let groups = ReportGroup.group(reports)
            reportGroups = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
            for (id, marker) in reportMarkers where reportGroups[id] == nil {
                marker.map = nil
                reportMarkers[id] = nil
            }
            for group in groups where reportMarkers[group.id] == nil {
                let marker = GMSMarker(position: group.coordinate)
                if group.reports.count > 1 {
                    marker.icon = Self.countIcon(group.reports.count)
                } else {
                    marker.icon = GMSMarker.markerImage(with: .systemRed)
                }
                marker.userData = group.id
                marker.zIndex = 2
                marker.map = map
                reportMarkers[group.id] = marker
            }
        }

        /// A red map pin with how many reports share it, in the pin's head.
        static func countIcon(_ count: Int) -> UIImage {
            let size = CGSize(width: 32, height: 43)
            return UIGraphicsImageRenderer(size: size).image { _ in
                // The usual teardrop pin: a circle on top narrowing to a point at the bottom middle.
                let w = size.width, h = size.height, r = w / 2 - 1.5
                let pin = UIBezierPath()
                pin.addArc(withCenter: CGPoint(x: w / 2, y: r + 1.5), radius: r, startAngle: .pi * 0.8, endAngle: .pi * 0.2, clockwise: true)
                pin.addLine(to: CGPoint(x: w / 2, y: h - 1.5))
                pin.close()
                UIColor.systemRed.setFill()
                pin.fill()
                UIColor.white.setStroke()
                pin.lineWidth = 2
                pin.stroke()
                let text = NSAttributedString(string: "\(count)", attributes: [
                    .font: UIFont.systemFont(ofSize: 16, weight: .bold),
                    .foregroundColor: UIColor.white,
                ])
                let textSize = text.size()
                text.draw(at: CGPoint(x: (w - textSize.width) / 2, y: r + 1.5 - textSize.height / 2))
            }
        }

        func updateRoutes(_ routes: [SafeRoute], selected: SafeRoute.ID?, stops: [CLLocationCoordinate2D], on map: GMSMapView) {
            let ids = routes.map(\.id)
            guard ids != drawnRoutes || selected != drawnSelection else { return }
            let isNewRouteSet = ids != drawnRoutes
            drawnRoutes = ids
            drawnSelection = selected

            routeLines.forEach { $0.map = nil }
            routeLines = []
            stopMarkers.forEach { $0.map = nil }
            stopMarkers = []

            // Draw alternates first so the selected route sits on top.
            for route in routes.filter({ $0.id != selected }) + routes.filter({ $0.id == selected }) {
                let path = GMSMutablePath()
                route.path.forEach { path.add($0) }
                let line = GMSPolyline(path: path)
                let isSelected = route.id == selected
                line.strokeColor = isSelected ? GoogleMapView.safeGreen : UIColor.systemGray.withAlphaComponent(0.7)
                line.strokeWidth = isSelected ? 7 : 5
                line.zIndex = isSelected ? 1 : 0
                line.isTappable = true
                line.userData = route.id
                line.map = map
                routeLines.append(line)
            }

            // A green pin for a single destination; numbered green circles, matching the stop list, for several.
            for (index, stop) in stops.enumerated() {
                let marker = GMSMarker(position: stop)
                if stops.count == 1 {
                    marker.icon = GMSMarker.markerImage(with: GoogleMapView.safeGreen)
                } else {
                    marker.icon = Self.stopIcon(number: index + 1)
                    marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
                }
                marker.zIndex = 3
                marker.map = map
                stopMarkers.append(marker)
            }

            if isNewRouteSet, !wasNavigating, let first = routes.first {
                let bounds = first.path.reduce(GMSCoordinateBounds()) { $0.includingCoordinate($1) }
                map.animate(with: GMSCameraUpdate.fit(bounds, withPadding: 60))
            }
        }

        static func stopIcon(number: Int) -> UIImage {
            let size = CGSize(width: 26, height: 26)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5))
                GoogleMapView.safeGreen.setFill()
                circle.fill()
                UIColor.white.setStroke()
                circle.lineWidth = 2.5
                circle.stroke()
                let text = NSAttributedString(string: "\(number)", attributes: [
                    .font: UIFont.systemFont(ofSize: 13, weight: .bold),
                    .foregroundColor: UIColor.white,
                ])
                let textSize = text.size()
                text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2))
            }
        }

        func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
            guard let id = marker.userData as? String, let group = reportGroups[id] else { return false }
            parent.onSelectReport(group.reports)
            return true
        }

        func mapView(_ mapView: GMSMapView, didTap overlay: GMSOverlay) {
            if let id = overlay.userData as? SafeRoute.ID { parent.onSelectRoute(id) }
        }

        func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
            if gesture { parent.onUserGesture() }
        }

        func mapView(_ mapView: GMSMapView, idleAt position: GMSCameraPosition) {
            parent.onCameraIdle(position.target)
        }
    }
}
