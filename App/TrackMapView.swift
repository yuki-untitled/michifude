import SwiftUI
import MapKit
import MichifudeCore

// 仕様: docs/spec/raw-logger.md#82-地図タブ
/// iOS 標準の地図(MKMapView)に軌跡を重ねる。iOS 15 では SwiftUI の Map に折れ線がないため UIKit をラップする。
struct TrackMapView: UIViewRepresentable {
    struct Line {
        var coordinates: [CLLocationCoordinate2D]
        var color: UIColor
    }
    struct Pin {
        var coordinate: CLLocationCoordinate2D
        var title: String
        var color: UIColor
    }

    var lines: [Line]
    var pins: [Pin] = []
    var showsUser = false
    /// この値が変わったときだけ地図を作り直す(描画の無駄を避ける)
    var version: Int
    var fitToContent = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let v = MKMapView()
        v.delegate = context.coordinator
        v.pointOfInterestFilter = .excludingAll
        return v
    }

    func updateUIView(_ v: MKMapView, context: Context) {
        v.showsUserLocation = showsUser
        let c = context.coordinator
        guard c.lastVersion != version else { return }
        c.lastVersion = version
        v.removeOverlays(v.overlays)
        v.removeAnnotations(v.annotations.filter { !($0 is MKUserLocation) })
        for l in lines where l.coordinates.count >= 2 {
            let p = ColoredPolyline(coordinates: l.coordinates, count: l.coordinates.count)
            p.color = l.color
            v.addOverlay(p)
        }
        for p in pins {
            let a = ColoredPin()
            a.coordinate = p.coordinate; a.title = p.title; a.color = p.color
            v.addAnnotation(a)
        }
        if showsUser, lines.allSatisfy({ $0.coordinates.count < 2 }) {
            v.setUserTrackingMode(.follow, animated: false)
        } else if fitToContent, let rect = boundingRect(v) {
            v.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 40, left: 40, bottom: 40, right: 40), animated: false)
        }
    }

    private func boundingRect(_ v: MKMapView) -> MKMapRect? {
        var rect = MKMapRect.null
        for o in v.overlays { rect = rect.union(o.boundingMapRect) }
        for a in v.annotations where !(a is MKUserLocation) {
            let p = MKMapPoint(a.coordinate)
            rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0.1, height: 0.1))
        }
        return rect.isNull ? nil : rect
    }

    final class ColoredPolyline: MKPolyline { var color: UIColor = .systemBlue }
    final class ColoredPin: MKPointAnnotation { var color: UIColor = .systemRed }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastVersion: Int?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let p = overlay as? ColoredPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: p)
            r.strokeColor = p.color
            r.lineWidth = 3
            r.lineJoin = .round
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? ColoredPin else { return nil }
            let id = "pin"
            let v = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: id)
            v.annotation = pin
            v.markerTintColor = pin.color
            v.canShowCallout = true
            return v
        }
    }
}

enum TrackColors {
    static func color(_ m: EffectiveMode) -> UIColor {
        switch m {
        case .walking: return .systemGreen
        case .cycling: return .systemOrange
        case .vehicle: return .systemBlue
        }
    }
}

enum TrackLoader {
    /// 長いログは点を間引いて描画の負担を抑える(軌跡の形が分かる程度に)
    static func coordinates(_ locations: [LocationSample], maxPoints: Int = 1500) -> [CLLocationCoordinate2D] {
        let valid = locations.filter(\.hasValidFix)
        let stride = max(1, valid.count / maxPoints)
        var out: [CLLocationCoordinate2D] = []
        for (i, s) in valid.enumerated() where i % stride == 0 || i == valid.count - 1 {
            out.append(CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon))
        }
        return out
    }
}
