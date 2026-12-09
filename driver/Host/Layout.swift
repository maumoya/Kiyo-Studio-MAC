// Layout: let the user ARRANGE the app — drag to reorder tabs, rename them, and pin up to 10
// most-used features onto the screen for one-click reach. Stable ids keep the main-tab switch
// working after a rename; display names and order live here and persist in UserDefaults.
import SwiftUI
import UniformTypeIdentifiers

/// A feature pinned to the screen. `id` carries its kind as a prefix: "tab:<TABID>" or "sw:<switch>".
struct Pin: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var icon: String
}

/// What the layout editor can change. Backward-compatible: unknown keys are ignored and missing
/// tabs are reconciled against the canonical list, so old installs open fine.
private struct LayoutState: Codable {
    var tabOrder: [String] = LayoutModel.defaultTabs
    var tabNames: [String: String] = [:]
    var pins: [Pin] = []
    var subOrder: [String: [String]] = [:]            // tab id → custom order of its area ids
    var subNames: [String: [String: String]] = [:]    // tab id → (area id → custom name)
    var seeded = false                                 // default pins added once (old installs too)

    init() {}
    // Decode each field with a fallback, so an older saved layout (no sub-tab fields) still loads
    // its tabs and pins instead of being thrown away whole.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tabOrder = (try? c.decodeIfPresent([String].self, forKey: .tabOrder)) ?? nil ?? LayoutModel.defaultTabs
        tabNames = (try? c.decodeIfPresent([String: String].self, forKey: .tabNames)) ?? nil ?? [:]
        pins = (try? c.decodeIfPresent([Pin].self, forKey: .pins)) ?? nil ?? []
        subOrder = (try? c.decodeIfPresent([String: [String]].self, forKey: .subOrder)) ?? nil ?? [:]
        subNames = (try? c.decodeIfPresent([String: [String: String]].self, forKey: .subNames)) ?? nil ?? [:]
        seeded = (try? c.decodeIfPresent(Bool.self, forKey: .seeded)) ?? nil ?? false
    }
}

