import SwiftUI

/// Visual state passed to every voice-first Talk stage.
enum PresencePhase: Equatable {
    case loading
    case setupNeeded
    case idle
    case listening
    case listeningOverPartner
    case transcribing
    case thinking
    case speaking
    case remembering

    var isAnimated: Bool {
        switch self {
        case .idle, .setupNeeded: return false
        default: return true
        }
    }

    var caption: String {
        switch self {
        case .loading: return "Getting ready"
        case .setupNeeded: return "Models needed in Lab"
        case .idle: return ""
        case .listening: return "Listening"
        case .listeningOverPartner: return "Speak to cut in"
        case .transcribing: return "Hearing you"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .remembering: return "Remembering"
        }
    }
}

/// Shared inputs for the three distinct Talk directions.
struct TalkStageInput {
    let phase: PresencePhase
    let level: Float
    let partnerName: String
    let partnerSummary: String?
    let liveText: String
    let fromLearner: Bool
    let promptHint: String
    let talkMode: ModelCheck.TalkMode
    let canInteract: Bool
    let isListening: Bool
    let onTapPrimary: () -> Void
    let onHoldStart: () -> Void
    let onHoldEnd: () -> Void
}

// MARK: - Direction 1: Horizon (Desert stillness, horizon line, breathing vessel)

struct HorizonStage: View {
    let input: TalkStageInput
    @Environment(\.colorScheme) private var scheme
    @State private var holding = false

    private var skyTop: Color {
        scheme == .dark
            ? Color(red: 0.055, green: 0.075, blue: 0.115)
            : Color(red: 0.91, green: 0.935, blue: 0.96)
    }

    private var skyHorizon: Color {
        scheme == .dark
            ? Color(red: 0.11, green: 0.135, blue: 0.185)
            : Color(red: 0.965, green: 0.97, blue: 0.98)
    }

    private var groundColor: Color {
        scheme == .dark
            ? Color(red: 0.04, green: 0.05, blue: 0.075)
            : Color(red: 0.945, green: 0.955, blue: 0.968)
    }

    private var ink: Color {
        scheme == .dark
            ? Color(red: 0.93, green: 0.95, blue: 0.98)
            : Color(red: 0.09, green: 0.12, blue: 0.18)
    }

