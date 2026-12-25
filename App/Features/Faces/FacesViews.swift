import SwiftUI
import UIKit
import FaceKit

// Apartado «Esferas del Apple Watch» (doc. 19): la que enseña el reloj al abrir Recupera, las demás, la galería de plantillas y el editor, con
// la vista previa siempre a la vista. Se guardan en el iPhone y se mandan solas al reloj, donde se ven dentro de la app de Recupera.

struct FacesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var library = FaceLibrary()
    @State private var editing: EditingFace?
    @State private var choosingTemplate = false
    @State private var deleting: FaceDesign?
    @State private var link = WatchLink.shared

    /// Lo del iPhone y, para ver cómo quedan, valores de ejemplo de lo que mide el reloj.
    private var previewData: FaceData { WatchLink.faceData(model: model).merged(withWatch: .demo()) }

    var body: some View {
        let data = previewData
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let first = library.designs.first { worn(first, data: data) }
                WatchStatusCard(link: link, demo: model.settings.demoMode)
                SectionTitle(library.designs.isEmpty ? "Tus esferas" : "Más esferas")
                others(data)
                SectionTitle("En el reloj")
                FacesHowToCard()
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Esferas del Watch")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { item in
            NavigationStack {
                FaceEditorView(design: item.design, isNew: item.isNew, data: previewData) { saved in
                    update { $0.save(saved) }
                } onDelete: {
                    update { $0.delete(item.design.id) }
                }
            }
        }
        .sheet(isPresented: $choosingTemplate) {
            NavigationStack {
                TemplateGallery(data: previewData) { template in
                    choosingTemplate = false
                    editing = EditingFace(design: template.defaultDesign(), isNew: true)
                }
            }
        }
        .confirmationDialog("¿Borrar «\(deleting?.name ?? "")»?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { design in
            Button("Borrar", role: .destructive) { update { $0.delete(design.id) } }
        } message: { _ in
            Text("Desaparece también del reloj.")
        }
        .onAppear {
            library = WatchLink.library(db: model.db)
            if AppModel.screenshotScreen == "face-editor", editing == nil, let first = library.designs.first { edit(first) }
        }
    }

    // MARK: La que llevas

    /// El reloj abre por la primera de la lista: es la que se ve aquí en grande, con sus segundos en marcha.
    private func worn(_ design: FaceDesign, data: FaceData) -> some View {
        VStack(spacing: 14) {
            Button { edit(design) } label: {
                VStack(spacing: 12) {
                    WatchPreview(design: design, data: data, night: design.startsInNightMode, live: true)
                        .frame(height: 292).accessibilityHidden(true)
                    VStack(spacing: 2) {
                        Text(design.name).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary)
                        Text("\(info(design)) · la primera en el reloj").font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            HStack(spacing: 10) {
                Button("Editar") { edit(design) }.fontWeight(.semibold)
                Menu { actions(design) } label: { Image(systemName: "ellipsis").frame(width: 22, height: 22) }
                    .menuStyle(.button).buttonBorderShape(.circle)
                    .accessibilityLabel("Más opciones de \(design.name)")
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4).padding(.bottom, 12)
        .glow(Color(design.accent), strength: 0.7)
    }

    // MARK: Las demás

    private func others(_ data: FaceData) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Metrics.gap), count: typeSize.isAccessibilitySize ? 1 : 2)
        let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        return LazyVGrid(columns: columns, spacing: Metrics.gap) {
            ForEach(library.designs.dropFirst()) { design in
                Button { edit(design) } label: {
                    FaceTile(name: design.name, info: info(design)) {
                        WatchPreview(design: design, data: data, night: design.startsInNightMode).accessibilityHidden(true)
                    }
                    .background(CardBackground())
                }
                .buttonStyle(.pressable)
                .contentShape(.contextMenuPreview, shape)
                .contextMenu { actions(design) }
            }
            Button { choosingTemplate = true } label: {
                FaceTile(name: "Nueva esfera", info: "Elige una plantilla") {
                    IconBadge(symbol: "plus", size: 56).accessibilityHidden(true)
                }
                .overlay { shape.strokeBorder(Palette.band, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])) }
            }
            .buttonStyle(.pressable)
        }
    }

    /// Si no le has cambiado el nombre, el de la plantilla sobraría: en su lugar, cómo es.
    private func info(_ design: FaceDesign) -> String {
        design.name == design.template.name ? design.template.summaryShort : design.template.name
    }

    /// Lo que se puede hacer con una esfera: en el botón «…» de la primera y, en las demás, al mantenerlas pulsadas.
    @ViewBuilder
    private func actions(_ design: FaceDesign) -> some View {
        let index = library.designs.firstIndex(of: design)
        Button { update { _ = $0.duplicate(design.id) } } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
        if let index, index > 0 {
            Button { update { $0.move(from: index, to: index - 1) } } label: { Label("Antes", systemImage: "arrow.left") }
        }
        if let index, index < library.designs.count - 1 {
            Button { update { $0.move(from: index, to: index + 1) } } label: { Label("Después", systemImage: "arrow.right") }
        }
        Button(role: .destructive) { deleting = design } label: { Label("Borrar", systemImage: "trash") }
    }

    private func edit(_ design: FaceDesign) { editing = EditingFace(design: design, isNew: false) }

    /// Cambia tus esferas, las guarda y las manda al reloj.
    private func update(_ change: (inout FaceLibrary) -> Void) {
        withAnimation(.snappy) { change(&library) }
        if AppModel.screenshotScreen == nil { WatchLink.save(library, db: model.db) }
        WatchLink.shared.push(model: model)
    }
}

