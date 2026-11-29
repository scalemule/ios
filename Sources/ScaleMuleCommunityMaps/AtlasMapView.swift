#if canImport(UIKit)
import SwiftUI
import MapKit
import UIKit

/// Where the map should look. Zoom uses the guide website's numbers
/// (about 11 for a whole town, 14 a neighborhood, 16 a street).
public struct AtlasMapCamera: Equatable, Sendable {
    public var center: MapCoordinate
    public var zoom: Double
    /// Change it to move the map to the same place again.
    public var token: Int

    public init(center: MapCoordinate, zoom: Double, token: Int = 0) {
        self.center = center; self.zoom = zoom; self.token = token
    }
}

/// A town's map with the guide's places on it.
///
/// Illustrated, it draws the town from its atlas in the same colours as the
/// guide's website; otherwise it is Apple's street map. Either way a street
/// with places on it glows (warmer with more places) and carries a badge with
/// the number; places the atlas has no street for (parks, plazas) get a pin.
public struct AtlasMapView: UIViewRepresentable {
    private let atlas: MapAtlas?
    private let places: [MapPlace]
    private let illustrated: Bool
    private let camera: AtlasMapCamera?
    private let showsUser: Bool
    private let bottomInset: CGFloat
    private let onStreet: (AtlasStreetActivity) -> Void
    private let onPlace: (MapPlace) -> Void

    public init(
        atlas: MapAtlas?,
        places: [MapPlace],
        illustrated: Bool = true,
        camera: AtlasMapCamera? = nil,
        showsUser: Bool = false,
        bottomInset: CGFloat = 0,
        onStreet: @escaping (AtlasStreetActivity) -> Void,
        onPlace: @escaping (MapPlace) -> Void
    ) {
        self.atlas = atlas; self.places = places; self.illustrated = illustrated
        self.camera = camera; self.showsUser = showsUser; self.bottomInset = bottomInset
        self.onStreet = onStreet; self.onPlace = onPlace
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> MKMapView {
        let map = AtlasMKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        map.accessibilityIdentifier = "atlasMap"
        map.register(StreetBadgeView.self, forAnnotationViewWithReuseIdentifier: StreetBadgeView.reuse)
        map.register(LandmarkView.self, forAnnotationViewWithReuseIdentifier: LandmarkView.reuse)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "place")
        return map
    }

    public func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onStreet = onStreet
        coordinator.onPlace = onPlace
        map.showsUserLocation = showsUser
        if map.layoutMargins.bottom != bottomInset {
            map.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        let base = "\(atlas?.areaSlug ?? "")|\(atlas?.streets.count ?? 0)|\(illustrated)"
        let townChanged = coordinator.town != (atlas?.areaSlug ?? "")
        if coordinator.base != base {
            coordinator.base = base
            coordinator.town = atlas?.areaSlug ?? ""
            coordinator.rebuild(map, atlas: atlas, illustrated: illustrated)
            coordinator.placesKey = nil
        }
        let key = places.map(\.id).joined(separator: ",")
        if coordinator.placesKey != key {
            coordinator.placesKey = key
            coordinator.show(places, on: map, atlas: atlas)
        }
        if let camera, coordinator.camera != camera {
            let animated = coordinator.camera != nil && !townChanged
            coordinator.camera = camera
            (map as? AtlasMKMapView)?.whenLaidOut { map in
                let metresPerPoint = 40_075_016.686 * cos(camera.center.latitude * .pi / 180) / (512 * pow(2, camera.zoom))
                let width = Double(max(map.bounds.width, 1)) * metresPerPoint
                let height = Double(max(map.bounds.height, 1)) * metresPerPoint
                map.setRegion(MKCoordinateRegion(center: camera.center.location, latitudinalMeters: height, longitudinalMeters: width), animated: animated)
            }
        } else if camera == nil, townChanged, let atlas {
            coordinator.camera = nil
            (map as? AtlasMKMapView)?.whenLaidOut { map in
                map.setVisibleMapRect(
                    AtlasOverlay.rect(of: atlas.bounds),
                    edgePadding: UIEdgeInsets(top: 24, left: 16, bottom: 24 + bottomInset, right: 16), animated: false
                )
            }
        }
    }

