//
//  SecretBroker+Fulfill.swift
//  ArgosCore
//
//  Aprobar (con Face ID), rechazar y cumplir una petición: resolver el valor (bóveda, pegado o
//  generado), escribirlo en su destino o entregarlo a `exec`, responder al script y, si se
//  pidió, recordar la aprobación. También la reinyección de lo recordado que desapareció.
//

import Foundation

extension SecretBroker {

    /// Aprobación del usuario. `choices`: valor para cada nombre pedido.
    @discardableResult
    /// `sawReplacing`: en un `save`, si la hoja le dijo al usuario que SUSTITUYE a uno de la
    /// bóveda (por defecto, lo que dice el pendiente).
    func approve(
        _ item: PendingSecret, choices: [String: SecretValueChoice], remember: Bool, sawReplacing: Bool? = nil
    ) async -> Bool {
        guard !lockedNow else { lastError = SecretDeliveryError.locked.errorDescription; return false }
        guard let context = contexts[item.serverID] else { lastError = SecretDeliveryError.noResponse.errorDescription; return false }
        let reason = String(localized: "Aprobar \(item.names.joined(separator: ", ")) para \(item.projectName) en \(item.serverName)")
        guard await authenticator.authenticate(reason: reason) else { return false }
        if case .save(let entry, let replacing) = item.kind {
            let saw = sawReplacing ?? replacing
            // La bóveda pudo cambiar mientras la hoja estaba abierta (otro dispositivo por iCloud,
            // otra aprobación): si ya no es lo que vio el usuario, no se escribe y se le vuelve a
            // mostrar.
            guard currentlyReplaces(entry) == saw else {
                refreshSavePending(item, entry: entry)
                return false
            }
            removePending(item)
            return await pickUp(entry, context: context, expectReplacing: saw)
        }
        let resolved: [String: SecretValueChoice]
        do {
            resolved = try materialize(choices, for: item)
        } catch {
            lastError = error.userMessage
            return false
        }
        removePending(item)
        let delivered = await fulfill(item, choices: resolved, context: context, automatic: false)
        if delivered && remember, let destination = item.destination {
            saveApprovals { book in
                for name in item.names {
                    guard case .vault(let vaultName) = resolved[name] else { continue }
                    // Sin orden: en `exec` lo recordado solo preselecciona (siempre pide Face ID).
                    book.remember(SecretApproval(
                        serverID: item.serverID, projectRoot: item.projectRoot, name: name,
                        destination: destination.canonical, command: nil, vaultName: vaultName, createdAt: currentDate
                    ))
                }
            }
        }
        return delivered
    }

    /// «Rechazar»: el script lo sabe al momento (no espera al plazo).
    func deny(_ item: PendingSecret) async {
        removePending(item)
        guard let context = contexts[item.serverID] else { return }
        let message = String(localized: "el usuario lo rechazó en Argos")
        switch item.kind {
        case .exec(let request):
            _ = try? await context.runner.runSecretOperation(.refuseExec(requestID: request.id, message: message))
        case .deliver(let request, _):
            _ = try? await context.runner.runSecretOperation(.respond(requestID: request.id, outcome: "denied " + message))
        case .save(let entry, _):
            _ = try? await context.runner.runSecretOperation(.shredMailbox(id: entry.id))
        }
        note(item.serverName, String(localized: "Rechazado: \(item.title)"), failed: false)
    }

    /// Valores pegados o generados → a la bóveda; devuelve todo como `.vault`.
    private func materialize(_ choices: [String: SecretValueChoice], for item: PendingSecret) throws -> [String: SecretValueChoice] {
        var result: [String: SecretValueChoice] = [:]
        for name in item.names {
            let choice = choices[name] ?? (item.isGenerate ? .generate(length: item.request?.length ?? SecretGenerator.defaultLength, alphabet: .alphanumeric) : .vault(name))
            switch choice {
            case .vault(let vaultName):
                guard vaultItem(named: vaultName) != nil else { throw SecretDeliveryError.missingValue(vaultName) }
                result[name] = .vault(vaultName)
            case .newValue(let value):
                try vault.save(name: name, value: value, note: item.request?.reason ?? "", generated: false, origin: nil)
                result[name] = .vault(name)
            case .generate(let length, let alphabet):
                let value = try SecretGenerator.generate(length: length, alphabet: alphabet)
                let origin = String(localized: "Generado por Argos para \(item.projectName)")
                try vault.save(name: name, value: value, note: item.request?.reason ?? "", generated: true, origin: origin)
                result[name] = .vault(name)
            }
        }
        reloadVault()
        return result
    }

