//
//  OfficeOverviewView.swift
//  ArgosUI
//
//  «Oficina» (Mac e iPhone/iPad): cómo va cada puesto (Recepción de WhatsApp y de Gmail,
//  Coordinación y Comunicación) con su próxima pasada, lo que pide algo (pausa, bóveda
//  bloqueada, sesión caducada, un puesto que no pasa), «Pausar todo», los agentes que trabajan,
//  el uso de Claude y lo último que hizo la oficina. Debajo, qué escucha cada proyecto
//  (Fuentes) y, en la barra, el central y los dispositivos que pueden lanzar.
//

import SwiftUI

struct OfficeOverviewView: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    /// Nombre del servidor que tiene la oficina (nil si ninguno de este dispositivo).
    let officeServerName: String?
    /// Conexión con el servidor de la oficina (nil si no está conectado).
    let office: () -> (any WorkTransport)?
    let hubCandidates: () -> [WorkHubCandidate]
    /// Uso de Claude en el servidor de la oficina.
    var limits: () -> ClaudeLimitsStatus? = { nil }
    /// Abre la Bandeja (respuestas por aprobar).
    var onOpenInbox: () -> Void = {}
    @State private var status = OfficeStatusModel()
    @State private var sources: OfficeSourcesTarget?
    @State private var settingUpHub: [WorkHubCandidate]?
    @State private var trustedDevices: [WorkHubCandidate]?
    @State private var confirmingPause = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { (context: TimelineViewDefaultContext) in
            form(now: context.date)
        }
        .navigationTitle("Oficina")
        .toolbar { toolbar }
        .task(id: officeServerName) { await refreshLoop() }
        .confirmationDialog("¿Pausar la oficina?", isPresented: $confirmingPause, titleVisibility: .visible) {
            Button("Pausar todo") { setPaused(true) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("No leerá correo, no propondrá, no redactará ni enviará nada hasta que la reanudes. WhatsApp se sigue leyendo para no perder mensajes, y los agentes que ya trabajan siguen.")
        }
        .sheet(item: $sources) { (target: OfficeSourcesTarget) in OfficeSourcesView(target: target) }
        .sheet(isPresented: hubSheetBinding) { WorkHubSetupView(candidates: settingUpHub ?? []) }
        .sheet(isPresented: trustedSheetBinding) { WorkTrustedDevicesView(candidates: trustedDevices ?? []) }
    }

    private func form(now: Date) -> some View {
        let evaluated = status.reading.map { OfficeOverview.evaluate($0, now: now) }
        let digest = WorkToday.digest(tasks: store.tasks, inbox: store.inbox, replies: store.replies, now: now)
        return Form {
            header(paused: status.reading?.isPaused == true)
            problems(evaluated?.problems ?? [])
            if officeServerName != nil {
                posts(evaluated?.posts ?? [], drafts: digest.needs.filter(\.isReply).count, now: now)
            }
            workers(digest.active, now: now)
            engines
            activity(now: now)
            #if os(iOS)
            trustLink
            #endif
            sourcesSection
        }
        .formStyle(.grouped)
    }

    private func refreshLoop() async {
        while !Task.isCancelled {
            await status.load(office())
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func setPaused(_ paused: Bool) {
        Task { await status.setPaused(paused, device: store.actor.id, transport: office()) }
    }

    // MARK: - Cabecera y problemas

    private func header(paused: Bool) -> some View {
        Section {
            headerRow(paused: paused)
                .padding(.vertical, 4)
            if let error = status.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if WorkSyncNotice.isVisible(store) {
                WorkSyncNotice(store: store) { settingUpHub = hubCandidates() }
            }
        }
    }

    /// En el Mac, el botón a la derecha; en el iPhone, debajo (no cabe sin partir el texto).
    @ViewBuilder
    private func headerRow(paused: Bool) -> some View {
        #if os(macOS)
        HStack(alignment: .center, spacing: 12) {
            headerText
            Spacer(minLength: 8)
            pauseButton(paused: paused)
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            headerText
            pauseButton(paused: paused)
        }
        #endif
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(kicker)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text("La oficina lee tus chats y correos y deja propuestas en la Bandeja. Nada se ejecuta sin una firma de un dispositivo tuyo.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var kicker: String {
        guard let officeServerName else { return String(localized: "Ningún servidor la tiene") }
        return String(localized: "\(officeServerName) · sigue con todo apagado")
    }

    @ViewBuilder
    private func pauseButton(paused: Bool) -> some View {
        if officeServerName == nil {
            EmptyView()
        } else if paused {
            Button("Reanudar", systemImage: "play.fill") { setPaused(false) }
                .buttonStyle(.borderedProminent)
                .disabled(office() == nil || status.isChangingPause)
        } else {
            Button("Pausar todo", systemImage: "pause.fill") { confirmingPause = true }
                .buttonStyle(.bordered)
                .disabled(office() == nil || status.reading == nil || status.isChangingPause)
        }
    }

    @ViewBuilder
    private func problems(_ problems: [OfficeProblem]) -> some View {
        if !problems.isEmpty {
            Section {
                ForEach(problems) { (problem: OfficeProblem) in
                    OfficeProblemRow(problem: problem, onResume: { setPaused(false) })
                }
            }
        }
    }

    // MARK: - Puestos

    @ViewBuilder
    private func posts(_ posts: [OfficePostStatus], drafts: Int, now: Date) -> some View {
        Section {
            if posts.isEmpty {
                Text(office() == nil ? "Conecta el servidor de la oficina para ver cómo va." : "Leyendo la oficina…")
                    .foregroundStyle(.secondary)
            } else {
                #if os(macOS)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(posts) { (post: OfficePostStatus) in
                        OfficePostCard(status: post, drafts: post.post == .communication ? drafts : 0, now: now,
                                       onOpenInbox: onOpenInbox)
                    }
                }
                .padding(.vertical, 4)
                #else
                ForEach(posts) { (post: OfficePostStatus) in
                    OfficePostCard(status: post, drafts: post.post == .communication ? drafts : 0, now: now,
                                   onOpenInbox: onOpenInbox)
                }
                #endif
            }
        } header: {
            Text("Puestos")
        }
    }

    // MARK: - Trabajadores, motores y actividad

    private func workers(_ active: [WorkActiveRun], now: Date) -> some View {
        Section {
            if active.isEmpty {
                Text("Ningún agente trabaja ahora.").foregroundStyle(.secondary)
            } else {
                ForEach(active, id: \.task.id) { (item: WorkActiveRun) in
                    WorkActiveRow(item: item, now: now)
                }
            }
        } header: {
            Text("Trabajadores · \(active.count)")
        } footer: {
            Text("En los servidores de cada proyecto.")
        }
    }

    @ViewBuilder
    private var engines: some View {
        if let window = limits()?.reading.windows.first(where: { $0.kind == ClaudeLimitWindow.fiveHour }) {
            Section("Motores") {
                LabeledContent {
                    Text("\(Int(window.effectivePercent(now: Date()).rounded())) %")
                        .monospacedDigit()
                } label: {
                    Text("Claude")
                    Text("Ventana de 5 h").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func activity(now: Date) -> some View {
        let items = store.officeActivity(since: now.addingTimeInterval(-24 * 3600))
        return Section {
            if items.isEmpty {
                Text("Nada en las últimas 24 horas.").foregroundStyle(.secondary)
            } else {
                ForEach(items) { (item: OfficeActivityItem) in
                    OfficeActivityRow(item: item, now: now)
                }
            }
        } header: {
            Text("Actividad")
        }
    }

    // MARK: - Confianza y fuentes

    #if os(iOS)
    private var trustLink: some View {
        Section {
            NavigationLink {
                OfficeSourcesOverview(projects: projects, officeServerName: officeServerName, office: office())
            } label: {
                Label("Fuentes", systemImage: "antenna.radiowaves.left.and.right")
            }
            NavigationLink {
                ClaudeEnginesView(candidates: hubCandidates())
            } label: {
                Label("Motores", systemImage: "cpu")
            }
            NavigationLink {
                OfficeNoticesView(store: store, office: office(), officeServerName: officeServerName)
            } label: {
                Label("Avisos", systemImage: "bell.badge")
            }
            NavigationLink {
                WorkTrustOverview(store: store, projects: projects, hubCandidates: hubCandidates)
            } label: {
                Label("Confianza", systemImage: "checkmark.shield")
            }
        } footer: {
            Text("Qué escucha la oficina, qué CLI hay en cada servidor, cómo te avisa y lo que se hace sin preguntarte.")
        }
    }
    #endif

    @ViewBuilder
    private var sourcesSection: some View {
        Section {
            if office() == nil { OfficeConnectServersButton() }
            if projects.isEmpty {
                Text("Conecta un servidor para ver sus proyectos.").foregroundStyle(.secondary)
            } else {
                ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                    sourceRow(project)
                }
            }
        } header: {
            Text("Qué escucha cada proyecto")
        } footer: {
            if office() == nil {
                Text("Para cambiar las fuentes, conecta el servidor de la oficina.")
            }
        }
    }

    private func sourceRow(_ project: WorkTask.ProjectRef) -> some View {
        LabeledContent {
            Button("Fuentes…") { openSources(project) }
                .disabled(office() == nil)
        } label: {
            Text(project.name)
            Text(project.node).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func openSources(_ project: WorkTask.ProjectRef) {
        guard let transport = office() else { return }
        sources = OfficeSourcesTarget(project: project, transport: transport)
    }

    // MARK: - Barra y hojas

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .secondaryAction) {
            Button("Configurar central…") { settingUpHub = hubCandidates() }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Dispositivos que pueden lanzar…") { trustedDevices = hubCandidates() }
        }
    }

    private var hubSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { settingUpHub != nil }, set: { if !$0 { settingUpHub = nil } })
    }

    private var trustedSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { trustedDevices != nil }, set: { if !$0 { trustedDevices = nil } })
    }
}