    public final class Coordinator: NSObject, MKMapViewDelegate {
        var base: String?
        var town = ""
        var placesKey: String?
        var camera: AtlasMapCamera?
        var onStreet: (AtlasStreetActivity) -> Void = { _ in }
        var onPlace: (MapPlace) -> Void = { _ in }
        private var overlay: AtlasOverlay?
        private weak var renderer: AtlasRenderer?

        func rebuild(_ map: MKMapView, atlas: MapAtlas?, illustrated: Bool) {
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations.filter { $0 is LandmarkPin })
            overlay = nil
            renderer = nil
            guard let atlas else {
                map.cameraBoundary = nil
                return
            }
            if illustrated {
                map.addOverlay(PaperTiles(), level: .aboveLabels)
                map.addAnnotations(atlas.landmarks.map(LandmarkPin.init))
            }
            let overlay = AtlasOverlay(atlas: atlas, illustrated: illustrated)
            self.overlay = overlay
            map.addOverlay(overlay, level: illustrated ? .aboveLabels : .aboveRoads)
            // Keep the map on the town: the atlas has nothing to draw elsewhere.
            map.cameraBoundary = MKMapView.CameraBoundary(mapRect: overlay.boundingMapRect)
            let span = max(overlay.boundingMapRect.width, overlay.boundingMapRect.height) * MKMetersPerMapPointAtLatitude(atlas.bounds.center.latitude)
            map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 250, maxCenterCoordinateDistance: max(span * 2.4, 4000))
        }

        func show(_ places: [MapPlace], on map: MKMapView, atlas: MapAtlas?) {
            map.removeAnnotations(map.annotations.filter { $0 is StreetBadge || $0 is PlacePin })
            let split: (streets: [AtlasStreetActivity], elsewhere: [MapPlace]) = atlas?.activity(for: places) ?? ([], places)
            overlay?.activity = split.streets
            renderer?.setNeedsDisplay()
            map.addAnnotations(split.streets.map(StreetBadge.init))
            map.addAnnotations(split.elsewhere.compactMap(PlacePin.init))
        }

        public func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tiles) }
            if let atlas = overlay as? AtlasOverlay {
                let renderer = AtlasRenderer(atlas: atlas)
                self.renderer = renderer
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        public func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            switch annotation {
            case let badge as StreetBadge:
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: StreetBadgeView.reuse, for: badge)
                (view as? StreetBadgeView)?.show(badge.activity)
                return view
            case let landmark as LandmarkPin:
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: LandmarkView.reuse, for: landmark)
                (view as? LandmarkView)?.show(landmark.landmark)
                return view
            case let pin as PlacePin:
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "place", for: pin)
                if let marker = view as? MKMarkerAnnotationView {
                    marker.markerTintColor = UIColor(atlasHex: AtlasActivityScale.hex(for: pin.place.featured ? 5 : 1))
                    marker.glyphImage = UIImage(systemName: pin.place.featured ? "star.fill" : "sparkles")
                    marker.displayPriority = .required
                    marker.titleVisibility = .adaptive
                    marker.accessibilityIdentifier = "atlasPlacePin"
                }
                return view
            default:
                return nil
            }
        }

        public func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            switch view.annotation {
            case let badge as StreetBadge:
                mapView.deselectAnnotation(badge, animated: false)
                onStreet(badge.activity)
            case let pin as PlacePin:
                mapView.deselectAnnotation(pin, animated: false)
                onPlace(pin.place)
            default:
                break
            }
        }
    }
}

// MARK: - Map view that knows when it has a size

final class AtlasMKMapView: MKMapView {
    private var waiting: [(MKMapView) -> Void] = []

