import GitHubPetCore
import SwiftUI

/// The incident marker (#37) for fixed-date renders (QA scenario renders, `SnapshotRenderer`, render-check):
/// the shared model (`IncidentMarker.params`) at one instant, drawn with CoreGraphics. It never reads a
/// presentation layer or the wall clock. The live panel shows the same model through Core Animation
/// (`IncidentMarkerLayerView`), so this view is never part of the live, ticking scene (#179).
///
/// It works in the 256-unit art canvas (top-left origin, y down), ground-anchored and upright: it does not
/// lean with the #29 gesture. The canvas spans the panel's full width (design lets the marker use the
/// gutters beside smaller art) and every layer is clipped to `IncidentMarker.frame(in:)`, so nothing can
/// reach the count, quality or DEMO labels.
struct IncidentMarkerView: View {
    let marker: IncidentMarker
    let layout: MascotLayout
    let params: IncidentMarker.Params
    var spec: IncidentMarkerSpec = .standard
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let art = layout.artFrame
        let slot = IncidentMarker.frame(in: layout)
        let clipTop = art.maxY - slot.maxY   // slot top below the art square's top, in points
        Canvas { context, _ in
            let scale = art.width / 256
            context.clip(to: Path(CGRect(x: slot.minX, y: clipTop, width: slot.width, height: slot.height)))
            context.translateBy(x: art.minX, y: 0)
            context.scaleBy(x: scale, y: scale)
            context.withCGContext { ctx in
                IncidentMarkerDrawing.draw(ctx, tier: marker.tier, artSide: Double(layout.artSide), params: params,
                                           appearance: colorScheme == .dark ? .dark : .light, spec: spec)
            }
        }
        .frame(width: layout.panelWidth, height: art.height)
        .offset(y: layout.laneHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
