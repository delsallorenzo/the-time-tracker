import SwiftUI

let kindTitle = ["app": "Apps", "site": "Sites", "path": "Folders"]
let kindIcon = ["app": "macwindow", "site": "globe", "path": "folder", "doc": "doc", "page": "doc.richtext"]

/// Un colore per container (chiaro, scuro). L'ordine conta: i vicini restano distinguibili anche per i daltonici.
let slotHex: [(UInt32, UInt32)] = [(0x257de0, 0x338ced), (0xf47230, 0xe76624), (0x00b894, 0x00a888), (0xf2a600, 0xd28e05),
                                   (0xee7fac, 0xe24d8b), (0x008a17, 0x0aac23), (0x6a4ce2, 0x9887ef), (0xec4647, 0xeb6263)]
let slotName = ["Blue", "Orange", "Teal", "Yellow", "Pink", "Green", "Purple", "Red"]
let slotNS = slotHex.map { hex in
    NSColor(name: nil) { ap in
        let v = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hex.1 : hex.0
        return NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}

@MainActor extension Store {
    /// "other", ignored e i container oltre l'ottavo sono grigi, se non hanno un colore scelto a mano.
    func nsColor(_ name: String) -> NSColor {
        guard let i = colors[name] ?? slot(name), slotNS.indices.contains(i) else { return .systemGray.withAlphaComponent(0.55) }
        return slotNS[i]
    }
    func color(_ name: String) -> Color { Color(nsColor: nsColor(name)) }

    /// Il filtro della sidebar in Stats: il resto si attenua.
    func lit(_ name: String) -> Bool { filter.isEmpty || filterNames.contains(name) }

    var periodWord: String {
        ["weekly": "this week", "monthly": "this month"][period] ?? (offset == 0 ? "today" : "this day")
    }

    /// (data per esteso, quanto e' lontana da oggi): "Tuesday 22 December", "Today".
    var dateTitle: (String, String) {
        let inp = DateFormatter(); inp.locale = Locale(identifier: "en_US_POSIX"); inp.dateFormat = "yyyy-MM-dd"
        guard let s = summary, let a = inp.date(from: s.from), let b = inp.date(from: s.to) else { return ("…", "") }
        func f(_ d: Date, _ format: String) -> String {
            let o = DateFormatter(); o.locale = Locale(identifier: "en_US_POSIX"); o.dateFormat = format; return o.string(from: d)
        }
        let now = Date(), thisYear = f(a, "yyyy") == f(now, "yyyy"), cal = Calendar(identifier: .gregorian)
        let year = thisYear ? "" : " yyyy"
        let days = cal.dateComponents([.day], from: a, to: cal.startOfDay(for: now)).day ?? 0
        func ago(_ n: Int, _ unit: String, _ zero: String, _ one: String) -> String {
            n <= 0 ? zero : n == 1 ? one : "\(n) \(unit) ago"
        }
        if s.from == s.to { return (f(a, "EEEE d MMMM" + year), ago(days, "days", "Today", "Yesterday")) }
        if s.from.hasSuffix("-01") && s.from.prefix(7) == s.to.prefix(7) && days >= 0 && period == "monthly" {
            let m = cal.dateComponents([.month], from: a, to: now).month ?? 0
            return (f(a, "MMMM yyyy"), ago(m, "months", "This month", "Last month"))
        }
        let sameMonth = s.from.prefix(7) == s.to.prefix(7)
        return (f(a, sameMonth ? "d" : "d MMM") + (sameMonth ? "–" : " – ") + "\(f(b, (sameMonth ? "d MMMM" : "d MMM") + year))",
                ago(days / 7, "weeks", "This week", "Last week"))
    }
}

/// Giorno/settimana/mese. Il Picker di SwiftUI in toolbar ignora il font: questo e' lo stesso controllo, in monospaced.
struct PeriodPicker: NSViewRepresentable {
    let period: String
    let pick: (String) -> Void
    static let all = [("daily", "Day"), ("weekly", "Week"), ("monthly", "Month")]

    func makeCoordinator() -> Target { Target() }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: Self.all.map(\.1), trackingMode: .selectOne,
                                   target: context.coordinator, action: #selector(Target.changed))
        c.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        c.setAccessibilityLabel("Period")
        return c
    }
    func updateNSView(_ c: NSSegmentedControl, context: Context) {
        context.coordinator.pick = pick
        c.selectedSegment = Self.all.firstIndex { $0.0 == period } ?? 0
    }

    @MainActor final class Target: NSObject {
        var pick: (String) -> Void = { _ in }
        @objc func changed(_ c: NSSegmentedControl) { pick(PeriodPicker.all[c.selectedSegment].0) }
    }
}

