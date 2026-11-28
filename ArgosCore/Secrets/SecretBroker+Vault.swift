//
//  SecretBroker+Vault.swift
//  ArgosCore
//
//  Acciones del usuario sobre la bóveda y el inventario: añadir/editar, generar, copiar (tras
//  Face ID), ROTAR (cambia el valor en la bóveda y en todos los destinos donde se escribió),
//  REVOCAR (lo borra de todos los destinos y, si se quiere, de la bóveda), quitar un destino,
//  añadir un archivo a .gitignore y buscar fugas.
//

import Foundation

/// Resultado de rotar o revocar en todos los destinos.
struct SecretPropagation: Equatable, Sendable {
    var updated: [String] = []
    var failed: [String] = []
    /// Servidores con el secreto escrito pero sin conexión ahora (se avisa).
    var unreachable: [String] = []
}

extension SecretBroker {

    /// Añade o reemplaza a mano (el usuario escribe el valor). Pide presencia si reemplaza.
    @discardableResult
    func store(name: String, value: String, note: String) async -> Bool {
        if vaultItem(named: name) != nil {
            guard await authenticator.authenticate(reason: String(localized: "Reemplazar \(name) en la bóveda")) else { return false }
        }
        do {
            try vault.save(name: name, value: value, note: note, generated: false, origin: nil)
            reloadVault()
            return true
        } catch {
            lastError = error.userMessage
            return false
        }
    }

    /// Genera uno nuevo (nadie lo ve) y lo guarda.
    @discardableResult
    func generate(name: String, length: Int, alphabet: SecretGenerator.Alphabet, note: String) -> Bool {
        guard vaultItem(named: name) == nil else { lastError = String(localized: "\(name) ya existe: usa Rotar."); return false }
        do {
            let value = try SecretGenerator.generate(length: length, alphabet: alphabet)
            try vault.save(name: name, value: value, note: note, generated: true, origin: String(localized: "Generado por Argos"))
            reloadVault()
            return true
        } catch {
            lastError = error.userMessage
            return false
        }
    }

    /// El valor, solo tras Face ID (para copiarlo).
    func revealForCopy(_ name: String) async -> String? {
        guard !lockedNow, await authenticator.authenticate(reason: String(localized: "Copiar \(name)")) else { return nil }
        do {
            return try vault.value(named: name)
        } catch {
            lastError = error.userMessage
            return nil
        }
    }

    /// Dónde escribió ESTE dispositivo `vaultName` (registro local). El inventario del servidor
    /// no decide nunca dónde se escribe ni qué se borra: un servidor hostil podría inventarse
    /// una entrada para llevarse el valor rotado.
    func deliveries(of vaultName: String) -> [SecretDeliveryRecord] {
        deliveries.records(of: vaultName)
    }

    /// Entradas del inventario del servidor que este dispositivo no escribió (solo se muestran).
    func isUnregistered(_ placement: SecretPlacement, serverID: UUID) -> Bool {
        !deliveries.contains(placement, serverID: serverID)
    }

    /// ROTAR: valor nuevo en la bóveda y en los destinos del registro LOCAL.
    func rotate(_ vaultName: String, to choice: SecretValueChoice) async -> SecretPropagation? {
        guard !lockedNow, let item = vaultItem(named: vaultName),
              await authenticator.authenticate(reason: String(localized: "Rotar \(vaultName)")) else { return nil }
        let value: String
        do {
            switch choice {
            case .newValue(let text): value = text
            case .generate(let length, let alphabet): value = try SecretGenerator.generate(length: length, alphabet: alphabet)
            case .vault: return nil
            }
            let generated: Bool
            if case .generate = choice { generated = true } else { generated = false }
            try vault.save(name: vaultName, value: value, note: item.note, generated: generated, origin: item.origin)
            reloadVault()
        } catch {
            lastError = error.userMessage
            return nil
        }
        var result = SecretPropagation()
        for record in deliveries(of: vaultName) {
            let label = label(record)
            guard let destination = record.parsedDestination, let context = contexts[record.serverID],
                  let project = context.projects.first(where: { $0.path == record.projectRoot }) else {
                result.unreachable.append(label)
                continue
            }
            do {
                try await write(value, name: record.name, origin: vaultName, to: destination, item: carrier(context, project), context: context)
                result.updated.append(label)
            } catch {
                result.failed.append(label + " — " + error.userMessage)
            }
        }
        note("", String(localized: "\(vaultName) rotado: \(String(result.updated.count)) destinos actualizados, \(String(result.failed.count)) con error."), failed: !result.failed.isEmpty)
        return result
    }

    /// REVOCAR: lo borra de los destinos del registro LOCAL; con `deleteFromVault`, también de
    /// la bóveda.
    func revoke(_ vaultName: String, deleteFromVault: Bool) async -> SecretPropagation? {
        guard !lockedNow, await authenticator.authenticate(reason: String(localized: "Revocar \(vaultName)")) else { return nil }
        var result = SecretPropagation()
        for record in deliveries(of: vaultName) {
            let label = label(record)
            guard let destination = record.parsedDestination, let context = contexts[record.serverID] else {
                result.unreachable.append(label)
                continue
            }
            if await remove(name: record.name, destination: destination, root: record.projectRoot, context: context) {
                result.updated.append(label)
            } else {
                result.failed.append(label)
            }
        }
        saveApprovals { $0.revoke(vaultName: vaultName) }
        if deleteFromVault {
            do { try vault.delete(name: vaultName) } catch { lastError = error.userMessage }
            reloadVault()
        }
        note("", String(localized: "\(vaultName) revocado de \(String(result.updated.count)) destinos."), failed: !result.failed.isEmpty)
        return result
    }

