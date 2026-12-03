import Dispatch
import Foundation
import MCP

@MainActor
final class MCPServerManager {
    private let homeKitManager: HomeKitProviding
    private var isPrepared = false
    private var signalSources: [DispatchSourceSignal] = []
    private var sessions: [ObjectIdentifier: Server] = [:]

    /// Called on the main actor whenever a socket client connects or leaves.
    var onSessionCountChange: ((Int) -> Void)?
    /// Called before the process exits (the menu bar app removes its socket here).
    var onShutdown: (() -> Void)?

    /// `startServer` is kept for the tests; pass `true` to serve stdio straight away.
    init(homeKitManager: HomeKitProviding? = nil, startServer: Bool = false) {
        self.homeKitManager = homeKitManager ?? HomeKitManager()
        if startServer {
            Task { await self.runStdio() }
        }
    }

    /// Loads HomeKit once; every session shares it.
    func prepare() async {
        guard !isPrepared else { return }
        isPrepared = true
        setupSignalHandlers()
        Log.info("Starting HomeKit MCP server...")
        await homeKitManager.start()
    }

    /// e.g. "My Home · 29 accessories", for the menu bar.
    var homeSummary: String {
        let homes = homeKitManager.listHomes()
        guard let home = homes.first(where: { $0["isPrimary"] as? Bool == true }) ?? homes.first else {
            return "No homes"
        }
        let name = home["name"] as? String ?? "Home"
        let devices = homeKitManager.listDevices(homeName: name, roomName: nil, type: nil).count
        return "\(name) · \(devices) accessories"
    }

    private func makeServer() async -> Server {
        let server = Server(
            name: "HomeKitMCP",
            version: "1.1.0",
            capabilities: .init(tools: .init(listChanged: false))
        )
        await registerToolHandlers(server: server)
        return server
    }

    /// Headless mode: a single client on stdin/stdout; exits when stdin closes.
    func runStdio() async {
        await prepare()
        let server = await makeServer()
        do {
            try await server.start(transport: StdioTransport())
            Log.info("MCP server started on stdio")
            await server.waitUntilCompleted()
            Log.info("MCP server stopped (stdin closed), exiting process")
            exit(0)
        } catch {
            Log.error("MCP server failed: \(error)")
            exit(1)
        }
    }

    /// Menu bar mode: one MCP session per accepted socket connection.
    func serve(socket fd: Int32) {
        Task {
            let server = await makeServer()
            let key = ObjectIdentifier(server)
            do {
                try await server.start(transport: SocketTransport(fileDescriptor: fd))
            } catch {
                Log.error("Session failed to start: \(error)")
                close(fd)
                return
            }
            sessions[key] = server
            onSessionCountChange?(sessions.count)
            Log.info("Session connected (\(sessions.count) open)")

            await server.waitUntilCompleted()
            await server.stop()
            sessions[key] = nil
            onSessionCountChange?(sessions.count)
            Log.info("Session closed (\(sessions.count) open)")
        }
    }

    // MARK: - Signal Handling