struct Dot: View {
    let color: Color
    var ring = false      // solo questo periodo: anello. Pieno = per regola, sempre
    var outlined = false  // su una riga selezionata il colore puo' coincidere con l'accento

    var body: some View {
        Circle().strokeBorder(color, lineWidth: ring ? 2 : 4).frame(width: 8, height: 8)
            .background(Circle().fill(.white).padding(-1.5).opacity(outlined ? 1 : 0))
    }
}

/// Durata: sempre la stessa colonna allineata a destra, in ogni vista.
struct Dur: View {
    let secs: Int
    var body: some View {
        Text(fmtDur(secs)).opacity(0.65).lineLimit(1).fixedSize().frame(minWidth: 52, alignment: .trailing)
    }
}

/// Il pallino di un container nella sidebar. Clic: menu per cambiargli colore.
struct ColorDot: View {
    @ObservedObject var store: Store
    let name: String

    var body: some View {
        let dot = Dot(color: store.color(name), outlined: store.filter.contains(name))
        if name == "other" {  // grigio = senza progetto, sempre
            dot.frame(width: 16)
        } else {
            Menu {
                ForEach(slotNS.indices, id: \.self) { i in
                    Toggle(isOn: Binding(get: { store.colors[name] == i }, set: { _ in store.colors[name] = i })) {
                        Label { Text(slotName[i]) } icon: { Image(nsImage: swatch(slotNS[i])) }.labelStyle(.titleAndIcon)
                    }
                }
                Divider()
                Toggle("Automatic", isOn: Binding(get: { store.colors[name] == nil }, set: { _ in store.colors[name] = nil }))
            } label: {
                dot.frame(width: 16, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Change color").accessibilityLabel("Color of \(name)")
        }
    }
}

/// Il colore del container di una voce. Clic: menu per spostarla (come il trascinamento).
struct ContainerDot: View {
    @ObservedObject var store: Store
    let item: Item
    var outlined = false
    let rowHover: Bool      // senza progetto il pallino non c'e': appare un cerchio vuoto solo sulla riga
    @Binding var hover: Bool

    var body: some View {
        let many = store.acting(on: item).count
        Menu {
            Section((many > 1 ? "\(many) items, only " : "Only ") + store.periodWord) { choices(always: false) }
            Menu("Always, as a rule") { choices(always: true) }
            Divider()
            Button("New container…") { store.editing = .new(items: store.acting(on: item), always: false) }
            Button("Ignore \(store.periodWord)") { store.move(store.acting(on: item), to: ignored, always: false) }
        } label: {
            Group {
                if item.container != "other" {
                    Dot(color: store.color(item.container), ring: item.override, outlined: outlined)
                } else {
                    Image(systemName: "circle.dotted").font(.system(size: 8)).opacity(rowHover ? 0.6 : 0)
                }
            }
            .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hover = $0 }
        .accessibilityLabel("Container: \(store.display(item.container))")
    }

    func choices(always: Bool) -> some View {
        ForEach(store.targets, id: \.self) { name in
            Toggle(isOn: Binding(get: { !always && store.acting(on: item).allSatisfy { $0.container == name } },
                                 set: { _ in store.move(store.acting(on: item), to: name, always: always) })) {
                Label { Text(store.display(name)) } icon: { Image(nsImage: swatch(store.nsColor(name))) }
                    .labelStyle(.titleAndIcon)
            }
        }
    }
}

/// Pallino colorato per le voci di menu (che accettano solo immagini).
func swatch(_ color: NSColor) -> NSImage {
    let img = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { r in
        color.setFill(); NSBezierPath(ovalIn: r).fill(); return true
    }
    img.isTemplate = false
    return img
}

/// "Adobe Photoshop 2027" -> "Photoshop": accanto al nome del file basta questo.
func shortApp(_ app: String) -> String {
    app.replacingOccurrences(of: "^Adobe | 20[0-9]{2}$", with: "", options: .regularExpression)
}

/// Testo di una voce: nel gruppo di un'app/sito il tempo senza file e' "(no title)";
/// fuori dal gruppo un file/pagina porta il nome della sua app/sito.
func label(_ it: Item, parent: Bool) -> String {
    if it.kind == "path" { return shortPath(it.value) }
    if (it.kind == "app" || it.kind == "site") && parent { return "(No title)" }
    if (it.kind == "doc" || it.kind == "page") && !parent { return "\(it.app) · \(it.value)" }
    return it.value
}

struct ContentView: View {
    @ObservedObject var store: Store

    var body: some View {
        NavigationSplitView {
            Sidebar(store: store).navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if let e = store.error {
                    Spacer(); Text(e).foregroundStyle(.secondary); Spacer()
                } else if store.summary == nil {
                    Spacer(); ProgressView(); Spacer()
                } else {
                    Group {
                        if store.layout == "stats" { StatsView(store: store) } else { ColumnsLayout(store: store) }
                    }
                    .padding(.top, 12)
                    .overlay(alignment: .bottom) { toast }  // sopra la barra, senza coprirla
                    Divider()
                    statusBar
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { store.unpick(); store.sel = nil }  // spazio vuoto: le righe hanno il loro clic
            .toolbar { tools }
        }
        .font(.system(size: 12))
        .fontDesign(.monospaced)
        .frame(minWidth: 920, minHeight: 520)
    }

    /// Che giorno e' quello che si guarda: in basso, con il totale.
    var statusBar: some View {
        let (title, ago) = store.dateTitle
        return HStack(spacing: 12) {
            Text(title).fontWeight(.medium)
            Text(ago).foregroundStyle(store.offset == 0 ? Color.accentColor : .secondary)
            if store.period != "daily" && store.offset == 0 {
                Text("Today is " + DotMatrix.nice.string(from: Date())).foregroundStyle(.secondary)
            }
            Spacer()
            Text(fmtDur(store.summary?.total ?? 0)).fontWeight(.medium)
        }
        .lineLimit(1).padding(.horizontal, 20).frame(height: 32)
    }

    /// Esito dell'ultima azione, per qualche secondo.
    @ViewBuilder var toast: some View {
        if let m = store.message {
            let text = Text(m).lineLimit(2).padding(.horizontal, 16).padding(.vertical, 8)
            Group {
                if #available(macOS 26, *) { text.glassEffect() } else { text.background(.regularMaterial, in: Capsule()) }
            }
            .padding(16)
        }
    }

    @ToolbarContentBuilder var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { store.step(-1) } label: { Label("Previous", systemImage: "chevron.left") }.help("Previous")
            Button { store.step(1) } label: { Label("Next", systemImage: "chevron.right") }
                .disabled(store.offset == 0).help("Next")
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .navigation) }
        ToolbarItem(placement: .navigation) {
            Button("Today") { store.step(-store.offset) }.disabled(store.offset == 0).help("Back to now")
        }
        ToolbarItem(placement: .principal) {
            PeriodPicker(period: store.period) { store.setPeriod($0) }
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: $store.layout) {
                Label("Columns", systemImage: "rectangle.split.3x1").tag("columns").help("Columns")
                Label("Stats", systemImage: "chart.bar.xaxis").tag("stats").help("Stats")
            }
            .pickerStyle(.segmented)
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItemGroup(placement: .primaryAction) {
            if store.layout == "columns" {
                Button { store.toggleAll() } label: {
                    Label("Groups", systemImage: store.anyOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                }
                .help(store.anyOpen ? "Collapse all groups" : "Expand all groups")
            }
            Button { store.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.help("Undo last move (⌘Z)")
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItem(placement: .primaryAction) { ShortcutsButton() }
    }
}

/// Come si usa la vista a colonne, a richiesta.
struct ShortcutsButton: View {
    @State private var open = false
    let keys = [("Click a dot", "Choose the container"), ("Drag", "Move for this period only"), ("⇧ drag", "Move always, as a rule"),
                ("⌘ click", "Add or remove from the selection"), ("⇧ click", "Select up to here"), ("↑ ↓ ← →", "Select (⇧ to extend, esc to clear)"), ("↩", "Open a group, filter by container"), ("⌫", "Ignore for this period"),
                ("⇧ ⌫", "Ignore always"), ("⌘ Z", "Undo"), ("Right-click", "Rename, archive or export a container")]

    var body: some View {
        Button { open.toggle() } label: { Label("Shortcuts", systemImage: "questionmark") }
            .help("Shortcuts")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(keys, id: \.0) { k in
                        GridRow {
                            Text(k.0).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                            Text(k.1)
                        }
                    }
                    GridRow {
                        HStack(spacing: 6) { Dot(color: .gray); Dot(color: .gray, ring: true) }
                        Text("Filled: by rule. Ring: this period only")
                    }
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(16)
            }
    }
}

// MARK: - drag & drop

func payload(_ items: [Item]) -> String {
    String(decoding: (try? JSONEncoder().encode(items)) ?? Data(), as: UTF8.self)
}

/// I container trascinati, senza doppioni: la lista puo' consegnare una riga per volta, ognuna con tutta la selezione.
func draggedContainers(_ strs: [String]) -> [String] {
    var seen: Set<String> = []
    return strs.flatMap { $0.split(separator: "\n") }.filter { $0.hasPrefix("container:") }.map { String($0.dropFirst(10)) }
        .filter { seen.insert($0).inserted }
}

/// Zona di rilascio: container esistente, oppure nil = "+ New container" (chiede il nome).
struct DropTarget: ViewModifier {
    @ObservedObject var store: Store
    let container: String?
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2)
                .opacity(targeted ? 1 : 0))
            .dropDestination(for: String.self) { strs, _ in
                // un container trascinato su un altro: raggruppamento
                let moved = draggedContainers(strs)
                if !moved.isEmpty {
                    guard let c = container else { return false }
                    store.group(moved, under: c)
                    return true
                }
                let always = NSEvent.modifierFlags.contains(.shift)
                let items = strs.flatMap { (try? JSONDecoder().decode([Item].self, from: Data($0.utf8))) ?? [] }
                if items.isEmpty { return false }
                if let c = container {
                    store.move(items, to: c, always: always)
                } else {
                    store.editing = .new(items: items, always: always)  // la riga diventa un campo
                }
                return true
            } isTargeted: { targeted = $0 }
    }
}

