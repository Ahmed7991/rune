import SwiftUI

extension Need {
    var color: Color {
        switch self {
        case .blocked: return Color(hex: 0xff5f57)
        case .justFinished: return Color(hex: 0x8e9cff)
        case .yourTurn: return Color(hex: 0xffb13b)
        case .working: return Color(hex: 0x34c759)
        }
    }
}

struct Swatch: View {
    var project: String
    var size: CGFloat = 9
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(ProjectPalette.color(for: project).gradient)
            .frame(width: size, height: size)
    }
}

/// A looping pulse that runs in the window server. A SwiftUI `repeatForever`
/// animation redraws its whole window every frame (about 20% CPU for as long as
/// a session is working, even when the window is covered); a Core Animation one
/// costs the app nothing. Still when Reduce Motion is on.
struct Pulse: NSViewRepresentable {
    enum Style { case ring, breathe }
    var style: Style
    var color: Color
    var duration: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> PulseView { PulseView() }
    func updateNSView(_ v: PulseView, context: Context) {
        v.configure(style: style, color: NSColor(color), duration: duration, animated: !reduceMotion)
    }

    final class PulseView: NSView {
        private let shape = CAShapeLayer()
        private var style = Style.ring
        private var color = NSColor.clear
        private var duration = 0.0
        private var animated = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            clipsToBounds = false
            layer?.addSublayer(shape)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(style: Style, color: NSColor, duration: Double, animated: Bool) {
            guard style != self.style || color != self.color || duration != self.duration || animated != self.animated else { return }
            (self.style, self.color, self.duration, self.animated) = (style, color, duration, animated)
            restart()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.bounds = bounds
            shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
            shape.path = CGPath(ellipseIn: bounds, transform: nil)
            CATransaction.commit()
        }

        // Layer animations are dropped when the view leaves a window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { restart() }
        }

        private func restart() {
            shape.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let fade = CABasicAnimation(keyPath: "opacity")
            var parts: [CAAnimation] = [fade]
            switch style {
            case .ring:
                shape.fillColor = nil
                shape.strokeColor = color.withAlphaComponent(0.6).cgColor
                shape.lineWidth = 1.5
                shape.opacity = 0
                fade.fromValue = 1; fade.toValue = 0
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 1; grow.toValue = 2.2
                parts.append(grow)
            case .breathe:
                shape.fillColor = color.cgColor
                shape.strokeColor = nil
                shape.opacity = 1
                fade.fromValue = 0.35; fade.toValue = 1
            }
            CATransaction.commit()
            guard animated, duration > 0 else { return }
            let loop = CAAnimationGroup()
            loop.animations = parts
            loop.duration = duration
            loop.autoreverses = style == .breathe
            loop.repeatCount = .infinity
            loop.timingFunction = CAMediaTimingFunction(name: style == .ring ? .easeOut : .easeInEaseOut)
            // A slow pulse doesn't need the display's full refresh rate.
            loop.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
            shape.add(loop, forKey: "pulse")
        }
    }
}

struct StatusDot: View {
    var need: Need?
    var running: Bool = true
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(running ? (need?.color ?? Color.secondary.opacity(0.5)) : Color.secondary.opacity(0.3))
            .frame(width: size, height: size)
            .overlay {
                if let need, need == .blocked || need == .working {
                    Pulse(style: .ring, color: need.color, duration: need == .blocked ? 1.2 : 1.8)
                        .frame(width: size, height: size)
                }
            }
            .help(running ? (need?.title ?? "Not running yet") : "Not running")
    }
}

struct NeedPill: View {
    var need: Need
    var body: some View {
        HStack(spacing: 5) {
            StatusDot(need: need, size: 7)
            Text(need.pill.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .tracking(0.4)
        }
        .foregroundStyle(need.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(need.color.opacity(0.12), in: Capsule())
    }
}

struct ModelChip: View {
    var model: String
    var body: some View {
        if !model.isEmpty {
            let fam = Cost.family(model)
            let tint: Color = switch fam {
            case .opus: Color(hex: 0x36d3fa)
            case .sonnet: Color(hex: 0x8ea2ff)
            case .haiku: Color(hex: 0x43e08a)
            case .fable: Color(hex: 0xffb13b)
            case .generic: .secondary
            }
            HStack(spacing: 4) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(Cost.modelLabel(model)).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.10), in: Capsule())
            .help(model)
        }
    }
}

struct ContextBar: View {
    var tokens: Int
    var model: String
    var body: some View {
        if let pct = Cost.contextPct(tokens: tokens, model: model) {
            let tint: Color = pct >= 80 ? Color(hex: 0xff5f57) : pct >= 50 ? Color(hex: 0xffb13b) : Color(hex: 0x36d3fa)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Context").foregroundStyle(.tertiary)
                    Spacer()
                    Text("\(pct)%").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.system(size: 10, weight: .medium))
                Gauge(value: Double(pct), in: 0...100) {}
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(tint)
                    .controlSize(.mini)
            }
            .frame(width: 92)
            .help("~\(Cost.formatTokens(tokens)) of \(Cost.formatTokens(Cost.contextWindow(model))) context tokens (window assumed from the model — estimated)")
        }
    }
}

struct CostText: View {
    var usd: Double
    var body: some View {
        Text("~" + Cost.formatUSD(usd))
            .font(.system(.callout, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .help("Estimated from public per-model token rates; excludes batch/priority pricing and may drift.")
    }
}

struct BranchLabel: View {
    var branch: String?
    var body: some View {
        if let b = branch {
            Label(b, systemImage: "arrow.triangle.branch")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("git branch: \(b)")
        }
    }
}

struct SectionHeader: View {
    var title: String
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold))
            if let t = trailing { Text(t).font(.callout).foregroundStyle(.secondary) }
            Spacer()
        }
    }
}

/// A card surface that reads as content (not glass), adapting to light/dark.
struct CardBackground: ViewModifier {
    var hovering = false
    func body(content: Content) -> some View {
        content
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(hovering ? 0.16 : 0.07), lineWidth: 1))
    }
}

extension View {
    func card(hovering: Bool = false) -> some View { modifier(CardBackground(hovering: hovering)) }
}

/// Session row used by the dashboard's recents and the project page.
struct SessionRow: View {
    var meta: SessionMeta
    var branch: String?
    var showProject = true
    var hosted = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(meta.title).font(.body.weight(.medium)).lineLimit(1)
                    if hosted {
                        Image(systemName: "terminal").font(.caption).foregroundStyle(.secondary).help("Open in rune")
                    }
                }
                HStack(spacing: 6) {
                    if showProject {
                        Swatch(project: meta.projectPath, size: 7)
                        Text(projectName(meta.projectPath)).foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.tertiary)
                    }
                    BranchLabel(branch: branch).foregroundStyle(.secondary)
                    if branch != nil { Text("·").foregroundStyle(.tertiary) }
                    Text("\(meta.promptCount) prompt\(meta.promptCount == 1 ? "" : "s")").foregroundStyle(.secondary).fixedSize()
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            ModelChip(model: meta.model).frame(width: 104, alignment: .trailing)
            ContextBar(tokens: meta.contextTokens, model: meta.model).frame(width: 92)
            VStack(alignment: .trailing, spacing: 2) {
                CostText(usd: meta.costUSD)
                Text(relativeTime(meta.modified)).font(.caption).foregroundStyle(.tertiary)
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .background(hover ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hover = $0 }
    }
}