    func whenLaidOut(_ work: @escaping (MKMapView) -> Void) {
        if bounds.width > 0, bounds.height > 0 { work(self) } else { waiting.append(work) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, !waiting.isEmpty else { return }
        let work = waiting
        waiting = []
        work.forEach { $0(self) }
    }
}

// MARK: - Annotations

final class StreetBadge: NSObject, MKAnnotation {
    let activity: AtlasStreetActivity
    var coordinate: CLLocationCoordinate2D { activity.anchor.location }
    var title: String? { activity.name }
    init(_ activity: AtlasStreetActivity) { self.activity = activity }
}

final class PlacePin: NSObject, MKAnnotation {
    let place: MapPlace
    let coordinate: CLLocationCoordinate2D
    var title: String? { place.title }
    init?(_ place: MapPlace) {
        guard let coordinate = place.coordinate else { return nil }
        self.place = place
        self.coordinate = coordinate.location
    }
}

final class LandmarkPin: NSObject, MKAnnotation {
    let landmark: MapAtlas.Landmark
    var coordinate: CLLocationCoordinate2D { landmark.coordinates.location }
    var title: String? { landmark.name }
    var subtitle: String? { landmark.description }
    init(_ landmark: MapAtlas.Landmark) { self.landmark = landmark }
}

/// A round badge on a street: how many places it has, in the scale's colour.
final class StreetBadgeView: MKAnnotationView {
    static let reuse = "streetBadge"
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        layer.cornerRadius = 17
        layer.borderWidth = 2.5
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.frame = bounds
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.adjustsFontSizeToFitWidth = true
        addSubview(label)
        displayPriority = .required
        collisionMode = .circle
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "atlasStreetBadge"
    }

    required init?(coder: NSCoder) { nil }

    func show(_ activity: AtlasStreetActivity) {
        backgroundColor = UIColor(atlasHex: AtlasActivityScale.hex(for: activity.count))
        label.text = activity.count > 99 ? "99+" : String(activity.count)
        accessibilityLabel = "\(activity.name), \(activity.count) \(activity.count == 1 ? "place" : "places")"
        // The busiest streets win when badges would overlap.
        zPriority = MKAnnotationViewZPriority(rawValue: Float(min(activity.count, 900)))
    }
}

/// A small drawing for a town's landmark (a park, the hills, the station).
final class LandmarkView: MKAnnotationView {
    static let reuse = "landmark"
    private let icon = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        backgroundColor = UIColor(atlasHex: 0xF7F0D5)
        layer.cornerRadius = 13
        layer.borderWidth = 1
        layer.borderColor = UIColor(atlasHex: 0x738C53).cgColor
        icon.frame = bounds.insetBy(dx: 5, dy: 5)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = UIColor(atlasHex: 0x4F6B3A)
        addSubview(icon)
        canShowCallout = true
        displayPriority = .defaultLow
        collisionMode = .circle
    }

    required init?(coder: NSCoder) { nil }

    func show(_ landmark: MapAtlas.Landmark) {
        let symbol: String
        switch landmark.kind {
        case "park", "oak": symbol = "tree.fill"
        case "garden": symbol = "leaf.fill"
        case "hills": symbol = "mountain.2.fill"
        case "town": symbol = "building.columns.fill"
        case "ranch": symbol = "house.fill"
        case "train": symbol = "tram.fill"
        case "owl": symbol = "bird.fill"
        default: symbol = "mappin"
        }
        icon.image = UIImage(systemName: symbol) ?? UIImage(systemName: "mappin")
        accessibilityLabel = landmark.name
    }
}

// MARK: - Overlays

/// Plain paper under the illustrated town, in place of Apple's map.
final class PaperTiles: MKTileOverlay {
    private static let tile: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).pngData { context in
            UIColor(atlasHex: AtlasPalette.paper).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
    }()

    init() {
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        result(Self.tile, nil)
    }
}

final class AtlasOverlay: NSObject, MKOverlay {
    let atlas: MapAtlas
    let illustrated: Bool
    let boundingMapRect: MKMapRect
    var coordinate: CLLocationCoordinate2D { atlas.bounds.center.location }

    private let lock = NSLock()
    private var streets: [AtlasStreetActivity] = []
    /// The streets that glow. Read while drawing, set from the main thread.
    var activity: [AtlasStreetActivity] {
        get { lock.lock(); defer { lock.unlock() }; return streets }
        set { lock.lock(); streets = newValue; lock.unlock() }
    }