/// Campo nella colonna (nuovo container o rinomina): Invio conferma, Esc annulla.
struct InlineField: View {
    @ObservedObject var store: Store
    let initial: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { text = initial; focused = true }
            .onSubmit { store.submit(text) }
            .onExitCommand { store.editing = nil }
    }
}

/// Tasto destro su un container.
struct ContainerMenu: View {
    @ObservedObject var store: Store
    let b: Bucket
    var folder = false

    var body: some View {
        let names = store.containers(at: folder ? "group:" + b.name : b.name), real = b.name != "other" && b.name != ignored
        let picked = (store.summary?.containers ?? []).filter { names.contains($0.name) }
        if names.count > 1 {
            if real && (b.archived ?? "").isEmpty {
                Button("Group \(names.count) Under “\(b.name)”") { store.group(names, under: b.name) }
            }
            if picked.contains(where: { !($0.group ?? "").isEmpty }) {
                Button("Remove from Folder") { store.group(picked.filter { !($0.group ?? "").isEmpty }.map(\.name), under: nil) }
            }
            let on = picked.contains { ($0.archived ?? "").isEmpty }
            Button("\(on ? "Archive" : "Unarchive") \(names.count) Containers") {
                store.archive(picked.filter { ($0.archived ?? "").isEmpty == on }.map(\.name), on)
            }
        } else {
            if folder { Button("Release Folder") { store.release(b.name) } }
            if b.name != ignored { Button("Rename…") { store.editing = .rename(b.name) } }
            if real {
                if (b.archived ?? "").isEmpty {
                    Button("Archive") { store.archive([b.name], true) }
                } else {
                    Button("Unarchive") { store.archive([b.name], false) }
                }
                if !(b.group ?? "").isEmpty { Button("Remove from Folder") { store.group([b.name], under: nil) } }
            }
            Divider()
            Button("Export \(store.periodWord)…") { store.export(b.name, all: false) }
            Button("Export all time…") { store.export(b.name, all: true) }
        }
    }
}

