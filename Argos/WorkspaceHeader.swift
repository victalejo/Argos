//
//  WorkspaceHeader.swift
//  Argos
//
//  Cabecera de la barra lateral: la marca, el cambiador rápido (⌘K), la búsqueda de
//  proyectos (⌘F) y el filtro por estado.
//

import SwiftUI

struct WorkspaceHeader: View {
    @Binding var searchText: String
    @Binding var statusFilter: ProjectStatusFilter
    var searchFocused: FocusState<Bool>.Binding
    /// Proyectos (y sesiones sueltas) por filtro, en los servidores cargados.
    let statusCounts: [ProjectStatusFilter: Int]
    let onQuickSwitch: () -> Void
    /// Intro en la búsqueda: abre el primer resultado visible (si lo hay).
    let onSubmitSearch: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            brandRow
            HStack(spacing: 6) {
                searchField
                filterMenu
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var brandRow: some View {
        HStack(spacing: 7) {
            ArgosGlyph(size: 18)
                .foregroundStyle(ArgosTheme.controlAccent)
            Text(verbatim: "Argos")
                .font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 4)
            Button(action: onQuickSwitch) {
                KeyboardHint(keys: "⌘ K")
            }
            .buttonStyle(.plain)
            .help("Buscar una sesión en todos tus servidores (⌘K)")
            .accessibilityLabel("Cambiar de sesión")
        }
        .padding(.horizontal, 4)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Buscar proyectos…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(searchFocused)
                .onKeyPress(.escape) {
                    if searchText.isEmpty { searchFocused.wrappedValue = false } else { searchText = "" }
                    return .handled
                }
                .onKeyPress(.return) {
                    onSubmitSearch()
                    // Intro es de la búsqueda aunque no haya resultados: que no lo reciba
                    // el botón por defecto «Abrir» de un proyecto.
                    return .handled
                }
                .accessibilityLabel("Buscar proyectos o sesiones")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Borrar búsqueda")
                .accessibilityLabel("Borrar búsqueda")
            } else {
                Text("⌘F")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(searchFocused.wrappedValue ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.07), lineWidth: 1)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: searchFocused.wrappedValue)
    }

    /// Filtro por estado en un menú (con su número); el activo se marca y tiñe el icono.
    private var filterMenu: some View {
        Menu {
            Picker("Mostrar", selection: $statusFilter) {
                ForEach(ProjectStatusFilter.allCases) { (option: ProjectStatusFilter) in
                    Label("\(option.title) (\(statusCounts[option] ?? 0))", systemImage: option.systemImage)
                        .tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: statusFilter == .all
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(statusFilter == .all ? Color.secondary : ArgosTheme.controlAccent)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(statusFilter == .all ? "Filtrar por estado" : "Filtro: \(statusFilter.title)")
        .accessibilityLabel("Filtrar por estado")
    }
}
