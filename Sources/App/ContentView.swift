import simd
import SwiftUI
import AstroCore

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: RemoveAdsStore
    @EnvironmentObject var lang: AppLanguage

    var body: some View {
        ZStack {
            SolarSceneView(model: model)
                .ignoresSafeArea()
            if !model.viewing {
                VStack(spacing: 10) {
                    TopBar().fitWidth()
                    if store.premiumNoticeVisible { PremiumBanner() }
                    Spacer()
                    if model.showInfo, let ufo = model.selectedUFO {
                        UFOInfoCard(entity: ufo)
                    } else if model.showInfo, let info = model.info {
                        InfoCard(info: info)
                    }
                    TimeBar().fitWidth().padding(.horizontal, 4)   // a little more room near the bottom corners
                }
                // Inside the safe area, plus a margin that clears the rounded corners. The bars never
                // overflow sideways: if their natural width does not fit (Display Zoom, SE, large text)
                // they are scaled down as a whole instead of spilling past both edges.
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .id(lang.code)
                .transition(.opacity)
            }
            if model.sleepMessageVisible {
                VStack {
                    SleepMessageBanner { model.dismissSleepMessage() }
                        .padding(.top, 160)
                    Spacer()
                }
                .transition(.opacity)
                .zIndex(1)
            }
            if model.arrivalNameVisible, !model.arrivalName.isEmpty, !model.ufoViewing {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.viewing {
                        Color.clear.frame(height: 62)
                    }
                    Text(model.arrivalName)
                        .font(.subheadline.weight(.light))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .shadow(color: .black.opacity(0.55), radius: 6, y: 1)
                        .padding(.top, model.viewing ? 14 : 0)
                        .padding(.horizontal, 22)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
                .transition(.opacity)
                .zIndex(2)
                .accessibilityHidden(true)
            }
            if model.ufoViewing {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            model.exitUFOView()
                        } label: {
                            Label(L("ufo.view.exit"), systemImage: "xmark")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .background(.ultraThinMaterial, in: Capsule())
                        .accessibilityLabel(L("ufo.view.exit"))
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 22)
                    Spacer()
                }
                .zIndex(3)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.viewing)
        .animation(.easeInOut(duration: 0.6), value: model.sleepMessageVisible)
        .animation(.easeInOut(duration: 0.8), value: model.arrivalNameVisible)
        #if os(iOS)
        .statusBarHidden(model.viewing)
        #endif
        .persistentSystemOverlays(model.viewing ? .hidden : .automatic)
        .background(Color.black)
        .preferredColorScheme(.dark)
        #if os(visionOS)
        .modifier(ImmersiveShotOpener())
        #endif
        .sheet(isPresented: $model.showPicker) { BodyPicker().environmentObject(model).appLanguage(lang).id(lang.code) }
        .sheet(isPresented: $model.showSettings) {
            SettingsView().environmentObject(model).environmentObject(store).environmentObject(SleepTimer.shared)
                .appLanguage(lang).id(lang.code)
        }
        .fullScreenCover(isPresented: $model.showGalaxy) {
            GalaxyScreen().environmentObject(model).appLanguage(lang).id(lang.code)
        }
    }
}


struct SleepMessageBanner: View {
    var onDismiss: () -> Void
    var body: some View {
        Text(L("sleep.started", L("sleep.duration", Fmt.number(Double(SleepTimer.shared.durationMinutes), digits: 0))))
            .font(.body)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: 420)
            .glass()
            .contentShape(Rectangle())
            .padding(.horizontal, 28)
            .onTapGesture(perform: onDismiss)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityAction(named: L("common.close"), onDismiss)
    }
}

struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.5))
    }
}
extension View { func glass() -> some View { modifier(GlassCapsule()) } }

