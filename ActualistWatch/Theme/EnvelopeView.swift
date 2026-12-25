import SwiftUI

/// The app icon's envelope, drawn so its card can drop in. `cardProgress` 0 holds the card
/// above the envelope, 1 rests it as in the icon. `checkProgress` draws the check on the front.
struct EnvelopeView: View {
    var cardProgress: Double = 1
    var amountText: String?
    var checkProgress: Double = 1

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let pocketHeight = width * 0.70
            let cardHeight = width * 0.46
            let pocketTop = proxy.size.height - pocketHeight
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(
                    topLeadingRadius: width * 0.09, bottomLeadingRadius: width * 0.2,
                    bottomTrailingRadius: width * 0.2, topTrailingRadius: width * 0.09, style: .continuous
                )
                .fill(WatchBrand.envelopeBottom.mix(with: .black, by: 0.35))
                .frame(height: pocketHeight)
                .offset(y: pocketTop)
                card(width: width)
                    .frame(width: width * 0.83, height: cardHeight)
                    .offset(y: pocketTop - width * 0.17 - (1 - cardProgress) * width * 0.75)
                    .opacity(min(cardProgress * 3, 1))
                EnvelopePocket()
                    .fill(LinearGradient(
                        colors: [WatchBrand.envelopeTop, WatchBrand.envelopeBottom], startPoint: .topTrailing, endPoint: .bottomLeading
                    ))
                    .overlay {
                        EnvelopePocket()
                            .stroke(WatchBrand.envelopeTop.mix(with: .white, by: 0.3), lineWidth: max(width * 0.008, 0.75))
                    }
                    .overlay {
                        EnvelopeCheck()
                            .trim(from: 0, to: checkProgress)
                            .stroke(WatchBrand.cream, style: StrokeStyle(lineWidth: width * 0.042, lineCap: .round, lineJoin: .round))
                            .frame(width: width * 0.27, height: width * 0.19)
                            .offset(y: width * 0.115)
                    }
                    .frame(height: pocketHeight)
                    .offset(y: pocketTop)
            }
            .frame(width: width)
        }
        .accessibilityHidden(true)
    }

    private func card(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: width * 0.075, style: .continuous)
            .fill(WatchBrand.card)
            .overlay(alignment: .top) {
                Group {
                    if let amountText {
                        Text(amountText)
                            // Drawn into the card, which does not grow with the text size.
                            .font(.system(size: width * 0.15, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    } else {
                        HStack(spacing: width * 0.08) {
                            Capsule().frame(width: width * 0.32, height: width * 0.03)
                            // Drawn into the card, which does not grow with the text size.
                            Text("$").font(.system(size: width * 0.24, weight: .semibold, design: .rounded))
                        }
                    }
                }
                .foregroundStyle(WatchBrand.cream)
                .padding(.horizontal, width * 0.05)
                .frame(height: width * 0.32)
            }
    }
}

private struct EnvelopePocket: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, corner = w * 0.2
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * w, y: rect.minY + y * h) }
        var path = Path()
        path.move(to: point(0, 0.08))
        path.addCurve(to: point(0.075, 0.215), control1: point(0, 0.14), control2: point(0.03, 0.18))
        path.addLine(to: point(0.235, 0.35))
        path.addQuadCurve(to: point(0.34, 0.39), control: point(0.285, 0.39))
        path.addLine(to: point(0.66, 0.39))
        path.addQuadCurve(to: point(0.765, 0.35), control: point(0.715, 0.39))
        path.addLine(to: point(0.925, 0.215))
        path.addCurve(to: point(1, 0.08), control1: point(0.97, 0.18), control2: point(1, 0.14))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY), radius: corner
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.midY), radius: corner
        )
        path.closeSubpath()
        return path
    }
}

private struct EnvelopeCheck: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.44))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
