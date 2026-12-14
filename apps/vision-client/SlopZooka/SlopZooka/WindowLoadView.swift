import SwiftUI

/// The same status surface covers a live window or stands alone during restoration.
/// Only the caller knows whether the connection is still making progress.
struct WindowLoadView<Actions: View>: View {
    let title: String
    let detail: String?
    let active: Bool
    let width: CGFloat
    let actions: Actions

    init(_ title: String, detail: String? = nil, active: Bool = true, width: CGFloat = 344,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.active = active
        self.width = width
        self.actions = actions()
    }

    var body: some View {
        let shape = AppCorners.panel
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }
        .frame(maxWidth: width)
        .background {
            RadialGradient(colors: [active ? Color.cyan.opacity(0.22) : Color.orange.opacity(0.13), .clear],
                           center: .top, startRadius: 0, endRadius: 215)
                .clipShape(shape)
        }
        .glassBackgroundEffect(in: shape)
    }

    private var content: some View {
        VStack(spacing: 18) {
            ZStack {
                Image("SlopZookaMark")
                    .resizable().scaledToFit().padding(6)
                    .shadow(color: .black.opacity(0.4), radius: 5, y: 4)
                    .background(Circle().fill(.black.opacity(0.22)))
                if active {
                    ConnectionActivityRing()
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.palette).foregroundStyle(.black, .orange)
                        .font(.title)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(width: 104, height: 104)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).font(.body).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            actions
        }
        .frame(maxWidth: .infinity)
        .padding(28)
    }
}

/// Keep the same recovery layout in restored scenes and offline fixtures.
/// The gateway supplies the appropriate retry, pairing or permission action.
struct WindowRecoverySurface<Primary: View>: View {
    let detail: String
    let active: Bool
    let openLauncher: () -> Void
    let close: (() -> Void)?
    @ViewBuilder let primary: () -> Primary

    var body: some View {
        WindowLoadView(active ? "Restoring window" : "Reconnect window", detail: detail, active: active, width: 484) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { controls }.fixedSize()
                VStack(spacing: 12) { controls }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        primary()
        Button("Open Launcher", action: openLauncher)
        if let close { Button("Close Window", action: close) }
    }
}

struct ConnectionActivityRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().strokeBorder(.cyan.opacity(0.20), lineWidth: 2)
            if reduceMotion {
                arc
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let elapsed = context.date.timeIntervalSinceReferenceDate
                    let turn = elapsed.truncatingRemainder(dividingBy: 1.2) / 1.2
                    arc.rotationEffect(.degrees(turn * 360))
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var arc: some View {
        Circle().inset(by: 1).trim(from: 0, to: 0.27)
            .stroke(.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}