/// Lays a bar out at the full available width when its natural (minimum) width fits; otherwise
/// shows it at its natural width scaled down to fit, so nothing is ever clipped by the screen edges.
struct FitWidth: ViewModifier {
    @State private var natural: CGFloat = 0
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let avail = geo.size.width
            let needsScale = natural > avail + 0.5 && natural > 0
            Group {
                if needsScale {
                    content.fixedSize()
                        .scaleEffect(avail / natural, anchor: .center)
                        .frame(width: avail, height: geo.size.height)
                } else {
                    content.frame(width: avail, height: geo.size.height)
                }
            }
        }
        .frame(height: max(natural > 0 ? measuredHeight : 0, 1))
        .background(
            content.fixedSize().hidden()
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { natural = g.size.width; measuredHeight = g.size.height }
                        .onChange(of: g.size) { _, v in natural = v.width; measuredHeight = v.height }
                })
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
    @State private var measuredHeight: CGFloat = 44
}
extension View { func fitWidth() -> some View { modifier(FitWidth()) } }

struct TopBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                if model.isLive {
                    HStack(spacing: 6) {
                        Circle().fill(Color.red).frame(width: 7, height: 7)
                        Text(L("time.live")).font(.caption2.weight(.bold)).foregroundStyle(Color.red)
                    }
                }
                Text(model.dateText.isEmpty ? " \n " : model.dateText)
                    .font(.caption.monospacedDigit()).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .glass()
            .layoutPriority(2)
            Spacer(minLength: 2)
            // Sleep | orbit-display | tour | galaxy | settings. Sleep sits immediately
            // leading of the orbit (Saturn/tornado) button. Tight spacing so small phones fit.
            HStack(spacing: 1) {
                IconButton(system: "moon.zzz", label: L("sleep.mode"), embedded: true) {
                    model.showOrbitMenu = false
                    model.startSleepMode()
                }
                ModeToggle(embedded: true)
                Rectangle().fill(Color.white.opacity(0.25)).frame(width: 1, height: 22).padding(.horizontal, 2)
                Button { model.startTour() } label: {
                    RocketGlyph().frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .accessibilityLabel(L("tour.start"))
                #if os(visionOS)
                ImmersiveToggle()
                #endif
                IconButton(system: "hurricane", label: L("galaxy.title"), embedded: true) { model.showOrbitMenu = false; model.showGalaxy = true }
                IconButton(system: "gearshape", label: L("settings.title"), embedded: true) { model.showOrbitMenu = false; model.showSettings = true }
            }
            .padding(3)
            .glass()
            .layoutPriority(1)
        }
        .padding(.top, 6)
        .zIndex(10)
        if model.showOrbitMenu {
            // Leading-aligned inside the already padded top bar so the menu stays
            // within the safe-area margins on every iPhone (SE through Pro Max),
            // iPad, LTR and Hebrew RTL — never clipped off the left (or leading) edge.
            OrbitDisplayMenu()
                .environmentObject(model)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                .zIndex(20)
        }
        } // VStack
    }
}

/// Tornado button: a compact popover to pick the orbit display (helical galactic trails
/// or Sun-centred ellipses). The button icon (tornado / Saturn) and highlight follow the choice.
struct ModeToggle: View {
    @EnvironmentObject var model: AppModel
    var embedded = false

