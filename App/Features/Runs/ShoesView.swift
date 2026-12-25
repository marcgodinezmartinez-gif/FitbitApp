import SwiftUI
import Insights
import Store
import RunKit

/// Zapatillas: los kilómetros de cada par frente a los que aguanta, y aviso cuando toca cambiarlas (doc. 18 §6).
struct ShoesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Shoe?
    @State private var adding = false

    var body: some View {
        let runs = model.runs
        let km = runs.history.shoeKilometers(shoes: runs.shoes, assignments: runs.assignments)
        let active = runs.shoes.filter { !$0.retired }, retired = runs.shoes.filter(\.retired)
        // La protagonista: el par que se asigna solo o, si no hay, el primero.
        let main = active.first(where: \.isDefault) ?? active.first
        let others = active.filter { $0.id != main?.id }
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let main {
                    row(main) { MainShoe(shoe: main, km: km[main.id] ?? main.startKm) }
                    if !others.isEmpty {
                        SectionTitle("También en uso")
                        ForEach(others) { shoe in row(shoe) { ShoeCard(shoe: shoe, km: km[shoe.id] ?? shoe.startKm) } }
                    }
                } else {
                    StateCard(symbol: "shoe.fill", title: retired.isEmpty ? "Aún no has añadido zapatillas" : "No tienes zapatillas en uso",
                              message: "Verás cuántos kilómetros lleva cada par y cuándo cambiarlo.", actionTitle: "Añadir zapatillas") {
                        adding = true
                    }
                    .padding(.top, 8)
                }
                if !retired.isEmpty { RetiredShoes(shoes: retired, km: km) { editing = $0 }.padding(.top, others.isEmpty ? 8 : 0) }
                if main != nil {
                    Text("Las predeterminadas se asignan solas a tus carreras desde el día en que las añades; en cada carrera puedes elegir otras.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.top, 4)
                }
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Zapatillas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Añadir zapatillas")
            }
        }
        .sheet(isPresented: $adding) { ShoeEditor(shoe: nil) }
        .sheet(item: $editing) { shoe in ShoeEditor(shoe: shoe) }
    }

    /// Al tocar un par se abre su ficha.
    private func row<Content: View>(_ shoe: Shoe, @ViewBuilder content: () -> Content) -> some View {
        Button { editing = shoe } label: { content() }.buttonStyle(.pressable).accessibilityHint("Abre su ficha")
    }
}

/// Cuánto les queda a unas zapatillas: el color va siempre con su símbolo y su frase.
private struct ShoeWear {
    let km: Double
    let limit: Double

    init(_ shoe: Shoe, km: Double) { (self.km, limit) = (km, shoe.limitKm) }

    var share: Double { km / max(1, limit) }
    private var isOver: Bool { km >= limit }
    /// Desde el 80 % del límite.
    private var isNear: Bool { km >= 0.8 * limit }

    var color: Color { isOver ? Palette.recoveryLow : (isNear ? Palette.recoveryMedium : Palette.recoveryHigh) }
    var symbol: String { isOver ? "exclamationmark.triangle.fill" : (isNear ? "exclamationmark.circle.fill" : "checkmark.circle.fill") }

    var text: String {
        if isOver { return "Ya pasan de \(Format.thousands(limit)) km: plantéate cambiarlas." }
        let left = "Les quedan unos \(Format.thousands(limit - km)) km"
        return isNear ? "\(left): ve buscando otras." : "\(left)."
    }

    /// El bisel de la esfera: hasta el 80 % van bien; en el último tramo, toca ir buscando otras.
    var bezel: [DialArc] {
        let end = isOver ? Palette.recoveryLow : Palette.recoveryMedium
        return [DialArc(range: 0...0.8, color: Palette.recoveryHigh, isOn: !isNear, mark: .symbol("checkmark")),
                DialArc(range: 0.8...1, color: end, isOn: isNear, mark: .symbol("exclamationmark.triangle.fill"))]
    }

    /// Los km de cada marca de la esfera, para que salgan entre 100 y 160; las largas, cada 100 km.
    private var step: Double { limit <= 300 ? 2 : (limit <= 800 ? 5 : 10) }
    var ticks: Int { max(20, Int((limit / step).rounded())) }
    var major: Int { Int(100 / step) }

    var spoken: String { "\(Format.thousands(km)) de \(Format.thousands(limit)) km. \(text)" }
}

/// La frase que acompaña al color de un par.
private struct WearNote: View {
    let wear: ShoeWear