// MARK: - sidebar

/// Container: lista di sistema, ridimensionabile. La selezione e' il filtro.
struct Sidebar: View {
    @ObservedObject var store: Store
    @State private var hoverFolder: String?

    var body: some View {
        let rows = store.columns()[0]
        List(selection: Binding<Set<String>>(get: { store.filter.isEmpty ? ["all"] : store.filter }, set: { keys in
            // All sta da solo: scelto insieme ad altri vince l'ultimo arrivato
            store.filter = keys.contains("all") && !store.filter.isEmpty ? [] : keys.subtracting(["all"])
            guard keys.count == 1, let i = rows.firstIndex(where: { Self.key($0) == keys.first }) else { return }
            store.sel = (0, i)
            store.sideAnchor = i
        })) {
            Section("Containers") {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in cell(row, i) }
            }
        }
        .listStyle(.sidebar)
    }

    static func key(_ row: Row) -> String {
        switch row {
        case .all: return "all"
        case .container(let b, _): return b.name
        case .cgroup(let name, _): return "group:" + name
        case .group(let key, _, _): return "row:" + key
        default: return "row:new"
        }
    }

    @ViewBuilder func cell(_ row: Row, _ i: Int) -> some View {
        switch row {
        case .all:
            line(secs: store.summary?.total ?? 0) {
                Image(systemName: "square.stack").frame(width: 16)
                Text("All")
            }
            .tag("all")
            .dropDestination(for: String.self) { strs, _ in  // container su All = esce dal gruppo
                let moved = draggedContainers(strs)
                store.group(moved, under: nil)
                return !moved.isEmpty
            }
        case .cgroup(let name, let secs):
            line(secs: secs) {
                Image(systemName: "folder").frame(width: 16)
                Text(name).fontWeight(.medium).lineLimit(1)
                if hoverFolder == name {
                    Button { store.release(name) } label: { Image(systemName: "folder.badge.minus") }
                        .buttonStyle(.borderless).help("Release folder: its containers stay").accessibilityLabel("Release folder \(name)")
                }
            }
            .onHover { hoverFolder = $0 ? name : hoverFolder == name ? nil : hoverFolder }
            .modifier(DropTarget(store: store, container: name))
            .contextMenu {
                if let b = store.summary?.containers.first(where: { $0.name == name }) { ContainerMenu(store: store, b: b, folder: true) }
            }
            .tag("group:" + name)
        case .container(let b, let child):
            line(secs: b.secs) {
                if b.name == ignored || !(b.archived ?? "").isEmpty {
                    Image(systemName: b.name == ignored ? "eye.slash" : "archivebox").opacity(0.6).frame(width: 16)
                } else {
                    ColorDot(store: store, name: b.name)
                }
                if store.editing == .rename(b.name) {
                    InlineField(store: store, initial: store.display(b.name))
                } else {
                    Text(store.display(b.name)).lineLimit(1)
                }
            }
            .padding(.leading, child ? 16 : 0)
            .opacity(b.name == ignored ? 0.6 : 1)
            .modifier(DropTarget(store: store, container: b.name))
            .contextMenu { ContainerMenu(store: store, b: b) }
            .draggable(store.containers(at: b.name).map { "container:" + $0 }.joined(separator: "\n"))  // su un altro container = raggruppa; su All = toglie
            .tag(b.name)
        case .group(let key, let count, let secs):
            line(secs: secs) {
                Image(systemName: store.expanded.contains(key) ? "chevron.down" : "chevron.right").frame(width: 16)
                Text("Archive (\(count))")
            }
            .opacity(0.7)
            .onTapGesture { store.tap(row, col: 0, index: i) }
            .selectionDisabled()
        default:
            HStack(spacing: 6) {
                Image(systemName: "plus").frame(width: 16)
                if case .new = store.editing { InlineField(store: store, initial: "") } else { Text("New container"); Spacer() }
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
            .onTapGesture { store.tap(row, col: 0, index: i) }
            .modifier(DropTarget(store: store, container: nil))
            .selectionDisabled()
        }
    }

    func line<C: View>(secs: Int, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content(); Spacer(minLength: 4); Dur(secs: secs) }.contentShape(Rectangle())
    }
}

