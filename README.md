# HomeKit MCP

A macOS app that bridges Apple HomeKit with the [Model Context Protocol](https://modelcontextprotocol.io), letting Claude (or other MCP-compatible LLMs) control your smart home devices over natural language.

Built as a Mac Catalyst app using the native HomeKit framework and the [official Swift MCP SDK](https://github.com/modelcontextprotocol/swift-sdk). Runs as a single menu bar app shared by every MCP client.

## Prerequisites

- **macOS 15.0+**
- **Xcode 26+** (includes Swift, Mac Catalyst support, and the iOS SDK)
- **Apple Developer account** (free or paid) for code signing — HomeKit requires a signed app with entitlements
- **HomeKit-configured home** — at least one home set up in the Apple Home app on your Mac or iOS device

## Building

1. **Clone the repository:**
   ```bash
   git clone https://github.com/grahamaloo/homekit_mcp.git
   cd homekit_mcp/HomeKitMCP
   ```

2. **Configure your development team:**
   ```bash
   cp Local.xcconfig.template Local.xcconfig
   ```
   Open `Local.xcconfig` and replace `YOUR_TEAM_ID_HERE` with your [Apple Development Team ID](https://developer.apple.com/help/account/manage-your-team/locate-your-team-id/).
   This file is gitignored so your credentials stay local.

3. **Open in Xcode:**
   ```bash
   open HomeKitMCP.xcodeproj
   ```
   The project will pick up your team ID from `Local.xcconfig` automatically. The HomeKit entitlement is already configured.

4. **Set the destination** to **My Mac (Mac Catalyst)** in the Xcode toolbar

5. **Build and run** (`Cmd+R`)

6. **Grant HomeKit access** when macOS prompts for permission on first launch

The built app will be located at:
```
~/Library/Developer/Xcode/DerivedData/HomeKitMCP-<hash>/Build/Products/Debug-maccatalyst/HomeKitMCP.app
```

> **Tip:** To find the exact path, right-click the app in Xcode's Products group and select "Show in Finder", or use `xcodebuild -showBuildSettings | grep BUILT_PRODUCTS_DIR`.

## Configuration

HomeKitMCP runs as a single menu bar app (a house icon, dimmed when no client
is connected) and serves every MCP client over a Unix socket that only your
user can open:

```
~/Library/Application Support/HomeKitMCP/mcp.sock
```

MCP clients connect through `Scripts/hkmcp-connect`, which launches the app if
it is not running and then bridges the client's stdio to the socket. Copy it
somewhere stable, e.g. `~/.local/bin/`.

### Claude Code

```bash
claude mcp add homekit -s user -- ~/.local/bin/hkmcp-connect
```

### Claude Desktop

```json
{
  "mcpServers": {
    "homekit": {
      "command": "/Users/you/.local/bin/hkmcp-connect"
    }
  }
}
```

Set `HOMEKIT_MCP_APP` if the app is not at `/Applications/HomeKitMCP.app`.

Use **Open at Login** in the menu to keep it running.

### One process per client (`--headless`)

`HomeKitMCP --headless` serves a single client on stdin/stdout and exits when
stdin closes, with no menu bar item. Every client then starts its own copy of
the app, so prefer the menu bar app.

## Capabilities

### MCP Tools

| Tool | Description |
|------|-------------|
| `list_homes` | List all HomeKit homes configured on this Mac |
| `list_rooms` | List rooms in a home with device counts |
| `list_devices` | List devices, filtered by home, room, or type |
| `get_device_state` | Get current state of a device (power, brightness, temperature, etc.) |
| `control_device` | Control a single device (on/off, brightness, color, lock, thermostat, etc.) |
| `batch_control_devices` | Control multiple devices in one call |
| `batch_get_device_state` | Query multiple device states in one call |
| `control_devices_by_filter` | Apply an action to all devices matching a filter (e.g. all lights in a room) |
| `list_scenes` | List HomeKit scenes/action sets |
| `execute_scene` | Trigger a scene by name or ID |

### Supported Device Types

| Type | Read | Control |
|------|------|---------|
| Lights | Power, brightness, hue, saturation | on, off, toggle, set_brightness, set_hue, set_saturation, set_color |
| Switches / Outlets | Power | on, off, toggle |
| Fans | Power | on, off, toggle |
| Locks | Lock state | lock |
| Garage Doors | Door state | close |
| Thermostats | Current temp, target temp, mode | set_temperature, set_thermostat_mode (off/heat/cool/auto) |
| Temperature Sensors | Temperature | read-only |
| Humidity Sensors | Humidity | read-only |
| Motion Sensors | Motion detected | read-only |
| Contact Sensors | Contact state | read-only |
| Occupancy Sensors | Occupancy | read-only |
| Windows / Doors / Coverings | Position | read-only |

### Device Addressing

Devices can be addressed by:
- **Name** (case-insensitive): `"name": "Living Room Light"`
- **Unique ID** (from `list_devices`): `"id": "ABC123-DEF456"` — preferred when multiple devices share a name
- **Name + qualifiers**: add `"home"` and/or `"room"` to disambiguate

## Example Usage

Once configured, you can ask Claude (or any MCP-compatible LLM) things like:

- "Turn off all the lights in the bedroom"
- "What's the temperature in the living room?"
- "Set the thermostat to 72 degrees"
- "Lock the front door"
- "Dim the kitchen lights to 30%"
- "Run the Good Night scene"

## Architecture

```
MCP clients (Claude, etc.)
        | stdin/stdout -> hkmcp-connect -> Unix socket
        | (newline-delimited JSON-RPC 2.0, one MCP session per connection)
        v
+---------------------------+
|  HomeKitMCP.app            |
|  (Mac Catalyst)            |
|                            |
|  +----------------------+  |
|  |  MCPServerManager    |  |  <- one Server per session,
|  |  (SocketTransport)   |  |     one shared HomeKitManager
|  +----------+-----------+  |
|             |              |
|  +----------v-----------+  |
|  |  HomeKitManager      |  |  <- async/await actor
|  |  (HMHomeManager)     |  |
|  +----------+-----------+  |
|             |              |
|  +----------v-----------+  |
|  |  Apple HomeKit       |  |  <- native framework
|  |  Framework           |  |
|  +----------------------+  |
+---------------------------+
```

## Troubleshooting

**"HomeKit permission denied" or no devices found:**
- Open **System Settings > Privacy & Security > HomeKit** and ensure HomeKitMCP is allowed
- Make sure you have at least one home configured in the Apple Home app
- The Mac must be signed into the same iCloud account as your Home setup

**Build fails with signing errors:**
- Make sure you've created `Local.xcconfig` from the template and set your Team ID
- Alternatively, select a team manually in Xcode under Signing & Capabilities
- A free Apple Developer account works, but the app must be re-signed every 7 days
- A paid account ($99/year) provides longer-lived signing

**MCP client can't connect:**
- Run `hkmcp-connect` in a terminal: it reports if the app did not start listening
- Set `HOMEKIT_MCP_APP` if the app is not in `/Applications`
- Check that the app has been run at least once manually to grant HomeKit permission

## License

MIT
