import UIKit

final class AppDelegate: UIResponder, UIApplicationDelegate {
    private var serverManager: MCPServerManager?
    private var socketServer: SocketServer?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Running as the unit-test host: start nothing.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }

        signal(SIGPIPE, SIG_IGN)
        let manager = MCPServerManager()
        serverManager = manager

        if CommandLine.arguments.contains("--headless") {
            #if targetEnvironment(macCatalyst)
            StatusBarLoader.load(statusItem: false)
            #endif
            closeWindows()
            // One client on stdio; the process exits when stdin closes.
            Task { await manager.runStdio() }
            return true
        }

        // Menu bar mode: one shared server for every client, over a Unix socket.
        let socketPath = SocketServer.defaultPath
        guard SocketServer.acquireInstanceLock(for: socketPath) else {
            Log.info("Another HomeKitMCP is already serving \(socketPath); exiting")
            exit(0)
        }

        #if targetEnvironment(macCatalyst)
        StatusBarLoader.load()
        #endif
        closeWindows()

        Task {
            await manager.prepare()
            StatusBarLoader.bridge?.setHomeSummary(manager.homeSummary)
            StatusBarLoader.bridge?.closeAllWindows()
            do {
                let server = SocketServer(path: socketPath) { fd in
                    manager.serve(socket: fd)
                }
                manager.onSessionCountChange = { count in
                    StatusBarLoader.bridge?.setSessionCount(count)
                }
                try server.start()
                manager.onShutdown = { server.stop() }
                socketServer = server
            } catch {
                Log.error("Could not listen on \(socketPath): \(error)")
                exit(1)
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// Mac Catalyst always opens a default window scene. The plugin keeps it off
    /// screen; destroying the scene as it connects frees it as well.
    private func closeWindows() {
        let destroy: (UIScene) -> Void = { scene in
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
        }
        UIApplication.shared.connectedScenes.forEach(destroy)
        NotificationCenter.default.addObserver(
            forName: UIScene.willConnectNotification, object: nil, queue: .main
        ) { note in
            guard let scene = note.object as? UIScene else { return }
            MainActor.assumeIsolated { destroy(scene) }
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        socketServer?.stop()
    }
}

/// UIKit requires the scene lifecycle; the scene exists but never shows anything.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
}
