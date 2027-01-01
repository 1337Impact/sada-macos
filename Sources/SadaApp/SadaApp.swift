import AppKit
import Combine
import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

@main
@MainActor
final class SadaApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var coordinator: DictationCoordinator?
    private var mainWindow: NSWindow?
    private var hudController: FloatingHUDController?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var phaseCancellable: AnyCancellable?

    static func main() {
        let app = NSApplication.shared
        let delegate = SadaApplication()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coord: DictationCoordinator
        if CommandLine.arguments.contains("--ui-test-mode") {
            coord = makeUITestCoordinator()
        } else {
            coord = DictationCoordinator()
        }
        self.coordinator = coord
        hudController = FloatingHUDController(coordinator: coord)

        setupMenuBar()
        setupMainMenu()
        setupMainWindow()
        observePhaseForMenuBarIcon()

        showMainWindow()
    }

    private func makeUITestCoordinator() -> DictationCoordinator {
        let tempDir: URL
        if let idx = CommandLine.arguments.firstIndex(of: "--ui-test-dir"),
            idx + 1 < CommandLine.arguments.count
        {
            tempDir = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
        } else {
            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("sada-uitest-\(UUID().uuidString)", isDirectory: true)
        }

        let store = LocalStore(baseDirectory: tempDir)
        if !CommandLine.arguments.contains("--empty-providers") {
            try? store.saveAPIKey("AIzaUITestKey")
        }
        var settings = AppSettings()
        settings.playSoundCues = false
        settings.autoPasteEnabled = false
        try? store.saveSettings(settings)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UITestMockURLProtocol.self]
        let mockClient = GeminiClient(session: URLSession(configuration: config))

        return DictationCoordinator(
            store: store,
            geminiClient: mockClient,
            providerSession: URLSession(configuration: config),
            audioRecorder: UITestMockAudioRecorder(),
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: true) },
            startMonitoringImmediately: false
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running quietly in the menu bar so Control + Option continues working globally.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        coordinator?.refreshPermissionsAndDevices()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stopMonitoring()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide window instead of destroying it so re-opening is instantaneous
        sender.orderOut(nil)
        return false
    }

    // MARK: - Main Window

    private func setupMainWindow() {
        guard let coordinator else { return }
        let rootView = MainWindowView(coordinator: coordinator)
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []

        let defaultSize = NSSize(width: 1040, height: 680)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Sada"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 860, height: 560)
        window.backgroundColor = NSColor(red: 0.965, green: 0.961, blue: 0.945, alpha: 1.0)
        window.contentViewController = hostingController
        window.setContentSize(defaultSize)
        window.delegate = self
        window.center()

        self.mainWindow = window
    }

    private func showMainWindow() {
        popover?.performClose(nil)
        if mainWindow == nil {
            setupMainWindow()
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Menu Bar Status Item

    private func setupMenuBar() {
        guard let coordinator else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = makeStatusBarIcon(recording: false)
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.toolTip = "Sada — Hold ⌃ Control + ⌥ Option to dictate"
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                coordinator: coordinator,
                onOpenMainWindow: { [weak self] in self?.showMainWindow() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        self.popover = pop
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            coordinator?.refreshPermissionsAndDevices()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func observePhaseForMenuBarIcon() {
        guard let coordinator else { return }
        phaseCancellable = coordinator.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard let self, let button = self.statusItem?.button else { return }
                switch phase {
                case .recording:
                    button.image = self.makeStatusBarIcon(recording: true)
                case .transcribing:
                    button.image = NSImage(
                        systemSymbolName: "ellipsis.circle", accessibilityDescription: "Transcribing")
                default:
                    button.image = self.makeStatusBarIcon(recording: false)
                }
            }
    }

    /// Draws the crisp 5-bar Sada equalizer icon for the macOS menu bar.
    private func makeStatusBarIcon(recording: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let color: NSColor = recording ? .systemRed : .labelColor
            color.setFill()

            let barWidth: CGFloat = 1.8
            let gap: CGFloat = 1.6
            let heights: [CGFloat] = [7.5, 13.0, 6.0, 14.0, 9.0]
            let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
            let startX = (size.width - totalWidth) / 2.0

            for (idx, h) in heights.enumerated() {
                let x = startX + CGFloat(idx) * (barWidth + gap)
                let y = (size.height - h) / 2.0
                let rect = NSRect(x: x, y: y, width: barWidth, height: h)
                NSBezierPath(roundedRect: rect, xRadius: 0.9, yRadius: 0.9).fill()
            }
            return true
        }
        image.isTemplate = !recording
        return image
    }

    // MARK: - Standard Application Menu (Cmd+C/V/X/A/W/Q)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "About Sada", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide Sada", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Sada", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // Edit menu (essential so Cmd+V works inside API key & search text fields!)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        // Window menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(
            withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Isolated UI Test Mocks (Active only with `--ui-test-mode`)

private final class UITestMockAudioRecorder: AudioRecording, @unchecked Sendable {
    var onAudioLevel: (@Sendable (Float) -> Void)?
    var onCaptureFailure: (@Sendable () -> Void)?
    var onMaxDurationReached: (@Sendable () -> Void)?
    private var timer: DispatchSourceTimer?

    func startStreaming(preferredDeviceUID: String?, sampleRate: Int, onPCM: @escaping @Sendable (Data) -> Void) throws
    {
        try start(preferredDeviceUID: preferredDeviceUID)
        onPCM(Data(repeating: 42, count: sampleRate * 2))
    }

    func start(preferredDeviceUID: String?) throws {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(60))
        t.setEventHandler { [weak self] in
            self?.onAudioLevel?(Float.random(in: 0.35...0.85))
        }
        t.resume()
        timer = t
    }

    func stop() -> RecordedAudio? {
        timer?.cancel()
        timer = nil
        let pcm = Data(repeating: 48, count: 16_000 * 2 * 2)
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: pcm)
        return RecordedAudio(wavData: wav, durationSeconds: 2.0, peakRMS: 0.14)
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }
}

private final class UITestMockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: String
        switch request.url?.lastPathComponent {
        case "models": body = #"{"data":[{"id":"whisper-test"},{"id":"text-only"}]}"#
        case "transcriptions": body = #"{"text":"Custom transcription succeeded."}"#
        default:
            body = """
                {
                  "candidates": [{ "content": { "parts": [{ "text": "UI test dictation succeeded cleanly." }] } }],
                  "usageMetadata": {
                    "promptTokenCount": 190,
                    "candidatesTokenCount": 10,
                    "thoughtsTokenCount": 0,
                    "promptTokensDetails": [
                      { "modality": "TEXT", "tokenCount": 70 },
                      { "modality": "AUDIO", "tokenCount": 120 }
                    ]
                  }
                }
                """
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