    var body: some View {
        let display = model.orbitDisplay
        let btn = Button { model.showOrbitMenu.toggle() } label: {
            Group {
                switch display {
                case .helix:
                    Image(systemName: "tornado").font(.system(size: 16, weight: .regular))
                case .solar:
                    SaturnGlyph(ring: Color.black.opacity(0.9))
                case .none:
                    Image(systemName: "circle.slash").font(.system(size: 16, weight: .regular))
                }
            }
            .frame(width: 36, height: 34)
            .foregroundStyle(Color.black)
            .background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .accessibilityLabel(L("frame.orbitDisplay"))
        .accessibilityValue(L(display.titleKey))
        if embedded { btn } else { btn.padding(3).glass() }
    }
}

struct OrbitDisplayMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.helix, "tornado", L("frame.helix"))
            row(.solar, nil, L("frame.solarOrbit"))
            row(.none, "circle.slash", L("frame.noOrbit"))
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass()
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .accessibilityLabel(L("frame.orbitDisplay"))
    }

    private func row(_ display: OrbitDisplay, _ icon: String?, _ title: String) -> some View {
        let on = model.orbitDisplay == display
        return Button { model.setOrbitDisplay(display) } label: {
            HStack(spacing: 10) {
                Group {
                    if let icon {
                        Image(systemName: icon).font(.system(size: 15, weight: .regular))
                    } else {
                        SaturnGlyph(ring: Color.primary).frame(width: 18, height: 16)
                    }
                }
                .frame(width: 22)
                Text(title).font(.body).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Small Saturn drawing (SF Symbols has none): planet disc with a tilted ring.
struct SaturnGlyph: View {
    var ring: Color = Color.white.opacity(0.9)
    var body: some View {
        ZStack {
            Ellipse().stroke(ring, lineWidth: 1.5)
                .frame(width: 26, height: 8).rotationEffect(.degrees(-22))
            Circle().fill(Color(red: 0.93, green: 0.82, blue: 0.6)).frame(width: 12, height: 12)
            // front half of the ring over the disc
            Ellipse().trim(from: 0, to: 0.5).stroke(ring, lineWidth: 1.5)
                .frame(width: 26, height: 8).rotationEffect(.degrees(-22))
        }
    }
}

/// Thin-line rocket for the tour button (SF Symbols has none), tilted to fly up and to the right.
struct RocketGlyph: View {
    var color: Color = .white
    var body: some View {
        Canvas { ctx, size in
            let u = min(size.width, size.height) / 24
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * u, y: y * u) }
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: .degrees(45))
            ctx.translateBy(x: -12 * u, y: -12 * u)
            var body = Path()
            body.move(to: p(12, 2.5))
            body.addCurve(to: p(15.5, 12), control1: p(14.6, 4.6), control2: p(15.5, 8))
            body.addLine(to: p(15.5, 16.5)); body.addLine(to: p(8.5, 16.5)); body.addLine(to: p(8.5, 12))
            body.addCurve(to: p(12, 2.5), control1: p(8.5, 8), control2: p(9.4, 4.6))
            body.closeSubpath()
            var fins = Path()
            fins.move(to: p(8.5, 12.5)); fins.addLine(to: p(5.5, 16)); fins.addLine(to: p(5.5, 18.5)); fins.addLine(to: p(8.5, 16.5))
            fins.move(to: p(15.5, 12.5)); fins.addLine(to: p(18.5, 16)); fins.addLine(to: p(18.5, 18.5)); fins.addLine(to: p(15.5, 16.5))
            var flame = Path()
            flame.move(to: p(10.5, 18.5)); flame.addLine(to: p(10.5, 20.5))
            flame.move(to: p(12, 18.5)); flame.addLine(to: p(12, 22))
            flame.move(to: p(13.5, 18.5)); flame.addLine(to: p(13.5, 20.5))
            let style = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            ctx.stroke(body, with: .color(color), style: style)
            ctx.stroke(fins, with: .color(color), style: style)
            ctx.stroke(flame, with: .color(color.opacity(0.8)), style: style)
            ctx.stroke(Path(ellipseIn: CGRect(x: 10.4 * u, y: 7.6 * u, width: 3.2 * u, height: 3.2 * u)), with: .color(color), style: style)
        }
        .frame(width: 22, height: 22)
    }
}

