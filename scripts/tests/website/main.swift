import AppKit
import WebKit

let args = CommandLine.arguments
let noScript = args.contains("--no-script")
let releaseScenario = args.first(where: { $0.hasPrefix("--release=") }).map {
    String($0.dropFirst("--release=".count))
} ?? "ok"
let width: CGFloat = args.contains("--mobile") ? 375 : 1440
let height: CGFloat = args.contains("--mobile") ? 812 : 1000
let snapshotDirectory: URL? = args.first(where: { $0.hasPrefix("--snapshots=") }).map {
    URL(fileURLWithPath: String($0.dropFirst("--snapshots=".count)), isDirectory: true)
}

@MainActor
final class WebsiteCheck: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let window: NSWindow
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("docs")

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = !noScript
        guard ["ok", "network-failure", "http-error"].contains(releaseScenario) else {
            fatalError("Unknown release fixture: \(releaseScenario)")
        }
        let fixture: [String: Any] = [
            "tag_name": "v2.3",
            "assets": ["PickleballScreensaver.dmg", "PickleballScreensaver.zip"].map { ["name": $0] }
        ]
        let fixtureJSON = String(data: try! JSONSerialization.data(withJSONObject: fixture), encoding: .utf8)!
        let response = releaseScenario == "network-failure" ?
            "Promise.reject(new Error('Fixture network failure'))" :
            "Promise.resolve({ok: \(releaseScenario != "http-error"), json: () => Promise.resolve(\(fixtureJSON))})"
        config.userContentController.addUserScript(WKUserScript(source: """
            window.__fixtureReleaseCalls = 0;
            window.fetch = function (url) {
                window.__fixtureReleaseCalls++;
                if (url !== "https://api.github.com/repos/denmanjohn-maker/pickleball-screensaver/releases/latest") {
                    return Promise.reject(new Error("Unexpected website request"));
                }
                return \(response);
            };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
        window = NSWindow(contentRect: webView.frame, styleMask: [.borderless],
                          backing: .buffered, defer: false)
        super.init()
        window.contentView = webView
        webView.navigationDelegate = self
    }

    func start() {
        if snapshotDirectory != nil { window.orderBack(nil) }
        webView.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                let result = try await webView.callAsyncJavaScript("""
                    const assert = (value, message) => { if (!value) throw new Error(message); };
                    const names = ["Classic", "Black Light", "Living Court", "Ink-and-paper", "Rally Painting",
                                   "Sun-Faded Rec League", "Saturday Broadcast", "Love Match", "Haunted Court",
                                   "Candy Cane Classic", "Star-Spangled Smash"];
                    const buttons = [...document.querySelectorAll(".appearance-button")];
                    const panels = [...document.querySelectorAll(".shot-panel")];
                    assert(buttons.length === 11 && panels.length === 11, "Eleven appearances required");
                    assert(buttons.every((b, i) => b.textContent === names[i]), "Incorrect appearance labels");
                    assert(new Set(panels.map(p => p.id)).size === 11, "Duplicate panel IDs");
                    const heroStart = {
                        classicActive: document.querySelectorAll(".monitor-screen img.is-active").length === 1 &&
                            document.querySelector(".monitor-screen img").classList.contains("is-active"),
                        caption: document.querySelector(".hero-theme").textContent,
                        firstDotCurrent: document.querySelector(".slide-dot")?.getAttribute("aria-current") === "true",
                    };
                    // Stop automatic rotation so the slow checks below cannot race a correct advance.
                    // It may already be paused (Reduce motion starts it paused), so only click when it is playing.
                    const heroPause = document.querySelector(".slide-pause");
                    if (!noScript && heroPause.getAttribute("aria-pressed") !== "true") heroPause.click();
                    assert(document.documentElement.scrollWidth <= window.innerWidth, "Horizontal overflow");
                    const pageText = document.documentElement.outerHTML.toLowerCase();
                    assert(!pageText.includes("windows") && !pageText.includes(".msi"), "Page still mentions Windows");
                    assert(window.__fixtureReleaseCalls === (noScript ? 0 : 1), "Unexpected live or duplicate release request");
                    const version = document.getElementById("version").textContent;
                    const expectedVersion = !noScript && releaseScenario === "ok" ? "Version 2.3 · " : "";
                    assert(version === expectedVersion, "Incorrect version label: " + JSON.stringify(version));
                    const macDownloads = [...document.querySelectorAll(".hero .cta-row a")];
                    assert(macDownloads.length === 2, "macOS download options changed");
                    assert(macDownloads[0].href === "https://github.com/denmanjohn-maker/pickleball-screensaver/releases/latest/download/PickleballScreensaver.dmg", "macOS DMG link changed");
                    assert(macDownloads[1].href === "https://github.com/denmanjohn-maker/pickleball-screensaver/releases/latest/download/PickleballScreensaver.zip", "macOS ZIP link changed");
                    for (const link of document.querySelectorAll('a[href^="#"]')) {
                        assert(document.getElementById(link.hash.slice(1)), "Broken section link");
                    }
                    for (const panel of panels) {
                        const img = panel.querySelector("img");
                        img.loading = "eager";
                        await img.decode();
                        assert(img.naturalWidth === 1280 && img.naturalHeight === 720, "Incorrect screenshot dimensions");
                        assert(img.alt.length > 30, "Missing screenshot description");
                        assert(panel.querySelector("a").getAttribute("href") === img.getAttribute("src"), "Full-size link mismatch");
                    }
                    if (noScript) {
                        assert(document.querySelector(".appearance-picker").hidden, "Inactive controls exposed");
                        assert(panels.every(p => !p.hidden), "No-script gallery hides screenshots");
                    } else {
                        assert(!document.querySelector(".appearance-picker").hidden, "Controls not initialized");
                        for (const button of buttons) {
                            button.click();
                            const selected = document.getElementById(button.getAttribute("aria-controls"));
                            assert(panels.filter(p => !p.hidden).length === 1 && !selected.hidden, "Wrong gallery panel");
                            assert(buttons.filter(b => b.getAttribute("aria-pressed") === "true").length === 1, "Incorrect selected state");
                            assert(button.getAttribute("aria-pressed") === "true", "Clicked button not selected");
                            const rect = selected.querySelector("img").getBoundingClientRect();
                            assert(rect.width > 0 && rect.left >= 0 && rect.right <= innerWidth, "Screenshot clipped");
                            assert(document.documentElement.scrollWidth <= innerWidth, "Gallery creates horizontal overflow");
                        }
                        buttons[0].focus();
                        assert(document.activeElement === buttons[0], "Gallery button cannot receive keyboard focus");
                        const focusRule = [...document.styleSheets].flatMap(sheet => [...sheet.cssRules])
                            .find(rule => rule.selectorText && rule.selectorText.includes("button:focus-visible"));
                        assert(focusRule && focusRule.style.outlineStyle !== "none", "Keyboard focus styling missing");
                        if (buttons[0].matches(":focus-visible")) {
                            assert(getComputedStyle(buttons[0]).outlineStyle !== "none", "Keyboard focus is not visible");
                        }
                    }
                    assert(document.querySelector(".shot-shell").getAnimations({subtree: true}).length === 0,
                           "Unexpected automatic gallery animation");
                    const heroImages = [...document.querySelectorAll(".monitor-screen img")];
                    const heroControls = document.querySelector(".slide-controls");
                    const heroActive = () => heroImages.filter(img => img.classList.contains("is-active"));
                    assert(heroImages[0].getAttribute("src") === "screenshot-classic.jpg", "Hero must start with Classic");
                    assert(heroStart.classicActive && heroStart.caption === "Classic", "Hero must show Classic first");
                    if (noScript) {
                        assert(heroImages.length === 1, "No-script hero must be a single static screenshot");
                        assert(heroControls.hidden, "Inactive slideshow controls exposed");
                    } else {
                        const dots = [...heroControls.querySelectorAll(".slide-dot")];
                        const pause = heroControls.querySelector(".slide-pause");
                        assert(!heroControls.hidden, "Slideshow controls not initialized");
                        assert(heroImages.length === 11 && dots.length === 11, "Hero slideshow must include every gallery screenshot");
                        assert(heroImages.every((img, i) => (img.getAttribute("src") || img.dataset.src) ===
                                                panels[i].querySelector("img").getAttribute("src")), "Hero slide order differs from gallery");
                        assert(heroStart.firstDotCurrent, "First slideshow dot not current");
                        dots[3].click();
                        for (let i = 0; i < 100 && !heroImages[3].classList.contains("is-active"); i++) {
                            await new Promise(resolve => setTimeout(resolve, 20));
                        }
                        await new Promise(resolve => setTimeout(resolve, 200));
                        assert(heroActive().length === 1 && heroActive()[0] === heroImages[3], "Slideshow dot did not switch slides");
                        assert(dots[3].getAttribute("aria-current") === "true" &&
                               dots.filter(d => d.getAttribute("aria-current") === "true").length === 1, "Slideshow dot state wrong");
                        assert(document.querySelector(".hero-theme").textContent === "Ink-and-paper", "Hero caption not updated");
                        assert(pause.getAttribute("aria-pressed") === "true", "Pause button did not pause");
                        pause.click();
                        assert(pause.getAttribute("aria-pressed") === "false", "Play button did not resume");
                        if (!document.hidden) {
                            assert(!heroControls.classList.contains("slideshow-paused"),
                                   "Play did not resume rotation (pointer focus must not keep it paused)");
                        }
                        dots[0].click();
                        assert(document.documentElement.scrollWidth <= innerWidth, "Slideshow creates horizontal overflow");
                    }
                    const sources = [...document.querySelectorAll("img")].map(img => img.getAttribute("src"));
                    return { width: innerWidth, screenshots: panels.length, noScript, releaseScenario, sources };
                    """, arguments: ["noScript": noScript, "releaseScenario": releaseScenario],
                    in: nil, contentWorld: .page)
                print("Website checks passed: \(String(describing: result))")
                if let directory = snapshotDirectory {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try await snapshot(to: directory.appendingPathComponent("top-\(Int(width)).png"))
                    _ = try await webView.callAsyncJavaScript("""
                        const paper = document.querySelector('[aria-controls="appearance-ink-and-paper"]');
                        if (!noScript) paper.click();
                        const section = document.getElementById("screens-title");
                        window.scrollTo({top: section.getBoundingClientRect().top + scrollY - 24, behavior: "instant"});
                        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
                        """, arguments: ["noScript": noScript], in: nil, contentWorld: .page)
                    try await snapshot(to: directory.appendingPathComponent("gallery-\(Int(width)).png"))
                }
                exit(0)
            } catch {
                fputs("FAIL: website: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func snapshot(to url: URL) async throws {
        let image = try await webView.takeSnapshot(configuration: nil)
        guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "WebsiteCheck", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unable to encode website snapshot"])
        }
        try png.write(to: url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fputs("FAIL: website navigation: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
}

_ = NSApplication.shared
let check = MainActor.assumeIsolated {
    let check = WebsiteCheck()
    check.start()
    return check
}
DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
    fputs("FAIL: website checks timed out\n", stderr)
    exit(1)
}
NSApplication.shared.run()