    /// Escribe o entrega y responde al script. `true` si se cumplió.
    @discardableResult
    func fulfill(_ item: PendingSecret, choices: [String: SecretValueChoice], context: SecretServerContext, automatic: Bool) async -> Bool {
        guard let request = item.request, beginFlight(item.id) else { return false }
        defer { endFlight(item.id) }
        do {
            var values: [(name: String, value: String, origin: String)] = []
            for name in item.names {
                guard case .vault(let vaultName) = choices[name], let value = try vault.value(named: vaultName) else {
                    throw SecretDeliveryError.missingValue(name)
                }
                values.append((name, value, vaultName))
            }
            switch item.kind {
            case .exec:
                let result = try await context.runner.runSecretOperation(
                    .deliver(requestID: request.id, values: values.map { ($0.name, $0.value) })
                )
                if let failure = result.failure { throw failure }
            case .deliver(_, let destination):
                if let destination, let first = values.first {
                    try await write(first.value, name: first.name, origin: first.origin, to: destination, item: item, context: context)
                }
                _ = try? await context.runner.runSecretOperation(.respond(requestID: request.id, outcome: "ok"))
            case .save:
                return false
            }
            let mode = automatic ? String(localized: "recordado") : String(localized: "aprobado")
            note(item.serverName, String(localized: "\(item.names.joined(separator: ", ")) → \(item.projectName) · \(item.destination?.canonical ?? "bóveda") (\(mode))"), failed: false)
            return true
        } catch {
            let message = error.userMessage
            let operation: SecretRemoteOperation = item.destination == .exec
                ? .refuseExec(requestID: request.id, message: message)
                : .respond(requestID: request.id, outcome: "error " + message)
            _ = try? await context.runner.runSecretOperation(operation)
            note(item.serverName, String(localized: "No se pudo entregar \(item.names.joined(separator: ", ")): \(message)"), failed: true)
            if !automatic { lastError = message }
            return false
        }
    }

    /// Escribe en un destino de disco/tmux/gh y anota los avisos de .gitignore.
    func write(
        _ value: String, name: String, origin: String, to destination: SecretDestination, item: PendingSecret, context: SecretServerContext
    ) async throws {
        let operation = SecretRemoteOperation.write(
            name: name, origin: origin, value: value, destination: destination, root: item.projectRoot,
            session: item.sessionName.isEmpty ? nil : item.sessionName, device: currentDeviceName
        )
        let result = try await context.runner.runSecretOperation(try operation.get())
        if let failure = result.failure { throw failure }
        saveDeliveries {
            $0.record(SecretDeliveryRecord(
                serverID: item.serverID, projectRoot: item.projectRoot, destination: destination.canonical,
                name: name, vaultName: origin, date: currentDate
            ))
        }
        guard let path = destination.projectPath else { return }
        var found: [SecretLeak] = []
        if result.gitState == .notIgnored {
            found.append(SecretLeak(serverID: item.serverID, projectRoot: item.projectRoot, name: name, kind: .notIgnored, detail: path))
        }
        if result.tracked == true {
            found.append(SecretLeak(serverID: item.serverID, projectRoot: item.projectRoot, name: name, kind: .tracked, detail: path))
        }
        addLeaks(found)
    }

    // MARK: - Reinyección

    /// Lo recordado que desapareció del servidor (p. ej. se borró el .env) se vuelve a escribir.
    func reinjectMissing(_ context: SecretServerContext) async {
        for placement in placements[context.serverID] ?? [] where placement.present == false {
            guard let approval = approvals.match(
                serverID: context.serverID, projectRoot: placement.project, name: placement.name,
                destination: placement.destination.canonical, command: nil
            ), let project = context.projects.first(where: { $0.path == placement.project }),
                reinjectAllowed("\(context.serverID)|\(placement.id)"), admit(context.serverID)
            else { continue }
            guard let value = try? vault.value(named: approval.vaultName) else { continue }
            let item = carrier(context, project)
            do {
                try await write(value, name: placement.name, origin: approval.vaultName, to: placement.destination, item: item, context: context)
                note(context.serverName, String(localized: "\(placement.name) faltaba en \(project.name) · \(placement.destination.canonical): reinyectado (recordado)."), failed: false)
            } catch {
                note(context.serverName, String(localized: "No se pudo reinyectar \(placement.name): \(error.userMessage)"), failed: true)
            }
        }
    }

    // MARK: - Aprobaciones recordadas

    func revokeApproval(_ approval: SecretApproval) {
        saveApprovals { $0.revoke(id: approval.id) }
    }

    /// ¿Hay algo que entregar con este nombre? (para proponer el valor por defecto).
    func defaultChoice(for name: String) -> SecretValueChoice? {
        vaultItem(named: name).map { .vault($0.name) }
    }
}
