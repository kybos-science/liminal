import SwiftUI
import MapKit
import CoreLocation

// Use the property wrapper explicitly so the standalone Swift compiler needs no macros.
private typealias ViewState<Value> = SwiftUI.State<Value>

@main struct LiminalApp: App {
    var body: some Scene { WindowGroup { Liminal() } }
}

@MainActor final class Origin: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published var location: CLLocation?
    @Published var error: String?
    @Published var locating = false

    func locate() {
        guard !locating else { return }
        error = nil
        locating = true
        manager.delegate = self
        checkPermission()
    }

    private func checkPermission() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        default:
            locating = false
            error = "Allow location in Settings or choose the Barcelona demo."
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if locating && manager.authorizationStatus != .notDetermined { checkPermission() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locating = false
        guard let fix = locations.last, fix.horizontalAccuracy >= 0 else {
            error = "No location fix. Try again outside."
            return
        }
        location = fix
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        locating = false
        self.error = "Unable to locate. Try again outside."
    }
}

struct Liminal: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var drawingLive = false
    @ViewState private var startedDraws = 0
    @ViewState private var completedDraws = 0
    @StateObject private var board = Board()
    @StateObject private var origin = Origin()
    @ViewState private var source = SharedKybos.configuredHost.isEmpty ? Source.replay : Source.shared
    @ViewState private var mode = Selection.dense
    @ViewState private var pointRadius = 500.0
    @ViewState private var walkable = false
    @ViewState private var minutes = 45
    @ViewState private var walk: WalkPlan?
    @ViewState private var planning: String?
    @ViewState private var pendingWalk = false
    private var radius: Double { walkable ? WalkPlanner.radius(minutes: minutes) : pointRadius }
    @ViewState private var route: MKRoute?
    @ViewState private var routeError: String?
    @ViewState private var routing: Task<Void, Never>?
    @ViewState private var camera = MapCameraPosition.automatic

    @ViewState private var demo = false
    @ViewState private var showCloud = true
    private enum Sheet: Identifiable {
        case guide, invite(String), intention
        var id: Int {
            switch self { case .guide: 0; case .invite: 1; case .intention: 2 }
        }
    }
    @ViewState private var sheet: Sheet?
    @ViewState private var sharedHost: String?
    @ViewState private var mapRect: MKMapRect?
    @ViewState private var requested = false
    private let ink = Color(red: 0.035, green: 0.090, blue: 0.107)
    private let mint = Color(red: 0.44, green: 0.94, blue: 0.79)
    private let gold = Color(red: 1, green: 0.75, blue: 0.35)
    private var center: CLLocationCoordinate2D {
        origin.location?.coordinate ?? .init(latitude: 41.38, longitude: 2.17)
    }
    private var hasCenter: Bool { origin.location != nil || demo }
    private var spot: Spot? { board.field?.spot(mode) }
    private var target: CLLocationCoordinate2D? { spot?.destination(from: center, meters: radius) }
    private var pointName: String { board.field?.resolved(mode).rawValue ?? mode.rawValue }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                ZStack {
                    if hasCenter {
                        map
                    } else {
                        RadialGradient(colors: [mint.opacity(0.13), ink], center: .center, startRadius: 0, endRadius: 205)
                        VStack(spacing: 14) {
                            Image(systemName: "location.viewfinder").font(.system(size: 48)).foregroundStyle(mint)
                            if origin.locating {
                                Text("Finding your location…")
                            } else if let error = origin.error {
                                Text(error).multilineTextAlignment(.center)
                                Button("Explore Barcelona demo") { demo = true; resetRoute() }
                                    .buttonStyle(.bordered)
                            }
                        }.padding()
                    }
                    VStack {
                        header
                        Spacer()
                        mapTools
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                ScrollView {
                    controls.padding(.horizontal, 18).padding(.vertical, 14)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(geo.size.height * 0.54, walkable ? (walk == nil ? 340 : 435) : (board.field == nil ? 335 : 430)))
                .background(ink)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .background(ink.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(mint)
        .task {
            guard !requested else { return }
            requested = true
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-demo") {
                demo = true
                walkable = ProcessInfo.processInfo.arguments.contains("-walk")
                source = .replay
                return
            }
            #endif
            if let membership = try? MembershipStore.read(), membership.host == SharedKybos.configuredHost {
                sharedHost = membership.host
                source = .shared
            }
            origin.locate()
        }
        .onChange(of: mode) { resetRoute() }
        .onChange(of: pointRadius) { resetRoute() }
        .onChange(of: minutes) { resetRoute() }
        .onChange(of: walkable) { resetRoute() }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.65), trigger: startedDraws)
        .sensoryFeedback(.success, trigger: completedDraws)
        .onReceive(board.$progress) { progress in
            guard drawingLive, progress == nil else { return }
            drawingLive = false
            if board.field != nil { completedDraws += 1 }
            if case .intention = sheet { sheet = nil }
        }
        .onReceive(board.$field) { field in
            guard pendingWalk, let field else { return }
            pendingWalk = false
            planWalk(field)
        }
        .onChange(of: origin.location) { resetRoute() }
        .onChange(of: source) {
                resetRoute()
                board.clear()
                #if targetEnvironment(simulator)
                if source == .replay, ProcessInfo.processInfo.arguments.contains("-demo") {
                    pendingWalk = walkable
                    board.start(.replay)
                }
                #endif
            }
        .onOpenURL { url in
            if ["liminal://join", "fieldwalk://join"].contains(url.absoluteString) {
                sheet = .invite("")
            } else if url.scheme == "https" {
                sheet = .invite(url.absoluteString)
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .guide: guide
            case .intention:
                intention
                    .presentationDetents([.fraction(0.82), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(ink)
                    .interactiveDismissDisabled(board.busy)
            case .invite(let link):
                InvitationView(link: link, currentHost: sharedHost) { host in
                    sharedHost = host
                    resetRoute()
                    board.clear()
                    source = .shared
                }
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("KYBOS").font(.caption2.monospaced().bold()).tracking(3).foregroundStyle(mint)
                Text("Liminal").font(.system(size: 29, weight: .bold, design: .rounded))
                Text("Explore the improbable.")
                    .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer()
            Menu {
                Picker("Draw source", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { Text($0.rawValue) }
                }
                Divider()
                Button("Invitation…", systemImage: "envelope.open") { sheet = .invite("") }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: source == .bluetooth ? "wave.3.right" : source == .shared ? "server.rack" : "arrow.counterclockwise")
                    Text(source.rawValue).bold()
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.subheadline).padding(.horizontal, 13).frame(height: 40)
                    .background(ink.opacity(0.95), in: Capsule())
                    .overlay(Capsule().stroke(mint.opacity(0.38)))
            }.disabled(board.busy).accessibilityLabel("Draw source, " + source.rawValue)
            Button { sheet = .guide } label: {
                Image(systemName: "info.circle").font(.title2).frame(width: 40, height: 44)
            }.accessibilityLabel("Field guide")
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 12)
        .background(LinearGradient(colors: [ink, ink.opacity(0)], startPoint: .top, endPoint: .bottom))
    }

    private var mapTools: some View {
        HStack(spacing: 8) {
            if hasCenter {
                Text(origin.location == nil ? "Barcelona demo" : String(format: "%.4f°  %.4f°", center.latitude, center.longitude))
                    .font(.caption.monospaced().bold()).padding(.horizontal, 12).frame(height: 34)
                    .background(ink.opacity(0.92), in: Capsule())
            }
            Spacer()
            if board.field != nil && walk == nil {
                Button { showCloud.toggle() } label: {
                    Image(systemName: "circle.grid.3x3.fill").foregroundStyle(showCloud ? mint : .white)
                        .frame(width: 44, height: 44).background(ink, in: Circle())
                }.accessibilityLabel(showCloud ? "Hide point cloud" : "Show point cloud")
            }
            if walk == nil {
            Button { origin.locate() } label: {
                Group {
                    if origin.locating { ProgressView() } else { Image(systemName: "location.fill") }
                }.frame(width: 44, height: 44).background(ink, in: Circle())
            }.disabled(origin.locating || board.busy || planning != nil).accessibilityLabel("Refresh my location")
            }
        }.padding(14).padding(.bottom, 14)
    }

    private var map: some View {
        Map(position: $camera, interactionModes: [.zoom, .pan]) {
            if walk == nil {
                MapCircle(center: center, radius: radius)
                .foregroundStyle(mint.opacity(0.07)).stroke(mint, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                MapCircle(center: center, radius: radius * 0.5).foregroundStyle(.clear).stroke(mint.opacity(0.45), lineWidth: 1)
            }
            Annotation("Start", coordinate: center) {
                Circle().fill(mint).frame(width: 12, height: 12).padding(5)
                    .background(ink, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
            }.annotationTitles(.hidden)
            if let walk {
                MapPolyline(walk.outbound.polyline).stroke(gold, lineWidth: 6)
                MapPolyline(walk.inbound.polyline).stroke(mint, style: StrokeStyle(lineWidth: 3, dash: [7, 5]))
                Marker(walk.name, systemImage: "figure.walk", coordinate: walk.destination).tint(gold)
            } else if !walkable, let target {
                Marker(pointName, systemImage: mode.symbol, coordinate: target).tint(gold)
            }
            if let route { MapPolyline(route.polyline).stroke(gold, lineWidth: 5) }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .continuous) { mapRect = $0.rect }
        .overlay {
            if walk == nil, showCloud, let field = board.field, let mapRect, route == nil {
                cloud(field, rect: mapRect).allowsHitTesting(false)
            }
        }
    }

    private func cloud(_ field: Field, rect: MKMapRect) -> some View {
        Canvas { context, size in
            guard rect.width > 0, rect.height > 0 else { return }
            let start = MKMapPoint(center)
            let scale = size.width / rect.width
            let r = radius * MKMapPointsPerMeterAtLatitude(center.latitude) * scale
            var dx = start.x - rect.midX
            dx -= (dx / MKMapSize.world.width).rounded() * MKMapSize.world.width
            context.translateBy(x: size.width / 2 + dx * scale, y: (start.y - rect.minY) * size.height / rect.height)
            var dots = Path()
            for p in field.points {
                let x = r * p.fraction * sin(p.angle), y = -r * p.fraction * cos(p.angle)
                dots.addEllipse(in: CGRect(x: x-0.8, y: y-0.8, width: 1.6, height: 1.6))
            }
            context.fill(dots, with: .color(mint.opacity(0.68)))
        }
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Exploration", selection: $walkable) {
                Text("Point").tag(false)
                Text("Walkable").tag(true)
            }.pickerStyle(.segmented).disabled(board.busy)
            HStack(spacing: 6) {
                ForEach(Selection.allCases, id: \.self) { item in
                    Button { mode = item } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.symbol).font(.title3).frame(height: 23)
                            Text(item.rawValue).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity).frame(height: 68)
                        .foregroundStyle(mode == item ? ink : .white)
                        .background(mode == item ? mint : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                    }.accessibilityAddTraits(mode == item ? .isSelected : [])
                }
            }
            .disabled(board.busy)
            if walkable {
                HStack {
                    Label("Round trip", systemImage: "clock").font(.subheadline)
                    Spacer()
                    Text("\(minutes) min").font(.headline.monospacedDigit()).foregroundStyle(mint)
                    Stepper("Minutes", value: $minutes, in: 15...180, step: 5)
                        .labelsHidden().disabled(board.busy)
                }
            } else {
                HStack {
                Text("RADIUS").font(.caption2.monospaced().bold()).tracking(1).foregroundStyle(.secondary)
                Picker("Radius", selection: $pointRadius) {
                    ForEach([250.0, 500, 1000, 3000], id: \.self) { value in
                        Text(value >= 1000 ? "\(Int(value/1000)) km" : "\(Int(value)) m")
                    }
                }.pickerStyle(.segmented)
            }
            }
            if source == .shared, sharedHost != nil, board.field == nil {
                Label("Shared Kybos", systemImage: "person.2.fill").font(.footnote).foregroundStyle(mint)
            }
            if let error = board.error { Text(error).font(.subheadline).foregroundStyle(gold) }
            if hasCenter, let error = origin.error { Text(error).font(.footnote).foregroundStyle(gold) }
            if source == .shared && sharedHost == nil {
                Button("Accept an invitation") { sheet = .invite("") }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(mint).foregroundStyle(ink)
                Text("Choose Replay in the Shared menu to try Liminal without an invitation.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if walkable, !board.busy {
                walkControls
            } else if let field = board.field, let spot, let target {
                result(field, spot, target)
            } else if let progress = board.progress {
                HStack {
                    ProgressView()
                    Text(progress).font(.subheadline.monospacedDigit())
                    Spacer()
                    Button("Cancel") { board.stop() }
                }.frame(height: 52)
            } else {
                Text(mode.hint).font(.subheadline).foregroundStyle(.secondary)
            }
            if !board.busy && !walkable && (source != .shared || sharedHost != nil) {
                Button {
                    prepareDraw()
                } label: {
                    HStack {
                        Image(systemName: source == .replay ? "arrow.counterclockwise" : "location.north.fill")
                        Text(source == .replay ? "Replay draw" : "Prepare to draw")
                        Spacer()
                        Image(systemName: "arrow.right")
                    }.font(.headline).padding(.horizontal, 20).frame(height: 52)
                        .foregroundStyle(ink).background(gold, in: RoundedRectangle(cornerRadius: 18))
                }.disabled(!hasCenter || origin.locating).opacity(hasCenter && !origin.locating ? 1 : 0.45)
                if board.field == nil {
                    Text(source == .bluetooth ? "Hold the Kybos button for 3 seconds to connect." :
                            source == .replay ? "Recorded data · Same point cloud every time" : "Your iPhone picks a destination near you. Kybos only supplies random numbers.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func result(_ field: Field, _ spot: Spot, _ target: CLLocationCoordinate2D) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(mode == .power ? "Power · " + pointName : pointName).foregroundStyle(gold).minimumScaleFactor(0.7)
                Spacer()
                Text("\(Int((spot.fraction * radius).rounded())) m · \(Int((spot.angle * 180 / .pi).rounded()) % 360)°")
                    .monospacedDigit()
            }.font(.title2.bold())
            Text(field.source + " · " + (spot.count.map { "\($0) in sector, 16 expected" } ?? "One random point"))
                .font(.footnote).foregroundStyle(.secondary)
            Text(String(format: "%.5f, %.5f", target.latitude, target.longitude))
                .font(.footnote.monospaced()).textSelection(.enabled)
            if let route {
                Text("Walk · \(Int(route.distance.rounded())) m · \(Int(ceil(route.expectedTravelTime / 60))) min one way").bold()
                Text("The route may end short of the target. Stay on public paths.").font(.caption)
            } else {
                Button(routing == nil ? "Preview walking route" : "Finding route…") { preview(target) }
                    .font(.subheadline.bold()).disabled(routing != nil)
                Text("Shares both points with Apple Maps. Check public access.").font(.caption).foregroundStyle(.secondary)
                if let routeError { Text(routeError).font(.footnote).foregroundStyle(gold) }
            }
        }
    }

    private func prepareDraw() {
        if source == .replay { beginDraw() }
        else { sheet = .intention }
    }

    private func beginDraw() {
        guard hasCenter, !origin.locating, !board.busy else { return }
        resetRoute()
        pendingWalk = walkable
        if source != .replay {
            drawingLive = true
            startedDraws += 1
        }
        board.start(source)
    }

    private var intention: some View {
        ScrollView {
            VStack(spacing: 20) {
                FocusLight(mint: mint, gold: gold, reduceMotion: reduceMotion)
                    .frame(width: 108, height: 108)
                    .scaleEffect(board.busy && !reduceMotion ? 1.15 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.8), value: board.busy)
                    .padding(.vertical, 6)
                if let progress = board.progress {
                    Text("Hold that thought.")
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text("Picture it as clearly as you can. Keep it in mind as the points take shape.")
                        .font(.title3)
                    HStack(spacing: 12) {
                        ProgressView().tint(mint)
                        Text(progress).monospacedDigit()
                    }.foregroundStyle(mint).padding(.vertical, 24)
                    Button("Cancel draw") {
                        pendingWalk = false
                        board.stop()
                    }.foregroundStyle(.secondary)
                } else {
                    Text("Hold a thought.")
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text("Take a breath. Picture something you’d like to encounter.")
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 13) {
                        Text("TRY ONE OF THESE").font(.caption.monospaced().bold()).tracking(1).foregroundStyle(mint)
                        Label("A splash of yellow", systemImage: "sun.max")
                        Label("A place that feels quiet", systemImage: "leaf")
                        Label("Something I’ve walked past a hundred times", systemImage: "eye")
                    }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                    Text("When the image feels clear, start the draw and hold it in mind.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button(action: beginDraw) {
                        Label("Generate my point", systemImage: "location.north.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(ink).background(gold, in: RoundedRectangle(cornerRadius: 18))
                    }.disabled(!hasCenter || origin.locating)
                    Button("Cancel") { sheet = nil }.foregroundStyle(.secondary)
                }
            }.multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 22).padding(.vertical, 30)
        }
    }

    private var guide: some View {
        NavigationStack {
            List {
                Section("Point types") {
                    ForEach(Selection.allCases, id: \.self) { option in
                        Label {
                            VStack(alignment: .leading) {
                                Text(option.rawValue).bold()
                                Text(option.hint).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: option.symbol).foregroundStyle(mint) }
                    }
                }
                Section("How Power chooses") {
                    Text("Each area averages 16 points. Imagine the busiest has 25 and the quietest has 5. That’s 9 extra points versus 11 missing, so the Void wins. A tie goes to the Attractor.")
                    Text("Walkable tries the most unusual areas first and looks for a route that fits your time.")
                }
                Section("Walkable") {
                    Text("Choose the time you have to get there and back. Your draw steers a search for nearby places. Apple Maps estimates each leg separately. We add 20% to walking time and reserve five minutes to look around.")
                    Text("Apple Maps receives coordinates for place searches and directions. Kybos receives no coordinates. Estimates depend on pace and access. Check crossings, opening hours and the return route before leaving.")
                    Text("Change the time or point type and search again with the same draw. The gold line goes out and the dashed mint line comes back. Keep your start fixed to navigate back.")
                }
                Section("Your walk") {
                    Text("Each draw places 2,048 points in 128 equal-area sectors. Switch modes to compare the same draw. Clusters occur naturally.")
                    Text("The location arrow updates your start. The grid button hides or shows the cloud. The radius is straight-line distance.")
                    Text("Open the source menu and choose Invitation to accept a friend’s link. After you accept, Shared becomes your default source on this iPhone.")
                    Text("Use the source menu to choose Bluetooth, Shared or the recorded demo. Rev B connects to the first Kybos nearby.")
                    Text("Skip unsafe or inaccessible places. Map coordinates are not checked for public access.")
                }
            }.navigationTitle("Kybos Liminal").toolbar { Button("Done") { sheet = nil } }
        }
    }
    private func resetRoute() {
        pendingWalk = false
        walk = nil
        planning = nil
        routing?.cancel()
        routing = nil
        route = nil
        routeError = nil
        camera = .automatic
    }

    @ViewBuilder private var walkControls: some View {
        if let walk {
            VStack(alignment: .leading, spacing: 7) {
                Text(walk.name).font(.title3.bold()).foregroundStyle(gold)
                Text("\(walk.totalMinutes) of \(minutes) min · \(walk.distance / 1000, specifier: "%.1f") km round trip")
                    .font(.subheadline.bold()).monospacedDigit()
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Rectangle().fill(gold).frame(width: geo.size.width * walk.outbound.expectedTravelTime / Double(minutes * 60))
                        Rectangle().fill(mint).frame(width: geo.size.width * walk.inbound.expectedTravelTime / Double(minutes * 60))
                        Rectangle().fill(.white.opacity(0.2))
                    }.clipShape(Capsule())
                }.frame(height: 6)
                HStack {
                    Text("\(Int(ceil(walk.outbound.expectedTravelTime / 60))) min out").foregroundStyle(gold)
                    Text("\(Int(ceil(walk.inbound.expectedTravelTime / 60))) min back").foregroundStyle(mint)
                    Spacer()
                    Text("\(minutes - walk.totalMinutes) min extra")
                }.font(.caption.bold())
                Text("Includes a 5 min stop and 20% walking margin. Check access and allow for your pace.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Walk there") { directions(to: walk.destination, name: walk.name) }
                    Button("Back to start") { directions(to: center, name: "Liminal start") }
                }.buttonStyle(.bordered).font(.subheadline)
                Text("Apple Maps uses your current location for directions.").font(.caption2).foregroundStyle(.secondary)
            }
        } else if let planning {
            HStack {
                ProgressView()
                Text(planning).font(.subheadline)
                Spacer()
                Button("Cancel") { resetRoute() }
            }.frame(minHeight: 52)
        } else {
            if let routeError { Text(routeError).foregroundStyle(gold).font(.subheadline) }
            if mode == .power { Text(mode.hint).font(.footnote).foregroundStyle(.secondary) }
            Text("Apple Maps uses your location to estimate the walk there and back.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if planning == nil {
            Button {
                if let field = board.field, walk == nil {
                    resetRoute()
                    planWalk(field)
                } else {
                    prepareDraw()
                }
            } label: {
                Label((walk == nil && board.field != nil) || source == .replay ? "Find a walk" : "Prepare to draw", systemImage: "figure.walk")
                    .font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                    .foregroundStyle(ink).background(gold, in: RoundedRectangle(cornerRadius: 16))
            }.disabled(!hasCenter || origin.locating).opacity(hasCenter && !origin.locating ? 1 : 0.45)
            if let field = board.field {
                HStack {
                    Text(field.source).foregroundStyle(.secondary)
                    Spacer()
                    if walk == nil { Button("Discard draw") { resetRoute(); board.clear() } }
                }.font(.caption)
            } else if source == .bluetooth {
                Text("Hold the Kybos button for 3 seconds to connect.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func directions(to coordinate: CLLocationCoordinate2D, name: String) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }

    private func planWalk(_ field: Field) {
        let start = center, selection = mode, budget = minutes
        planning = "Finding places…"
        routing = Task { @MainActor in
            do {
                let plan = try await WalkPlanner.plan(field: field, selection: selection, origin: start, minutes: budget) { text in
                    if !Task.isCancelled { planning = text }
                }
                try Task.checkCancellation()
                walk = plan
                let bounds = plan.outbound.polyline.boundingMapRect.union(plan.inbound.polyline.boundingMapRect)
                let side = max(bounds.width, bounds.height) * 1.8
                camera = .rect(MKMapRect(x: bounds.midX - side/2, y: bounds.midY - side/2, width: side, height: side))
            } catch {
                guard !Task.isCancelled else { return }
                routeError = error.localizedDescription
            }
            planning = nil
            routing = nil
        }
    }

    private func preview(_ target: CLLocationCoordinate2D) {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: center))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target))
        request.transportType = .walking
        routeError = nil
        routing = Task {
            let response = try? await MKDirections(request: request).calculate()
            guard !Task.isCancelled else { return }
            route = response?.routes.first
            if route == nil { routeError = "No walking route available. Try another point." }
            camera = .automatic
            routing = nil
        }
    }
}

private struct FocusLight: View {
    let mint: Color
    let gold: Color
    let reduceMotion: Bool
    @ViewState private var expanded = false

    var body: some View {
        ZStack {
            Circle().stroke(mint.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [1, 5]))
            Circle().stroke(mint.opacity(0.3)).padding(12)
            ForEach([-1, 1], id: \.self) { side in
                Circle().stroke(mint.opacity(0.7), lineWidth: 1)
                    .frame(width: 56, height: 56)
                    .offset(x: CGFloat(side) * (expanded ? 18 : 3))
            }
            Circle().fill(RadialGradient(colors: [gold.opacity(0.5), .clear],
                                         center: .center, startRadius: 2, endRadius: 36))
                .scaleEffect(expanded ? 1.25 : 0.7)
            Circle().fill(gold).frame(width: 13, height: 13)
        }
        .accessibilityHidden(true)
        .onAppear { expanded = !reduceMotion }
        .onChange(of: reduceMotion) { expanded = !reduceMotion }
        .animation(reduceMotion ? nil : .easeInOut(duration: 3.5).repeatForever(autoreverses: true), value: expanded)
    }
}