    /// Quita un destino concreto (desde el inventario): solo dentro de un proyecto de Argos de
    /// ese servidor.
    @discardableResult
    func removePlacement(_ placement: SecretPlacement, serverID: UUID) async -> Bool {
        guard let context = contexts[serverID], context.projects.contains(where: { $0.path == placement.project }),
              placement.destination != .exec,
              await authenticator.authenticate(reason: String(localized: "Quitar \(placement.name) de \(placement.destination.canonical)"))
        else { return false }
        return await remove(name: placement.name, destination: placement.destination, root: placement.project, context: context)
    }

    /// Borra en el servidor y del registro local. Solo con la raíz de un proyecto conocido.
    private func remove(name: String, destination: SecretDestination, root: String, context: SecretServerContext) async -> Bool {
        guard let project = context.projects.first(where: { $0.path == root }) else {
            note(context.serverName, String(localized: "No se quita \(name): \(root) no es un proyecto de Argos."), failed: true)
            return false
        }
        let operation = SecretRemoteOperation.remove(name: name, destination: destination, root: project.path, session: project.sessionName)
        do {
            let result = try await context.runner.runSecretOperation(operation)
            if let failure = result.failure { throw failure }
            let removed = SecretPlacement(name: name, project: root, destination: destination, since: 0, present: nil, origin: name)
            dropPlacement(matching: removed, serverID: context.serverID)
            saveDeliveries { ledger in
                for record in ledger.records where record.matches(removed, serverID: context.serverID) { ledger.remove(id: record.id) }
            }
            saveApprovals { book in
                for approval in book.approvals where approval.serverID == context.serverID && approval.projectRoot == root
                    && approval.name == name && approval.destination == destination.canonical {
                    book.revoke(id: approval.id)
                }
            }
            return true
        } catch {
            note(context.serverName, String(localized: "No se pudo quitar \(name): \(error.userMessage)"), failed: true)
            return false
        }
    }

    // MARK: - Fugas

    func addToGitignore(_ leak: SecretLeak) async {
        guard let context = contexts[leak.serverID] else { return }
        do {
            let result = try await context.runner.runSecretOperation(.addToGitignore(path: leak.detail, root: leak.projectRoot))
            if let failure = result.failure { throw failure }
            dismissLeak(leak)
            note(context.serverName, String(localized: "\(leak.detail) añadido a .gitignore."), failed: false)
        } catch {
            lastError = error.userMessage
        }
    }

    /// Busca los valores de la bóveda en git (preparado y últimos commits) y en el historial del
    /// terminal del proyecto. La búsqueda es por huellas, en el dispositivo.
    func scanLeaks(serverID: UUID, project: Project) async {
        guard let context = contexts[serverID] else { return }
        let key: Data
        do { key = try vault.fingerprintKey() } catch { lastError = error.userMessage; return }
        var map: [String: String] = [:]
        for item in vaultItems { for fingerprint in item.fingerprints { map[fingerprint] = item.name } }
        var found: [SecretLeak] = []
        if let result = try? await context.runner.runSecretOperation(.scanGit(root: project.path)), let text = result.scanText {
            found += SecretLeakScanner.leakedNames(in: text, fingerprints: map, key: key).sorted().map {
                SecretLeak(serverID: serverID, projectRoot: project.path, name: $0, kind: .inGit, detail: "git")
            }
        }
        if let text = await context.runner.terminalText(session: project.sessionName) {
            found += SecretLeakScanner.leakedNames(in: text, fingerprints: map, key: key).sorted().map {
                SecretLeak(serverID: serverID, projectRoot: project.path, name: $0, kind: .inTerminal, detail: project.sessionName)
            }
        }
        addLeaks(found, replacingServer: serverID, root: project.path, kinds: [.inGit, .inTerminal])
        note(context.serverName, String(localized: "Búsqueda de fugas en \(project.name): \(String(found.count)) avisos."), failed: false)
    }

    // MARK: - Ayudas

    private func label(_ record: SecretDeliveryRecord) -> String {
        let server = contexts[record.serverID]?.serverName ?? String(localized: "servidor")
        let project = contexts[record.serverID]?.projects.first { $0.path == record.projectRoot }?.name ?? record.projectRoot
        return "\(server) · \(project) · \(record.destination)"
    }

    func carrier(_ context: SecretServerContext, _ project: Project) -> PendingSecret {
        PendingSecret(
            serverID: context.serverID, serverName: context.serverName, projectName: project.name,
            projectRoot: project.path, sessionName: project.sessionName,
            kind: .save(.init(id: "rotate", name: "", reason: "", workingDirectory: project.path, createdAt: 0, raw: false), replacing: false)
        )
    }
}