    init(atlas: MapAtlas, illustrated: Bool) {
        self.atlas = atlas
        self.illustrated = illustrated
        let rect = Self.rect(of: atlas.bounds)
        boundingMapRect = rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25)
    }

    static func rect(of bounds: MapAtlas.Bounds) -> MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.north, longitude: bounds.west))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: bounds.south, longitude: bounds.east))
        return MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

enum AtlasPalette {
    static let paper: UInt32 = 0xEEE9CF
    static let city: UInt32 = 0xC1D58B
    static let cityEdge: UInt32 = 0x738C53
    static let cityShadow: UInt32 = 0xD3CFAC
    static let wood: UInt32 = 0x7F9E60
    static let park: UInt32 = 0x9CBD67
    static let green: UInt32 = 0xACC879
    static let greenEdge: UInt32 = 0x7A9D58
    static let water: UInt32 = 0x8EC9CA
    static let waterLine: UInt32 = 0x7DB5B9
    static let roadEdge: UInt32 = 0x98AA70
    static let road: UInt32 = 0xF6EEC7
    static let majorRoad: UInt32 = 0xF6E5B3
    static let label: UInt32 = 0x647251
    static let labelHalo: UInt32 = 0xF7F0D5
}

/// Draws a town from its atlas. Widths are in screen points and grow with
/// zoom, the way the guide's website draws the same town.
final class AtlasRenderer: MKOverlayRenderer {
    private struct Shape {
        let path: CGPath
        let box: CGRect
        let color: CGColor
    }
    private struct Road {
        let path: CGPath
        let box: CGRect
        let major: Bool
        let walk: Bool
    }
    private struct Label {
        let text: NSAttributedString
        let halo: NSAttributedString
        let size: CGSize
        let anchor: CGPoint
        let angle: CGFloat
        /// The street's length, in the renderer's units.
        let room: CGFloat
        let major: Bool
    }
    private struct Placed {
        let label: Label
        let box: CGRect
    }

    private let illustrated: Bool
    private var city: CGPath?
    private var land: [Shape] = []
    private var ponds: [Shape] = []
    private var streams: [Road] = []
    private var roads: [Road] = []
    private var labels: [Label] = []
    private let lock = NSLock()
    private var placed: [Int: [Placed]] = [:]

    init(atlas overlay: AtlasOverlay) {
        illustrated = overlay.illustrated
        super.init(overlay: overlay)
        guard illustrated else { return }
        let atlas = overlay.atlas
        city = polygons(atlas.boundary)
        land = atlas.land.map { area in
            let path = polygons(area.polygons)
            let hex = area.isWooded ? AtlasPalette.wood : area.isPark ? AtlasPalette.park : AtlasPalette.green
            return Shape(path: path, box: path.boundingBoxOfPath, color: UIColor(atlasHex: hex).cgColor)
        }
        let waterColor = UIColor(atlasHex: AtlasPalette.water).cgColor
        for water in atlas.water {
            if !water.polygons.isEmpty {
                let path = polygons(water.polygons)
                ponds.append(Shape(path: path, box: path.boundingBoxOfPath, color: waterColor))
            }
            for line in water.lines {
                let path = self.line(line)
                streams.append(Road(path: path, box: path.boundingBoxOfPath, major: false, walk: false))
            }
        }
        var longest: [String: (name: String, major: Bool, line: [CGPoint], length: CGFloat)] = [:]
        for street in atlas.streets {
            let walk = !street.isAddressable && street.kind != "motorway"
            for coordinates in street.lines {
                let points = coordinates.map { point(for: MKMapPoint($0.location)) }
                let path = CGMutablePath()
                path.addLines(between: points)
                roads.append(Road(path: path, box: path.boundingBoxOfPath, major: street.isMajor, walk: walk))
                guard !walk, let key = AtlasStreetKey.key(street.name) else { continue }
                let length = Self.length(points)
                if longest[key].map({ length > $0.length }) ?? true {
                    longest[key] = (street.name, street.isMajor, points, length)
                }
            }
        }
        let ink = UIColor(atlasHex: AtlasPalette.label), halo = UIColor(atlasHex: AtlasPalette.labelHalo)
        labels = longest.values.compactMap { street in
            guard let (anchor, angle) = Self.middle(of: street.line, length: street.length) else { return nil }
            let font = UIFont.systemFont(ofSize: street.major ? 11.5 : 10.5, weight: street.major ? .semibold : .medium)
            let text = NSAttributedString(string: street.name, attributes: [.font: font, .foregroundColor: ink])
            let around = NSAttributedString(string: street.name, attributes: [.font: font, .strokeColor: halo, .strokeWidth: 28, .foregroundColor: halo])
            return Label(text: text, halo: around, size: text.size(), anchor: anchor, angle: angle, room: street.length, major: street.major)
        }
        // Through roads first, then the longest streets, so the same streets
        // are named at every zoom.
        .sorted { ($0.major ? 1 : 0, $0.room, $0.text.string) > ($1.major ? 1 : 0, $1.room, $1.text.string) }
    }

