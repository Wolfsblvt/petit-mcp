import Foundation
import SwiftUI

enum JournalWidgetRoute {
    static let landmark = URL(string: "planetjournal-widget://landmark")
    static let today = URL(string: "planetjournal-widget://today")
    static let planKind = "NextStep"
}

/// The same quiet globe in the journal and on the Home Screen.
struct JournalPlanetIllustration: View {
    var rotation = 0.0

    var body: some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width, geometry.size.height)
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.66, green: 0.85, blue: 0.66),
                                                  Color(red: 0.16, green: 0.44, blue: 0.47),
                                                  Color(red: 0.12, green: 0.24, blue: 0.36)],
                                         center: .topLeading, startRadius: 0, endRadius: diameter))
                Ellipse().stroke(.white.opacity(0.25), lineWidth: 1)
                    .frame(width: diameter, height: diameter * 0.48)
                    .rotationEffect(.degrees(-15))
                Ellipse().fill(.mint.opacity(0.20))
                    .frame(width: diameter * 0.63, height: diameter * 0.24)
                    .rotationEffect(.degrees(29))
                    .offset(x: CGFloat(sin(rotation)) * diameter * 0.38, y: diameter * 0.17)
                Circle().strokeBorder(.white.opacity(0.28), lineWidth: 2)
            }
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