    private func setupSignalHandlers() {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signalSources = [SIGINT, SIGTERM].map { sig in
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                Log.info("Received signal \(sig), shutting down…")
                guard let self else { exit(0) }
                Task { @MainActor in await self.shutdown() }
            }
            source.resume()
            return source
        }
    }

    // MARK: - Shutdown

    func shutdown() async {
        Log.info("Graceful shutdown started…")
        for server in sessions.values {
            await server.stop()
        }
        sessions.removeAll()
        onShutdown?()
        Log.info("Graceful shutdown complete, exiting process")
        exit(0)
    }

    private func registerToolHandlers(server: Server) async {
        let allTools = ToolDefinitions.all
        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: allTools)
        }

        await server.withMethodHandler(CallTool.self) { [weak self] params in
            guard let self else {
                return CallTool.Result(content: [.text("Server shutting down")], isError: true)
            }
            return await self.handleToolCall(params)
        }
    }

    func handleToolCall(_ params: CallTool.Parameters) async -> CallTool.Result {
        do {
            let args = params.arguments ?? [:]
            let result: Any

            switch params.name {
            case "list_homes":
                result = homeKitManager.listHomes()
                Log.info("Got [list_homes] result: \(result)")

            case "list_rooms":
                let home = args["home"]?.stringValue
                result = homeKitManager.listRooms(homeName: home)
                
                Log.info("Got [list_rooms] for home \(String(describing: home)) result: \(result)")

            case "list_devices":
                let home = args["home"]?.stringValue
                let room = args["room"]?.stringValue
                let type = args["type"]?.stringValue
                result = homeKitManager.listDevices(homeName: home, roomName: room, type: type)
                
                Log.info("Got [list_devices] for home \(String(describing: home)), room \(String(describing: room)), type \(String(describing: type)) result: \(result)")

            case "get_device_state":
                let id = args["id"]?.stringValue
                let name = args["name"]?.stringValue
                guard id != nil || name != nil else {
                    return CallTool.Result(content: [.text("Either 'id' or 'name' is required")], isError: true)
                }
                let home = args["home"]?.stringValue
                let room = args["room"]?.stringValue
                result = try await homeKitManager.getDeviceState(id: id, name: name, homeName: home, roomName: room)

            case "control_device":
                let id = args["id"]?.stringValue
                let name = args["name"]?.stringValue
                guard id != nil || name != nil else {
                    return CallTool.Result(content: [.text("Either 'id' or 'name' is required")], isError: true)
                }
                guard let action = args["action"]?.stringValue else {
                    return CallTool.Result(content: [.text("Missing required parameter: action")], isError: true)
                }
                let home = args["home"]?.stringValue
                let room = args["room"]?.stringValue
                let value = args["value"].map { convertValue($0) }
                result = try await homeKitManager.controlDevice(
                    id: id, name: name, homeName: home, roomName: room,
                    action: action, value: value
                )

            case "batch_control_devices":
                guard let commandValues = args["commands"]?.arrayValue, !commandValues.isEmpty else {
                    return CallTool.Result(content: [.text("Missing or empty required parameter: commands")], isError: true)
                }
                let commands = commandValues.map { convertValue($0) as? [String: Any] ?? [:] }
                result = await homeKitManager.batchControlDevices(commands: commands)

            case "batch_get_device_state":
                guard let deviceValues = args["devices"]?.arrayValue, !deviceValues.isEmpty else {
                    return CallTool.Result(content: [.text("Missing or empty required parameter: devices")], isError: true)
                }
                let devices = deviceValues.map { convertValue($0) as? [String: Any] ?? [:] }
                result = await homeKitManager.batchGetDeviceState(devices: devices)

            case "control_devices_by_filter":
                guard let action = args["action"]?.stringValue else {
                    return CallTool.Result(content: [.text("Missing required parameter: action")], isError: true)
                }
                let home = args["home"]?.stringValue
                let room = args["room"]?.stringValue
                let type = args["type"]?.stringValue
                guard home != nil || room != nil || type != nil else {
                    return CallTool.Result(content: [.text("At least one filter (home, room, or type) is required")], isError: true)
                }
                let value = args["value"].map { convertValue($0) }
                result = await homeKitManager.controlDevicesByFilter(
                    homeName: home, roomName: room, type: type,
                    action: action, value: value
                )

            case "list_scenes":
                let home = args["home"]?.stringValue
                result = homeKitManager.listScenes(homeName: home)
                Log.info("Got [list_scenes] for home \(String(describing: home)) result: \(result)")

            case "execute_scene":
                let id = args["id"]?.stringValue
                let name = args["name"]?.stringValue
                guard id != nil || name != nil else {
                    return CallTool.Result(content: [.text("Either 'id' or 'name' is required")], isError: true)
                }
                let home = args["home"]?.stringValue
                result = try await homeKitManager.executeScene(name: name, homeName: home, id: id)

            default:
                return CallTool.Result(
                    content: [.text("Unknown tool: \(params.name)")],
                    isError: true
                )
            }

            let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            let text = String(data: json, encoding: .utf8) ?? "{}"
            return CallTool.Result(content: [.text(text)])
        } catch {
            Log.error("Tool '\(params.name)' failed: \(error)")
            return CallTool.Result(
                content: [.text("Error: \(error.localizedDescription)")],
                isError: true
            )
        }
    }

    /// Convert MCP Value to native Swift types for HomeKitManager
    func convertValue(_ value: Value) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s):
            // Models sometimes stringify JSON objects — try to parse them back
            if let data = s.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data),
               parsed is [String: Any] || parsed is [Any] {
                return parsed
            }
            return s
        case .array(let arr): return arr.map { convertValue($0) }
        case .object(let dict):
            var result: [String: Any] = [:]
            for (k, v) in dict {
                result[k] = convertValue(v)
            }
            return result
        case .data(_, let d): return d
        }
    }
}
