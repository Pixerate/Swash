// Renders an App Store app preview from scripts/app_preview/compose.html in an offscreen WKWebView:
// every frame as a JPEG piped into ffmpeg (H.264, 1920×1080, 30 fps, with a silent stereo track),
// or with --stills, single frames at the given seconds as JPEGs, to look at.
// Usage: swift render.swift <page URL> <output.mp4> [--stills 1.5,4,9 <folder>]
// The page must be served over HTTP from the repository root (module scripts can't load from file://).
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 3, URL(string: args[1]) != nil else {
    FileHandle.standardError.write("usage: render.swift <page URL> <output.mp4> [--stills t1,t2 <folder>]\n".data(using: .utf8)!)
    exit(1)
}
let pageURL = URL(string: args[1])!
let output = args[2]
let stills: [Double]? = args.count >= 5 && args[3] == "--stills" ? args[4].split(separator: ",").compactMap { Double($0) } : nil
let stillsFolder = args.count >= 6 ? args[5] : "."

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("render: \(message)\n".data(using: .utf8)!)
    exit(1)
}

final class Renderer: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1920, height: 1080))
    func start() {
        view.navigationDelegate = self
        view.load(URLRequest(url: pageURL))
    }
    func jpeg(_ value: Any?) throws -> Data {
        guard let url = value as? String, let comma = url.firstIndex(of: ","),
              let data = Data(base64Encoded: String(url[url.index(after: comma)...])) else {
            throw NSError(domain: "render", code: 1, userInfo: [NSLocalizedDescriptionKey: "no frame came back"])
        }
        return data
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                for _ in 0..<600 {
                    if (try? await webView.evaluateJavaScript("window.previewReady === true")) as? Bool == true { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard let info = try await webView.evaluateJavaScript("window.previewInfo") as? [String: Any],
                      let frames = info["frames"] as? Int, let fps = info["fps"] as? Int else { fail("the page didn't get ready") }
                for warning in info["warnings"] as? [String] ?? [] { print("warning: \(warning)") }
                if let stills {
                    for t in stills {
                        let data = try jpeg(try await webView.callAsyncJavaScript("return await window.renderFrame(i)",
                            arguments: ["i": Int((t * Double(fps)).rounded())], contentWorld: .page))
                        let path = "\(stillsFolder)/still-\(t).jpg"
                        try data.write(to: URL(fileURLWithPath: path))
                        print("Wrote \(path)")
                    }
                    exit(0)
                }
                let ffmpeg = Process()
                ffmpeg.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                ffmpeg.arguments = ["ffmpeg", "-v", "error", "-y", "-f", "image2pipe", "-c:v", "mjpeg", "-framerate", "\(fps)", "-i", "-",
                                    "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-shortest",
                                    "-c:v", "libx264", "-preset", "medium", "-crf", "12", "-pix_fmt", "yuv420p", "-r", "\(fps)",
                                    "-c:a", "aac", "-b:a", "256k", output]
                let pipe = Pipe()
                ffmpeg.standardInput = pipe
                try ffmpeg.run()
                let started = Date()
                for i in 0..<frames {
                    let data = try jpeg(try await webView.callAsyncJavaScript("return await window.renderFrame(i)",
                        arguments: ["i": i], contentWorld: .page))
                    try pipe.fileHandleForWriting.write(contentsOf: data)
                    if i % 60 == 0 { print("frame \(i)/\(frames) (\(Int(Date().timeIntervalSince(started)))s)") }
                }
                try pipe.fileHandleForWriting.close()
                ffmpeg.waitUntilExit()
                guard ffmpeg.terminationStatus == 0 else { fail("ffmpeg failed") }
                print("Wrote \(output)")
                exit(0)
            } catch {
                fail("\(error)")
            }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail("\(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail("\(error)") }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer()
renderer.start()
app.run()