    var body: some View {
        Label(wear.text, systemImage: wear.symbol).labelStyle(TintedIconLabel(tint: wear.color))
            .font(.subheadline).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// El par que usas: una esfera que se llena hasta los kilómetros que aguanta.
private struct MainShoe: View {
    let shoe: Shoe
    let km: Double

    var body: some View {
        let wear = ShoeWear(shoe, km: km)
        VStack(alignment: .leading, spacing: 14) {
            // Si ya tenían kilómetros, cuántos son de antes y cuántos has corrido con ellas.
            DialStage(color: wear.color,
                      topLeading: shoe.startKm > 0 ? DialNote(value: "\(Format.thousands(shoe.startKm)) km", caption: "ya tenían") : nil,
                      topTrailing: shoe.startKm > 0 ? DialNote(value: "\(Format.thousands(km - shoe.startKm)) km", caption: "en carreras") : nil) {
                Dial(progress: wear.share, color: wear.color, ticks: wear.ticks, major: wear.major, bezel: wear.bezel) { u in
                    DialCenter(title: "Kilómetros", value: km, format: { Format.thousands($0) }, unit: u) {
                        Text("de \(Format.thousands(shoe.limitKm))")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AdaptiveRow(alignment: .center, spacing: 10) {
                        Text(shoe.name).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                        if shoe.isDefault { Pill(text: "Predeterminadas", symbol: "checkmark") }
                    }
                    Spacer(minLength: 8)
                    Chevron()
                }
                WearNote(wear: wear)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shoe.name + (shoe.isDefault ? ", predeterminadas" : ""))
        .accessibilityValue(wear.spoken + (shoe.startKm > 0 ? " Ya tenían \(Format.thousands(shoe.startKm)) km." : ""))
    }
}

/// Otro par en uso, con la escala de la esfera en recto.
private struct ShoeCard: View {
    let shoe: Shoe
    let km: Double

    var body: some View {
        let wear = ShoeWear(shoe, km: km)
        Card(spacing: 10) {
            SectionHeader(title: shoe.name, opens: true)
            AdaptiveRow(spacing: 6) {
                Quantity(Format.thousands(km), unit: "km", size: 34)
                Text("de \(Format.thousands(shoe.limitKm))").font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            TickMeter(progress: wear.share, color: wear.color, count: 40, height: 26)
            WearNote(wear: wear)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shoe.name)
        .accessibilityValue(wear.spoken)
    }
}

/// Las retiradas, plegadas: se quedan por si quieres mirar lo que duraron.
private struct RetiredShoes: View {
    let shoes: [Shoe]
    let km: [String: Double]
    let open: (Shoe) -> Void
    @State private var isExpanded = false

    var body: some View {
        Card {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(spacing: 0) {
                    ForEach(shoes) { shoe in
                        RowDivider()
                        Button { open(shoe) } label: { row(shoe) }.buttonStyle(.pressable).accessibilityHint("Abre su ficha")
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Retiradas").font(.headline).foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 8)
                    Text(RunFormat.count(shoes.count, "par", "pares")).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .tint(Palette.textSecondary)
            // La fila ya mide lo que un dedo: el margen de la tarjeta la dejaría muy alta.
            .padding(.vertical, -10)
        }
    }

    private func row(_ shoe: Shoe) -> some View {
        HStack(spacing: 8) {
            AdaptiveRow {
                Text(shoe.name).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Quantity(Format.thousands(km[shoe.id] ?? shoe.startKm), unit: "km", size: 18, weight: .semibold)
                Text("de \(Format.thousands(shoe.limitKm))").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            Chevron()
        }
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// La ficha de un par: su nombre, los kilómetros que tenía y los que aguanta. Sin par, uno nuevo.
struct ShoeEditor: View {
    let shoe: Shoe?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var startKm = 0.0
    @State private var limitKm = 700.0
    @State private var isDefault = false
    @State private var retired = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            AppForm {
                Section { TextField("Nombre (p. ej. Pegasus 41)", text: $name) }
                Section {
                    Stepper(value: $startKm, in: 0...3000, step: 10) { figure("Km que ya tenían", startKm) }
                    Stepper(value: $limitKm, in: 200...1500, step: 50) { figure("Cambiarlas a los", limitKm) }
                } footer: {
                    Text("Unas zapatillas de entrenamiento suelen durar 500–800 km; las de competición, 300–500.")
                }
                Section {
                    Toggle("Predeterminadas", isOn: $isDefault).disabled(retired)
                    if shoe != nil { Toggle("Retiradas", isOn: $retired) }
                } footer: {
                    Text("Las predeterminadas se asignan solas a tus carreras.")
                }
                .switchTint()
                if shoe != nil {
                    Section { deleteButton }
                }
            }
            .navigationTitle(shoe == nil ? "Nuevas zapatillas" : "Editar zapatillas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") { save() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard let shoe else { return }
                name = shoe.name
                startKm = shoe.startKm
                limitKm = shoe.limitKm
                isDefault = shoe.isDefault
                retired = shoe.retired
            }
        }
    }

    private func figure(_ title: String, _ km: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.footnote).foregroundStyle(Palette.textSecondary)
            Quantity(Format.thousands(km), unit: "km", size: 24, weight: .semibold)
        }
        .accessibilityElement(children: .combine)
    }

    private var deleteButton: some View {
        Button("Borrar", role: .destructive) { confirmDelete = true }
            .confirmationDialog("¿Borrar estas zapatillas?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) { delete() }
            } message: {
                Text("Las carreras que tenían asignadas quedan sin zapatillas.")
            }
    }

    private func save() {
        var list = model.runs.shoes
        var s = shoe ?? Shoe(name: name)
        s.name = name.trimmingCharacters(in: .whitespaces)
        s.startKm = startKm
        s.limitKm = limitKm
        s.isDefault = isDefault && !retired
        s.retired = retired
        if s.isDefault { for i in list.indices { list[i].isDefault = false } }
        if let i = list.firstIndex(where: { $0.id == s.id }) { list[i] = s } else { list.append(s) }
        model.runs.saveShoes(list, model: model)
        dismiss()
    }

    private func delete() {
        guard let shoe else { return }
        model.runs.saveShoes(model.runs.shoes.filter { $0.id != shoe.id }, model: model)
        dismiss()
    }
}