final class LayoutModel: ObservableObject {
    static let defaultTabs = ["CAMERA", "EFFECTS", "STYLE", "COACH", "CHECK", "APP"]
    static let pinCap = 10
    /// The quick-access features every install starts with. They are ordinary pins: unpin any of them.
    static let defaultPins: [Pin] = [
        Pin(id: "sw:MIRROR", label: "MIRROR", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right"),
        Pin(id: "sw:EYE CONTACT", label: "EYE CONTACT", icon: "eye"),
        Pin(id: "sw:FOLLOW ME", label: "FOLLOW ME", icon: "person.crop.square.badge.camera"),
        Pin(id: "sw:BLUR", label: "BLUR", icon: "aqi.medium"),
        Pin(id: "sw:SCREEN COACH", label: "SCREEN COACH", icon: "graduationcap"),
    ]
    private static let key = "kiyo.layout.v1"
    /// One layout for the whole app: Studio draws the pins, the menu-bar right-click lists them.
    static let shared = LayoutModel()

    @Published var tabOrder: [String] = LayoutModel.defaultTabs
    @Published var tabNames: [String: String] = [:]
    @Published var pins: [Pin] = []
    @Published var subOrder: [String: [String]] = [:]
    @Published var subNames: [String: [String: String]] = [:]
    @Published var editing = false      // not persisted: the ARRANGE mode toggle

    init() {
        var seeded = false
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(LayoutState.self, from: data) {
            // Reconcile order against the canonical list: keep known tabs in the saved order,
            // then append any tabs this build added that the saved layout never saw.
            var order = s.tabOrder.filter { Self.defaultTabs.contains($0) }
            for t in Self.defaultTabs where !order.contains(t) { order.append(t) }
            tabOrder = order
            tabNames = s.tabNames.filter { Self.defaultTabs.contains($0.key) }
            pins = Array(s.pins.prefix(Self.pinCap))
            subOrder = s.subOrder
            subNames = s.subNames
            seeded = s.seeded
        }
        // One row on the picture: the old fixed quick switches become default pins, once, ahead of
        // anything the user pinned before (no duplicates, cap kept).
        if !seeded {
            let mine = pins.filter { p in !Self.defaultPins.contains { $0.id == p.id } }
            pins = Array((Self.defaultPins + mine).prefix(Self.pinCap))
            save()
        }
    }

    private func save() {
        var s = LayoutState()
        s.tabOrder = tabOrder; s.tabNames = tabNames; s.pins = pins
        s.subOrder = subOrder; s.subNames = subNames; s.seeded = true
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    // MARK: tabs

    /// The custom name if set and non-empty, otherwise the default (the stable id).
    func displayName(_ id: String) -> String {
        let n = tabNames[id]?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? id : n
    }

    func rename(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || n == id { tabNames[id] = nil } else { tabNames[id] = n }
        save()
        // A pinned tab shows its name, so keep the pin label in step.
        if let i = pins.firstIndex(where: { $0.id == "tab:\(id)" }) { pins[i].label = displayName(id); save() }
    }

    func moveTab(_ id: String, before target: String) {
        guard id != target, let from = tabOrder.firstIndex(of: id) else { return }
        tabOrder.remove(at: from)
        guard let to = tabOrder.firstIndex(of: target) else { tabOrder.append(id); save(); return }
        tabOrder.insert(id, at: to)
        save()
    }

    // MARK: sub-tabs (areas inside a tab)

    /// The area ids for a tab in the user's order, reconciled against this build's defaults
    /// (unknown dropped, new appended), so renames/reorders survive and new areas still appear.
    func orderedSubs(_ tab: String, defaults: [String]) -> [String] {
        guard let saved = subOrder[tab] else { return defaults }
        var order = saved.filter { defaults.contains($0) }
        for s in defaults where !order.contains(s) { order.append(s) }
        return order
    }

    func subDisplayName(_ tab: String, _ id: String) -> String {
        let n = subNames[tab]?[id]?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? id : n
    }

    func renameSub(_ tab: String, _ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        var m = subNames[tab] ?? [:]
        if n.isEmpty || n == id { m[id] = nil } else { m[id] = n }
        subNames[tab] = m.isEmpty ? nil : m
        save()
        if let i = pins.firstIndex(where: { $0.id == "sub:\(tab):\(id)" }) { pins[i].label = subDisplayName(tab, id); save() }
    }

    func moveSub(_ tab: String, _ id: String, before target: String, defaults: [String]) {
        guard id != target else { return }
        var order = orderedSubs(tab, defaults: defaults)
        guard let from = order.firstIndex(of: id), let _ = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        if let to = order.firstIndex(of: target) { order.insert(id, at: to) } else { order.append(id) }
        subOrder[tab] = order
        save()
    }

    // MARK: pins

    func isPinned(_ id: String) -> Bool { pins.contains { $0.id == id } }

    /// Toggle a pin. Returns false (and does nothing) when adding would pass the cap of 10.
    @discardableResult
    func togglePin(_ pin: Pin) -> Bool {
        if let i = pins.firstIndex(where: { $0.id == pin.id }) { pins.remove(at: i); save(); return true }
        guard pins.count < Self.pinCap else { return false }
        pins.append(pin); save(); return true
    }

    func unpin(_ id: String) {
        pins.removeAll { $0.id == id }
        save()
    }

    // MARK: reset

    func resetLayout() {
        tabOrder = Self.defaultTabs
        tabNames = [:]
        pins = Self.defaultPins
        subOrder = [:]
        subNames = [:]
        save()
    }
}

// MARK: - Arrangeable tab bar

/// Replaces the plain TabBar: same look when idle, drag-to-reorder + inline rename while ARRANGE is on,
/// and a right-click "Pin to screen" on every tab.
struct ArrangeableTabBar: View {
    @ObservedObject var layout: LayoutModel
    @Binding var selection: String
    @State private var dragging: String?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(layout.tabOrder.enumerated()), id: \.element) { i, id in
                // A thin divider between tabs so neighbours never read as one label ("CAMERA EFFECTS").
                if i > 0 { Rectangle().fill(Theme.border).frame(width: 1, height: 14) }
                tab(id)
                    .onDrag(if: layout.editing) { dragging = id; return NSItemProvider(object: id as NSString) }
                    .onDrop(of: [.text], delegate: TabDrop(target: id, dragging: $dragging, layout: layout, enabled: layout.editing))
            }
        }
        .background(Theme.surface)
        .overlay(Rectangle().fill(Theme.border).frame(height: 1), alignment: .bottom)
    }

    @ViewBuilder private func tab(_ id: String) -> some View {
        let on = selection == id
        Button { if !layout.editing { selection = id } } label: {
            VStack(spacing: 6) {
                if layout.editing {
                    Image(systemName: "line.3.horizontal").font(.system(size: 8)).foregroundStyle(Theme.secondary)
                    TextField("", text: nameBinding(id))
                        .textFieldStyle(.plain).multilineTextAlignment(.center)
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text)
                        .padding(.vertical, 2).padding(.horizontal, 3)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.canvas))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.neon.opacity(0.4)))
                } else {
                    Text(layout.displayName(id)).font(.system(size: 10.5, weight: .bold)).tracking(0.6)
                        .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 2)
                }
                Rectangle().fill(on && !layout.editing ? Theme.neon : .clear).frame(height: 2)
                    .shadow(color: Theme.neon, radius: on && !layout.editing ? 5 : 0)
            }
            .foregroundStyle(on ? Theme.text : Theme.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 9)
            .background((on && !layout.editing ? Theme.neon.opacity(0.06) : .clear))
            .overlay(layout.editing ? RoundedRectangle(cornerRadius: 3).stroke(Theme.border).padding(2) : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(dragging == id ? 0.4 : 1)
        .contextMenu {
            let pid = "tab:\(id)"
            Button(layout.isPinned(pid) ? "Unpin from screen" : "Pin to screen") {
                if !layout.togglePin(Pin(id: pid, label: layout.displayName(id), icon: "square.grid.2x2")) {
                    NSSound.beep()
                }
            }
        }
    }

    private func nameBinding(_ id: String) -> Binding<String> {
        Binding(get: { layout.displayName(id) }, set: { layout.rename(id, to: $0) })
    }
}

