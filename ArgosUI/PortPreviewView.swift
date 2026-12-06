//
//  PortPreviewView.swift
//  ArgosUI
//
//  Vista previa integrada (Mac e iPhone/iPad): un WebView dentro de la app que abre el puerto
//  reenviado (`localhost:PUERTO`) para ver lo que construye el agente sin salir. Datos
//  efímeros (sin cookies ni caché persistentes), navegación limitada al puerto del túnel
//  (`PortPreviewPolicy`) y enlaces externos al navegador solo si el usuario los toca.
//

import Observation
import SwiftUI
import WebKit

@MainActor
@Observable
final class PortPreviewController: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let webView: WKWebView
    let target: PortPreviewTarget
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = true
    private(set) var pageTitle: String?
    private(set) var address: String
    private(set) var errorMessage: String?
    @ObservationIgnored var openExternally: (URL) -> Void = { _ in }
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(target: PortPreviewTarget) {
        self.target = target
        self.address = target.address
        let configuration = WKWebViewConfiguration()
        // Nada de lo que sirva el servidor queda guardado en este dispositivo.
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        webView.isInspectable = true
        #endif
        observations = [
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            webView.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.pageTitle = view.title } },
            webView.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = view.url, let host = url.host else { return }
                    self.address = url.port.map { "\(host):\($0)\(url.path)" } ?? "\(host)\(url.path)"
                }
            },
        ]
        load()
    }

    func load() {
        errorMessage = nil
        webView.load(URLRequest(url: target.url))
    }

    func reload() {
        errorMessage = nil
        if webView.url == nil { load() } else { webView.reload() }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func stop() { webView.stopLoading() }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let decision = PortPreviewPolicy.decide(
            url: navigationAction.request.url, target: target,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
            isUserLink: navigationAction.navigationType == .linkActivated
        )
        switch decision {
        case .allow: return .allow
        case .cancel: return .cancel
        case .openExternally:
            if let url = navigationAction.request.url { openExternally(url) }
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        errorMessage = nil
    }

    private func report(_ error: Error) {
        let code = (error as NSError).code
        // Una navegación cancelada (por la política o por otra carga) no es un fallo.
        guard code != NSURLErrorCancelled, code != 102 else { return }
        errorMessage = String(localized: "No se pudo cargar \(target.address). Comprueba que el servidor sigue escuchando en ese puerto y que el túnel está abierto.")
    }

    // MARK: - WKUIDelegate

    /// `target="_blank"` y `window.open`: se cargan en la misma vista (si la política lo permite).
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let decision = PortPreviewPolicy.decide(
            url: navigationAction.request.url, target: target, isMainFrame: true,
            isUserLink: navigationAction.navigationType == .linkActivated
        )
        switch decision {
        case .allow: webView.load(navigationAction.request)
        case .openExternally: if let url = navigationAction.request.url { openExternally(url) }
        case .cancel: break
        }
        return nil
    }
}

#if os(macOS)
private struct PortPreviewWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct PortPreviewWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

struct PortPreviewView: View {
    let target: PortPreviewTarget
    /// iPhone/iPad: cerrar la vista previa (en el Mac es una ventana con su botón).
    var onClose: (() -> Void)?

    @State private var controller: PortPreviewController
    @Environment(\.openURL) private var openURL

    init(target: PortPreviewTarget, onClose: (() -> Void)? = nil) {
        self.target = target
        self.onClose = onClose
        _controller = State(initialValue: PortPreviewController(target: target))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = controller.errorMessage { errorBanner(error) }
            PortPreviewWebView(webView: controller.webView)
        }
        .onAppear { controller.openExternally = { (url: URL) in openURL(url) } }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 360)
        .navigationTitle(controller.pageTitle ?? target.address)
        #endif
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if let onClose {
                Button("Cerrar", action: onClose)
            }
            Button { controller.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!controller.canGoBack)
                .accessibilityLabel(Text("Atrás"))
            Button { controller.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!controller.canGoForward)
                .accessibilityLabel(Text("Adelante"))
            Button {
                if controller.isLoading { controller.stop() } else { controller.reload() }
            } label: {
                Image(systemName: controller.isLoading ? "xmark" : "arrow.clockwise")
            }
            .accessibilityLabel(Text(controller.isLoading ? "Detener" : "Recargar"))
            Text(verbatim: controller.address)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { openURL(target.url) } label: { Image(systemName: "safari") }
                .help("Abrir en el navegador")
                .accessibilityLabel(Text("Abrir en el navegador"))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button("Reintentar") { controller.reload() }
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
    }
}