struct EditingFace: Identifiable {
    var design: FaceDesign
    var isNew: Bool
    var id: String { design.id }
}

/// Una casilla de la cuadrícula. La de añadir usa la misma: así miden igual.
private struct FaceTile<Picture: View>: View {
    var name: String
    var info: String
    @ViewBuilder var picture: Picture

    var body: some View {
        VStack(spacing: 12) {
            picture.frame(height: 166)
            VStack(spacing: 1) {
                Text(name).font(.headline).foregroundStyle(Palette.textPrimary)
                Text(info).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(.vertical, Metrics.page).padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Si el reloj está listo y cuándo se mandaron las esferas por última vez.
private struct WatchStatusCard: View {
    let link: WatchLink
    let demo: Bool

    var body: some View {
        Callout(symbol: link.isReady ? "applewatch.radiowaves.left.and.right" : "applewatch.slash", title: title, message: detail, tint: tint)
            .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        if link.isReady { return Palette.recoveryHigh }
        return link.isPaired ? Palette.recoveryMedium : Palette.textSecondary
    }

    private var title: String {
        if link.isReady { return "En tu Apple Watch" }
        return link.isPaired ? "Falta la app en el reloj" : "Sin Apple Watch emparejado"
    }

    private var detail: String {
        if link.isReady {
            if demo { return "En el modo demostración no se manda nada al reloj: tus esferas le llegan al salir de él." }
            if let sent = link.lastSentAt {
                return "Tus esferas y tus datos se mandan solos. Último envío: \(sent.formatted(date: .omitted, time: .shortened))."
            }
            return "Tus esferas y tus datos se mandan solos cada vez que cambian."
        }
        if link.isPaired { return "Instálala desde la app Watch del iPhone (Apps disponibles) o activa la instalación automática." }
        return "Puedes diseñar tus esferas igualmente: se mandarán cuando emparejes el reloj."
    }
}

/// Cómo se usan en el reloj (y por qué no son esferas del sistema).
private struct FacesHowToCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            Card(spacing: 18) {
                step("hand.draw", "Pasar de una a otra", "Abre Recupera en el Watch y desliza.")
                step("digitalcrown.horizontal.arrow.clockwise", "Modo noche",
                     "Gira la corona hacia arriba para verlo todo en rojo y hacia abajo para quitarlo.")
                step("clock.arrow.circlepath", "Que se quede puesta",
                     "En el reloj, Ajustes › General › Volver al reloj › Recupera › Después de 1 hora.")
                step("square.grid.2x2", "Volver con un toque", "En tu esfera de Apple, añade la complicación «Mis esferas» de Recupera.")
            }
            Text("Apple no deja que ninguna app instale esferas propias en el reloj, así que estas se ven dentro de la app de Recupera.")
                .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private func step(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
                Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Plantillas

extension FaceTemplate {
    /// Una línea para la galería.
    var summaryShort: String {
        switch self {
        case .ultraModular: return "Estilo Modular Ultra"
        case .wayfinder: return "Estilo Wayfinder"
        case .recovery: return "Anillo de recuperación"
        case .analog: return "Agujas clásicas"
        case .digital: return "Hora enorme"
        }
    }
}

struct TemplateGallery: View {
    let data: FaceData
    let onChoose: (FaceTemplate) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.gap) {
                ForEach(FaceTemplate.allCases) { template in
                    Button { onChoose(template) } label: { row(template) }.buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Elige una plantilla")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
    }

    private func row(_ template: FaceTemplate) -> some View {
        Card {
            AdaptiveRow(alignment: .center, spacing: 18) {
                WatchPreview(design: template.defaultDesign(id: "preview-\(template.rawValue)"), data: data)
                    .frame(width: 116, height: 142).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(template.name).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    Text(template.summary).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Editor

struct FaceEditorView: View {
    @State var design: FaceDesign
    let isNew: Bool
    let data: FaceData
    let onSave: (FaceDesign) -> Void
    var onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var night = false
    @State private var confirmDelete = false

    var body: some View {
        // El reloj no se desplaza con las opciones: se ve cómo queda cada cambio.
        VStack(spacing: 0) {
            preview
            AppForm {
                Section("Nombre") { TextField("Nombre", text: $design.name) }
                colorSection
                timeSection
                dataSection
                nightSection
                if !isNew, onDelete != nil { deleteSection }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .overlay(alignment: .top) { fade }
        }
        .screenBackground()
        .navigationTitle(isNew ? "Nueva esfera" : "Editar esfera")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Añadir" : "Guardar") {
                    var d = design.normalized()
                    d.updatedAt = Date()
                    onSave(d)
                    Haptics.success()
                    dismiss()
                }
            }
        }
        .onAppear { night = design.startsInNightMode }
    }

    // MARK: Vista previa

    private var preview: some View {
        WatchPreview(design: design.normalized(), data: data, night: night, live: true)
            .frame(height: 236)
            .frame(maxWidth: .infinity)
            .padding(.top, 4).padding(.bottom, 12)
            // La luz sube por debajo de la barra y se apaga justo donde empiezan las opciones.
            .background(alignment: .bottom) { Glow(color: Color(design.accent), strength: 0.8).frame(height: 400).padding(.horizontal, -140) }
            .overlay(alignment: .bottomTrailing) { nightButton.padding(.trailing, Metrics.page).padding(.bottom, 12) }
    }

    /// Cómo se ve en rojo, sin cambiar el diseño.
    private var nightButton: some View {
        Button {
            night.toggle()
            Haptics.selection()
        } label: {
            Image(systemName: night ? "moon.fill" : "moon").font(.body.weight(.semibold))
                .foregroundStyle(night ? Palette.onColor : Palette.textPrimary)
                .frame(width: 46, height: 46)
                .background(night ? Palette.accent : Palette.surface, in: Circle())
                .overlay { Circle().strokeBorder(Palette.hairline, lineWidth: night ? 0 : 1) }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Ver en modo noche")
        .accessibilityAddTraits(night ? .isSelected : [])
    }

    /// Las filas se desvanecen debajo del reloj en vez de cortarse.
    private var fade: some View {
        LinearGradient(colors: [Palette.bg, Palette.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 14).allowsHitTesting(false)
    }

    // MARK: Opciones

    private var colorSection: some View {
        Section("Color") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 4) {
                ForEach(FaceColor.presets) { swatch($0) }
            }
            ColorPicker("Otro color", selection: Binding(get: { Color(design.accent) }, set: { setAccent(FaceColor(uiColor: UIColor($0))) }),
                        supportsOpacity: false)
            AdaptiveRow(alignment: .center) {
                Text("Fondo")
                Spacer(minLength: 16)
                Picker("Fondo", selection: Binding(get: { BackgroundChoice(design.background) }, set: { setBackground($0) })) {
                    ForEach(BackgroundChoice.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: 230)
            }
        }
    }

    private func swatch(_ preset: NamedFaceColor) -> some View {
        let isOn = design.accent == preset.color
        return Button {
            withAnimation(.snappy) { setAccent(preset.color) }
            Haptics.selection()
        } label: {
            // El filo, para que el blanco se vea sobre el tema claro.
            Circle().fill(Color(preset.color)).frame(width: 32, height: 32)
                .overlay { Circle().strokeBorder(Palette.band, lineWidth: 1) }
                .padding(5)
                .overlay { Circle().strokeBorder(Palette.textPrimary, lineWidth: isOn ? 2.5 : 0) }
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var timeSection: some View {
        Section("Hora") {
            Picker("Letra", selection: $design.font) {
                ForEach(FaceFont.allCases) { Text($0.name).tag($0) }
            }
            if !design.template.hasHands { Toggle("24 horas", isOn: $design.use24h).switchTint() }
            Toggle(design.template.hasHands ? "Segundero" : "Segundos", isOn: $design.showSeconds).switchTint()
            if design.template.hasHands {
                Picker("Marcas", selection: $design.dial) {
                    ForEach(FaceDial.allCases) { Text($0.name).tag($0) }
                }
            }
            if design.template.bezels.count > 1 {
                Picker("Bisel", selection: $design.bezel) {
                    ForEach(design.template.bezels) { Text($0.name).tag($0) }
                }
            }
        }
    }

    private var dataSection: some View {
        Section {
            ForEach(design.template.slots) { slot in
                Picker(slot.name, selection: Binding(get: { design.complication(slot.id) }, set: { design.slots[slot.id] = $0 })) {
                    ForEach(FaceComplication.options(for: slot.kind)) { Text($0.name).tag($0) }
                }
            }
        } header: {
            Text("Datos")
        } footer: {
            Text(dataFooter)
        }
    }

    private var nightSection: some View {
        Section {
            Toggle("Empezar en modo noche", isOn: $design.startsInNightMode).switchTint()
        } footer: {
            Text("En el reloj, gira la corona hacia arriba para ponerlo y hacia abajo para quitarlo, como en el Ultra.")
        }
    }

    private var deleteSection: some View {
        Section {
            Button("Borrar esfera", role: .destructive) { confirmDelete = true }
                .confirmationDialog("¿Borrar esta esfera?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Borrar", role: .destructive) {
                        onDelete?()
                        dismiss()
                    }
                }
        }
    }

    private var dataFooter: String {
        var parts: [String] = []
        let shown = design.normalized()
        if shown.needsHealth {
            parts.append("El pulso, los pasos y los anillos los mide el reloj: te pedirá permiso para leerlos de Salud.")
        }
        if shown.needsLocation { parts.append("La brújula y el tiempo usan la ubicación del reloj en el momento (no se guarda).") }
        parts.append("Lo demás (recuperación, carga, sueño, tu plan) lo manda el iPhone.")
        return parts.joined(separator: " ")
    }

    private func setAccent(_ color: FaceColor) {
        design.accent = color
        switch design.background {
        case .solid: design.background = .solid(color)
        case .glow: design.background = .glow(color)
        case .black: break
        }
    }

    private func setBackground(_ choice: BackgroundChoice) {
        switch choice {
        case .black: design.background = .black
        case .solid: design.background = .solid(design.accent)
        case .glow: design.background = .glow(design.accent)
        }
    }
}

enum BackgroundChoice: String, CaseIterable, Identifiable {
    case black, solid, glow

    init(_ background: FaceBackground) {
        switch background {
        case .black: self = .black
        case .solid: self = .solid
        case .glow: self = .glow
        }
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .black: return "Negro"
        case .solid: return "Color"
        case .glow: return "Halo"
        }
    }
}

extension FaceColor {
    init(uiColor: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(Double(r), Double(g), Double(b))
    }
}

// MARK: - Vista previa con forma de reloj

/// La esfera dentro de una caja de Apple Watch (45 mm), para la galería y el editor.
struct WatchPreview: View {
    let design: FaceDesign
    let data: FaceData
    var night = false
    /// Segundo a segundo (el editor); en la galería, al minuto.
    var live = false

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let width = height * 0.8
            let screenW = width * 0.86, screenH = screenW * 242 / 198
            ZStack {
                RoundedRectangle(cornerRadius: width * 0.3, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.32), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: width * 0.27, style: .continuous)
                    .fill(Color.black)
                    .padding(width * 0.035)
                TimelineView(.periodic(from: .now, by: live ? 1 : 60)) { context in
                    FaceView(design: design, data: data, date: context.date, night: night)
                }
                .frame(width: screenW, height: screenH)
                .clipShape(RoundedRectangle(cornerRadius: screenW * 0.22, style: .continuous))
            }
            .frame(width: width, height: height * 0.97)
            .overlay(alignment: .trailing) {
                Capsule().fill(LinearGradient(colors: [Color(white: 0.45), Color(white: 0.18)], startPoint: .top, endPoint: .bottom))
                    .frame(width: width * 0.05, height: height * 0.15)
                    .offset(x: width * 0.035, y: -height * 0.13)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vista previa de la esfera \(design.name)")
    }
}
