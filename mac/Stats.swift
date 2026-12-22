import SwiftUI

struct DayAvg: Codable, Hashable { let day: String; let avg: Int }
struct Top: Codable, Hashable { let kind, value: String; let secs: Int }
struct Stats: Codable {
    let by_weekday: [DayAvg]
    let top: [Top]
}
struct HeatDay: Codable { let date: String; let secs: Int; let slots: [Int] }  // 24 ore: indice in names, -1 = vuota
struct Heat: Codable { let from, to, first: String; let names: [String]; let days: [HeatDay] }

struct StatsView: View {
    @ObservedObject var store: Store

    var body: some View {
        HStack(spacing: 12) {  // riempie la finestra: meta' e meta', a tutta altezza
            panel { DotMatrix(store: store) }
            VStack(spacing: 12) {
                panel { section("Top items") { top } }
                panel { section("Average by weekday") { weekdays } }.frame(height: 206)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    func panel<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }

    func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: elenchi

    /// Riga del registro: nome, barra sottile, durata in colonna.
    func ledger(_ name: String, share: Double, secs: Int) -> some View {
        HStack(spacing: 8) {
            Text(name).lineLimit(1).frame(width: 30, alignment: .leading)
            GeometryReader { g in
                Capsule().fill(Color.primary.opacity(0.3)).frame(width: secs > 0 ? max(2, g.size.width * share) : 0, height: 4)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            Dur(secs: secs)
        }
    }

    @ViewBuilder var weekdays: some View {
        if let st = store.stats {
            let most = Double(max(1, st.by_weekday.map(\.avg).max() ?? 1))
            VStack(spacing: 0) {
                ForEach(st.by_weekday, id: \.day) { d in
                    ledger(d.day, share: Double(d.avg) / most, secs: d.avg)
                        .frame(maxHeight: 24)  // si stringono con la finestra
                }
            }
            .help("Only days with at least 30 minutes")
        } else { ProgressView() }
    }

    @ViewBuilder var top: some View {
        if let st = store.stats {
            GeometryReader { g in  // l'altezza la decide il grafico: solo le voci che ci stanno intere
                VStack(spacing: 4) {
                    ForEach(st.top.prefix(Int((g.size.height + 4) / 24)), id: \.self) { t in
                        HStack(spacing: 8) {
                            Image(systemName: kindIcon[t.kind] ?? "questionmark").opacity(0.6).frame(width: 16)
                            Text(t.kind == "path" ? shortPath(t.value) : t.value)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Dur(secs: t.secs)
                        }
                        .frame(height: 20)
                    }
                }
            }
        } else { ProgressView() }
    }
}

/// Un mese a punti: una riga per giorno, un punto per ora, il colore del container prevalente.
struct DotMatrix: View {
    @ObservedObject var store: Store
    @State private var spot: (day: Int, slot: Int)?
    static let iso = formatter("yyyy-MM-dd"), nice = formatter("EEE d MMM"), row = formatter("EEE d"), month = formatter("MMMM yyyy")
    static let left: CGFloat = 52, foot: CGFloat = 20, slots = 24  // colonna dei giorni, riga delle ore

    static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f; return d
    }

    /// Tutti i giorni del mese a schermo.
    var days: [Date] {
        guard let h = store.heat, let a = Self.iso.date(from: h.from), let b = Self.iso.date(from: h.to) else { return [] }
        let cal = Calendar(identifier: .gregorian)
        return (0...(cal.dateComponents([.day], from: a, to: b).day ?? 0)).compactMap { cal.date(byAdding: .day, value: $0, to: a) }
    }

    var body: some View {
        let days = days
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Button { store.stepMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 20) }
                    .disabled((store.heat?.first ?? "") >= (store.heat?.from ?? "")).help("Previous month")
                Button { store.stepMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 20) }
                    .disabled(store.month == 0).help("Next month")
                Text(title(days)).font(.system(size: 13, weight: .medium)).padding(.leading, 4)
                Text(fmtDur((store.heat?.days ?? []).reduce(0) { $0 + $1.secs })).foregroundStyle(.secondary).padding(.leading, 4)
            }
            .buttonStyle(.borderless).lineLimit(1)
            Text(detail(days)).font(.system(size: 11)).foregroundStyle(spot == nil ? .secondary : .primary).lineLimit(1)
            if let heat = store.heat {
                GeometryReader { g in
                    grid(heat, days, px: max(1, g.size.width - Self.left) / CGFloat(Self.slots),
                         py: max(1, g.size.height - Self.foot) / CGFloat(max(1, days.count)))
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    func title(_ days: [Date]) -> String { days.first.map { Self.month.string(from: $0) } ?? "…" }

    func detail(_ days: [Date]) -> String {
        guard let s = spot, let heat = store.heat, days.indices.contains(s.day) else { return "Click a day to open it" }
        let d = days[s.day], day = heat.days.first { $0.date == Self.iso.string(from: d) }
        let n = day?.slots[s.slot] ?? -1
        return Self.nice.string(from: d) + String(format: " %02d:00", s.slot)
            + " · \(n < 0 ? "–" : store.display(heat.names[n])) · \(fmtDur(day?.secs ?? 0)) that day"
    }

    func grid(_ heat: Heat, _ days: [Date], px: CGFloat, py: CGFloat) -> some View {
        let byDate = Dictionary(heat.days.map { ($0.date, $0.slots) }, uniquingKeysWith: { a, _ in a })
        let cal = Calendar.current, today = cal.startOfDay(for: Date()), left = Self.left, dot = min(px, py) * 0.6
        let now = days.firstIndex(of: today), bottom = CGFloat(days.count) * py
        /// Giorno e ora sotto un punto, se il giorno e' gia' arrivato. Sull'etichetta vale la riga.
        func hit(_ q: CGPoint) -> (day: Int, slot: Int)? {
            let i = Int((q.y / py).rounded(.down)), x = Int((max(0, q.x - left) / px).rounded(.down))
            return days.indices.contains(i) && days[i] <= today && x < Self.slots ? (i, x) : nil
        }
        return Canvas { ctx, _ in
            func text(_ t: String, _ at: CGPoint, bold: Bool = false) {
                ctx.draw(Text(t).font(.system(size: 10, weight: bold ? .bold : .regular, design: .monospaced))
                    .foregroundStyle(bold ? Color.accentColor : .secondary), at: at, anchor: .leading)
            }
            for h in stride(from: 0, to: 24, by: 3) { text(String(format: "%02d", h), CGPoint(x: left + (CGFloat(h) + 0.5) * px - 6, y: bottom + 12)) }
            var empty = Path(), dots: [Int: Path] = [:]  // un solo tracciato per colore
            for (i, d) in days.enumerated() {
                let slots = byDate[Self.iso.string(from: d)], y = CGFloat(i) * py
                for x in 0..<Self.slots {
                    let n = slots?[x] ?? -1
                    let r = CGRect(x: left + CGFloat(x) * px + (px - dot) / 2, y: y + (py - dot) / 2, width: dot, height: dot)
                    if n < 0 { empty.addEllipse(in: r) } else { dots[n, default: Path()].addEllipse(in: r) }
                }
                // etichette: i lunedi' e oggi; un lunedi' attaccato a oggi cede il posto
                if i == now || (cal.component(.weekday, from: d) == 2 && abs(i - (now ?? -9)) * Int(py) >= 12) {
                    text(Self.row.string(from: d), CGPoint(x: 0, y: max(6, y + py / 2)), bold: i == now)
                }
            }
            ctx.fill(empty, with: .color(.primary.opacity(0.07)))
            for (n, path) in dots {
                let name = heat.names[n]
                ctx.fill(path, with: .color(store.color(name).opacity(store.lit(name) ? 1 : 0.15)))
            }
        }
        .frame(width: left + CGFloat(Self.slots) * px, height: bottom + Self.foot)
        .overlay(alignment: .topLeading) {  // il giorno sotto il mouse
            if let s = spot {
                RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.4))
                    .frame(width: CGFloat(Self.slots) * px, height: py).offset(x: left, y: CGFloat(s.day) * py).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let q) = phase { spot = hit(q) } else { spot = nil }
        }
        .gesture(SpatialTapGesture().onEnded { t in
            if let h = hit(t.location) { store.jump(to: Self.iso.string(from: days[h.day])) }
        })
        .accessibilityLabel(title(days))
    }
}
