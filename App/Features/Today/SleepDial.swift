import SwiftUI
import MetricsKit
import Insights

/// La noche en un reloj de doce horas: encendidas, las marcas de cuando estabas en la cama; a media luz, lo que te faltó por dormir; y por
/// dentro, cada fase a la hora que fue.
struct SleepDial: View {
    let session: SleepSession
    let sleep: SleepResult

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let halfDay: Double = 12 * 3600

    /// La vuelta de un momento, desde las doce y a la hora de donde dormiste.
    private var start: Double {
        let seconds = Double(session.start.timeIntervalSince1970) + Double(session.utcOffsetSeconds)
        return seconds.truncatingRemainder(dividingBy: Self.halfDay) / Self.halfDay
    }

    private var length: Double { Swift.min(1, session.end.timeIntervalSince(session.start) / Self.halfDay) }

    private var missing: Double { Swift.max(0, Swift.min(1 - length, (sleep.need.totalMin - sleep.asleepMin) * 60 / Self.halfDay)) }

    private var pieces: [NightScale.Piece] {
        session.stages.map { s in
            NightScale.Piece(from: s.start.timeIntervalSince(session.start) / Self.halfDay, to: s.end.timeIntervalSince(session.start) / Self.halfDay, stage: s.stage)
        }
        .filter { $0.to <= 1.0001 }
    }

    var body: some View {
        GeometryReader { geo in
            let side = Swift.min(geo.size.width, geo.size.height), u = side / 330
            ZStack {
                DialPlate()
                NightScale(shown: shown, start: start, length: length, missing: missing, pieces: session.hasStages ? pieces : [])
                VStack(spacing: 1 * u) {
                    Text("DORMISTE").font(.system(size: Swift.max(11, 12 * u), weight: .semibold)).tracking(1.1).foregroundStyle(Palette.textSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4 * u) {
                        let total = Int(sleep.asleepMin.rounded())
                        number(total / 60, u)
                        Text("h").font(.system(size: 22 * u, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textSecondary)
                        number(total % 60, u)
                    }
                    Text("de \(DayDial.short(sleep.need.totalMin))").font(.system(size: Swift.max(12, 15 * u), weight: .medium)).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { if reduceMotion { shown = 1 } else { withAnimation(.easeInOut(duration: 1.1)) { shown = 1 } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dormiste \(Format.duration(minutes: sleep.asleepMin)) de las \(Format.duration(minutes: sleep.need.totalMin)) que necesitabas")
        .accessibilityValue("De \(Format.clock(session.start, utcOffsetSeconds: session.utcOffsetSeconds)) a \(Format.clock(session.end, utcOffsetSeconds: session.utcOffsetSeconds))")
    }

    private func number(_ value: Int, _ u: CGFloat) -> some View {
        Text("\(value)").font(.system(size: 48 * u, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Palette.textPrimary)
    }
}

/// Las marcas, los carriles y las fases de la noche; `shown` recorre la noche de principio a fin al aparecer.
private struct NightScale: View, Animatable {
    struct Piece: Hashable {
        /// En vueltas, desde que te acostaste.
        var from: Double
        var to: Double
        var stage: SleepStageKind
    }

    var shown: Double
    let start: Double
    let length: Double
    let missing: Double
    let pieces: [Piece]
    @Environment(\.colorScheme) private var scheme

    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    private static func lane(_ s: SleepStageKind) -> CGFloat {
        switch s {
        case .wake: return 118
        case .rem: return 107
        case .light, .asleep: return 96
        case .deep: return 85
        }
    }

    var body: some View {
        Canvas { context, size in
            let u = Swift.min(size.width, size.height) / 330, center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ turn: Double, _ r: CGFloat) -> CGPoint {
                CGPoint(x: center.x + r * u * CGFloat(sin(turn * 2 * Double.pi)), y: center.y - r * u * CGFloat(cos(turn * 2 * Double.pi)))
            }
            func line(_ turn: Double, _ a: CGFloat, _ b: CGFloat, _ path: inout Path) {
                path.move(to: point(turn, a))
                path.addLine(to: point(turn, b))
            }
            // Una marca cada cinco minutos; las horas, más largas.
            var on = Path(), off = Path(), hours = Path(), lost = Path()
            for i in 0..<144 {
                let turn = Double(i) / 144, isHour = i % 12 == 0
                let since = (turn - start + 1).truncatingRemainder(dividingBy: 1)
                if since <= length * shown {
                    line(turn, isHour ? 141 : 147, 158, &on)
                } else if since > length, since <= length + missing, shown > 0.98 {
                    line(turn, isHour ? 141 : 149, 158, &lost)
                } else if isHour {
                    line(turn, 143, 158, &hours)
                } else {
                    line(turn, 151, 158, &off)
                }
            }
            context.stroke(off, with: .color(Palette.textSecondary.opacity(0.42)), lineWidth: 1.2)
            context.stroke(hours, with: .color(Palette.textSecondary), lineWidth: 1.7)
            context.stroke(lost, with: .color(Palette.sleep.opacity(0.45)), lineWidth: 1.7)
            var light = context
            if scheme == .dark { light.addFilter(.shadow(color: Palette.sleep.opacity(0.6), radius: 4 * u)) }
            light.stroke(on, with: .color(Palette.sleep), lineWidth: 2.2)
            for (text, turn) in [("12", 0.0), ("3", 0.25), ("6", 0.5), ("9", 0.75)] {
                context.draw(Text(text).font(.system(size: 13 * u, weight: .semibold, design: .rounded)).foregroundStyle(Palette.textSecondary), at: point(turn, 131))
            }
            guard !pieces.isEmpty else { return }
            for r in [CGFloat(118), 107, 96, 85] {
                context.stroke(Path(ellipseIn: CGRect(x: center.x - r * u, y: center.y - r * u, width: r * u * 2, height: r * u * 2)), with: .color(Palette.separator), lineWidth: 1)
            }
            let visible = pieces.filter { $0.from < length * shown }
            var threads = Path()
            for (a, b) in zip(visible, visible.dropFirst()) where a.stage != b.stage && b.from - a.to < 0.003 {
                line(start + b.from, Self.lane(a.stage), Self.lane(b.stage), &threads)
            }
            context.stroke(threads, with: .color(Palette.band), lineWidth: 1.2)
            for p in visible {
                // Los despertares de un momento también se ven.
                let to = Swift.max(Swift.min(p.to, length * shown), p.from + 0.0035)
                var arc = Path()
                arc.addArc(center: center, radius: Self.lane(p.stage) * u, startAngle: .degrees((start + p.from) * 360 - 90 + 0.35),
                           endAngle: .degrees((start + to) * 360 - 90 - 0.35), clockwise: false)
                context.stroke(arc, with: .color(Hypnogram.color(p.stage)), style: StrokeStyle(lineWidth: 9 * u, lineCap: .butt))
            }
        }
        .accessibilityHidden(true)
    }
}