    // MARK: Drawing

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let tile = rect(for: mapRect)
        let point = 1 / zoomScale
        let zoom = 19 + log2(Double(zoomScale))
        let near = tile.insetBy(dx: -24 * point, dy: -24 * point)
        context.setLineJoin(.round)

        if illustrated {
            if let city {
                context.addPath(city)
                context.setStrokeColor(UIColor(atlasHex: AtlasPalette.cityShadow).cgColor)
                context.setLineWidth(12 * point)
                context.strokePath()
                context.addPath(city)
                context.setFillColor(UIColor(atlasHex: AtlasPalette.city).cgColor)
                context.fillPath(using: .evenOdd)
            }
            context.setAlpha(0.8)
            for shape in land where shape.box.intersects(near) {
                context.addPath(shape.path)
                context.setFillColor(shape.color)
                context.fillPath(using: .evenOdd)
            }
            context.setAlpha(1)
            context.setLineCap(.round)
            let waterLine = UIColor(atlasHex: AtlasPalette.waterLine).cgColor
            stroke(streams.filter { $0.box.intersects(near) }, color: waterLine, width: 1.3 * point, in: context)
            for shape in ponds where shape.box.intersects(near) {
                context.addPath(shape.path)
                context.setFillColor(shape.color)
                context.fillPath(using: .evenOdd)
            }
            if let city {
                context.addPath(city)
                context.setStrokeColor(UIColor(atlasHex: AtlasPalette.cityEdge).cgColor)
                context.setLineWidth(1.5 * point)
                context.setLineDash(phase: 0, lengths: [4.5 * point, 4.5 * point])
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            }
            let reach = Self.step(zoom, 11, 14, 17, 1.5, 6, 15) * point
            let visible = roads.filter { $0.box.insetBy(dx: -reach, dy: -reach).intersects(tile) }
            let driven = visible.filter { !$0.walk }
            if zoom >= 14 {
                context.setLineDash(phase: 0, lengths: [3 * point, 3 * point])
                stroke(visible.filter(\.walk), color: UIColor(atlasHex: AtlasPalette.roadEdge).cgColor, width: 1 * point, in: context)
                context.setLineDash(phase: 0, lengths: [])
            }
            stroke(driven, color: UIColor(atlasHex: AtlasPalette.roadEdge).cgColor, width: Self.step(zoom, 11, 14, 17, 1.5, 6, 15) * point, in: context)
            stroke(driven, color: UIColor(atlasHex: AtlasPalette.road).cgColor, width: Self.step(zoom, 11, 14, 17, 0.7, 3.8, 11) * point, in: context)
            stroke(driven.filter(\.major), color: UIColor(atlasHex: AtlasPalette.majorRoad).cgColor, width: Self.step(zoom, 11, 14, 17, 2, 6, 15) * point, in: context)
        }

        // The streets with places on them.
        context.setLineCap(.round)
        for street in (overlay as? AtlasOverlay)?.activity ?? [] {
            let path = CGMutablePath()
            for line in street.lines {
                path.addLines(between: line.map { self.point(for: MKMapPoint($0.location)) })
            }
            guard path.boundingBoxOfPath.insetBy(dx: -20 * point, dy: -20 * point).intersects(tile) else { continue }
            let color = UIColor(atlasHex: AtlasActivityScale.hex(for: street.count))
            context.addPath(path)
            context.setStrokeColor(color.withAlphaComponent(0.25).cgColor)
            context.setLineWidth(17 * point)
            context.strokePath()
            context.addPath(path)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth((street.count >= 10 ? 8 : street.count >= 5 ? 6.5 : street.count >= 2 ? 5.5 : 4.5) * point)
            context.strokePath()
        }