private extension WorkNeed {
    var isReply: Bool {
        if case .reply = self { return true }
        return false
    }
}

/// Un puesto: qué es, cómo va y cuándo vuelve a pasar.
private struct OfficePostCard: View {
    let status: OfficePostStatus
    let drafts: Int
    let now: Date
    let onOpenInbox: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(OfficePostStyle.title(status.post)).font(.headline)
                Text(OfficePostStyle.subtitle(status.post)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            Label(OfficePostStyle.line(status), systemImage: OfficePostStyle.symbol(status.health))
                .font(.callout.weight(.medium))
                .foregroundStyle(OfficePostStyle.color(status.health))
            if let detail = shownDetail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Text(OfficePostStyle.role(status.post))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(OfficePostStyle.engine(status.post))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if drafts > 0 {
                Button(action: onOpenInbox) {
                    Label(String(localized: "Te necesita · \(drafts) borradores"), systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        #else
        .padding(.vertical, 4)
        #endif
    }

    /// Lo que dice el servidor, solo si hay algo que contar.
    private var shownDetail: String? {
        switch status.health {
        case .error, .limit, .unknown: return status.detail
        case .ok, .stale, .login, .locked, .paused: return nil
        }
    }
}

/// Algo de la oficina que pide hacer algo.
private struct OfficeProblemRow: View {
    let problem: OfficeProblem
    let onResume: () -> Void
    @Environment(\.openOfficeVault) private var openOfficeVault

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if case .vaultLocked = problem, let openOfficeVault {
                Button("Abrir bóveda") { openOfficeVault() }
                    .buttonStyle(.bordered)
            }
            if case .paused = problem {
                Button("Reanudar", action: onResume)
            }
        }
        .padding(.vertical, 2)
    }

    private var symbol: String {
        switch problem {
        case .paused: return "pause.circle.fill"
        case .vaultLocked: return "lock.fill"
        case .mailLogin: return "person.crop.circle.badge.exclamationmark"
        case .whatsAppDown: return "bubble.left.and.exclamationmark.bubble.right"
        case .stale: return "clock.badge.exclamationmark"
        case .noStatusFolder: return "folder.badge.questionmark"
        }
    }

    private var tint: Color {
        if case .paused = problem { return .secondary }
        return .orange
    }

    private var title: String {
        switch problem {
        case .paused(let since):
            guard let since else { return String(localized: "La oficina está en pausa") }
            return String(localized: "La oficina está en pausa desde las \(OfficePostStyle.time(since))")
        case .vaultLocked: return String(localized: "La bóveda de la oficina está bloqueada")
        case .mailLogin: return String(localized: "La sesión de claude.ai de la oficina caducó")
        case .whatsAppDown: return String(localized: "WhatsApp no responde")
        case .stale(let post, let since):
            let name = OfficePostStyle.fullName(post)
            guard let since else { return String(localized: "\(name) no pasa") }
            return String(localized: "\(name) no pasa desde las \(OfficePostStyle.time(since))")
        case .noStatusFolder: return String(localized: "Los puestos no comparten su estado")
        }
    }

    private var message: String {
        switch problem {
        case .paused:
            return String(localized: "No lee correo, no propone, no redacta ni envía nada. WhatsApp se sigue leyendo para no perder mensajes.")
        case .vaultLocked:
            return String(localized: "Los puestos no pueden usar sus claves: las rondas esperan y no se pierde ningún mensaje. Desbloquéala; desde el iPhone puede quedarse abierta 30 días.")
        case .mailLogin:
            return String(localized: "Gmail y las reuniones esperan. Entra por SSH en el servidor de la oficina y haz /login en Claude Code.")
        case .whatsAppDown(let detail):
            return detail
        case .stale:
            return String(localized: "Revisa su cron en el servidor de la oficina.")
        case .noStatusFolder:
            return String(localized: "Falta la carpeta «status» junto a la bandeja de la oficina: sin ella solo se ve el lector de WhatsApp.")
        }
    }
}

/// Lo que hizo la oficina: cuándo, quién y qué.
private struct OfficeActivityRow: View {
    let item: OfficeActivityItem
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(when)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .leading)
            Text(actor).font(.callout.weight(.medium))
                + Text(verbatim: " ")
                + Text(action).font(.callout)
        }
    }

    private var when: String {
        if Calendar.current.isDate(item.at, inSameDayAs: now) { return OfficePostStyle.time(item.at) }
        return item.at.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: WorkCalendar.zone))
    }

    private var actor: String {
        switch item.actor {
        case "recepcion-whatsapp": return String(localized: "Recepción WhatsApp")
        case "recepcion-gmail": return String(localized: "Recepción Gmail")
        case "recepcion-meet": return String(localized: "Recepción Reuniones")
        case "coordinacion": return String(localized: "Coordinación")
        case "comunicacion": return String(localized: "Comunicación")
        default: return CodingAgent(rawValue: item.actor)?.displayName ?? item.actor
        }
    }

    private var action: String {
        let subject = item.subject ?? String(localized: "una tarea")
        switch item.action {
        case .proposed: return String(localized: "propuso «\(subject)»")
        case .merged: return String(localized: "unió una propuesta repetida con «\(subject)»")
        case .resolved: return String(localized: "dio por resuelta «\(subject)»")
        case .drafted: return String(localized: "redactó la respuesta de «\(subject)»")
        case .sentAlone: return String(localized: "envió sola la respuesta de «\(subject)»")
        case .ackedAlone: return String(localized: "acusó recibo de «\(subject)»")
        case .sendFailed: return String(localized: "no pudo enviar la respuesta de «\(subject)»")
        case .wroteSummary: return String(localized: "escribió el resumen del día")
        case .finished(let done):
            return done ? String(localized: "terminó «\(subject)»") : String(localized: "dejó «\(subject)» sin terminar")
        }
    }
}

