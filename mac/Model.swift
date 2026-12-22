import AppKit
import UniformTypeIdentifiers

struct Item: Codable, Hashable, Identifiable {
    let kind, value, container: String
    let secs: Int
    let override: Bool
    let app: String  // app di appartenenza (file e app); vuoto per siti e cartelle
    var id: String { "\(kind)|\(value)|\(container)" }
    var key: String { id + "|" + app }  // unica anche fra app con file omonimi
}

struct Bucket: Codable, Hashable {
    let name: String
    let secs: Int
    var group: String? = nil  // capogruppo, se il container e' raggruppato
    var archived: String? = nil  // data di archiviazione, se archiviato
}

struct Summary: Codable {
    let label, from, to: String
    var other_name: String? = nil  // etichetta di "other" (default general)
    let total: Int
    let containers: [Bucket]
    let items: [Item]
}

/// Campo di testo aperto nella colonna Containers: nuovo container (con le voci rilasciate) o rinomina.
enum Editing: Equatable {
    case new(items: [Item], always: Bool)
    case rename(String)
}

/// Una riga navigabile della vista a colonne (la stessa lista serve a disegnare e alla tastiera).
enum Row: Hashable {
    case all
    case container(Bucket, child: Bool = false)
    case cgroup(name: String, secs: Int)  // raggruppamento di container: capogruppo + i suoi
    case newContainer
    case item(Item, child: Bool = false, parent: Bool = false)  // parent = dentro il gruppo di un'app/sito
    case app(name: String, secs: Int, kind: String)  // app/sito con piu' voci: gruppo aperto di default
    case group(key: String, count: Int, secs: Int)  // voci < 2m, chiuso di default
}

let ignored = "ignored"
let smallSecs = 120  // voci sotto i 2 minuti: raccolte in un gruppo

/// Come fmt_dur in cli.py: minuti arrotondati, "1h01m".
func fmtDur(_ s: Int) -> String {
    let m = Int(Double(s) / 60.0 + 0.5)
    return m >= 60 ? "\(m / 60)h" + String(format: "%02d", m % 60) + "m" : "\(m)m"
}

func shortPath(_ p: String) -> String {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()  // $HOME: anche nella demo
    return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
}