// MARK: - vista a colonne

/// Riga con hover e selezione; il contenuto lo decide chi la usa.
struct RowShell<Content: View>: View {
    let selected: Bool
    var onHover: (Bool) -> Void = { _ in }
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) { content }
            .frame(height: 24).padding(.horizontal, 6)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 6).fill(
                selected ? Color.accentColor : hover ? Color.primary.opacity(0.07) : .clear))
            .contentShape(Rectangle())
            .onHover { hover = $0; onHover($0) }
    }
}

/// Il ramo che lega una voce al suo gruppo, come negli alberi di cartelle: ├ e, in fondo, └.
struct Branch: Shape {
    let last: Bool

    func path(in r: CGRect) -> Path {
        var p = Path()
        let x = r.minX + 16  // centro della freccia del gruppo
        p.move(to: CGPoint(x: x, y: r.minY))
        p.addLine(to: CGPoint(x: x, y: last ? r.midY : r.maxY))
        if !last { p.move(to: CGPoint(x: x, y: r.midY)) }  // in fondo l'angolo e' un tratto unico
        p.addLine(to: CGPoint(x: x + 10, y: r.midY))
        return p
    }
}

/// Una voce (o un'app con i suoi file): pallino del container, nome, durata.
struct EntryRow: View {
    @ObservedObject var store: Store
    let name: String
    var app = ""               // l'app di un file fuori dal suo gruppo
    let item: Item
    var open: Bool?            // gruppo: aperto o chiuso; il pallino ce l'hanno solo le voci singole
    let selected: Bool
    @State private var onDot = false
    @State private var onRow = false