/// Nombres, textos y colores de los puestos.
enum OfficePostStyle {
    static func title(_ post: OfficePost) -> String {
        switch post {
        case .receptionWhatsApp, .receptionMail, .receptionMeet: return String(localized: "Recepción")
        case .coordination: return String(localized: "Coordinación")
        case .communication: return String(localized: "Comunicación")
        }
    }

    static func subtitle(_ post: OfficePost) -> String {
        switch post {
        case .receptionWhatsApp: return "WhatsApp"
        case .receptionMail: return "Gmail"
        case .receptionMeet: return String(localized: "Reuniones")
        case .coordination: return String(localized: "Ordena y asigna")
        case .communication: return String(localized: "Responde al cliente")
        }
    }

    /// «Recepción de WhatsApp», para una frase.
    static func fullName(_ post: OfficePost) -> String {
        switch post {
        case .receptionWhatsApp: return String(localized: "La Recepción de WhatsApp")
        case .receptionMail: return String(localized: "La Recepción de Gmail")
        case .receptionMeet: return String(localized: "La Recepción de reuniones")
        case .coordination: return String(localized: "Coordinación")
        case .communication: return String(localized: "Comunicación")
        }
    }

    static func role(_ post: OfficePost) -> String {
        switch post {
        case .receptionWhatsApp:
            return String(localized: "Lee los mensajes de la ronda y propone tareas. No envía, no tiene shell ni red.")
        case .receptionMail:
            return String(localized: "Lee el correo con herramientas de solo lectura y propone. No envía ni crea borradores.")
        case .receptionMeet:
            return String(localized: "Lee las notas de Gemini de las reuniones de Meet que terminaron y propone. No entra a las reuniones ni cambia nada.")
        case .coordination:
            return String(localized: "Une duplicados, propone lo que dejan pendiente los agentes y escribe el resumen del día. No lee mensajes ni ejecuta.")
        case .communication:
            return String(localized: "Redacta la respuesta al chat o correo de origen cuando una tarea queda hecha. Sale solo lo que apruebas o en lo que confías.")
        }
    }