/// Tutta la logica sta in Python: qui si chiama `ttt` e si mostra il risultato.
@MainActor final class Store: ObservableObject {
    @Published var summary: Summary?
    @Published var stats: Stats?
    @Published var heat: Heat?
    @Published var period = UserDefaults.standard.string(forKey: "period") ?? "daily"  // -period per gli screenshot
    @Published var offset = 0
    @Published var message: String?
    @Published var error: String?
    @Published var editing: Editing?
    @Published var filter: Set<String> = []      // container scelti nella sidebar ("group:nome" = cartella); vuoto = All
    @Published var expanded: Set<String> = []    // gruppi < 2m aperti (chiave: kind o "app:Nome")
    @Published var collapsedApps = Set(UserDefaults.standard.stringArray(forKey: "collapsedApps") ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsedApps), forKey: "collapsedApps") }
    }
    @Published var sel: (col: Int, row: Int)? = nil  // dove sono le frecce
    /// Voci selezionate (Item.key), come nel Finder: clic una, ⌘ aggiunge o toglie, ⇧ fino a qui.
    @Published var picked: Set<String> = []
    private var anchor: String?         // da dove parte ⇧
    var sideAnchor: Int?                // lo stesso, nella sidebar
    private var base: Set<String> = []  // cosa c'era prima di ⇧
    /// Colori scelti a mano (container -> posto nella tavolozza); gli altri seguono l'ordine nel file.
    @Published var colors = UserDefaults.standard.dictionary(forKey: "colors") as? [String: Int] ?? [:] {
        didSet { UserDefaults.standard.set(colors, forKey: "colors") }
    }
    @Published var layout = UserDefaults.standard.string(forKey: "layout") ?? "columns" {
        didSet { UserDefaults.standard.set(layout, forKey: "layout"); reload() }
    }
    private var generation = 0
    @Published var month = 0  // mese del grafico a punti: 0 = corrente, -1 = il precedente
    // Letture gia' fatte: si mostrano subito e, se il periodo e' ancora in corso, si aggiornano dietro.
    private var sums: [String: Summary] = [:], statsOf: [String: Stats] = [:]
    private var heats: [Int: (Heat, Date)] = [:]
    private var version = 0  // cambia a ogni scrittura: le letture partite prima non entrano in memoria
    private var undoable = 0
    private var clearTask: Task<Void, Never>?

    /// Dove sta `ttt`: il repo (installazione da sorgente, TTTRepo in Info.plist), le Resources
    /// dell'app scaricata (DMG), o accanto all'eseguibile (binario `menubar` nel repo).
    nonisolated static var codeDir: URL {
        if let repo = Bundle.main.infoDictionary?["TTTRepo"] as? String, !repo.isEmpty {
            return URL(fileURLWithPath: repo)
        }
        if let res = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: res.appendingPathComponent("ttt").path) {
            return res
        }
        return Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()
    }

    /// App scaricata: il codice Python e' dentro il bundle.
    nonisolated static var standalone: Bool { codeDir == Bundle.main.resourceURL }

    nonisolated static func ttt(_ args: [String]) -> String {
        // nell'app il repo e il python sono scritti in Info.plist da `ttt menubar on`
        let info = Bundle.main.infoDictionary ?? [:]
        let dir = Store.codeDir
        let p = Process()
        // launchd ha un PATH minimo: serve il python giusto (env TTT_PYTHON o Info.plist)
        if let py = ProcessInfo.processInfo.environment["TTT_PYTHON"] ?? info["TTTPython"] as? String, !py.isEmpty {
            p.executableURL = URL(fileURLWithPath: py)
            p.arguments = [dir.appendingPathComponent("ttt").path] + args
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["python3", dir.appendingPathComponent("ttt").path] + args
        }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { return "error: can't run ttt: \(error.localizedDescription)" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func run(_ args: [String]) async -> String {
        await Task.detached { Store.ttt(args) }.value
    }

    private func decode<T: Decodable>(_ out: String, _: T.Type) -> T? {
        if let v = try? JSONDecoder().decode(T.self, from: Data(out.utf8)) { error = nil; return v }
        if let e = try? JSONDecoder().decode([String: String].self, from: Data(out.utf8)) {
            error = e["error"]
        } else {
            error = out.isEmpty ? "ttt returned nothing" : out
        }
        return nil
    }

    /// Chiave di un periodo; con la data di oggi, perche' "-1" domani e' un altro giorno.
    private func key(_ p: String, _ o: Int) -> String { "\(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)|\(p)|\(o)" }

    /// Dopo una scrittura, o riaprendo la finestra (le regole possono cambiare anche dal terminale).
    func forget() { version += 1; sums = [:]; statsOf = [:]; heats = [:] }

    func reload() {
        generation += 1
        let gen = generation, ver = version, k = key(period, offset), past = offset < 0
        let args = [period, "--json", "--offset", String(offset)], wantStats = layout == "stats"
        if let s = sums[k] { summary = s; error = nil }
        if wantStats, let s = statsOf[k] { stats = s }
        // un periodo passato non cresce: se c'e' gia', basta quello
        let needSum = !(past && sums[k] != nil), needStats = wantStats && !(past && statsOf[k] != nil)
        Task {
            async let sum = needSum ? run(args) : nil
            async let st = needStats ? run(args + ["--stats"]) : nil
            if let out = await sum {
                guard gen == generation else { return }  // risposta vecchia: ignorata
                if let s = decode(out, Summary.self) { summary = s; if ver == version { sums[k] = s } }
            }
            if let out = await st {
                guard gen == generation else { return }
                if let s = decode(out, Stats.self) { stats = s; if ver == version { statsOf[k] = s } }
            }
            guard gen == generation else { return }
            if wantStats { await loadHeat() }
            await prefetch(gen)
        }
    }

    private func loadHeat() async {
        let q = month, ver = version
        if let (h, at) = heats[q] {
            heat = h
            if q < 0 || Date().timeIntervalSince(at) < 600 { return }
        }
        let out = await run(["heatmap", "--json", "--offset", String(q)])
        guard ver == version, let h = decode(out, Heat.self) else { return }
        heats[q] = (h, Date())
        if q == month { heat = h }
    }

    func stepMonth(_ d: Int) { month = min(0, month + d); Task { await loadHeat() } }

    /// Il grafico segue il periodo in alto: mostra il mese in cui cade.
    private func followPeriod() {
        let cal = Calendar.current, now = Date()
        let unit: Calendar.Component = ["weekly": .weekOfYear, "monthly": .month][period] ?? .day
        guard let d = cal.date(byAdding: unit, value: offset, to: now) else { return }
        let a = cal.dateComponents([.year, .month], from: d), b = cal.dateComponents([.year, .month], from: now)
        month = min(0, (a.year! - b.year!) * 12 + a.month! - b.month!)
    }

    /// Giorno, settimana e mese correnti e il periodo prima di quello a schermo: pronti prima del clic.
    private func prefetch(_ gen: Int) async {
        let ver = version, wantStats = layout == "stats"
        for (p, o) in [("daily", 0), ("weekly", 0), ("monthly", 0), (period, offset - 1)] {
            let k = key(p, o), args = [p, "--json", "--offset", String(o)]
            if sums[k] == nil {
                let out = await run(args)
                guard gen == generation, ver == version else { return }
                sums[k] = try? JSONDecoder().decode(Summary.self, from: Data(out.utf8))
            }
            if wantStats && statsOf[k] == nil {
                let out = await run(args + ["--stats"])
                guard gen == generation, ver == version else { return }
                statsOf[k] = try? JSONDecoder().decode(Stats.self, from: Data(out.utf8))
            }
        }
    }

    func setPeriod(_ p: String) { period = p; offset = 0; sel = nil; unpick(); followPeriod(); reload() }
    func step(_ d: Int) { offset = min(0, offset + d); unpick(); followPeriod(); reload() }

    /// Dalla heatmap: vista colonne su quel giorno.
    func jump(to date: String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: date) else { return }
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
        period = "daily"
        offset = -max(0, days)
        followPeriod()
        filter = []
        sel = nil
        unpick()
        layout = "columns"  // didSet ricarica
    }

    // MARK: colonne

    /// Nome mostrato: "other" ha un'etichetta scelta dall'utente (default general).
    func display(_ name: String) -> String {
        name == "other" ? (summary?.other_name ?? "general") : name
    }

    /// Posto del container nel file: decide il colore, quindi non cambia con periodo o classifica.
    func slot(_ name: String) -> Int? {
        (summary?.containers ?? []).filter { $0.name != "other" && $0.name != ignored }
            .firstIndex { $0.name == name }
    }

    /// Dove si puo' spostare una voce dal menu del pallino.
    var targets: [String] {
        (summary?.containers ?? []).filter { $0.name != ignored && ($0.archived ?? "").isEmpty }.map(\.name)
    }

    /// Voci visibili di un tipo col filtro attuale (ignored solo se è lui il filtro).
    func items(_ kind: String) -> [Item] {
        (summary?.items ?? []).filter {
            // il Finder senza una cartella aperta sta con le cartelle, non fra le app: il suo tempo e' gia' li'
            ($0.app == "Finder" ? "path" : $0.kind) == kind && (filter.isEmpty ? $0.container != ignored : filterNames.contains($0.container))
        }
    }

    /// Container mostrati dal filtro; una cartella vale per tutti i suoi.
    var filterNames: Set<String> {
        Set(filter.flatMap { f -> [String] in
            guard f.hasPrefix("group:") else { return [f] }
            let name = String(f.dropFirst(6))
            return [name] + inFolder(name)
        })
    }

    /// I container dentro una cartella (senza il capogruppo che le da' il nome).
    func inFolder(_ name: String) -> [String] { (summary?.containers ?? []).filter { $0.group == name }.map(\.name) }

    static func filterKey(_ row: Row) -> String? {
        switch row {
        case .container(let b, _): return b.name
        case .cgroup(let name, _): return "group:" + name
        default: return nil
        }
    }

    /// Su quali container agisce un gesto su questa riga: tutti i selezionati se ne fa parte, altrimenti lei.
    func containers(at key: String) -> [String] {
        guard filter.count > 1, filter.contains(key) else { return [key.hasPrefix("group:") ? String(key.dropFirst(6)) : key] }
        let names = filterNames
        return (summary?.containers ?? []).map(\.name).filter { names.contains($0) && $0 != "other" && $0 != ignored }
    }

    func columns() -> [[Row]] {
        let cs = summary?.containers ?? []
        let real = cs.filter { $0.name != ignored && ($0.archived ?? "").isEmpty }
        let archived = cs.filter { !($0.archived ?? "").isEmpty }
        var first: [Row] = [.all]
        for b in real where (b.group ?? "").isEmpty {
            let kids = real.filter { $0.group == b.name }
            if kids.isEmpty { first.append(.container(b)); continue }
            first.append(.cgroup(name: b.name, secs: b.secs + kids.reduce(0) { $0 + $1.secs }))
            first += ([b] + kids).map { .container($0, child: true) }
        }
        first.append(.newContainer)
        if let ig = cs.first(where: { $0.name == ignored }) { first.append(.container(ig)) }
        if !archived.isEmpty {  // progetti finiti: chiusi in fondo, i dati restano
            first.append(.group(key: "archive", count: archived.count, secs: archived.reduce(0) { $0 + $1.secs }))
            if expanded.contains("archive") { first += archived.map { .container($0, child: true) } }
        }
        return [first, grouped(["site", "page"], key: "site"), grouped(["app", "doc"], key: "app"),
                flat(items("path").sorted { $0.secs > $1.secs }, key: "path")]
    }

    /// Voci >= 2m, poi il gruppo chiuso con le piccole.
    private func flat(_ all: [Item], key: String, child: Bool = false, parent: Bool = false) -> [Row] {
        let big = all.filter { $0.secs >= smallSecs }.map { Row.item($0, child: child, parent: parent) }
        let small = all.filter { $0.secs < smallSecs }
        if small.isEmpty { return big }
        let g = Row.group(key: key, count: small.count, secs: small.reduce(0) { $0 + $1.secs })
        return big + [g] + (expanded.contains(key) ? small.map { Row.item($0, child: true, parent: parent) } : [])
    }

    /// Colonne Sites/Apps: un sito con piu' pagine o un'app con piu' file diventa un gruppo
    /// (aperto finche' non lo chiudi). kinds[0] = la voce "intera" (sito o app).
    private func grouped(_ kinds: [String], key: String) -> [Row] {
        let all = kinds.flatMap { items($0) }
        var byApp: [String: [Item]] = [:]
        for it in all { byApp[it.app, default: []].append(it) }
        let apps = byApp.map { (name: $0.key, items: $0.value.sorted { $0.secs > $1.secs },
                                secs: $0.value.reduce(0) { $0 + $1.secs }) }
            .sorted { $0.secs > $1.secs }
        var rows: [Row] = []
        var small: [Item] = []
        for a in apps {
            if a.secs < smallSecs { small += a.items; continue }
            if a.items.count == 1 { rows.append(.item(a.items[0])); continue }
            rows.append(.app(name: a.name, secs: a.secs, kind: kinds[0]))
            if !collapsedApps.contains(a.name) {
                rows += flat(a.items, key: "app:" + a.name, child: true,
                             parent: a.items.contains { $0.kind == "doc" || $0.kind == "page" })  // diviso solo per container: resta il nome
            }
        }
        if !small.isEmpty {
            rows.append(.group(key: key, count: small.count, secs: small.reduce(0) { $0 + $1.secs }))
            if expanded.contains(key) { rows += small.sorted { $0.secs > $1.secs }.map { Row.item($0, child: true) } }
        }
        return rows
    }

    /// App mostrate come gruppo (con piu' file) nella vista attuale.
    var appGroups: [String] {
        columns()[1...2].flatMap { $0 }.compactMap { if case .app(let name, _, _) = $0 { return name } else { return nil } }
    }

    /// Qualcosa e' aperto? (un'app con i suoi file o un gruppo "under 2m")
    var anyOpen: Bool { !expanded.isEmpty || appGroups.contains { !collapsedApps.contains($0) } }

    /// Un clic: chiude tutto se qualcosa e' aperto, altrimenti apre tutto (anche gli "under 2m").
    func toggleAll() {
        let groups = appGroups
        if anyOpen {
            collapsedApps.formUnion(groups)
            expanded = []
        } else {
            collapsedApps.subtract(groups)
            expanded = Set(["site", "app", "path"] + groups.map { "app:" + $0 })  // chiavi dei gruppi "under 2m"
        }
    }

    /// Blocchi da disegnare con uno sfondo: un'app con i suoi file, o un gruppo "under 2m" con le sue voci.
    static func blocks(_ rows: [Row]) -> [(range: Range<Int>, group: Bool)] {
        var out: [(range: Range<Int>, group: Bool)] = []
        for (i, row) in rows.enumerated() {
            let starts: Bool, inside: Bool
            switch row {
            case .app: starts = true; inside = false
            case .group(let k, _, _): starts = !k.hasPrefix("app:"); inside = k.hasPrefix("app:")
            case .cgroup: starts = true; inside = false
            case .container(_, let child): starts = false; inside = child
            case .item(_, let child, _): starts = false; inside = child
            default: starts = false; inside = false
            }
            if inside, let last = out.last, last.group, last.range.upperBound == i {
                out[out.count - 1].range = last.range.lowerBound..<(i + 1)
            } else {
                out.append((i..<(i + 1), starts))
            }
        }
        return out
    }

    /// La voce che un tasto o un drag sposta: un file, un'app, un sito… (riga app = app intera).
    func movable(_ row: Row?) -> Item? {
        switch row {
        case .item(let it, _, _)?: return it
        case .app(let name, let secs, let kind)?:
            return Item(kind: kind, value: name, container: "", secs: secs, override: false, app: name)
        default: return nil
        }
    }

    // MARK: selezione

    func unpick() { picked = []; base = []; anchor = nil }

    func isPicked(_ row: Row) -> Bool { movable(row).map { picked.contains($0.key) } ?? false }

    /// Su cosa agisce un gesto su questa voce: tutta la selezione se ne fa parte, altrimenti solo lei.
    func acting(on item: Item) -> [Item] { picked.count > 1 && picked.contains(item.key) ? pickedItems : [item] }

    /// Solo le righe a schermo: una voce selezionata e poi nascosta non si sposta di nascosto.
    var pickedItems: [Item] { columns().dropFirst().joined().compactMap { movable($0) }.filter { picked.contains($0.key) } }

    /// Clic su una voce o un gruppo. Senza tasti un gruppo si apre o si chiude, come sempre.
    func click(_ row: Row, col: Int, index: Int, flags: NSEvent.ModifierFlags) {
        guard let it = movable(row) else { return tap(row, col: col, index: index) }
        if flags.contains(.shift) {
            extend(to: index, col: col)
        } else if flags.contains(.command) {
            sel = (col, index)
            picked.formSymmetricDifference([it.key])
            (anchor, base) = (it.key, picked)
        } else if case .app = row {
            tap(row, col: col, index: index)
        } else {
            pick(row, col: col, index: index)
        }
    }

    private func pick(_ row: Row, col: Int, index: Int) {
        sel = (col, index)
        anchor = movable(row)?.key
        picked = anchor.map { [$0] } ?? []
        base = picked
    }

    /// Tutto fra il punto di partenza e questa riga, nella stessa colonna.
    private func extend(to index: Int, col: Int) {
        let rows = columns()[col]
        guard let from = rows.firstIndex(where: { anchor != nil && movable($0)?.key == anchor }) else {
            return pick(rows[index], col: col, index: index)
        }
        sel = (col, index)
        let range = min(from, index)...max(from, index)
        picked = base.union(range.compactMap { i in
            // un gruppo aperto vale per tutti i suoi file: attraversato, entra solo se ci stanno tutti
            if case .app = rows[i], i != from, i != index {
                let end = rows[(i + 1)...].firstIndex {
                    if case .item(_, child: true, _) = $0 { return false }
                    if case .group(let k, _, _) = $0 { return !k.hasPrefix("app:") }
                    return true
                } ?? rows.count
                if end - 1 > range.upperBound { return nil }
            }
            return movable(rows[i])?.key
        })
    }

    func tap(_ row: Row, col: Int, index: Int) {
        // gruppi e "+ New container" sono azioni, non voci: il clic non li lascia selezionati
        switch row {
        case .group, .newContainer, .app: break
        default: sel = (col, index)
        }
        switch row {
        case .all, .container, .cgroup: filter = Self.filterKey(row).map { [$0] } ?? []
        case .group(let key, _, _): toggle(key)
        case .app(let name, _, _):
            if collapsedApps.contains(name) { collapsedApps.remove(name) } else { collapsedApps.insert(name) }
        case .newContainer: editing = .new(items: [], always: false)  // la riga diventa un campo
        default: break
        }
    }

    func toggle(_ kind: String) {
        if expanded.contains(kind) { expanded.remove(kind) } else { expanded.insert(kind) }
    }

    // MARK: tastiera


    /// Ritorna true se il tasto è stato usato.
    func key(_ code: UInt16, shift: Bool) -> Bool {
        let cols = columns()
        var (c, r) = sel ?? (1, -1)
        switch code {
        case 125, 126:  // ↓ ↑
            r = max(0, min(r + (code == 125 ? 1 : -1), cols[c].count - 1))
        case 123, 124:  // ← →
            let nc = c + (code == 124 ? 1 : -1)
            guard nc >= 0, nc < cols.count, !cols[nc].isEmpty else { return true }
            c = nc
            r = max(0, min(r, cols[c].count - 1))
        case 36:  // invio
            if let row = cell(cols, c, r) { tap(row, col: c, index: r) }
            return true
        case 51:  // ⌫ = ignora
            move(pickedItems, to: ignored, always: shift)
            return true
        case 53:  // esc
            if picked.isEmpty && filter.count < 2 { return false }
            if picked.isEmpty { filter = [] } else { unpick() }
            return true
        default:
            return false
        }
        guard cols[c].indices.contains(r) else { return true }
        if shift && c > 0 && (code == 125 || code == 126) { extend(to: r, col: c) } else { pick(cols[c][r], col: c, index: r) }
        if c == 0 {  // nella colonna container la selezione è il filtro
            if !shift || sideAnchor == nil { sideAnchor = r }
            let a = sideAnchor!
            filter = Set(cols[0].indices.filter { (min(a, r)...max(a, r)).contains($0) }.compactMap { Self.filterKey(cols[0][$0]) })
        }
        return true
    }

    private func cell(_ cols: [[Row]], _ c: Int, _ r: Int) -> Row? {
        cols.indices.contains(c) && cols[c].indices.contains(r) ? cols[c][r] : nil
    }

    // MARK: scritture

    /// Una o piu' voci insieme: una sola copia di sicurezza, quindi un solo ⌘Z.
    /// ponytail: un processo ttt per voce; se le selezioni diventano enormi, un comando che le prende tutte.
    func move(_ items: [Item], to container: String, always: Bool) {
        guard let s = summary else { return }
        var seen: Set<String> = []  // lo stesso file diviso fra due container e' uno spostamento solo
        let cmds: [[String]] = items.compactMap { item in
            if !always && item.container == container { return nil }
            let args = ["move", item.kind, item.value, container]
                + (always ? ["--always"] : ["--from", s.from, "--to", s.to])
                // file e pagine: la regola "sempre" resta legata alla loro app o sito
                + (always && ["doc", "page"].contains(item.kind) ? ["--in", item.app] : [])
            return seen.insert(args.joined(separator: "\0")).inserted ? args : nil
        }
        if cmds.isEmpty { return }
        unpick()
        batch(cmds) { "moved \($0) items to '\(self.display(container))'" }
    }

    /// Piu' comandi come una modifica sola: una copia di sicurezza, un ⌘Z.
    private func batch(_ cmds: [[String]], _ say: @escaping (Int) -> String) {
        if cmds.isEmpty { return }
        enqueue {
            var done = 0, last = "", failed: String?
            for args in cmds {
                last = await self.run(args + (done > 0 ? ["--no-backup"] : []))
                let ok = last.hasPrefix("moved") || last.hasPrefix("archived")
                    || ["now always goes to", "is now grouped", "no longer grouped", "is active again"].contains(where: last.contains)
                if ok { done += 1 } else { failed = failed ?? last }
            }
            if done > 0 { self.undoable += 1 }
            self.show(cmds.count == 1 ? last : say(done) + (failed.map { ". Not done: \(cmds.count - done) (\($0))" } ?? ""))
        }
    }

    /// Scritture in fila: due ttt in parallelo perderebbero uno spostamento (read-modify-write).
    private var chain: Task<Void, Never>?
    private func write(_ args: [String], then: @escaping (String) -> Void = { _ in }) {
        enqueue {
            let out = await self.run(args)
            then(out)
            self.show(out)
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let prev = chain
        chain = Task {
            await prev?.value
            await work()
            forget()  // i totali sono cambiati
            reload()
        }
    }

    /// Invio nel campo della colonna: crea (e sposta le voci rilasciate) o rinomina. Validazione in ttt.
    func submit(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard let e = editing else { return }
        editing = nil
        if name.isEmpty { return }
        switch e {
        case .rename(let old):
            if name != display(old) {
                colors[name] = colors[old]  // il vecchio nome resta: serve se si annulla
                counted(["containers", "rename", old, name])
            }
        case .new(let items, let always):
            if items.isEmpty {
                counted(["containers", "new", name])
            } else {
                move(items, to: name, always: always)  // move crea il container
            }
        }
    }

    func archive(_ names: [String], _ on: Bool) {
        filter = []  // le righe si spostano: niente filtro su qualcosa che non si vede piu'
        batch(names.map { ["containers", on ? "archive" : "unarchive", $0] }) { "\(on ? "archived" : "unarchived") \($0) containers" }
    }

    /// Scrittura che ⌘Z puo' annullare (se ttt non ha risposto con un errore).
    private func counted(_ args: [String]) {
        write(args) { out in
            if !["no ", "can't", "invalid", "usage", "error", "container '"].contains(where: out.hasPrefix) {
                self.undoable += 1
            }
        }
    }

    /// CSV di un container (periodo visto o tutto) salvato dove sceglie l'utente.
    func export(_ name: String, all: Bool) {
        guard let s = summary else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(display(name))-\(all ? "all" : s.from == s.to ? s.from : s.from + "_" + s.to).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let args = ["export", name] + (all ? [] : ["--from", s.from, "--to", s.to])
        Task {
            let csv = await run(args)
            guard csv.hasPrefix("date,") else { show(csv); return }
            do {
                try (csv + "\n").write(to: url, atomically: true, encoding: .utf8)
                show("Exported \(url.lastPathComponent)")
            } catch { show("Export failed: \(error.localizedDescription)") }
        }
    }

    /// Container in una cartella, quella di `parent` (nil = fuori).
    func group(_ names: [String], under parent: String?) {
        filter = []
        let cmds = names.filter { $0 != parent }.map { n in parent.map { ["containers", "group", n, $0] } ?? ["containers", "ungroup", n] }
        batch(cmds) { n in parent.map { "grouped \(n) containers under \($0)" } ?? "took \(n) containers out of their folder" }
    }

    /// Scioglie una cartella: i container restano, uno per riga.
    func release(_ folder: String) { group(inFolder(folder), under: nil) }

    /// Solo le mosse fatte da questa finestra: mai tornare a backup vecchi di giorni.
    func undo() {
        guard undoable > 0 else { show("Nothing to undo in this window"); return }
        undoable -= 1
        write(["undo"])
    }

    func show(_ msg: String) {
        message = msg.prefix(1).uppercased() + msg.dropFirst()  // i messaggi di ttt sono minuscoli
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { message = nil }
        }
    }
}
