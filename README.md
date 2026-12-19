<h1 align="center">Hostbar</h1>

<p align="center">
  Run your local projects and apps from the Mac menu bar.<br>
  Drop in a website, a Node or Python server, any script, or a Mac app. Switch it on, off or on a schedule, from your Mac, your iPhone or your AI agents.
</p>

<p align="center">
  <a href="https://github.com/davidkrammer/hostbar/releases/latest"><b>Download for Mac</b></a> ·
  <a href="#build-and-install">Build and install</a> ·
  <a href="#iphone-app">iPhone app</a> ·
  <a href="#ai-agents-mcp">AI agents (MCP)</a> ·
  <a href="#command-line">Command line</a> ·
  <a href="#support">Donate</a>
</p>

## Download

Download the **.zip** from the [latest release](https://github.com/davidkrammer/hostbar/releases/latest), unzip it and move **Hostbar** to Applications. It's signed with Developer ID and notarized by Apple. Requires macOS 26 or later, Apple silicon or Intel.

Hostbar lives in the menu bar (the **H** at the top of the screen); it has no Dock icon. Open it again from Applications to show its window.

Hostbar keeps itself up to date with [Sparkle](https://sparkle-project.org): it checks for a new version once a day and installs it when you agree. Every update is signed, so only real Hostbar releases are accepted. Settings › General has **Check for Updates…** and a switch to turn automatic checks off. (Version 0.1.0 has no updater; if you have it, download the latest version once by hand.)

## What it does

- **Drop a folder or an app in** (or click +). Hostbar looks at it and picks how to run it:
  - `package.json` with a `dev` or `start` script → runs it with npm, pnpm, yarn or bun. Vite and Astro get `--port $PORT --host`, Next.js gets `-p $PORT`, everything else reads `PORT`. A fresh clone without `node_modules` gets its packages installed (`npm ci`, `pnpm install`, `yarn install` or `bun install`) before the first start.
  - `server.py`, `app.py`, `main.py` or Django's `manage.py` → runs it with Python.
  - Anything else (HTML, JS, CSS, images) → Hostbar serves the folder itself, no extra tools needed.
  - A Mac app (`.app`) → Hostbar opens it, opens it again if it quits, and quits it when you switch it off or its schedule ends.

  You can always change the command, and any command works: a bot, a worker, `docker compose up`, a shell script. Commands run in the project folder with your Terminal's `PATH`, so `node`, `python3`, `bun`, `uv` and Homebrew tools are found.
- **Icons.** Every project shows its own icon: the app's icon, the site's favicon or logo, an Xcode project's app icon, or a symbol for its type. Drop any image on the icon to change it.
- **Always runs from your folder.** Edit a file and the next page load shows it: static folders are read fresh on every request, and dev servers reload as usual. That's what makes it work well with coding agents: they edit the project, the server keeps up.
- **Ports.** One port per server, checked for conflicts before it's used. A new project gets its own port: the one in its scripts, or the framework's usual one (Next.js 3000, Vite 5173, Astro 4321, Python 8000), or the next free one if that's taken. Scripts and apps don't need one. Servers get `PORT` and `HOST=0.0.0.0`, and `$PORT` works in the command.
- **On, off, always or on a schedule.** Everything that's switched on starts again whenever Hostbar opens (optionally at login) and after a crash. Schedules use weekly time windows like "Mon–Fri 07:00–22:00"; a window can run past midnight.
- **Open it anywhere on your network.** Every project shows its localhost, LAN IP and `.local` addresses, plus a QR code to open it on your phone.
- **Proxy routes** for static projects: `/api` → `http://192.168.1.50:8080` lets a page talk to another device or API through Hostbar, without CORS problems. Handy for dashboards that read a smart-home device, a solar inverter or a local API.
- **Logs** per project: requests, errors and the server's own output.
- **Lives in the menu bar**, with every project, its icon, status and an on/off switch. No Dock icon; the window opens from the menu bar (or by opening Hostbar again) and closing it keeps everything running. Quitting Hostbar stops its servers and commands; Mac apps keep running.

Hidden files such as `.env` and `.git` are never served by the built-in server.

## iPhone app

`Remote/` is a small iPhone app (iOS 26+) that controls Hostbar on your Mac: every project with its icon and status, an on/off switch, Always or On a schedule, a schedule editor, restart, the log, and Open in Safari for servers. Tap + to add a project folder or a Mac app by browsing the Mac.

1. On the Mac: **Hostbar › Settings › iPhone**, switch on **Allow the iPhone app to connect**.
2. On the iPhone: open Hostbar and scan the code (or paste the pairing link).

The code holds the Mac's addresses and a secret token; the token is stored in the iPhone's Keychain. The app tries all addresses at once and uses the first that answers.

**Away from home:** install [Tailscale](https://tailscale.com) on the Mac and the iPhone and sign in to the same account. Hostbar includes the Mac's Tailscale address in the pairing code, so the app reaches the Mac through Tailscale when you're not at home, with no port forwarding. Pair (or pair again) after Tailscale is set up. At home the connection is plain HTTP inside your network, protected by the token; through Tailscale it's encrypted.

Build it with the `HostbarRemote` scheme in Xcode and run it on your iPhone (set your team under Signing & Capabilities).

## AI agents (MCP)

Hostbar has a built-in MCP server, so Claude Code, Codex, Cursor and other agents can manage your projects. It listens only on `127.0.0.1` (on your network too while iPhone access is on) and every request needs a token.

Open **Hostbar › Settings › Agents** and copy the ready-made setup, for example for Claude Code:

```bash
claude mcp add --scope user --transport http hostbar http://127.0.0.1:7777/mcp \
  --header "Authorization: Bearer <token>"
```

Or for any client that reads JSON config:

```json
{"mcpServers":{"hostbar":{"type":"http","url":"http://127.0.0.1:7777/mcp","headers":{"Authorization":"Bearer <token>"}}}}
```

Tools: `list_projects`, `add_project` (folder or `.app`), `start`, `stop`, `restart`, `set_mode`, `set_schedule`, `update_project` (name, port, kind, command, schedule use, proxies, single-page-app fallback), `remove_project`, `get_logs`, `browse`, `check_port`.

Then just ask: *"Serve ~/Projects/landing on port 3000 and keep it running on weekdays from 8 to 6."*

## Command line

`cli/hostbar` is a small Python script with no dependencies that talks to the running app:

```bash
ln -s "$PWD/cli/hostbar" ~/.local/bin/hostbar   # or anywhere on your PATH

hostbar list
hostbar add ~/Projects/landing --port 3000 --on
hostbar add ~/Projects/bot --command "python3 bot.py" --on
hostbar add /Applications/Obsidian.app
hostbar schedule landing mon,tue,wed,thu,fri 08:00-18:00 sat,sun 10:00-14:00
hostbar proxy dashboard /api=http://192.168.1.50:8080
hostbar logs landing 30
hostbar stop landing
```

It finds the app's address and token by itself. `hostbar help` lists everything.

## Build and install

To build it yourself you need macOS 26 and Xcode 26 or newer.

```bash
brew install xcodegen
git clone https://github.com/davidkrammer/hostbar.git && cd hostbar
xcodegen generate
xcodebuild -project Hostbar.xcodeproj -scheme Hostbar -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/Hostbar.app /Applications/
```

Or open `Hostbar.xcodeproj` and press Run. Builds are ad-hoc signed by default. To sign with your own team without changing `project.yml`, create `project.local.yml` (ignored by git) and generate with `xcodegen generate --spec project.local.yml`:

```yaml
include: [project.yml]
targets:
  Hostbar:
    settings:
      configs:
        Release:
          DEVELOPMENT_TEAM: YOURTEAMID
          CODE_SIGN_IDENTITY: Apple Development
```

On first use macOS asks once for **Local Network** access. Hostbar needs it to reach other devices through proxy routes.

## Privacy

Hostbar has no account and no analytics. It talks only to the projects you add, the proxy targets you set, the agents you connect on your own Mac, the iPhones you pair, and GitHub to look for updates (once a day, unless you turn it off; no system information is sent). The iPhone app talks only to your paired Macs.

## Support

Hostbar is free and open source. If it saves you time, you can tip any amount with [PayPal](https://www.paypal.com/donate/?business=hello%40strics.at&currency_code=EUR&item_name=Hostbar) or on [GitHub Sponsors](https://github.com/sponsors/davidkrammer), once or monthly. Bug reports and pull requests help too.

## Development

```bash
xcodegen generate
xcodebuild -project Hostbar.xcodeproj -scheme Hostbar test
```

Layout: `Hostbar/App` (entry point), `Hostbar/Core` (projects, HTTP server, static/proxy handler, command runner, app launcher, scheduler, MCP), `Hostbar/Design` (icons, shared views), `Hostbar/Features/{Projects,MenuBar,Settings}`, `Hostbar/AppIcon.icon` (Icon Composer, shared by both apps), `Remote` (iPhone app), `cli/hostbar`, `Tests`.

**Releasing** (maintainer): bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` (Sparkle compares the build number), archive in Xcode, distribute with **Direct Distribution** and export the notarized app. Then zip it with `ditto -c -k --sequesterRsrc --keepParent Hostbar.app Hostbar-X.Y.Z.zip`, run `scripts/make-appcast.sh Hostbar-X.Y.Z.zip [notes.html]` (signs the zip with the update key from the Keychain and writes `appcast.xml`), and attach both files to a GitHub release tagged `vX.Y.Z`. The app reads `releases/latest/download/appcast.xml`.

Hostbar is not sandboxed on purpose: the macOS App Sandbox doesn't allow starting `node`, `python3` or other programs, which is most of what Hostbar is for. That's also why it isn't in the Mac App Store.

## License

[MIT](LICENSE) © 2026 STRICS IT GmbH
