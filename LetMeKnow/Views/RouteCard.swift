import SwiftUI

/// F6: the stops on the trip, the suggested routes and what makes each one safer.
struct RouteCard: View {
    @Binding var stops: [SearchSheet.Destination]
    @Binding var mode: TravelMode
    var routes: [SafeRoute]
    var isRouting: Bool
    @Binding var selectedID: SafeRoute.ID?
    var isSharing: Bool
    /// Riders' scores and live positions for the bus and train lines shown.
    var transitInfo: TransitInfo
    var onAddStop: () -> Void
    var onShare: () -> Void
    var onStart: () -> Void
    var onClose: () -> Void

    /// More stops make the card too tall to leave any map showing.
    static let maxStops = 5
    private static let rowHeight: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            stopList
            modePicker

            if isRouting {
                ProgressView("Finding a safer route…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }

            ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                Button {
                    selectedID = route.id
                } label: {
                    row(route, isBest: index == 0, isSelected: route.id == selectedID)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Button(action: onShare) {
                    Label(isSharing ? "Sharing" : "Share", systemImage: isSharing ? "person.wave.2.fill" : "square.and.arrow.up")
                        .font(.headline)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glass)
                Button(action: onStart) {
                    Label("Start", systemImage: "location.north.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(.green)
                .disabled(selectedID == nil || isRouting)
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    /// Walk, bike or scooter, car, bus, or train.
    private var modePicker: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { option in
                let isOn = option == mode
                Button {
                    mode = option
                } label: {
                    Image(systemName: option.symbol)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(isOn ? .white : .primary)
                        .background(isOn ? Color.green : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
    }

    /// The stops in the order being dragged, shown until the drag ends; then `stops` is updated once.
    @State private var draft: [SearchSheet.Destination]?
    @State private var draggingID: UUID?
    /// How far the dragged row sits from its current slot.
    @State private var dragOffset: CGFloat = 0
    /// Rows the dragged stop has already moved past during this drag.
    @State private var slotsMoved = 0

    /// Where the trip starts, then each stop: drag a handle to reorder, tap − to remove.
    private var stopList: some View {
        let shown = draft ?? stops
        return VStack(alignment: .leading, spacing: 0) {
            // The close button sits on this row only, so the stop rows below use the card's full width.
            HStack {
                Label("My Location", systemImage: "location.circle.fill")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("End", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
            .frame(height: Self.rowHeight)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, stop in
                stopRow(stop, index: index, count: shown.count)
            }
            if stops.count < Self.maxStops {
                Button(action: onAddStop) {
                    Label("Add Stop", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(height: Self.rowHeight)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stopRow(_ stop: SearchSheet.Destination, index: Int, count: Int) -> some View {
        let isDragging = draggingID == stop.id
        return HStack(spacing: 10) {
            Image(systemName: "\(index + 1).circle.fill")
                .foregroundStyle(.green)
            Text(stop.name)
                .lineLimit(1)
            Spacer(minLength: 0)
            if count > 1 {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: Self.rowHeight)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag(stop.id, by: $0.translation.height) }
                            .onEnded { _ in endDrag() }
                    )
                    .accessibilityHidden(true)
                Button("Remove \(stop.name)", systemImage: "minus.circle.fill") {
                    stops.removeAll { $0.id == stop.id }
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(.red)
                .buttonStyle(.plain)
            }
        }
        .frame(height: Self.rowHeight)
        .padding(.horizontal, isDragging ? 8 : 0)
        .background { if isDragging { Capsule().fill(.background).shadow(radius: 6) } }
        .padding(.horizontal, isDragging ? -8 : 0)
        .offset(y: isDragging ? dragOffset : 0)
        .zIndex(isDragging ? 1 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Move Up") { move(stop.id, by: -1) }
        .accessibilityAction(named: "Move Down") { move(stop.id, by: 1) }
    }

    /// Follows the finger, swapping the stop with its neighbor once it is dragged halfway over it.
    private func drag(_ id: UUID, by translation: CGFloat) {
        if draggingID != id {
            draggingID = id
            draft = stops
            slotsMoved = 0
        }
        guard var order = draft, var index = order.firstIndex(where: { $0.id == id }) else { return }
        var offset = translation - CGFloat(slotsMoved) * Self.rowHeight
        while offset > Self.rowHeight / 2, index < order.count - 1 {
            order.swapAt(index, index + 1)
            index += 1
            slotsMoved += 1
            offset -= Self.rowHeight
        }
        while offset < -Self.rowHeight / 2, index > 0 {
            order.swapAt(index, index - 1)
            index -= 1
            slotsMoved -= 1
            offset += Self.rowHeight
        }
        draft = order
        dragOffset = offset
    }

    private func endDrag() {
        if let draft, draft.map(\.id) != stops.map(\.id) { stops = draft }
        withAnimation(.snappy) {
            draft = nil
            draggingID = nil
            dragOffset = 0
        }
    }

    private func move(_ id: UUID, by step: Int) {
        guard let index = stops.firstIndex(where: { $0.id == id }), stops.indices.contains(index + step) else { return }
        stops.swapAt(index, index + step)
    }

    private func row(_ route: SafeRoute, isBest: Bool, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Int((route.seconds / 60).rounded())) min")
                    .font(.title3.bold())
                Text(Measurement(value: route.meters, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road)))
                    .foregroundStyle(.secondary)
                Spacer()
                if isBest {
                    Text("Safest")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }
            }
            if let summary = route.summary {
                Label(summary, systemImage: route.mode.symbol)
                    .font(.subheadline)
                    .lineLimit(2)
            }
            // Tapping a bus or train route shows what riders say about its lines.
            if isSelected {
                ForEach(Array(route.rides.enumerated()), id: \.element) { i, ride in
                    // A line ridden twice (one leg per stop) shows its scores once.
                    rideInfo(ride, showScores: !route.rides[..<i].contains { $0.key == ride.key })
                }
            }
            HStack(spacing: 6) {
                chip(
                    route.nearbyReports == 0 ? "No reports nearby" : "\(route.nearbyReports) report\(route.nearbyReports == 1 ? "" : "s") nearby",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: route.nearbyReports == 0 ? .green : .red
                )
                // Lighting and crowds only matter on foot or on a bike, and "% lit" only where there's streetlight data.
                if route.mode.scoresStreets {
                    if StreetlightIndex.shared.hasData {
                        chip("\(Int((route.litFraction * 100).rounded()))% lit", systemImage: "lightbulb.fill", tint: .yellow)
                    }
                    chip(crowdLabel(route.crowdLevel), systemImage: "person.3.fill", tint: .blue)
                }
            }
        }
        .padding(12)
        .background(isSelected ? Color.green.opacity(0.15) : .clear, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isSelected ? Color.green : .clear, lineWidth: 1.5))
        .contentShape(.rect)
    }

    /// "Bus 51B · Crowded 3.2/5 · Clean 4.1/5 (12 ratings)" and, when a rider's bus is near, when it will reach the stop.
    private func rideInfo(_ ride: Ride, showScores: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !showScores {
                EmptyView()
            } else if let scores = transitInfo.scores[ride.key] {
                Text("\(ride.name): crowdedness \(scores.crowdedness, specifier: "%.1f")/5 · cleanliness \(scores.cleanliness, specifier: "%.1f")/5 · \(scores.ratings) rating\(scores.ratings == 1 ? "" : "s")")
            } else {
                Text("\(ride.name): no rider ratings yet")
            }
            if let seconds = transitInfo.liveSeconds[ride] {
                Label(
                    seconds < 60 ? "Live: a rider's bus is at \(ride.stopName) now" : "Live: a rider's bus is about \(Int((seconds / 60).rounded())) min from \(ride.stopName)",
                    systemImage: "dot.radiowaves.left.and.right"
                )
                .foregroundStyle(.green)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func chip(_ text: String, systemImage: String, tint: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(tint.opacity(0.25)), in: .capsule)
    }

    private func crowdLabel(_ level: Double) -> String {
        switch level {
        case ..<0.15: "Quiet"
        case ..<0.45: "Some people"
        default: "Busy"
        }
    }
}