/// Live reorder while dragging a tab over another.
private struct TabDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let layout: LayoutModel
    let enabled: Bool

    func dropEntered(info: DropInfo) {
        guard enabled, let d = dragging, d != target else { return }
        withAnimation(.easeInOut(duration: 0.15)) { layout.moveTab(d, before: target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

// MARK: - Pinned strip on the screen

/// One row on the picture: a pin badge (hover explains pinning), then every pinned feature,
/// the defaults first. Click a chip to turn it on/off or open it; the X or right-click unpins.
struct PinStrip: View {
    @ObservedObject var layout: LayoutModel
    let isOn: (Pin) -> Bool
    let activate: (Pin) -> Void
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pin.fill").font(.system(size: 11, weight: .black))
                .foregroundStyle(Theme.neon)
                .frame(width: 26, height: 24)
                .background(Theme.canvas.opacity(0.8))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.neon.opacity(0.6)))
                .onHover { showHelp = $0 }
                .popover(isPresented: $showHelp, arrowEdge: .bottom) { PinHelp() }
                .accessibilityLabel("How pinning works")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(layout.pins) { pin in chip(pin) }
                    if layout.pins.isEmpty {
                        Text("RIGHT-CLICK ANY SWITCH > PIN TO SCREEN").font(.system(size: 9, weight: .black))
                            .tracking(0.6).foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
    }

    func chip(_ pin: Pin) -> some View {
        let on = isOn(pin)
        return HStack(spacing: 5) {
            Button { activate(pin) } label: {
                HStack(spacing: 5) {
                    Image(systemName: pin.icon).font(.system(size: 10, weight: .bold))
                    Text(pin.label.uppercased()).font(.system(size: 9, weight: .black)).tracking(0.6)
                        .lineLimit(1).fixedSize()
                }
                .foregroundStyle(on ? Color.black : Theme.text)
            }.buttonStyle(.plain)
            Button { layout.unpin(pin.id) } label: {
                Image(systemName: "xmark").font(.system(size: 7, weight: .black))
                    .foregroundStyle(on ? Color.black.opacity(0.7) : Theme.secondary)
                    .frame(width: 12, height: 12).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Unpin")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(on ? Theme.neon : Theme.canvas.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Theme.neon : Theme.border))
        .contextMenu { Button("Unpin from screen") { layout.unpin(pin.id) } }
        .help(on ? "On: click to turn off" : "Off: click to turn on")
    }
}

/// The hover card on the pin badge: how pinning works, in four steps.
struct PinHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("PINNED FEATURES").font(.system(size: 10, weight: .black)).tracking(0.8)
            row("pin", "Pin", "Right-click any switch, tab or area > Pin to screen (up to \(LayoutModel.pinCap))")
            row("power", "Turn on", "Click a chip: it turns green")
            row("power.circle", "Turn off", "Click a green chip again")
            row("pin.slash", "Unpin", "Click its X, or right-click > Unpin from screen")
        }
        .padding(12).frame(width: 300)
    }
    func row(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10, weight: .bold))
                Text(text).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

