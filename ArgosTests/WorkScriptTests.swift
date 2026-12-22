//
//  WorkScriptTests.swift
//  ArgosTests
//
//  `argos-work` (nodo) y `argos-hub` (central) ejecutados con el `sh` del Mac: dos nodos y
//  un central en carpetas temporales, con el central llamado directamente en lugar de por
//  SSH (`ARGOS_WORK_HUB_EXEC`). Comprueba que nada se pierde ni se duplica al sincronizar.
//

import Foundation
import Testing
@testable import Argos

@Suite("Log de trabajo: scripts del servidor", .serialized)
struct WorkScriptTests {

    /// Dos nodos (`a`, `b`) y un central en una carpeta temporal.
    private final class Lab {
        let root: URL
        let hubScript: URL
        let hubExec: URL

        init() throws {
            root = try LocalShell.makeTemporaryDirectory()
            hubScript = root.appendingPathComponent("argos-hub")
            try WorkHubScript.source.write(to: hubScript, atomically: true, encoding: .utf8)
            hubExec = root.appendingPathComponent("hub-exec")
            let hubHome = root.appendingPathComponent("hub").path
            try """
            #!/bin/sh
            HOME=\(ShellQuoting.singleQuoted(hubHome)) SSH_ORIGINAL_COMMAND="$*" exec /bin/sh \(ShellQuoting.singleQuoted(hubScript.path)) "${ARGOS_TEST_NODE:-node}"

            """.write(to: hubExec, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hubExec.path)
            try """
            #!/bin/sh
            case "$1" in
              -l) [ -f "$HOME/crontab" ] || { echo "no crontab for test" >&2; exit 1; }; cat "$HOME/crontab" ;;
              -) cat > "$HOME/crontab" ;;
              *) exit 2 ;;
            esac

            """.write(to: fakeCrontab, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCrontab.path)
            for node in ["a", "b", "hub"] {
                try FileManager.default.createDirectory(at: home(node), withIntermediateDirectories: true)
            }
        }

        deinit { LocalShell.remove(root) }

        func home(_ node: String) -> URL { root.appendingPathComponent(node, isDirectory: true) }

        /// `crontab` de mentira: guarda la tabla de cada nodo en `$HOME/crontab` (nunca toca la real).
        var fakeCrontab: URL { root.appendingPathComponent("fake-crontab") }

        func crontab(_ node: String) -> String? {
            try? String(contentsOf: home(node).appendingPathComponent("crontab"), encoding: .utf8)
        }

        /// Instala el script y apunta el nodo al central de pruebas.
        func install(_ node: String) throws {
            let result = try LocalShell.run(WorkScript.installCommand, home: home(node))
            #expect(result.exitCode == 0, "\(result.stderr)")
            let hub = home(node).appendingPathComponent(".config/argos/work/hub")
            try FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
            try Data().write(to: hub.appendingPathComponent("id_ed25519"))
            try Data().write(to: hub.appendingPathComponent("known_hosts"))
            try "host=central\nport=22\nuser=argos-hub\n".write(to: hub.appendingPathComponent("conf"), atomically: true, encoding: .utf8)
        }

        @discardableResult
        func run(_ node: String, _ command: String, stdin: String? = nil) throws -> LocalShell.Result {
            var full = "ARGOS_WORK_HUB_EXEC=\(ShellQuoting.singleQuoted(hubExec.path)) ARGOS_TEST_NODE=\(node) "
                + "ARGOS_WORK_CRONTAB=\(ShellQuoting.singleQuoted(fakeCrontab.path)) \(command)"
            if let stdin {
                let input = root.appendingPathComponent("stdin-\(UUID().uuidString)")
                try stdin.write(to: input, atomically: true, encoding: .utf8)
                full += " < \(ShellQuoting.singleQuoted(input.path))"
            }
            return try LocalShell.run(full, home: home(node))
        }