    var body: some View {
        RowShell(selected: selected, onHover: { onRow = $0 }) {
            if let open {
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).opacity(0.5).frame(width: 20)
            } else { dot }
            Text(name).fontWeight(open == nil ? .regular : .medium).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if !app.isEmpty && !onDot {
                ViewThatFits(in: .horizontal) {  // o intero o niente
                    Text(shortApp(app)).font(.system(size: 10)).opacity(0.6).lineLimit(1)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Spacer(minLength: 4)
            if onDot {  // il nome del container si legge solo passando sul colore
                Text(who).font(.system(size: 10)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.1))).layoutPriority(2)
            }
            Dur(secs: item.secs)
        }
        .help(app.isEmpty ? name : "\(app) · \(name)")
    }

    var dot: some View {
        ContainerDot(store: store, item: item, outlined: selected, rowHover: onRow || selected, hover: $onDot)
    }

    var who: String {
        item.container == "other" ? "no project" : "\(store.display(item.container)) · \(item.override ? store.periodWord : "always")"
    }
}

struct ColumnsLayout: View {
    @ObservedObject var store: Store

    var body: some View {
        let cols = store.columns()
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(["site", "app", "path"].enumerated()), id: \.offset) { i, kind in
                if i > 0 { Divider() }
                column(i + 1, kindTitle[kind]!,
                       (store.items(kind) + store.items(["app": "doc", "site": "page"][kind] ?? "")).reduce(0) { $0 + $1.secs },
                       cols[i + 1])
            }
        }
    }

    func column(_ c: Int, _ title: String, _ total: Int, _ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                Dur(secs: total)
            }
            .padding(.leading, 20).padding(.trailing, 16).padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Store.blocks(rows), id: \.range.lowerBound) { b in
                            VStack(spacing: 0) {
                                ForEach(b.range, id: \.self) { r in
                                    let child = r > b.range.lowerBound
                                    cell(rows[r], c, r).padding(.leading, child ? 24 : 0)
                                        .background(alignment: .leading) {
                                            if child {
                                                Branch(last: r == b.range.upperBound - 1)
                                                    .stroke(Color.primary.opacity(0.2), lineWidth: 1).frame(width: 30)
                                            }
                                        }
                                        .id(r)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 16)
                }
                .onChange(of: store.sel?.row) { _, new in
                    if store.sel?.col == c, let new { proxy.scrollTo(new) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    func cell(_ row: Row, _ c: Int, _ r: Int) -> some View {
        let selected = store.movable(row) == nil ? store.sel?.col == c && store.sel?.row == r : store.isPicked(row)
        let click = { store.click(row, col: c, index: r, flags: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags) }
        switch row {
        case .group(let key, let count, let secs):
            RowShell(selected: selected) {
                Image(systemName: store.expanded.contains(key) ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).opacity(0.5).frame(width: 20)
                Text("\(count) under 2m").opacity(0.65)
                Spacer()
                Dur(secs: secs)
            }
            .onTapGesture { store.tap(row, col: c, index: r) }
        case .app(let name, _, _):
            EntryRow(store: store, name: name, item: store.movable(row)!, open: !store.collapsedApps.contains(name), selected: selected)
                .onTapGesture(perform: click)
                .draggable(payload(store.acting(on: store.movable(row)!))) { dragLabel(name, store.movable(row)!) }
        case .item(let item, _, let parent):
            let file = (item.kind == "doc" || item.kind == "page") && !parent
            EntryRow(store: store, name: file ? item.value : label(item, parent: parent), app: file ? item.app : "",
                     item: item, selected: selected)
                .onTapGesture(perform: click)
                .draggable(payload(store.acting(on: item))) { dragLabel(label(item, parent: false), item) }
        default: EmptyView()  // le righe dei container stanno nella sidebar
        }
    }

    func dragLabel(_ text: String, _ item: Item) -> some View {
        let n = store.acting(on: item).count
        return Text(n > 1 ? "\(n) items" : text).font(.system(size: 12, design: .monospaced)).padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }
}
