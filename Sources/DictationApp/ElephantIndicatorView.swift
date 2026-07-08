import SwiftUI
import AppKit

/// Bridges AppKit -> SwiftUI for the recording indicator: the coordinator sets `mode` and streams
/// `level` (0...1 mic loudness); the view observes both.
final class IndicatorModel: ObservableObject {
    @Published var mode: FloatingIndicator.Mode = .hidden
    @Published var level: CGFloat = 0
}

/// The floating pill: a cute baby-elephant mascot (a soft-3D image generated for the app, grey with
/// warm Namib-Ochre ears -- a quiet nod to Olli's Wildlife) that listens while recording ("Ganz
/// Ohr…", a voice-reactive ring pulsing with the mic level and a gentle bob) and thinks while
/// processing ("Denkt nach…"). Continuous motion stops when hidden or under the system "Reduce
/// motion" setting; the voice ring still reacts (it is information, not decoration).
struct ElephantIndicatorView: View {
    @ObservedObject var model: IndicatorModel
    @State private var bobbing = false

    private static let ringColor = Color(red: 0.49, green: 0.69, blue: 1.0)
    /// The bundled mascot (copied into the .app by build-app.sh via Resources/app/). Loaded once.
    private static let elephant: NSImage? = {
        if let url = Bundle.main.url(forResource: "elephant", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        return NSImage(named: "elephant")
    }()

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var recording: Bool { model.mode == .recording }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if recording {
                    Circle()
                        .stroke(Self.ringColor, lineWidth: 2)
                        .frame(width: 34 + model.level * 20, height: 34 + model.level * 20)
                        .opacity(0.10 + Double(model.level) * 0.5)
                        .animation(.easeOut(duration: 0.08), value: model.level)
                }
                mascot
                    .frame(width: 42, height: 42)
                    .offset(y: (recording && bobbing && !reduceMotion) ? -2.5 : 0)
            }
            .frame(width: 46, height: 48)

            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .fixedSize()
        .onAppear { updateBob() }
        .onChange(of: model.mode) { _, _ in updateBob() }
    }

    @ViewBuilder private var mascot: some View {
        if let img = Self.elephant {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
        } else {
            Circle().fill(Color(red: 0.604, green: 0.643, blue: 0.690)) // fallback if asset missing
        }
    }

    private func updateBob() {
        if recording && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { bobbing = true }
        } else {
            withAnimation(.default) { bobbing = false }
        }
    }

    private var label: String {
        switch model.mode {
        case .recording:  return "Ganz Ohr…"
        case .processing: return "Denkt nach…"
        case .hidden:     return ""
        }
    }
}