    static func engine(_ post: OfficePost) -> String {
        switch post {
        case .receptionWhatsApp: return String(localized: "Claude · clave de API · cada 20 min")
        case .receptionMail, .receptionMeet: return String(localized: "Claude · sesión de claude.ai · cada 20 min")
        case .coordination: return String(localized: "Claude · clave de API · 4 veces por hora")
        case .communication: return String(localized: "Claude · clave de API · cada 5 min · solo al origen")
        }
    }

    /// «al día · próxima 11:40».
    static func line(_ status: OfficePostStatus) -> String {
        let next = status.nextPass.map(time) ?? "—"
        switch status.health {
        case .ok: return String(localized: "al día · próxima \(next)")
        case .unknown: return String(localized: "sin datos todavía · próxima \(next)")
        case .limit: return String(localized: "en el límite de uso · próxima \(next)")
        case .error: return String(localized: "falló · próxima \(next)")
        case .stale:
            guard let last = status.lastPass else { return String(localized: "no pasa") }
            return String(localized: "no pasa desde las \(time(last))")
        case .login: return String(localized: "sesión caducada")
        case .locked: return String(localized: "esperando la bóveda")
        case .paused: return String(localized: "en pausa")
        }
    }

    static func symbol(_ health: OfficePostStatus.Health) -> String {
        switch health {
        case .ok: return "checkmark.circle.fill"
        case .unknown: return "circle.dashed"
        case .limit, .stale: return "clock.badge.exclamationmark"
        case .error: return "xmark.octagon.fill"
        case .login: return "person.crop.circle.badge.exclamationmark"
        case .locked: return "lock.fill"
        case .paused: return "pause.circle.fill"
        }
    }

    static func color(_ health: OfficePostStatus.Health) -> Color {
        switch health {
        case .ok: return .green
        case .unknown, .paused: return .secondary
        case .limit, .stale, .login, .locked: return .orange
        case .error: return .red
        }
    }

    /// Hora de Colombia, «11:40».
    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))
    }
}
