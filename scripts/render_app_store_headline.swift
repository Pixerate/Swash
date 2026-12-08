// Renders an App Store screenshot headline with the ribbon curl from Flair's `swash-text` shader,
// as on the marketing site, to a transparent PNG at twice the size it's drawn
// (scripts/app_store_headline/index.html does the drawing in an offscreen WKWebView).
// Usage: swift render_app_store_headline.swift <page URL> <output.png> <headline> [progress 0–1] [font size]
// The page must be served over HTTP from the repository root (module scripts can't load from file://).
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 4, URL(string: args[1]) != nil else {
    FileHandle.standardError.write("usage: render_app_store_headline.swift <page URL> <output.png> <headline> [progress] [size]\n".data(using: .utf8)!)
    exit(1)
}
let pageURL = URL(string: args[1])!
let output = args[2], text = args[3]
let progress = args.count > 4 ? Double(args[4]) ?? 0.5 : 0.5
let size = args.count > 5 ? Double(args[5]) ?? 120 : 120

final class Renderer: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    func start() {
        view.navigationDelegate = self
        view.load(URLRequest(url: pageURL))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                // Module scripts run after load; wait for the page to say it's ready.
                for _ in 0..<100 {
                    if (try? await webView.evaluateJavaScript("window.headlineReady === true")) as? Bool == true { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                let result = try await webView.callAsyncJavaScript(
                    "return await window.renderHeadline({ text, progress, size })",
                    arguments: ["text": text, "progress": progress, "size": size], contentWorld: .page)
                guard let dict = result as? [String: Any], let png = dict["png"] as? String,
                      let data = Data(base64Encoded: String(png.dropFirst("data:image/png;base64,".count))) else {
                    throw NSError(domain: "headline", code: 1, userInfo: [NSLocalizedDescriptionKey: "no image came back"])
                }
                try data.write(to: URL(fileURLWithPath: output))
                print("Wrote \(output)")
                exit(0)
            } catch {
                FileHandle.standardError.write("render_app_store_headline: \(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        FileHandle.standardError.write("render_app_store_headline: \(error)\n".data(using: .utf8)!); exit(1)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        FileHandle.standardError.write("render_app_store_headline: \(error)\n".data(using: .utf8)!); exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer()
renderer.start()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
    FileHandle.standardError.write("render_app_store_headline: timed out\n".data(using: .utf8)!); exit(1)
}
app.run()