        guard illustrated, zoom >= 11 else { return }
        UIGraphicsPushContext(context)
        for item in names(zoomScale: zoomScale, zoom: zoom) where item.box.intersects(tile) {
            let label = item.label
            context.saveGState()
            context.translateBy(x: label.anchor.x, y: label.anchor.y)
            context.rotate(by: label.angle)
            context.scaleBy(x: point, y: point)
            let origin = CGPoint(x: -label.size.width / 2, y: -label.size.height / 2)
            label.halo.draw(at: origin)
            label.text.draw(at: origin)
            context.restoreGState()
        }
        UIGraphicsPopContext()
    }

    private func stroke(_ roads: [Road], color: CGColor, width: CGFloat, in context: CGContext) {
        guard !roads.isEmpty else { return }
        for road in roads { context.addPath(road.path) }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }

    /// The street names shown at one zoom: decided once for the whole town so
    /// every tile agrees, with no two names on top of each other.
    private func names(zoomScale: MKZoomScale, zoom: Double) -> [Placed] {
        let level = Int((zoom * 2).rounded())
        lock.lock()
        defer { lock.unlock() }
        if let known = placed[level] { return known }
        let point = 1 / zoomScale
        var result: [Placed] = []
        for label in labels {
            guard label.major || zoom >= 13 else { continue }
            let width = label.size.width * point, height = label.size.height * point
            guard width <= label.room * 0.92 else { continue }
            let c = abs(cos(label.angle)), s = abs(sin(label.angle))
            let half = CGSize(width: (width * c + height * s) / 2 + 5 * point, height: (width * s + height * c) / 2 + 5 * point)
            let box = CGRect(x: label.anchor.x - half.width, y: label.anchor.y - half.height, width: half.width * 2, height: half.height * 2)
            if result.contains(where: { $0.box.intersects(box) }) { continue }
            result.append(Placed(label: label, box: box))
        }
        placed[level] = result
        return result
    }

    // MARK: Geometry

    private func line(_ coordinates: [MapCoordinate]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: coordinates.map { point(for: MKMapPoint($0.location)) })
        return path
    }

    private func polygons(_ polygons: [[[MapCoordinate]]]) -> CGPath {
        let path = CGMutablePath()
        for rings in polygons {
            for ring in rings where ring.count > 2 {
                path.addLines(between: ring.map { point(for: MKMapPoint($0.location)) })
                path.closeSubpath()
            }
        }
        return path
    }

    private static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The middle of a line by distance, and which way the line runs there
    /// (turned so text never reads upside down).
    private static func middle(of points: [CGPoint], length: CGFloat) -> (CGPoint, CGFloat)? {
        guard points.count > 1, length > 0 else { return nil }
        var left = length / 2
        for (a, b) in zip(points, points.dropFirst()) {
            let segment = hypot(b.x - a.x, b.y - a.y)
            if segment >= left, segment > 0 {
                let t = left / segment
                var angle = atan2(b.y - a.y, b.x - a.x)
                if angle > .pi / 2 { angle -= .pi } else if angle < -.pi / 2 { angle += .pi }
                return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), angle)
            }
            left -= segment
        }
        return nil
    }

    /// A width that grows with zoom, in straight lines between three stops.
    static func step(_ zoom: Double, _ z1: Double, _ z2: Double, _ z3: Double, _ w1: CGFloat, _ w2: CGFloat, _ w3: CGFloat) -> CGFloat {
        if zoom <= z1 { return w1 }
        if zoom >= z3 { return w3 }
        if zoom <= z2 { return w1 + (w2 - w1) * CGFloat((zoom - z1) / (z2 - z1)) }
        return w2 + (w3 - w2) * CGFloat((zoom - z2) / (z3 - z2))
    }
}

public extension UIColor {
    /// A colour from the guide's palette, such as `0xEEE9CF`.
    convenience init(atlasHex hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }
}
#endif