// Apply onDrag only when editing, so idle tabs stay plain clickable buttons.
extension View {
    @ViewBuilder func onDrag(if enabled: Bool, _ provider: @escaping () -> NSItemProvider) -> some View {
        if enabled { self.onDrag(provider) } else { self }
    }
}

// MARK: - Arrangeable sub-tab bar (the areas inside a tab)

/// Drop-in for SubTabBar: same chips/arrows/dots when idle, but order and names come from the
/// layout model. While ARRANGE is on, drag chips to reorder, rename them inline, and right-click to
/// pin an area to the screen. `selection` carries the stable area **id**, so the content switch below
/// keeps working after a rename.
struct ArrangeableSubTabBar: View {
    @ObservedObject var layout: LayoutModel
    let tab: String            // parent tab id (e.g. "CAMERA")
    let defaults: [String]     // this build's default area ids, in shipped order
    @Binding var selection: String
    @State private var dragging: String?

    private var items: [String] { layout.orderedSubs(tab, defaults: defaults) }

    private func step(_ d: Int) {
        let it = items
        guard let i = it.firstIndex(of: selection) ?? it.indices.first else { return }
        selection = it[(i + d + it.count) % it.count]
    }

    private func arrow(_ name: String, _ d: Int) -> some View {
        Button { step(d) } label: {
            Image(systemName: name).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary)
                .frame(width: 18, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                if !layout.editing { arrow("chevron.left", -1).keyboardShortcut(.leftArrow, modifiers: [.command]) }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(items, id: \.self) { id in
                                chip(id)
                                    .id(id)
                                    .onDrag(if: layout.editing) { dragging = id; return NSItemProvider(object: id as NSString) }
                                    .onDrop(of: [.text], delegate: SubDrop(tab: tab, target: id, defaults: defaults,
                                                                           dragging: $dragging, layout: layout, enabled: layout.editing))
                            }
                        }.padding(.vertical, 2)
                    }
                    .onChange(of: selection) { s in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s, anchor: .center) } }
                }
                if !layout.editing { arrow("chevron.right", 1).keyboardShortcut(.rightArrow, modifiers: [.command]) }
            }
            if !layout.editing {
                HStack(spacing: 4) {
                    ForEach(items, id: \.self) { id in
                        Rectangle().fill(selection == id ? Theme.neon : Theme.border).frame(width: 5, height: 5)
                    }
                }
            }
        }
    }

    @ViewBuilder private func chip(_ id: String) -> some View {
        let on = selection == id
        Button { if !layout.editing { selection = id } } label: {
            HStack(spacing: 4) {
                if layout.editing {
                    Image(systemName: "line.3.horizontal").font(.system(size: 8)).foregroundStyle(Theme.secondary)
                    TextField("", text: nameBinding(id))
                        .textFieldStyle(.plain).multilineTextAlignment(.center)
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text)
                        .frame(minWidth: 52)
                } else {
                    Text(layout.subDisplayName(tab, id)).font(.system(size: 10, weight: .bold)).tracking(1)
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(minWidth: 62)
            .foregroundStyle(on && !layout.editing ? Theme.neon : Theme.secondary)
            .background(AngularShape(cut: 5).fill(Theme.raised))
            .overlay(AngularShape(cut: 5).stroke(on && !layout.editing ? Theme.neon : (layout.editing ? Theme.neon.opacity(0.4) : Theme.border),
                                                 lineWidth: on && !layout.editing ? 1.5 : 1))
            .shadow(color: on && !layout.editing ? Theme.neon.opacity(0.25) : .clear, radius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(dragging == id ? 0.4 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            let pid = "sub:\(tab):\(id)"
            Button(layout.isPinned(pid) ? "Unpin from screen" : "Pin to screen") {
                if !layout.togglePin(Pin(id: pid, label: layout.subDisplayName(tab, id), icon: "rectangle.grid.1x2")) {
                    NSSound.beep()
                }
            }
        }
    }

    private func nameBinding(_ id: String) -> Binding<String> {
        Binding(get: { layout.subDisplayName(tab, id) }, set: { layout.renameSub(tab, id, to: $0) })
    }
}

/// Live reorder while dragging an area chip over another.
private struct SubDrop: DropDelegate {
    let tab: String
    let target: String
    let defaults: [String]
    @Binding var dragging: String?
    let layout: LayoutModel
    let enabled: Bool

    func dropEntered(info: DropInfo) {
        guard enabled, let d = dragging, d != target else { return }
        withAnimation(.easeInOut(duration: 0.15)) { layout.moveSub(tab, d, before: target, defaults: defaults) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

// MARK: - Pinnable switches (shared by the preview chips and the menu-bar favorites menu)

extension StudioModel {
    /// Every effect switch that can be pinned, by pin id. Any ToggleRow given one of these ids gets
    /// "Pin to screen" on right-click; the pin then works from the picture and the menu bar.
    static let fxPins: [String: WritableKeyPath<FXSettings, Bool>] = [
        "sw:MIRROR": \.mirror, "sw:EYE CONTACT": \.eyes, "sw:FOLLOW ME": \.frame,
        "sw:DETECTION": \.debug, "sw:SKIN METRICS": \.skinMetrics,
        "sw:HEART HANDS": \.hearts, "sw:THUMBS UP": \.thumbs, "sw:PEACE": \.peace, "sw:ROCK ON": \.rock,
        "sw:POUT": \.tears, "sw:WAVE": \.wave, "sw:CLAP": \.clap, "sw:CONFETTI": \.confetti,
    ]

    /// On/off state of a pinnable switch, or nil when `id` is not a switch pin.
    func switchOn(_ id: String) -> Bool? {
        if let kp = Self.fxPins[id] { return fx[keyPath: kp] }
        if id.hasPrefix("bg:") { return fx.bg == String(id.dropFirst(3)) }
        switch id {
        case "sw:BLUR": return fx.bg == "blur"
        case "sw:SCREEN COACH": return coach.on
        case "sw:TALK": return coach.voice
        case "sw:GAMER": return Gamer.shared.on
        default: return nil
        }
    }

    /// Flip a pinnable switch: one click turns the effect on or off.
    func flipSwitch(_ id: String) {
        if let kp = Self.fxPins[id] { fx[keyPath: kp].toggle(); return }
        if id.hasPrefix("bg:") { let b = String(id.dropFirst(3)); fx.bg = fx.bg == b ? "none" : b; return }
        switch id {
        case "sw:BLUR": fx.bg = fx.bg == "blur" ? "none" : "blur"
        case "sw:SCREEN COACH": coach.on ? stopCoach() : startCoach(); tab = "COACH"
        case "sw:TALK": coach.voice.toggle()
        case "sw:GAMER": Gamer.shared.toggle(via: "pin")
        default: break
        }
    }
}

// MARK: - Right-click "Pin to screen" on any single feature

/// Adds "Pin to screen" / "Unpin from screen" to a feature's right-click menu.
struct PinMenu: ViewModifier {
    @ObservedObject var layout = LayoutModel.shared
    let pin: Pin
    func body(content: Content) -> some View {
        content.contextMenu {
            Button(layout.isPinned(pin.id) ? "Unpin from screen" : "Pin to screen") {
                if !layout.togglePin(pin) { NSSound.beep() }
            }
        }
    }
}

extension View {
    func pinMenu(_ id: String, _ label: String, _ icon: String) -> some View {
        modifier(PinMenu(pin: Pin(id: id, label: label, icon: icon)))
    }
}

// MARK: - Installed parts: UPDATE, REMOVE and UNINSTALL per item

struct PartsPanel: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        VStack(spacing: 8) {
            row("Kiyo Pro camera", m.extStatus) {
                Button("UPDATE") { m.onInstall() }.buttonStyle(OutlineButtonStyle())
                    .help("Install this build's camera over the one macOS has now")
                Button("REMOVE") { m.onRemove() }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
                    .help("Ask macOS to remove the Kiyo Pro camera; the app and your profiles stay")
            }
            row("Kiyo Studio app", "version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")") {
                Button("UPDATE") { m.checkUpdate() }.buttonStyle(OutlineButtonStyle())
                    .help("Check GitHub for a newer release")
            }
            row("Launch at login", m.launchAtLogin ? "on" : "off") {
                Button("REMOVE") { m.toggleLogin(false) }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
                    .disabled(!m.launchAtLogin)
            }
            row("Everything", "camera, settings, profiles, pictures, logs and the app") {
                Button("UNINSTALL ALL") { m.onUninstall() }.buttonStyle(OutlineButtonStyle(color: Theme.danger))
            }
        }
    }

    private func row<B: View>(_ title: String, _ detail: String, @ViewBuilder _ buttons: () -> B) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            buttons()
        }
    }
}
