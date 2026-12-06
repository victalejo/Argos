//
//  DictateClaudeIntent.swift
//  ArgosiOS
//
//  Atajo «Dictar a Claude en ‹proyecto›»: hablas («arregla el test que falla en el módulo
//  de pagos») y Argos lo convierte en un encargo bien formulado —con `claude -p` en el
//  servidor (`DictationBrief`/`DictationScript`)— y lo manda al agente del proyecto, con el
//  modo elegido, SIN abrir la app. Comparte con «Pedir a Claude» todo el camino de envío y
//  sus garantías (`ShortcutAgentSender`).
//
//  Seguridad (las mismas que «Pedir a Claude», más dos):
//  - Dispositivo desbloqueado y bloqueo de la app antes de tocar la red.
//  - Si el agente actúa sin preguntar o acepta ediciones solo, se confirma con servidor,
//    proyecto, modo Y el texto ya reformulado: lo que Claude reescribe se ve antes de actuar.
//  - Si reformular falla o se sale de lo dictado, se manda lo dictado limpio.
//  - El modo elegido solo vale para agentes que ya trabajan en él (o uno nuevo con ese modo):
//    nunca se «sube» el modo de un agente existente.
//

import AppIntents
import Foundation

enum ShortcutModeOption: String, AppEnum {
    case ask, acceptEdits, plan, bypassPermissions

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Modo del agente" }
    static var caseDisplayRepresentations: [ShortcutModeOption: DisplayRepresentation] {
        [
            .ask: "Preguntar cada permiso",
            .acceptEdits: "Aceptar ediciones",
            .plan: "Solo planificar",
            .bypassPermissions: "Sin preguntar",
        ]
    }

    var permissionMode: ClaudeAgentCommand.PermissionMode {
        switch self {
        case .ask: return .default
        case .acceptEdits: return .acceptEdits
        case .plan: return .plan
        case .bypassPermissions: return .bypassPermissions
        }
    }
}

struct DictateClaudeIntent: ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Dictar a Claude"
    static let description: IntentDescription? = IntentDescription(
        "Dicta un encargo: Argos lo redacta con claridad, lo manda al agente de Claude Code de un proyecto con el modo que elijas y te avisa cuando termine o necesite permiso. No abre la app.",
        categoryName: "Agentes"
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Proyecto", requestValueDialog: "¿En qué proyecto?")
    var project: ProjectEntity

    @Parameter(
        title: "Dictado",
        inputOptions: String.IntentInputOptions(multiline: true),
        requestValueDialog: "¿Qué quieres que haga Claude?"
    )
    var dictation: String

    @Parameter(title: "Modo")
    var mode: ShortcutModeOption?

    @Parameter(title: "Redactar con Claude", default: true)
    var formulate: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Dictar a Claude en \(\.$project): \(\.$dictation)") {
            \.$mode
            \.$formulate
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let spoken = try ShortcutTask.validated(dictation)
        try await ShortcutAuthenticator.requireUnlock(for: self)
        let target = try ShortcutAgentSender.target(forProjectID: project.id)
        let prepared = try await ShortcutAgentSender.prepare(target, requestedMode: mode?.permissionMode)
        let result = await formulated(spoken, prepared: prepared)
        let text = try ShortcutTask.validated(result.text)

        let agentMode = prepared.plan.permissionMode
        if ShortcutAgentPlanner.requiresConfirmation(mode: agentMode, allowsUnconfirmed: ShortcutPreferences.allowsUnconfirmed()) {
            let base = ShortcutAgentSender.confirmationText(prepared)
            let shown = DictationBrief.preview(text)
            do {
                try await requestConfirmation(
                    actionName: .send,
                    dialog: IntentDialog(stringLiteral: String(localized: "\(base)\n\nEncargo: «\(shown)»"))
                )
            } catch {
                ShortcutAgentSender.close(prepared.service)
                throw error
            }
        }
        try await ShortcutAgentSender.send(text, prepared: prepared)
        let name = prepared.target.project.displayName
        let shown = DictationBrief.preview(text, limit: 240)
        let done = result.wasFormulated
            ? String(localized: "Enviado a Claude en «\(name)»: «\(shown)»")
            : String(localized: "Enviado tal cual a Claude en «\(name)» (no se pudo redactar): «\(shown)»")
        return .result(dialog: IntentDialog(stringLiteral: done))
    }

    /// Redacta el dictado en el servidor (con plazo propio); sin redactar, el dictado limpio.
    private func formulated(_ spoken: String, prepared: ShortcutAgentSender.Prepared) async -> DictationBrief.Result {
        let cleaned = DictationBrief.clean(spoken)
        guard formulate else { return .fallback(text: cleaned, reason: "desactivado") }
        let name = prepared.target.project.displayName
        let service = prepared.service
        let budget = Duration.seconds(DictationBrief.timeoutSeconds + 15)
        let outcome = try? await Deadline.value(within: budget, timeoutError: { ShortcutError.timedOut }) {
            await service.formulateDictation(spoken, projectName: name)
        }
        return outcome ?? .fallback(text: cleaned, reason: "plazo")
    }
}
