<h1 align="center">Hostbar</h1>

<p align="center">
  Run your local web projects from the Mac menu bar.<br>
  Drop a folder in, pick a port, switch it on, off or on a schedule. Your AI agents can do the same over MCP or the command line.
</p>

<p align="center">
  <a href="#build-and-install">Build and install</a> ·
  <a href="#ai-agents-mcp">AI agents (MCP)</a> ·
  <a href="#command-line">Command line</a> ·
  <a href="#support">Donate</a>
</p>

## What it does

- **Drop a folder in** (or click +). Hostbar looks at it and picks how to run it:
  - `package.json` with a `dev` or `start` script → runs it with npm, pnpm, yarn or bun. Vite and Astro get `--port $PORT --host`, Next.js gets `-p $PORT`, everything else reads `PORT`.
  - `server.py`, `app.py`, `main.py` or Django's `manage.py` → runs it with Python.
  - Anything else (HTML, JS, CSS, images) → Hostbar serves the folder itself, no extra tools needed.

  You can always change the command.
- **Always runs from your folder.** Edit a file and the next page load shows it: static folders are read fresh on every request, and dev servers reload as usual. That's what makes it work well with coding agents: they edit the project, the server keeps up.
- **Ports.** One port per project, checked for conflicts before it's used.
- **On, Off or Schedule.** Projects set to On start again whenever Hostbar opens (optionally at login). Schedules use weekly time windows like "Mon–Fri 07:00–22:00"; a window can run past midnight.
- **Open it anywhere on your network.** Every project shows its localhost, LAN IP and `.local` addresses, plus a QR code to open it on your phone.
- **Proxy routes** for static projects: `/api` → `http://192.168.1.50:8080` lets a page talk to another device or API through Hostbar, without CORS problems. Handy for dashboards that read a smart-home device, a solar inverter or a local API.
- **Logs** per project: requests, errors and the server's own output.
- **Menu bar** with every project, its status and an on/off switch. Closing the window keeps the servers running.

Hidden files such as `.env` and `.git` are never served by the built-in server.

## AI agents (MCP)

Hostbar has a built-in MCP server, so Claude Code, Codex, Cursor and other agents can manage your projects. It only listens on `127.0.0.1` and every request needs a token.

Open **Hostbar › Settings › Agents** and copy the ready-made setup, for example for Claude Code:

```bash
claude mcp add --scope user --transport http hostbar http://127.0.0.1:7777/mcp \
  --header "Authorization: Bearer <token>"
```

Or for any client that reads JSON config:

```json
{"mcpServers":{"hostbar":{"type":"http","url":"http://127.0.0.1:7777/mcp","headers":{"Authorization":"Bearer <token>"}}}}
```

Tools: `list_projects`, `add_project`, `start`, `stop`, `restart`, `set_mode`, `set_schedule`, `update_project` (name, port, kind, command, proxies, single-page-app fallback), `remove_project`, `get_logs`, `check_port`.

Then just ask: *"Serve ~/Projects/landing on port 3000 and keep it running on weekdays from 8 to 6."*

## Command line

`cli/hostbar` is a small Python script with no dependencies that talks to the running app:

```bash
ln -s "$PWD/cli/hostbar" ~/.local/bin/hostbar   # or anywhere on your PATH

hostbar list
hostbar add ~/Projects/landing --port 3000 --on
hostbar schedule landing mon,tue,wed,thu,fri 08:00-18:00 sat,sun 10:00-14:00
hostbar proxy dashboard /api=http://192.168.1.50:8080
hostbar logs landing 30
hostbar stop landing
```

It finds the app's address and token by itself. `hostbar help` lists everything.

## Build and install

Requires macOS 26 and Xcode 26 or newer.

```bash
brew install xcodegen
git clone https://github.com/strics-at/hostbar.git && cd hostbar
xcodegen generate
xcodebuild -project Hostbar.xcodeproj -scheme Hostbar -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/Hostbar.app /Applications/
```

Or open `Hostbar.xcodeproj` and press Run. Builds are ad-hoc signed by default; to sign with your own team, set it in Xcode under Signing & Capabilities.

On first use macOS asks once for **Local Network** access. Hostbar needs it to reach other devices through proxy routes.

## Privacy

Hostbar has no account, no analytics and no update check. It talks only to the projects you add, the proxy targets you set, and the agents you connect on your own Mac.

## Support

Hostbar is free and open source. If it saves you time, you can tip any amount with [PayPal](https://www.paypal.com/donate/?business=hello%40strics.at&currency_code=EUR&item_name=Hostbar) or on [GitHub Sponsors](https://github.com/sponsors/davidkrammer), once or monthly. Bug reports and pull requests help too.

## Development

```bash
xcodegen generate
xcodebuild -project Hostbar.xcodeproj -scheme Hostbar test
```

Layout: `Hostbar/App` (entry point), `Hostbar/Core` (projects, HTTP server, static/proxy handler, command runner, scheduler, MCP), `Hostbar/Design`, `Hostbar/Features/{Projects,MenuBar,Settings}`, `cli/hostbar`, `Tests`.

The app also builds sandboxed (set `ENABLE_APP_SANDBOX: YES` and add the sandbox entitlements). In that mode it can only serve folders: the macOS sandbox doesn't allow starting `node`, `python3` or other programs.

## License

[MIT](LICENSE) © 2026 STRICS IT GmbH
