//
//  ArgosApp.swift
//  Argos
//
//  Gestor visual de sesiones tmux remotas vía SSH.
//

import AppKit
#if !APPSTORE
import Sparkle
#endif
import SwiftUI

@main
struct ArgosApp: App {
    /// Dueño del modelo único de la app (ver `ArgosAppDelegate`).
    @NSApplicationDelegateAdaptor(ArgosAppDelegate.self) private var appDelegate
    @AppStorage("appearance") private var appearance = "system"
    /// Extra de la barra de menús con la bandeja de atención (activado por defecto).
    @AppStorage(AttentionSettings.showsMenuBarExtraKey) private var showsMenuBarExtra = true

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    #if !APPSTORE
    // Sparkle: controlador del actualizador (OTA). `startingUpdater: true` arranca los
    // chequeos programados en segundo plano (gobernados por SUEnableAutomaticChecks).
    // En el canal App Store no existe: las actualizaciones las entrega la App Store.
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    #endif

    init() {
        // Antes de que exista ninguna ventana: si un toque en un aviso lanzó la app, el
        // sistema lo entrega enseguida y sin delegado se pierde.
        ClaudeActivityNotifier.shared.activate()
    }

    var body: some Scene {
        // Ventana ÚNICA: el estado vive en `ArgosAppModel` (del delegado), no en la
        // ventana. Cerrarla no cierra la app; el Dock o el menú Ventana la reabren tal cual.
        Window("Argos", id: ArgosAppModel.mainWindowID) {
            ContentView(model: appDelegate.model)
                .preferredColorScheme(colorScheme)
                .tint(ArgosTheme.controlAccent)
        }
        .defaultSize(width: 1380, height: 860)
        // Al lanzar siempre hay ventana (aunque se cerrara antes de salir).
        .defaultLaunchBehavior(.presented)
        .commands {
            // Menú Ventana → «Mostrar la ventana de Argos» (y el abridor para el modelo).
            WindowCommands(model: appDelegate.model)

            // Menú «Pestañas»: ⌘T nueva ventana/conversación, ⌘W cerrar, ⌘1…⌘9,
            // ⌘⇧[ ⌘⇧] y ⌘⌥1…3 para lanzar agentes. También quita "Nueva ventana" (⌘N)
            // por defecto (⌘N es "Nuevo proyecto").
            TabCommands()

            // Menú Visualización → «Tareas» (⇧⌘L): la ventana de tareas de Argos 3.0.
            WorkCommands()

            // Menú «Terminal»: buscar en el historial (⌘F, ⌘G, ⇧⌘G), copiar la salida del
            // último comando (⌥⌘C) y las marcas de prompt del servidor.
            TerminalFindCommands()

            // Menú de la app: "Acerca de Argos" propio (panel nativo con icono/enlaces)
            // + "Buscar actualizaciones…" (Sparkle, o la ficha de la App Store).
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de Argos") { AboutPanel.show() }
                #if APPSTORE
                Button(String(localized: "Buscar actualizaciones…")) { Self.open(AppStoreLinks.productPage) }
                #else
                CheckForUpdatesView(updater: updaterController.updater)
                #endif
            }

            // Menú Ayuda funcional (reemplaza el "ayuda no disponible" por defecto).
            CommandGroup(replacing: .help) {
                Button("Documentación de Argos") { Self.open(AboutPanel.repoURL) }
                Button("Novedades…") {
                    Self.open(URL(string: "https://github.com/victalejo/Argos/releases")!)
                }
                Divider()
                Button("Doctor del servidor…") { appDelegate.model.presentDoctor() }
                    .disabled(appDelegate.model.selectedServerID == nil)
                Button("Reportar un problema…") {
                    Self.open(URL(string: "https://github.com/victalejo/Argos/issues/new")!)
                }
            }

            // Cambiador rápido de sesión (⌘K) y zoom de fuente del terminal, en el
            // menú Visualización.
            CommandGroup(after: .sidebar) {
                Button("Cambiar de sesión…") { appDelegate.model.presentQuickSwitcher() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Ir al siguiente que me necesita") { appDelegate.model.openNextAttention() }
                    .keyboardShortcut("j", modifiers: .command)
                Button("Bóveda de secretos…") { appDelegate.model.presentVault() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(!appDelegate.model.canPresentVault)
                Divider()
                Button("Aumentar tamaño de fuente") { TerminalSettings.shared.increaseFontSize() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Reducir tamaño de fuente") { TerminalSettings.shared.decreaseFontSize() }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Tamaño de fuente original") { TerminalSettings.shared.resetFontSize() }
                    .keyboardShortcut("0", modifiers: .command)
            }

            // El terminal de SwiftTerm implementa copy:/paste:/selectAll: como acciones
            // estándar de AppKit, pero sin estos ítems de menú (con sus atajos) las teclas
            // Cmd+C/Cmd+V se enviarían como bytes crudos al PTY en vez de tocar el
            // portapapeles del Mac. Enrutamos al first responder con `sendAction(to: nil)`.
            CommandGroup(replacing: .pasteboard) {
                Button("Cortar") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: .command)

                Button("Copiar") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("Pegar") {
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("v", modifiers: .command)

                Button("Seleccionar todo") {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("a", modifiers: .command)
            }
        }

        // Bandeja de atención en la barra de menús: funciona con la ventana cerrada.
        MenuBarExtra(isInserted: menuBarExtraInserted) {
            AttentionMenuContent(model: appDelegate.model)
        } label: {
            AttentionMenuBarLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.menu)

        // Tareas de Argos 3.0: las mismas en todos los dispositivos (log de trabajo).
        Window("Tareas", id: WorkCommands.windowID) {
            WorkBoardView(store: appDelegate.model.workLog, projects: appDelegate.model.workProjects,
                          filterRequest: Binding<WorkTaskFilter?>(get: { appDelegate.model.workFilterRequest },
                                                                  set: { appDelegate.model.workFilterRequest = $0 }),
                          hubCandidates: { appDelegate.model.workHubCandidates() },
                          launcher: { (task: WorkTask) in appDelegate.model.workLaunchTarget(for: task) },
                          replier: { () -> (any WorkTransport)? in appDelegate.model.officeReplyTransport() })
                .preferredColorScheme(colorScheme)
                .tint(ArgosTheme.controlAccent)
        }
        .defaultSize(width: 760, height: 780)

        // Vista previa integrada de un puerto reenviado (una ventana por puerto).
        WindowGroup("Vista previa", id: PortPreviewWindow.id, for: PortPreviewTarget.self) { $target in
            if let target {
                PortPreviewView(target: target)
                    .preferredColorScheme(colorScheme)
            }
        }
        .defaultSize(width: 1000, height: 720)

        Settings {
            #if APPSTORE
            SettingsView()
                .preferredColorScheme(colorScheme)
            #else
            SettingsView(updater: updaterController.updater)
                .preferredColorScheme(colorScheme)
            #endif
        }
    }

    /// Solo escribe el ajuste si cambia: el sistema reafirma `isInserted` y escribir el
    /// mismo valor en UserDefaults reevaluaría la escena sin fin.
    private var menuBarExtraInserted: Binding<Bool> {
        Binding(
            get: { showsMenuBarExtra },
            set: { newValue in if newValue != showsMenuBarExtra { showsMenuBarExtra = newValue } }
        )
    }

    /// Abre una URL en el navegador por defecto (para los ítems del menú Ayuda).
    private static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
