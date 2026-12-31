import SwiftUI

/// ContentView mounts this both as a loading screen and as a timed overlay.
/// Fade away early only when there's a destination behind the glass.
struct LaunchAnimationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState: AppState?
    @State private var start = Date()
    @State private var settled = false

    private var dismissed: Bool {
        guard settled, let appState else { return false }
        return appState.showServerSetup || appState.showLogin || appState.showMainInterface
    }

    var body: some View {
        TimelineView(.animation(paused: settled)) { clock in
            LaunchFrame(time: settled ? 1.45 : clock.date.timeIntervalSince(start), reduced: reduceMotion)
        }
        .ignoresSafeArea()
        .opacity(dismissed ? 0 : 1)
        .animation(.easeInOut(duration: 0.24), value: dismissed)
        .allowsHitTesting(!dismissed)
        .accessibilityHidden(dismissed)
        .task(id: reduceMotion) {
            start = Date()
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 420 : 1450))
                settled = true
            } catch { return }
        }
    }
}

private struct LaunchFrame: View {
    let time: Double
    let reduced: Bool

    private let gold = Color(red: 229/255, green: 184/255, blue: 92/255)
    private let ivory = Color(red: 1, green: 244/255, blue: 214/255)
    // Resolve the catalog's 1x-only PNG once, including on Retina displays.
    private static let artwork = UIImage(named: "BrandMascotTransparent")
    private var mark: Image {
        Image(uiImage: Self.artwork ?? UIImage()).resizable()
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = min(324, min(size.width, size.height) * 0.82)
            let title = reduced ? ease(0, 0.24) : ease(0.88, 1.28)
            ZStack {
                Color(red: 7/255, green: 10/255, blue: 15/255)
                aperture(side: side, width: size.width)
                    .frame(width: side, height: side)
                    .offset(y: -30)
                    .accessibilityHidden(true)
                Text("Cinera")
                    .font(.system(size: 32, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(.white.opacity(0.96))
                    .blur(radius: reduced ? 0 : 3 * (1 - title))
                    .opacity(title)
                    .offset(y: side * 0.27 + 13 + (reduced ? 0 : 7 * (1 - title)))
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func aperture(side: CGFloat, width: CGFloat) -> some View {
        let lock = reduced ? ease(0, 0.24) : ease(0.81, 0.92)
        return ZStack {
            if !reduced && lock < 1 {
                ForEach(Blade.flight.indices, id: \.self) { index in
                    blade(Blade.flight[index], index: index, side: side, width: width)
                }
                .opacity(1 - lock)
            }
            mark.opacity(lock)
            if !reduced && time > 0.85 && time < 1.35 {
                reflections(side: side)
            }
        }
    }

    private func blade(_ blade: Blade, index: Int, side: CGFloat, width: CGFloat) -> some View {
        let delay = Double(index) * 0.04
        let travel = max(0, 1 - max(0, time - delay) / 0.70)
        let depth = travel * travel
        let tilt = 1 - ease(delay, delay + 0.68)
        let pivot = blade.pivot
        return mark
            .clipShape(blade)
            .rotationEffect(.degrees(blade.roll * tilt), anchor: pivot)
            .rotation3DEffect(.degrees(blade.pitch * tilt), axis: (1, 0, 0), anchor: pivot, perspective: 0.55)
            .rotation3DEffect(.degrees(blade.yaw * tilt), axis: (0, 1, 0), anchor: pivot, perspective: 0.55)
            .scaleEffect(1 + blade.zoom * tilt, anchor: pivot)
            .blur(radius: 2.6 * depth)
            .opacity(ease(delay, delay + 0.09))
            .offset(x: width * blade.distance * depth, y: side * blade.lift * tilt)
    }

    private func reflections(side: CGFloat) -> some View {
        let phase = (time - 0.85) / 0.5
        return ZStack {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: gold.opacity(0.22), location: 0.39),
                .init(color: ivory.opacity(0.52), location: 0.48),
                .init(color: .white, location: 0.50),
                .init(color: ivory.opacity(0.32), location: 0.52),
                .init(color: .clear, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
            .frame(width: side * 0.24, height: side)
            .rotationEffect(.degrees(24))
            .offset(x: side * (phase - 0.5))

            // Catch the upper bevel first, then the bottom return of the C.
            glint(side, x: -0.15, y: -0.217, peak: 0.98)
            glint(side, x: 0.165, y: 0.204, peak: 1.22)
        }
        .frame(width: side, height: side)
        .mask(mark)
        .blendMode(.plusLighter)
    }

    private func glint(_ side: CGFloat, x: CGFloat, y: CGFloat, peak: Double) -> some View {
        RadialGradient(colors: [ivory, gold.opacity(0.6), .clear],
                       center: .center, startRadius: 0, endRadius: side * 0.08)
            .opacity(ease(peak - 0.09, peak) - ease(peak, peak + 0.13))
            .offset(x: side * x, y: side * y)
    }

    private func ease(_ from: Double, _ to: Double) -> Double {
        let t = min(1, max(0, (time - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }
}

/// Clip the original bevels in the artwork's 1024-point coordinate space.
/// Each short terminal facet travels with its neighbor to keep six moving pieces.
private struct Blade: Shape {
    let pivot: UnitPoint
    let distance, lift, zoom, pitch, yaw, roll: Double
    let outline: Path

    func path(in rect: CGRect) -> Path {
        outline.applying(.init(scaleX: rect.width / 1024, y: rect.height / 1024))
    }

    static let flight: [Blade] = [
        Blade(pivot: .init(x: 0.32, y: 0.48), distance: 0.67, lift: -0.18, zoom: 1.25,
              pitch: -36, yaw: 53, roll: -64, outline: Path { p in
            p.move(to: .init(x: 248, y: 434))
            p.addQuadCurve(to: .init(x: 522, y: 395), control: .init(x: 370, y: 350))
            p.addQuadCurve(to: .init(x: 267, y: 637), control: .init(x: 323, y: 431))
            p.addQuadCurve(to: .init(x: 248, y: 434), control: .init(x: 211, y: 548))
        }),
        Blade(pivot: .init(x: 0.34, y: 0.62), distance: 0.77, lift: 0.25, zoom: 0.94,
              pitch: 48, yaw: -32, roll: 76, outline: Path { p in
            p.move(to: .init(x: 270, y: 644))
            p.addQuadCurve(to: .init(x: 438, y: 421), control: .init(x: 302, y: 489))
            p.addQuadCurve(to: .init(x: 426, y: 774), control: .init(x: 311, y: 591))
            p.addQuadCurve(to: .init(x: 270, y: 644), control: .init(x: 317, y: 741))
        }),
        Blade(pivot: .init(x: 0.41, y: 0.33), distance: 0.84, lift: -0.31, zoom: 1.13,
              pitch: 38, yaw: 45, roll: 53, outline: Path { p in
            p.move(to: .init(x: 248, y: 431))
            p.addQuadCurve(to: .init(x: 388, y: 266), control: .init(x: 280, y: 320))
            p.addQuadCurve(to: .init(x: 603, y: 438), control: .init(x: 539, y: 301))
            p.addQuadCurve(to: .init(x: 248, y: 431), control: .init(x: 433, y: 310))
        }),
        Blade(pivot: .init(x: 0.46, y: 0.69), distance: 0.89, lift: 0.31, zoom: 1.31,
              pitch: -42, yaw: -50, roll: -72, outline: Path { p in
            p.move(to: .init(x: 429, y: 777))
            p.addQuadCurve(to: .init(x: 395, y: 504), control: .init(x: 345, y: 643))
            p.addQuadCurve(to: .init(x: 634, y: 762), control: .init(x: 432, y: 704))
            p.addQuadCurve(to: .init(x: 429, y: 777), control: .init(x: 539, y: 813))
        }),
        Blade(pivot: .init(x: 0.57, y: 0.33), distance: 0.98, lift: -0.22, zoom: 0.87,
              pitch: -50, yaw: 37, roll: -58, outline: Path { p in
            p.move(to: .init(x: 392, y: 265))
            p.addQuadCurve(to: .init(x: 758, y: 388), control: .init(x: 628, y: 170))
            p.addLine(to: .init(x: 747, y: 429))
            p.addLine(to: .init(x: 618, y: 482))
            p.addQuadCurve(to: .init(x: 392, y: 265), control: .init(x: 564, y: 310))
        }),
        Blade(pivot: .init(x: 0.59, y: 0.65), distance: 1.09, lift: 0.16, zoom: 1.19,
              pitch: 41, yaw: -48, roll: 68, outline: Path { p in
            p.move(to: .init(x: 421, y: 586))
            p.addQuadCurve(to: .init(x: 659, y: 552), control: .init(x: 550, y: 682))
            p.addLine(to: .init(x: 775, y: 594))
            p.addQuadCurve(to: .init(x: 636, y: 759), control: .init(x: 736, y: 708))
            p.addQuadCurve(to: .init(x: 421, y: 586), control: .init(x: 484, y: 720))
        })
    ]
}

#Preview { LaunchAnimationView() }
