//
//  GoldenCatalog+Secrets.swift
//  ArgosTests
//
//  Goldens del gestor de secretos. Android ya porta el PARSER del sondeo (`secret-poll-parse`,
//  `SecretPollParserTest` con esta misma entrada `pollSample`); los scripts, la skill y la
//  codificación quedan en `pendingAndroidPort` hasta que tenga la interfaz.
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    /// Entrada del parser: válidas, inválidas y basura de un servidor no confiable. La MISMA
    /// lista está en `SecretPollParserTest.kt`.
    static let secretPollSample: [String] = [
        "now 1700000100",
        "R\t1700000000-42-a1b2c3\tv=1",
        "R\t1700000000-42-a1b2c3\top=request",
        "R\t1700000000-42-a1b2c3\tnames=STRIPE_KEY",
        "R\t1700000000-42-a1b2c3\tinto=env:.env.local",
        "R\t1700000000-42-a1b2c3\treason=Pagos\u{1}en local",
        "R\t1700000000-42-a1b2c3\tproject=/srv/web/apps/api",
        "R\t1700000000-42-a1b2c3\thome=/home/u",
        "R\t1700000000-42-a1b2c3\tcreated=1700000000",
        "R\t1700000001-7-ffff00\tv=1",
        "R\t1700000001-7-ffff00\top=exec",
        "R\t1700000001-7-ffff00\tnames=AWS_KEY AWS_SECRET",
        "R\t1700000001-7-ffff00\tinto=exec",
        "R\t1700000001-7-ffff00\treason=",
        "R\t1700000001-7-ffff00\tproject=/srv/web",
        "R\t1700000001-7-ffff00\thome=/home/u",
        "R\t1700000001-7-ffff00\tcreated=1700000001",
        "R\t1700000001-7-ffff00\tcmd=./deploy.sh --prod",
        "R\t1699999999-3-abcdef\tv=1",
        "R\t1699999999-3-abcdef\top=generate",
        "R\t1699999999-3-abcdef\tnames=JWT_SECRET",
        "R\t1699999999-3-abcdef\tinto=",
        "R\t1699999999-3-abcdef\tproject=/srv/web",
        "R\t1699999999-3-abcdef\thome=/home/u",
        "R\t1699999999-3-abcdef\tcreated=1699999999",
        "R\t1699999999-3-abcdef\tlength=64",
        "R\t1700000002-1-bad000\tv=1",
        "R\t1700000002-1-bad000\top=request",
        "R\t1700000002-1-bad000\tnames=A;rm",
        "R\t1700000002-1-bad000\tinto=env",
        "R\t1700000002-1-bad000\tproject=/srv/web",
        "R\t1700000002-1-bad000\thome=/home/u",
        "R\t1700000002-1-bad000\tcreated=1",
        "R\t../escape\tv=1",
        "B\t1700000003-5-cafe00\tv=1",
        "B\t1700000003-5-cafe00\top=save",
        "B\t1700000003-5-cafe00\tnames=RESEND_KEY",
        "B\t1700000003-5-cafe00\traw=1",
        "B\t1700000003-5-cafe00\treason=Creada en Resend",
        "B\t1700000003-5-cafe00\tproject=/srv/web",
        "B\t1700000003-5-cafe00\tcreated=1700000003",
        "P\tSTRIPE_KEY\t/srv/web\tenv:apps/api/.env.local\t1700000050\t1\tSTRIPE_LIVE",
        "P\tGCP_SA\t/srv/web\tfile:keys/sa.json\t1700000051\t0\tGCP_SA",
        "P\tAPI_TOKEN\t/srv/web\tsystemd:api.service\t1700000052\t-\tAPI_TOKEN",
        "P\tDEPLOY\t/srv/web\tgh\t1700000053\t-\t9bad",
        "P\tX\t/srv/web\tenv:../fuera\t1\t1\tX",
        "P\tY\trelativa\ttmux\t1\t-\tY",
        "basura sin tabuladores",
    ]

    static func secrets() -> [String: String] {
        [
            "secret-poll-parse": SecretPollParser.canonical(SecretPollParser.parse(secretPollSample)),
            "secret-poll-section": SecretScripts.pollSection,
            "secret-apply-script": SecretScripts.applyScript,
            "secret-cli-script": SecretScripts.cliScript,
            "secret-skill": SecretScripts.skillContent,
            "secret-install": SecretScripts.installCommand,
            "secret-wire": [
                SecretWire.octal("a'b\"$\\\nñ"),
                (try? EnvFileQuoting.line(name: "K", value: "it's \"x\" $y `z` \\ \n", style: .dotenv).get()) ?? "",
                (try? EnvFileQuoting.line(name: "K", value: "plain", style: .systemd).get()) ?? "",
                TmuxEnvironmentQuoting.setLine(session: "grupo/web", name: "K", value: "a\"b$c~\n"),
            ].joined(separator: "\n") + "\n",
        ]
    }
}