struct IconButton: View {
    let system: String
    let label: String
    var embedded = false
    let action: () -> Void
    var body: some View {
        let b = Button(action: action) {
            Image(systemName: system).font(.system(size: 17, weight: embedded ? .regular : .semibold))
                .frame(width: embedded ? 34 : 40, height: embedded ? 34 : 40)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(label)
        if embedded { b } else { b.glass() }
    }
}

struct TimeBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.showPicker = true } label: {
                Image(systemName: "globe.americas")
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("bodyPickerButton")
            .accessibilityLabel(L("picker.title"))
            .accessibilityValue(model.focus.localizedName)
            .layoutPriority(2)
            .foregroundStyle(.white)
            .glass()
            Spacer(minLength: 2)
            HStack(spacing: 2) {
                ctl("backward.fill", L("time.slower")) { model.slower() }
                Button { model.goLive() } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 7, height: 7)
                        Text(L("time.live"))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.red)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Color.white.opacity(model.isLive ? 0.08 : 0.16), in: Capsule())
                }
                .accessibilityLabel(L("time.now"))
                .accessibilityAddTraits(model.isLive ? .isSelected : [])
                ctl("forward.fill", L("time.faster")) { model.faster() }
                // Pause/play lives on the speed label so the LIVE button can take the old pause slot
                // without overflowing the bar.
                Button { model.togglePause() } label: {
                    HStack(spacing: 3) {
                        if model.paused {
                            Image(systemName: "play.fill").font(.system(size: 10, weight: .semibold))
                        }
                        Text(SpeedSteps.label(model.rate))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .frame(minWidth: 44)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.trailing, 8)
                    .foregroundStyle(.white)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(model.paused ? L("time.play") : L("time.pause"))
            }
            .glass()
            Spacer(minLength: 2)
            Button { model.viewing = true } label: {
                Image(systemName: "eye")
                    .font(.system(size: 18, weight: .regular))
                    .frame(width: 44, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L("view.mode"))
            .layoutPriority(2)
            .foregroundStyle(.white)
            .glass()
        }
        .environment(\.layoutDirection, .leftToRight)   // time arrows keep their physical meaning in RTL
    }

    private func ctl(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 16, weight: .semibold)).frame(width: 38, height: 44)
        }
        .foregroundStyle(.white)
        .accessibilityLabel(label)
    }
}

struct InfoCard: View {
    @EnvironmentObject var model: AppModel
    let info: BodyInfo

    var body: some View {
        let b = Catalog.body(info.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(info.id.localizedName).font(.title3.weight(.bold))
                Text(b.kind.localizedName).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { withAnimation { model.showInfo = false } } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .accessibilityLabel(L("common.close"))
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                row(L("info.radius"), L("unit.km", Fmt.number(b.radiusKm)))
                if info.id != .sun { row(L("info.distanceSun"), Fmt.distance(km: info.distanceSunKm)) }
                if info.id != .earth {
                    row(L("info.distanceEarth"), Fmt.distance(km: info.distanceEarthKm) + "  ·  " + Fmt.lightTime(km: info.distanceEarthKm))
                }
                if let p = info.periodDays { row(L("info.period"), Fmt.duration(days: p)) }
                if info.id != .sun { row(L("info.orbitalSpeed"), L("unit.kms", Fmt.number(info.orbitalSpeed, digits: 1))) }
                row(L("info.galacticSpeed"), L("unit.kms", Fmt.number(info.galacticSpeed, digits: 1)))
            }
            .font(.footnote)
            if model.mode == .galactic {
                Text(L("info.galacticNote", Fmt.number(GalacticMotion.speed, digits: 0)))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: 520)
        .glass()
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).monospacedDigit()
        }
    }
}


struct UFOInfoCard: View {
    @EnvironmentObject var model: AppModel
    let entity: UFOEntity

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(entity.localizedName).font(.title3.weight(.bold))
                Spacer()
                Button { withAnimation { model.showInfo = false } } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .accessibilityLabel(L("common.close"))
            }
            section(L("ufo.info.what"), L("ufo.info.\(entity.infoKey).what"))
            section(L("ufo.info.reported"), L("ufo.info.\(entity.infoKey).reported"))
            section(L("ufo.info.official"), L("ufo.info.\(entity.infoKey).official"))
            if entity.canRide, !model.ufoViewing {
                Button {
                    model.enterUFOView()
                } label: {
                    Label(L("ufo.view.enter"), systemImage: "viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(L("ufo.view.enter"))
            }
        }
        .padding(14)
        .frame(maxWidth: 520)
        .glass()
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(body).font(.footnote).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PremiumBanner: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: RemoveAdsStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(.yellow)
            Text(L("ads.banner")).font(.footnote).lineLimit(2)
            Spacer()
            Button(L("ads.learnMore")) { model.showSettings = true; store.dismissPremiumNotice() }
                .font(.footnote.weight(.semibold))
            Button { store.dismissPremiumNotice() } label: { Image(systemName: "xmark") }
                .accessibilityLabel(L("common.close"))
        }
        .padding(12)
        .glass()
    }
}
