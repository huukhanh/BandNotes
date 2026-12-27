import Foundation
import UIKit
import WebKit

public struct RenderedLatexAsset: Sendable {
    public let assetId: String
    public let latex: String
    public let pngData: Data
    public let width: Int
    public let height: Int

    public var uiImage: UIImage? {
        UIImage(data: pngData)
    }
}

/// Offline KaTeX -> crisp high-contrast PNG renderer for Xiaomi Vela wearables.
/// Uses a single reusable hidden WKWebView backed by bundled `katex.min.js`, `katex-ios.min.css`,
/// and `.woff2` fonts (100% offline, zero external requests), with both RAM and disk caching.
@MainActor
public final class LatexImageRenderer: NSObject, WKNavigationDelegate {
    public static let shared = LatexImageRenderer()

    private static let maxCanvasWidth: CGFloat = 620
    private static let maxCanvasHeight: CGFloat = 240
    private static let cacheVersion = "v1"

    private var webView: WKWebView?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var isPageLoaded = false
    private var memoryCache: [String: RenderedLatexAsset] = [:]
    private let cacheDir: URL

    private override init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = base.appendingPathComponent("BandNotesLatex_\(Self.cacheVersion)", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public func cachedAsset(for assetId: String) -> RenderedLatexAsset? {
        if let hit = memoryCache[assetId] {
            return hit
        }
        return loadFromDisk(assetId: assetId)
    }

    public func render(latex: String, assetId: String? = nil) async -> RenderedLatexAsset? {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = assetId ?? TextProcessor.latexAssetID(for: trimmed)

        if let hit = memoryCache[id] {
            return hit
        }
        if let diskHit = loadFromDisk(assetId: id) {
            memoryCache[id] = diskHit
            return diskHit
        }

        do {
            try await ensureWebViewReady()
            guard let wv = webView else { return nil }

            let encodedArg = try JSONSerialization.data(withJSONObject: [trimmed], options: [])
            guard let argArrayJSON = String(data: encodedArg, encoding: .utf8) else { return nil }
            let js = "window.__bandRender(\(argArrayJSON)[0]);"

            let rawResult = try await wv.evaluateJavaScript(js)
            guard let dict = rawResult as? [String: Any],
                  let w = (dict["w"] as? NSNumber)?.doubleValue,
                  let h = (dict["h"] as? NSNumber)?.doubleValue,
                  w >= 4, h >= 4 else {
                return nil
            }

            // Wait for KaTeX webfonts + 2 layout frames so glyphs are guaranteed painted
            _ = try? await wv.callAsyncJavaScript(
                "await document.fonts.ready; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )

            // Re-measure #stage (which already includes 8px padding on all sides) after fonts settle
            let settledResult = (try? await wv.evaluateJavaScript("window.__bandMeasure();")) as? [String: Any]
            let finalW = max(w, (settledResult?["w"] as? NSNumber)?.doubleValue ?? w)
            let finalH = max(h, (settledResult?["h"] as? NSNumber)?.doubleValue ?? h)

            let cropW = min(Self.maxCanvasWidth, max(44, ceil(CGFloat(finalW))))
            let cropH = min(Self.maxCanvasHeight, max(28, ceil(CGFloat(finalH))))

            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: cropW, height: cropH)
            // Render at exact 1:1 physical pixel size so PNG stays ~2-6 KB and sharp on Band OLED
            config.snapshotWidth = NSNumber(value: Double(cropW))

            let snapshot = try await wv.takeSnapshot(configuration: config)
            guard let pngData = encodeOpaquePNG(snapshot, size: CGSize(width: cropW, height: cropH)) else {
                return nil
            }

            let asset = RenderedLatexAsset(
                assetId: id,
                latex: trimmed,
                pngData: pngData,
                width: Int(cropW),
                height: Int(cropH)
            )
            memoryCache[id] = asset
            saveToDisk(asset)
            return asset
        } catch {
            return nil
        }
    }

    private func ensureWebViewReady() async throws {
        if isPageLoaded, webView != nil {
            return
        }

        let katexJS = Bundle.main.url(forResource: "katex.min", withExtension: "js", subdirectory: "katex")
            ?? Bundle.main.url(forResource: "katex.min", withExtension: "js")
        let katexCSS = Bundle.main.url(forResource: "katex-ios.min", withExtension: "css", subdirectory: "katex")
            ?? Bundle.main.url(forResource: "katex-ios.min", withExtension: "css")

        guard let jsURL = katexJS, let cssURL = katexCSS else {
            throw NSError(domain: "LatexImageRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Thiếu tài nguyên KaTeX offline trong app bundle."])
        }

        let baseURL = jsURL.deletingLastPathComponent()
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = false

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: Self.maxCanvasWidth + 32, height: Self.maxCanvasHeight + 32), configuration: config)
        wv.navigationDelegate = self
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0x12 / 255.0, green: 0x13 / 255.0, blue: 0x18 / 255.0, alpha: 1.0)
        wv.scrollView.isScrollEnabled = false
        wv.isUserInteractionEnabled = false
        // Attach offscreen to active UIWindow so WebKit reliably loads @font-face KaTeX woff2 fonts on real iPhones
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
            wv.frame = CGRect(x: -2000, y: -2000, width: Self.maxCanvasWidth + 32, height: Self.maxCanvasHeight + 32)
            window.addSubview(wv)
        }
        self.webView = wv

        let html = """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0" />
          <link rel="stylesheet" href="\(cssURL.lastPathComponent)" />
          <script src="\(jsURL.lastPathComponent)"></script>
          <style>
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: #121318;
              color: #ffffff;
              overflow: hidden;
            }
            #stage {
              display: inline-block;
              padding: 8px;
              background: #121318;
            }
            #eq {
              display: inline-block;
              font-size: 20px;
              line-height: 1.25;
              color: #ffffff;
              white-space: nowrap;
            }
            .katex-display {
              margin: 0 !important;
              text-align: left !important;
            }
          </style>
        </head>
        <body>
          <div id="stage"><div id="eq"></div></div>
          <script>
            window.__bandMeasure = function() {
              var el = document.getElementById('stage');
              var r = el.getBoundingClientRect();
              return { w: Math.ceil(r.width), h: Math.ceil(r.height) };
            };
            window.__bandRender = function(latex) {
              var el = document.getElementById('eq');
              el.innerHTML = '';
              try {
                katex.render(latex, el, {
                  displayMode: true,
                  throwOnError: false,
                  strict: 'ignore',
                  output: 'html'
                });
              } catch (e) {
                el.textContent = latex;
              }
              return window.__bandMeasure();
            };
          </script>
        </body>
        </html>
        """

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.loadContinuation = cont
            wv.loadHTMLString(html, baseURL: baseURL)
        }
        isPageLoaded = true
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadContinuation?.resume()
        loadContinuation = nil
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: error)
        loadContinuation = nil
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuation?.resume(throwing: error)
        loadContinuation = nil
    }

    /// Re-encodes snapshot at 1.0x scale on an opaque dark canvas (RGB24 PNG, compact & 100% LVGL lodepng compatible).
    private func encodeOpaquePNG(_ image: UIImage, size: CGSize) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let flat = renderer.image { ctx in
            UIColor(red: 0x12 / 255.0, green: 0x13 / 255.0, blue: 0x18 / 255.0, alpha: 1.0).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return flat.pngData()
    }

    private func diskPNGURL(_ assetId: String) -> URL {
        cacheDir.appendingPathComponent("\(assetId).png")
    }

    private func diskMetaURL(_ assetId: String) -> URL {
        cacheDir.appendingPathComponent("\(assetId).json")
    }

    private func saveToDisk(_ asset: RenderedLatexAsset) {
        try? asset.pngData.write(to: diskPNGURL(asset.assetId), options: .atomic)
        let meta: [String: Any] = [
            "id": asset.assetId,
            "latex": asset.latex,
            "w": asset.width,
            "h": asset.height
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: meta, options: []) {
            try? metaData.write(to: diskMetaURL(asset.assetId), options: .atomic)
        }
    }

    private func loadFromDisk(assetId: String) -> RenderedLatexAsset? {
        guard let pngData = try? Data(contentsOf: diskPNGURL(assetId)),
              let metaData = try? Data(contentsOf: diskMetaURL(assetId)),
              let dict = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
              let w = dict["w"] as? Int,
              let h = dict["h"] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let latex = (dict["latex"] as? String) ?? ""
        return RenderedLatexAsset(assetId: assetId, latex: latex, pngData: pngData, width: w, height: h)
    }
}