        func append(_ node: String, _ events: [WorkEvent]) throws -> String {
            let lines = try events.map(WorkScript.appendLine).joined(separator: "\n") + "\n"
            return try run(node, WorkScript.appendCommand, stdin: lines).stdout
        }

        func ids(_ node: String) throws -> Set<ULID> {
            let output = try run(node, WorkScript.listCommand(cursor: 0)).stdout
            return Set(try #require(WorkLogReading.page(output)).events.map(\.id))
        }

        func status(_ node: String) throws -> WorkLogStatus? {
            let output = try run(node, WorkScript.statusCommand).stdout
            return WorkLogReading.status(output.split(separator: "\n").map(String.init))
        }
    }

    private func event(_ title: String, by node: String = "a") -> WorkEvent {
        WorkEvent(task: ULID(), kind: .taskCreated, by: .init(kind: "device", id: node), data: ["title": .string(title)])
    }

    @Test("Instala una sola vez y deja el script solo para el usuario")
    func install() throws {
        let lab = try Lab()
        try lab.install("a")
        let again = try LocalShell.run(WorkScript.installCommand, home: lab.home("a"))
        #expect(again.exitCode == 0)
        let path = lab.home("a").appendingPathComponent(WorkScript.installedRelativePath).path
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test("Una app con argos-work 1 no pisa la versión nueva; la nueva sí actualiza la 1")
    func olderAppsKeepNewerScript() throws {
        let lab = try Lab()
        try lab.install("a")
        let path = lab.home("a").appendingPathComponent(WorkScript.installedRelativePath)
        // El instalador de la 1: "si el archivo ya dice argos-work 1, no hagas nada".
        let oldCheck = try LocalShell.run("grep -qs 'argos-work 1' \"$HOME/\(WorkScript.installedRelativePath)\"", home: lab.home("a"))
        #expect(oldCheck.exitCode == 0)
        try "#!/bin/sh\n# argos-work 1\n".write(to: path, atomically: true, encoding: .utf8)
        #expect(try LocalShell.run(WorkScript.installCommand, home: lab.home("a")).exitCode == 0)
        #expect(try String(contentsOf: path, encoding: .utf8).contains(WorkScript.version))
        // Los de la 2 y la 3 tampoco la pisan.
        for older in ["argos-work 2", "argos-work 3"] {
            let check = try LocalShell.run("grep -qs '\(older)' \"$HOME/\(WorkScript.installedRelativePath)\"", home: lab.home("a"))
            #expect(check.exitCode == 0)
        }
    }

    @Test("Guarda los eventos válidos una vez y los lista desde un cursor")
    func appendAndList() throws {
        let lab = try Lab()
        try lab.install("a")
        let first = event("Primera"), second = event("Segunda")
        let lines = [try WorkScript.appendLine(first), try WorkScript.appendLine(second), try WorkScript.appendLine(first),
                     "2026-12/../../etc/passwd {\"x\":1}", "2026-12/\(ULID().string) no es json",
                     "2026-12/\(ULID().string) {\"a\":\"tab\there\"}"].joined(separator: "\n")
        let appended = try lab.run("a", WorkScript.appendCommand, stdin: lines).stdout
        #expect(appended == "ARGOS_WORK_APPENDED 2 1 3\n")

        let all = try #require(WorkLogReading.page(try lab.run("a", WorkScript.listCommand(cursor: 0)).stdout))
        #expect(all.events == [first, second])
        #expect(all.cursor == 2)
        let rest = try #require(WorkLogReading.page(try lab.run("a", WorkScript.listCommand(cursor: 1)).stdout))
        #expect(rest.events == [second])
        let future = try #require(WorkLogReading.page(try lab.run("a", WorkScript.listCommand(cursor: 9)).stdout))
        #expect(future.reset)
        let status = try #require(try lab.status("a"))
        #expect(status.seq == 2 && status.pending == 2 && status.hubConfigured && status.lastSync == nil)
        #expect(status.epoch == all.epoch)
    }

    @Test("Dos nodos convergen a través del central sin duplicar nada")
    func twoNodesConverge() throws {
        let lab = try Lab()
        try lab.install("a")
        try lab.install("b")
        let fromA = [event("A1"), event("A2")]
        let fromB = [event("B1", by: "b")]
        _ = try lab.append("a", fromA)
        _ = try lab.append("b", fromB)
        for node in ["a", "b", "a"] {
            let sync = try lab.run(node, WorkScript.syncCommand)
            #expect(sync.exitCode == 0, "\(sync.stderr)")
            #expect(sync.stdout.hasPrefix("ARGOS_WORK_SYNCED "))
        }
        let everything = Set((fromA + fromB).map(\.id))
        #expect(try lab.ids("a") == everything)
        #expect(try lab.ids("b") == everything)
        #expect(try lab.status("a")?.pending == 0)
        #expect(try lab.status("b")?.pending == 0)
        // Sincronizar otra vez no cambia nada.
        #expect(try lab.run("a", WorkScript.syncCommand).stdout.hasPrefix("ARGOS_WORK_SYNCED 0 0 "))
    }

    @Test("sync no deja temporales y barre los viejos que dejaban las versiones anteriores")
    func syncLeavesNoTemporaries() throws {
        let lab = try Lab()
        try lab.install("a")
        let work = lab.home("a").appendingPathComponent(".config/argos/work")
        func temporaries() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: work.path).filter { $0.hasPrefix("tmp.") })
        }
        let stale = work.appendingPathComponent("tmp.OLD123.names")
        let fresh = work.appendingPathComponent("tmp.NEW123.names")
        for file in [stale, fresh] { #expect(FileManager.default.createFile(atPath: file.path, contents: Data())) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86_400)],
                                              ofItemAtPath: stale.path)
        _ = try lab.append("a", [event("Una")])
        for _ in 0..<2 {
            let sync = try lab.run("a", WorkScript.syncCommand)
            #expect(sync.exitCode == 0, "\(sync.stderr)")
        }
        // Lo de otro proceso que aún puede estar en marcha (reciente) no se toca.
        #expect(try temporaries() == ["tmp.NEW123.names"])
    }

    @Test("Si el central se rehace desde cero, los nodos vuelven a subirlo todo")
    func rebuiltHub() throws {
        let lab = try Lab()
        try lab.install("a")
        try lab.install("b")
        let shared = event("Compartida")
        _ = try lab.append("a", [shared])
        try lab.run("a", WorkScript.syncCommand)
        try lab.run("b", WorkScript.syncCommand)
        // b escribe algo que el central aún no tiene… y el central se pierde.
        let onlyB = event("Solo en b", by: "b")
        _ = try lab.append("b", [onlyB])
        try FileManager.default.removeItem(at: lab.home("hub").appendingPathComponent(".config"))
        try lab.run("a", WorkScript.syncCommand)
        try lab.run("b", WorkScript.syncCommand)
        try lab.run("a", WorkScript.syncCommand)
        #expect(try lab.ids("a") == [shared.id, onlyB.id])
        let hubPull = try LocalShell.run("SSH_ORIGINAL_COMMAND='pull 0' /bin/sh \(ShellQuoting.singleQuoted(lab.hubScript.path)) test",
                                         home: lab.home("hub"))
        #expect(hubPull.stdout.split(separator: "\n").filter { $0.hasPrefix("E ") }.count == 2)
    }

    @Test("Un fallo del central queda a la vista y no pierde lo pendiente")
    func syncFailure() throws {
        let lab = try Lab()
        try lab.install("a")
        _ = try lab.append("a", [event("Pendiente")])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lab.hubExec.path)
        let failed = try lab.run("a", WorkScript.syncCommand)
        #expect(failed.exitCode == 69)
        let broken = try #require(try lab.status("a"))
        #expect(broken.pending == 1)
        #expect(broken.syncError != nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.hubExec.path)
        #expect(try lab.run("a", WorkScript.syncCommand).exitCode == 0)
        let fixed = try #require(try lab.status("a"))
        #expect(fixed.pending == 0)
        #expect(fixed.syncError == nil)
        #expect(fixed.lastSync != nil)
    }

    @Test("Sin central configurado no sincroniza y el sondeo solo informa")
    func noHub() throws {
        let lab = try Lab()
        #expect(try LocalShell.run(WorkScript.pollCommand, home: lab.home("a")).stdout.isEmpty)
        #expect(try LocalShell.run(WorkScript.installCommand, home: lab.home("a")).exitCode == 0)
        #expect(try lab.run("a", WorkScript.syncCommand).stdout == "ARGOS_WORK_NO_HUB\n")
        let poll = try LocalShell.run(WorkScript.pollCommand, home: lab.home("a")).stdout
        let status = try #require(WorkLogReading.status(poll.split(separator: "\n").map(String.init)))
        #expect(status.seq == 0 && status.pending == 0 && !status.hubConfigured && status.lastSync == nil)
        #expect(!status.epoch.isEmpty)
    }

    @Test("hub-set valida lo que guarda y fija la host key del central")
    func hubSet() throws {
        let lab = try Lab()
        try lab.install("a")
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
        try "0 3 * * * backup\n".write(to: lab.home("a").appendingPathComponent("crontab"), atomically: true, encoding: .utf8)
        let ok = try lab.run("a", WorkScript.hubSetCommand(host: "178.0.0.1", port: 2222, user: "argos-hub"), stdin: key + "\n")
        #expect(ok.stdout == "ARGOS_WORK_HUB_SET\n")
        // Programa el sync una sola vez y conserva lo que había en el crontab.
        let again = try lab.run("a", WorkScript.hubSetCommand(host: "178.0.0.1", port: 2222, user: "argos-hub"), stdin: key + "\n")
        #expect(again.stdout == "ARGOS_WORK_HUB_SET\n")
        let cron = try #require(lab.crontab("a"))
        #expect(cron == "0 3 * * * backup\n*/2 * * * * sh \"$HOME/.config/argos/bin/argos-work\" sync > /dev/null 2>&1 # argos-work-sync\n")
        let knownHosts = try String(contentsOf: lab.home("a").appendingPathComponent(".config/argos/work/hub/known_hosts"), encoding: .utf8)
        #expect(knownHosts == "[178.0.0.1]:2222 \(key)\n")
        for (host, user, input) in [("-oProxyCommand=x", "u", key), ("h", "u;id", key), ("h", "u", "ssh-ed25519 AAAA extra"),
                                    ("h", "u", "ssh-dss AAAA")] {
            let bad = try lab.run("a", WorkScript.hubSetCommand(host: host, port: 22, user: user), stdin: input + "\n")
            #expect(bad.exitCode == 64, "\(host) \(user) \(input)")
        }
    }

    @Test("El central solo acepta ping, push y pull, y rechaza envíos con mala forma")
    func hubRejects() throws {
        let lab = try Lab()
        let script = ShellQuoting.singleQuoted(lab.hubScript.path)
        func hub(_ command: String, node: String = "n1", stdin: String = "") throws -> LocalShell.Result {
            let input = lab.root.appendingPathComponent("in-\(UUID().uuidString)")
            try stdin.write(to: input, atomically: true, encoding: .utf8)
            return try LocalShell.run("SSH_ORIGINAL_COMMAND=\(ShellQuoting.singleQuoted(command)) /bin/sh \(script) \(ShellQuoting.singleQuoted(node)) < \(ShellQuoting.singleQuoted(input.path))",
                                      home: lab.home("hub"))
        }
        for command in ["bash", "ping; id", "pull 0 $(id)", "pull -1", "", "push x", "cat /etc/passwd"] {
            #expect(try hub(command).exitCode == 64, "«\(command)»")
        }
        #expect(try hub("ping", node: "bad node").exitCode == 64)
        #expect(try hub("ping").stdout.hasPrefix("ARGOS_HUB_PONG 2 0"))
        // Sus datos van aparte del log del nodo de la misma cuenta.
        #expect(FileManager.default.fileExists(atPath: lab.home("hub").path + "/.config/argos/hub/hub/epoch"))
        #expect(!FileManager.default.fileExists(atPath: lab.home("hub").path + "/.config/argos/work"))
        let good = try WorkScript.appendLine(event("ok"))
        let pushed = try hub("push", stdin: [good, good, "2026-12/../x {}", "2026-12/\(ULID().string) {\"a\":\"\u{1}\"}", "sin ruta"].joined(separator: "\n"))
        #expect(pushed.stdout == "ARGOS_HUB_PUSHED 1 1 3\n")
        let pull = try hub("pull 0")
        #expect(pull.stdout.split(separator: "\n").last?.hasPrefix("ARGOS_HUB_CURSOR 1 ") == true)
        #expect(try hub("pull 5").stdout == "ARGOS_HUB_RESET 1\n")
    }

    @Test("La línea de authorized_keys solo admite nodos y claves seguros")
    func authorizedKeys() {
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl argos-node:dev"
        let path = "/home/victor/.config/argos/bin/argos-hub"
        #expect(WorkHubScript.authorizedKeyLine(node: "dev-pro", publicKey: key, hubPath: path)
                == "restrict,command=\"/home/victor/.config/argos/bin/argos-hub dev-pro\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl argos-node:dev-pro")
        #expect(WorkHubScript.authorizedKeyLine(node: "a b", publicKey: key, hubPath: path) == nil)
        #expect(WorkHubScript.authorizedKeyLine(node: "-x", publicKey: key, hubPath: path) == nil)
        #expect(WorkHubScript.authorizedKeyLine(node: "x\"", publicKey: key, hubPath: path) == nil)
        #expect(WorkHubScript.authorizedKeyLine(node: "dev", publicKey: "ssh-rsa AAAA", hubPath: path) == nil)
        #expect(WorkHubScript.authorizedKeyLine(node: "dev", publicKey: "ssh-ed25519 AAAA\"x", hubPath: path) == nil)
        for bad in ["relativo/argos-hub", "/h/a b", "/h/\"x", "/h/$(id)", "/h/../etc", "/h/x;id", "/"] {
            #expect(WorkHubScript.authorizedKeyLine(node: "dev", publicKey: key, hubPath: bad) == nil, "\(bad)")
        }
    }

    @Test("Lee las páginas y el estado aunque traigan basura")
    func reading() {
        let good = event("Bien")
        let line = (try? good.encodedLine()) ?? ""
        let output = "E 1 \(good.relativePath) \(line)\nE 2 2026-01/\(good.id.string) \(line)\nE x y\nbasura\nARGOS_WORK_CURSOR 2 0a1b\n"
        let page = WorkLogReading.page(output)
        #expect(page?.events == [good])
        #expect(page?.rejected == 2)
        #expect(page?.cursor == 2)
        #expect(page?.epoch == "0a1b")
        #expect(WorkLogReading.page("ARGOS_WORK_CURSOR 2\n") == nil)
        #expect(WorkLogReading.page("E 1 a b\n") == nil)
        let status = WorkLogReading.status(["ARGOS_WORK_STATUS 4 1 1 1797446216 9f", "ARGOS_WORK_SYNC_ERROR el central no responde"])
        #expect(status?.seq == 4)
        #expect(status?.syncError == "el central no responde")
        #expect(WorkLogReading.status(["ARGOS_WORK_STATUS -1 0 0 0 9f"]) == nil)
        #expect(WorkLogReading.status(["ARGOS_WORK_STATUS 1 0 0 0 ZZ"]) == nil)
    }
}
