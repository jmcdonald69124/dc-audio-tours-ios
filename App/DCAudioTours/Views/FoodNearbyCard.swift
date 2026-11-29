import MapKit
import SwiftUI
import TourKit

/// Live "where can I eat near this stop?" using Apple Maps' own search, so hours and closures are current.
/// Nothing is fetched until the listener asks, and the search is centred on the stop, not the listener.
struct FoodNearbyCard: View {
    let stop: Stop

    private struct Place: Identifiable {
        let id = UUID()
        let item: MKMapItem
        let meters: Double
    }

    @State private var places: [Place] = []
    @State private var state: LoadState = .idle
    private enum LoadState { case idle, loading, done, failed }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Food nearby", systemImage: "fork.knife")
                .font(EdFont.serif(18, relativeTo: .headline)).foregroundStyle(Ed.textStrong)

            switch state {
            case .idle:
                Text("Restaurants and cafés within a short walk of this stop.")
                    .font(.system(size: 14)).foregroundStyle(Ed.textMuted)
                Button("Show food nearby") { Task { await load() } }
                    .buttonStyle(.bordered).tint(Ed.accent)
            case .loading:
                ProgressView()
            case .failed:
                Text("Couldn’t find food spots right now.")
                    .font(.system(size: 14)).foregroundStyle(Ed.textMuted)
                Button("Try again") { Task { await load() } }.buttonStyle(.bordered).tint(Ed.accent)
            case .done:
                if places.isEmpty {
                    Text("Couldn’t find food spots right now.")
                        .font(.system(size: 14)).foregroundStyle(Ed.textMuted)
                } else {
                    ForEach(places) { place in
                        Button {
                            place.item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.item.name ?? "").font(.system(size: 15, weight: .medium)).foregroundStyle(Ed.textStrong)
                                    Text(Formatters.distance(place.meters)).font(.system(size: 13)).foregroundStyle(Ed.textMuted)
                                }
                                Spacer()
                                Image(systemName: "figure.walk").foregroundStyle(Ed.accent)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if place.id != places.last?.id { Hairline() }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func load() async {
        guard let location = stop.location else { state = .failed; return }
        state = .loading
        let centre = CLLocationCoordinate2D(latitude: location.lat, longitude: location.lon)
        let request = MKLocalPointsOfInterestRequest(center: centre, radius: 600)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery, .foodMarket])
        do {
            let response = try await MKLocalSearch(request: request).start()
            let origin = CLLocation(latitude: centre.latitude, longitude: centre.longitude)
            places = response.mapItems
                .map { Place(item: $0, meters: origin.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude, longitude: $0.placemark.coordinate.longitude))) }
                .sorted { $0.meters < $1.meters }
                .prefix(6).map { $0 }
            state = .done
        } catch {
            state = .failed
        }
    }
}