    private var vesselAccent: Color {
        switch input.phase {
        case .listening, .listeningOverPartner:
            return Color(red: 0.85, green: 0.27, blue: 0.22)
        case .speaking:
            return scheme == .dark
                ? Color(red: 0.88, green: 0.92, blue: 0.97)
                : Color(red: 0.12, green: 0.18, blue: 0.28)
        default:
            return ink.opacity(0.75)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let horizonY = geo.size.height * 0.44
            ZStack {
                VStack(spacing: 0) {
                    LinearGradient(colors: [skyTop, skyHorizon], startPoint: .top, endPoint: .bottom)
                        .frame(height: horizonY)
                    groundColor
                }
                .ignoresSafeArea()

                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !input.phase.isAnimated)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        let w = Double(size.width)
                        let hy = Double(size.height) * 0.44
                        let cx = w * 0.5
                        let amp = Double(min(max(input.level, 0), 1))

                        // Subtle horizon line; ripples gently when voice is active.
                        var horizonPath = Path()
                        horizonPath.move(to: CGPoint(x: 0, y: hy))
                        let steps = 48
                        for s in 0...steps {
                            let fx = Double(s) / Double(steps)
                            let x = fx * w
                            let envelope = exp(-pow((fx - 0.5) * 4.2, 2))
                            let wave: Double
                            switch input.phase {
                            case .listening, .listeningOverPartner:
                                wave = sin(fx * 18 + t * 7) * (3 + amp * 20) * envelope
                            case .speaking:
                                wave = (sin(fx * 14 - t * 5.2) * 5 + sin(fx * 23 + t * 3.1) * 2.5) * envelope
                            case .thinking, .transcribing, .loading, .remembering:
                                wave = sin(fx * 10 + t * 2.4) * 2.5 * envelope
                            default:
                                wave = 0
                            }
                            horizonPath.addLine(to: CGPoint(x: x, y: hy + wave))
                        }
                        context.stroke(horizonPath, with: .color(ink.opacity(0.22)), lineWidth: 1)

                        // Central breathing vessel resting at the horizon.
                        let baseR: Double = 62
                        let dynamicR: Double
                        switch input.phase {
                        case .listening, .listeningOverPartner:
                            dynamicR = baseR + 6 + amp * 26 + sin(t * 4.5) * 2.5
                        case .speaking:
                            dynamicR = baseR + 4 + sin(t * 4.2) * 7 + cos(t * 6.8) * 3
                        case .thinking, .transcribing, .loading, .remembering:
                            dynamicR = baseR - 4 + sin(t * 2.0) * 4
                        default:
                            dynamicR = baseR
                        }

                        // Soft echo ring when active.
                        if input.phase == .listening || input.phase == .listeningOverPartner || input.phase == .speaking {
                            let ringR = dynamicR + 18 + sin(t * 2.8) * 5
                            let ringRect = CGRect(x: cx - ringR, y: hy - ringR, width: ringR * 2, height: ringR * 2)
                            context.stroke(Path(ellipseIn: ringRect), with: .color(vesselAccent.opacity(0.18)), lineWidth: 1.2)
                        }

                        // Organic slightly-modulated circle (code-driven harmonic contour).
                        var bodyPath = Path()
                        let lobes = 72
                        for i in 0...lobes {
                            let angle = (Double(i) / Double(lobes)) * .pi * 2
                            let wobble: Double
                            switch input.phase {
                            case .listening, .listeningOverPartner:
                                wobble = (sin(angle * 3 + t * 5) * 2.5 + cos(angle * 5 - t * 3.5) * 1.5) * (0.4 + amp * 2.2)
                            case .speaking:
                                wobble = sin(angle * 2 + t * 4.1) * 3.2 + cos(angle * 4 - t * 3.0) * 2.0
                            case .thinking, .transcribing, .loading, .remembering:
                                wobble = sin(angle * 2 + t * 1.8) * 1.8
                            default:
                                wobble = 0
                            }
                            let r = dynamicR + wobble
                            let pt = CGPoint(x: cx + cos(angle) * r, y: hy + sin(angle) * r)
                            if i == 0 { bodyPath.move(to: pt) } else { bodyPath.addLine(to: pt) }
                        }
                        bodyPath.closeSubpath()

                        context.fill(bodyPath, with: .color(vesselAccent.opacity(scheme == .dark ? 0.14 : 0.09)))
                        context.stroke(bodyPath, with: .color(vesselAccent.opacity(0.85)), lineWidth: 2)

                        // Inner core dot for calm focal anchoring.
                        let coreR: Double = input.phase == .listening ? (6 + amp * 8) : 5
                        let coreRect = CGRect(x: cx - coreR, y: hy - coreR, width: coreR * 2, height: coreR * 2)
                        context.fill(Path(ellipseIn: coreRect), with: .color(vesselAccent))
                    }
                }
                .allowsHitTesting(false)

                VStack(spacing: 0) {
                    Spacer().frame(height: max(horizonY - 96, 40))

                    // Interactive target directly over the living vessel.
                    stageHitTarget(size: 192)

                    Spacer().frame(height: 20)

                    // Quiet single-utterance text below the horizon.
                    VStack(spacing: 10) {
                        if !input.liveText.isEmpty {
                            Text(input.liveText)
                                .font(.system(size: 20, weight: .medium, design: .rounded))
                                .lineSpacing(6)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(input.fromLearner ? ink.opacity(0.62) : ink)
                                .padding(.horizontal, 28)
                                .lineLimit(5)
                                .minimumScaleFactor(0.85)
                                .animation(.easeOut(duration: 0.2), value: input.liveText)
                        } else if !input.promptHint.isEmpty {
                            Text(input.promptHint)
                                .font(.system(size: 16, weight: .medium, design: .rounded))
                                .lineSpacing(4)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(ink.opacity(0.45))
                                .padding(.horizontal, 36)
                        }

                        if !input.phase.caption.isEmpty {
                            Text(input.phase.caption)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(vesselAccent.opacity(0.85))
                        }
                    }

                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func stageHitTarget(size: CGFloat) -> some View {
        switch input.talkMode {
        case .hold:
            Color.clear
                .frame(width: size, height: size)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !holding, input.canInteract else { return }
                            holding = true
                            input.onHoldStart()
                        }
                        .onEnded { _ in
                            guard holding else { return }
                            holding = false
                            input.onHoldEnd()
                        }
                )
                .accessibilityLabel("Hold to speak")
                .accessibilityAddTraits(.isButton)
        case .pause:
            Button(action: input.onTapPrimary) {
                Color.clear
                    .frame(width: size, height: size)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!input.canInteract && !input.isListening)
            .accessibilityLabel(input.isListening ? "Send or cut in" : "Speak")
        }
    }
}

// MARK: - Direction 2: Instrument (Halide tactile precision + London clarity)

struct InstrumentStage: View {
    let input: TalkStageInput
    @Environment(\.colorScheme) private var scheme
    @State private var holding = false

    private var ground: Color {
        scheme == .dark ? Color(red: 0.05, green: 0.055, blue: 0.06) : Color(red: 0.985, green: 0.985, blue: 0.988)
    }

    private var ink: Color {
        scheme == .dark ? Color(red: 0.95, green: 0.95, blue: 0.94) : Color(red: 0.07, green: 0.075, blue: 0.085)
    }

    private let signalRed = Color(red: 0.86, green: 0.21, blue: 0.16)

    var body: some View {
        ZStack {
            ground.ignoresSafeArea()

            VStack(spacing: 0) {
                // Crisp partner readout line.
                VStack(spacing: 4) {
                    Text(input.partnerName)
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(ink)
                    if !input.phase.caption.isEmpty {
                        Text(input.phase.caption)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(input.phase == .listening || input.phase == .listeningOverPartner
                                             ? signalRed : ink.opacity(0.55))
                    } else if let summary = input.partnerSummary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(ink.opacity(0.5))
                            .lineLimit(1)
                    }
                }
                .padding(.top, 12)
                .padding(.horizontal, 24)

                Spacer(minLength: 16)

                // Precision radial acoustic iris.
                ZStack {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !input.phase.isAnimated)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        Canvas { context, size in
                            let cx = Double(size.width) * 0.5
                            let cy = Double(size.height) * 0.5
                            let maxR = Double(min(size.width, size.height)) * 0.44
                            let amp = Double(min(max(input.level, 0), 1))
                            let ticks = 48

                            for i in 0..<ticks {
                                let frac = Double(i) / Double(ticks)
                                let angle = frac * .pi * 2 - .pi / 2
                                let major = i % 4 == 0
                                let activeWave: Double
                                switch input.phase {
                                case .listening, .listeningOverPartner:
                                    activeWave = max(0, sin(angle * 4 + t * 6.5)) * (8 + amp * 26)
                                case .speaking:
                                    activeWave = (0.5 + 0.5 * sin(angle * 3 - t * 5.0)) * 16
                                case .thinking, .transcribing, .loading, .remembering:
                                    let sweep = (t * 0.7).truncatingRemainder(dividingBy: 1.0)
                                    let dist = min(abs(frac - sweep), 1 - abs(frac - sweep))
                                    activeWave = dist < 0.14 ? (1 - dist / 0.14) * 14 : 0
                                default:
                                    activeWave = 0
                                }

                                let inner = maxR - (major ? 14 : 9)
                                let outer = maxR + activeWave
                                var tick = Path()
                                tick.move(to: CGPoint(x: cx + cos(angle) * inner, y: cy + sin(angle) * inner))
                                tick.addLine(to: CGPoint(x: cx + cos(angle) * outer, y: cy + sin(angle) * outer))

                                let isHot = input.phase == .listening || input.phase == .listeningOverPartner
                                let color: Color = isHot && activeWave > 5
                                    ? signalRed.opacity(0.9)
                                    : ink.opacity(major ? 0.55 : 0.24)
                                context.stroke(tick, with: .color(color), lineWidth: major ? 2 : 1.2)
                            }

                            // Weighted inner mechanical shutter ring.
                            let ringR = maxR * 0.56 + (input.phase == .listening ? amp * 10 : 0)
                            let rect = CGRect(x: cx - ringR, y: cy - ringR, width: ringR * 2, height: ringR * 2)
                            let isListening = input.phase == .listening || input.phase == .listeningOverPartner
                            context.stroke(
                                Path(ellipseIn: rect),
                                with: .color(isListening ? signalRed : ink.opacity(0.8)),
                                lineWidth: isListening ? 2.5 : 1.8
                            )

                            if isListening {
                                let dotR: Double = 7 + amp * 5
                                let dot = CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)
                                context.fill(Path(ellipseIn: dot), with: .color(signalRed))
                            } else {
                                let dotR: Double = 5
                                let dot = CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)
                                context.fill(Path(ellipseIn: dot), with: .color(ink.opacity(0.75)))
                            }
                        }
                    }
                    .frame(width: 248, height: 248)
                    .allowsHitTesting(false)

                    instrumentTrigger(size: 180)
                }

                Spacer(minLength: 16)

                // Hairline divider + strictly set utterance line.
                Rectangle()
                    .fill(ink.opacity(0.12))
                    .frame(height: 1)
                    .padding(.horizontal, 24)

                Group {
                    if !input.liveText.isEmpty {
                        Text(input.liveText)
                            .font(.system(size: 19, weight: .medium, design: .rounded))
                            .lineSpacing(6)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(input.fromLearner ? ink.opacity(0.6) : ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(4)
                    } else {
                        Text(input.promptHint)
                            .font(.system(size: 16, weight: .medium, design: .rounded))
                            .lineSpacing(4)
                            .foregroundStyle(ink.opacity(0.42))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(minHeight: 92, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func instrumentTrigger(size: CGFloat) -> some View {
        switch input.talkMode {
        case .hold:
            Color.clear
                .frame(width: size, height: size)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !holding, input.canInteract else { return }
                            holding = true
                            input.onHoldStart()
                        }
                        .onEnded { _ in
                            guard holding else { return }
                            holding = false
                            input.onHoldEnd()
                        }
                )
                .accessibilityLabel("Hold to speak")
                .accessibilityAddTraits(.isButton)
        case .pause:
            Button(action: input.onTapPrimary) {
                Color.clear
                    .frame(width: size, height: size)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!input.canInteract && !input.isListening)
            .accessibilityLabel(input.isListening ? "Send or cut in" : "Speak")
        }
    }
}

// MARK: - Direction 3: Strata (Three soft strata + Apple Music-inspired live speech stage)

struct StrataStage: View {
    let input: TalkStageInput
    @Environment(\.colorScheme) private var scheme
    @State private var holding = false

    private var topStratum: Color {
        scheme == .dark ? Color(red: 0.08, green: 0.095, blue: 0.12) : Color(red: 0.945, green: 0.955, blue: 0.97)
    }

    private var midStratum: Color {
        scheme == .dark ? Color(red: 0.055, green: 0.068, blue: 0.09) : Color(red: 0.985, green: 0.988, blue: 0.992)
    }

    private var lowStratum: Color {
        scheme == .dark ? Color(red: 0.095, green: 0.11, blue: 0.14) : Color(red: 0.925, green: 0.938, blue: 0.958)
    }

    private var ink: Color {
        scheme == .dark ? Color(red: 0.94, green: 0.955, blue: 0.98) : Color(red: 0.08, green: 0.11, blue: 0.17)
    }

    private var waveAccent: Color {
        switch input.phase {
        case .listening, .listeningOverPartner:
            return Color(red: 0.85, green: 0.27, blue: 0.22)
        default:
            return scheme == .dark
                ? Color(red: 0.56, green: 0.72, blue: 0.86)
                : Color(red: 0.16, green: 0.34, blue: 0.52)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Stratum 1: quiet identity & status band.
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(input.partnerName)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(ink)
                    if !input.phase.caption.isEmpty {
                        Text(input.phase.caption)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(waveAccent)
                    } else if let summary = input.partnerSummary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(ink.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(topStratum)

            // Stratum 2: prominent spoken typography stage + layered acoustic ribbon.
            ZStack {
                midStratum

                VStack(spacing: 24) {
                    Spacer(minLength: 8)

                    Group {
                        if !input.liveText.isEmpty {
                            Text(input.liveText)
                                .font(.system(size: 24, weight: .medium, design: .rounded))
                                .lineSpacing(8)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(input.fromLearner ? ink.opacity(0.62) : ink)
                                .padding(.horizontal, 28)
                                .minimumScaleFactor(0.75)
                                .animation(.easeOut(duration: 0.18), value: input.liveText)
                        } else {
                            Text(input.promptHint)
                                .font(.system(size: 20, weight: .medium, design: .rounded))
                                .lineSpacing(6)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(ink.opacity(0.4))
                                .padding(.horizontal, 32)
                        }
                    }

                    // Three soft acoustic wave strata driven by live voice.
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !input.phase.isAnimated)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        Canvas { context, size in
                            let w = Double(size.width)
                            let midY = Double(size.height) * 0.5
                            let amp = Double(min(max(input.level, 0), 1))
                            let layers: [(freq: Double, speed: Double, opacity: Double, height: Double)] = [
                                (2.2, 3.8, 0.25, 1.0),
                                (3.1, -2.7, 0.45, 0.72),
                                (4.3, 4.9, 0.85, 0.48),
                            ]
                            for layer in layers {
                                var path = Path()
                                let steps = 60
                                for i in 0...steps {
                                    let fx = Double(i) / Double(steps)
                                    let x = fx * w
                                    let env = sin(fx * .pi)
                                    let scale: Double
                                    switch input.phase {
                                    case .listening, .listeningOverPartner:
                                        scale = (6 + amp * 26) * layer.height
                                    case .speaking:
                                        scale = 14 * layer.height
                                    case .thinking, .transcribing, .loading, .remembering:
                                        scale = 4 * layer.height
                                    default:
                                        scale = 1.2 * layer.height
                                    }
                                    let y = midY + sin(fx * .pi * 2 * layer.freq + t * layer.speed) * scale * env
                                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                                }
                                context.stroke(path, with: .color(waveAccent.opacity(layer.opacity)), lineWidth: 2)
                            }
                        }
                    }
                    .frame(height: 68)
                    .padding(.horizontal, 16)

                    Spacer(minLength: 8)
                }
            }

            // Stratum 3: anchored voice trigger band.
            ZStack {
                lowStratum
                strataTrigger
                    .padding(.vertical, 18)
            }
            .frame(height: 112)
        }
    }

    @ViewBuilder
    private var strataTrigger: some View {
        let active = input.phase == .listening || input.phase == .listeningOverPartner
        let label = active
            ? (input.talkMode == .hold ? "Release to send" : "Tap to send")
            : (input.talkMode == .hold ? "Hold to speak" : "Tap to speak")

        let shape = HStack(spacing: 12) {
            Circle()
                .fill(active ? waveAccent : ink)
                .frame(width: 12, height: 12)
            Text(label)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundStyle(ink)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(midStratum, in: RoundedRectangle(cornerRadius: 14))

        switch input.talkMode {
        case .hold:
            shape
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !holding, input.canInteract else { return }
                            holding = true
                            input.onHoldStart()
                        }
                        .onEnded { _ in
                            guard holding else { return }
                            holding = false
                            input.onHoldEnd()
                        }
                )
                .opacity(input.canInteract || active ? 1 : 0.45)
                .accessibilityLabel("Hold to speak")
                .accessibilityAddTraits(.isButton)
        case .pause:
            Button(action: input.onTapPrimary) { shape }
                .buttonStyle(.plain)
                .disabled(!input.canInteract && !input.isListening)
                .opacity(input.canInteract || input.isListening ? 1 : 0.45)
        }
    }
}
