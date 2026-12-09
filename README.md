<p align="center">
  <img src="docs/icon.png" width="128" alt="Nook icon">
</p>

<h1 align="center">Nook</h1>

<p align="center">
  <b>Your agents, in the notch.</b><br>
  A quiet companion that lives in your MacBook notch and keeps an eye on Claude Code (and Codex, Gemini & co.),<br>
  your pull requests, your focus, your music and your Mac, so you don't have to.
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-single%20file-black?logo=swift">
  <img alt="0.2% CPU" src="https://img.shields.io/badge/idle-0.2%25%20CPU-black">
  <img alt="Version" src="https://img.shields.io/badge/version-2.0.0-black">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-black">
  <a href="https://buymeacoffee.com/mattiamarescotti"><img alt="Buy Me a Coffee" src="https://img.shields.io/badge/Buy%20me%20a%20coffee-support-black?logo=buymeacoffee"></a>
</p>

<p align="center">
  <img src="docs/collapsed.png" width="460" alt="Nook collapsed in the notch: agents working, needing you and idle, with a focus timer">
</p>

<p align="center">
  <img src="docs/expanded.png" width="720" alt="Agents tab: live sessions, Claude limits and token usage">
</p>

<p align="center">
  <a href="#install"><b>Install</b></a> ·
  <a href="#whats-inside"><b>What's inside</b></a> ·
  <a href="#privacy"><b>Privacy</b></a> ·
  <a href="#support"><b>Support</b></a>
</p>

---

## Why

You run Claude Code agents all day. You keep switching windows to check whether they're done, whether one is stuck waiting on a permission, how much of your session is left, and who's waiting on your review.

Nook puts all of it where your eyes already are, in the notch, and stays out of the way the rest of the time. Black, minimal, no dock icon, no notifications to clear.

## The dots

Everything in Nook is drawn with one shape: a small rounded-square dot. The agents square, the equalizer, the timer digits, the ruler, the progress bars, the album art, even the closed notch's corners. Same size, same spacing, same corner, everywhere.

A 3×3 square of dots tells you how your agents are doing at a glance. The dots are shared out between the agents running right now, each in its AI's colour:

| | |
|---|---|
| **Thinking** | The dots twinkle while an agent is working |
| **Needs you** | Steady dots, plus a ✋ count, when an agent is waiting on a permission or an answer |
| **Idle** | Dim dots, plus a 💤 count, when everything is done |
| **Asleep** | Faded, when no agent is open |

When a focus session ends, Nook opens the notch and chimes until you dismiss it.

### Supported agents

| Agent | Dot | Detected by | Needs you | Tokens |
|---|---|---|---|---|
| [Claude Code](https://claude.com/claude-code) | 🟠 orange | its session records in `~/.claude/sessions` | ✓ reported by Claude Code | ✓ `~/.claude/projects` |
| [Codex CLI](https://github.com/openai/codex) | ⚪ white | the `codex` process | ✓ from its session log | ✓ `~/.codex/sessions` |
| [Gemini CLI](https://github.com/google-gemini/gemini-cli) | 🔵 blue | the `gemini` process | ✓ from its session log | ✓ `~/.gemini/tmp` |
| [OpenCode](https://opencode.ai) | 🟡 yellow | the `opencode` process | ✓ from its database | ✓ `~/.local/share/opencode` |
| [GitHub Copilot CLI](https://github.com/github/copilot-cli) | 🟣 purple | the `copilot` process | with a [hook](#needs-you-for-copilot-aider-and-other-agents) | – |
| [Aider](https://aider.chat) | 🟢 green | the `aider` process | with a [hook](#needs-you-for-copilot-aider-and-other-agents) | – |
| [Cursor CLI](https://cursor.com/cli) | 🩵 cyan | the `cursor-agent` process | – | – |

**Working or idle.** Nook looks at CPU for every agent except Claude Code: an agent that used more than 1% since the last check, itself or through a command it started (tests, builds), is working. Otherwise it's idle.

**Needs you.** Claude Code tells Nook directly. For the others, Nook marks an agent as needing you when it's quiet but its own session log shows a tool call that hasn't run yet. Codex and Gemini write a tool call to their log before asking you to approve it, and only write the result after it runs. OpenCode keeps a turn open in its database until it finishes. Agents that log nothing useful can tell Nook through a hook ([below](#needs-you-for-copilot-aider-and-other-agents)). Cursor CLI has no hook for permission prompts, so it shows working or idle only.

**Tokens.** Claude Code, Codex, Gemini CLI and OpenCode all keep per-request token counts on your Mac. Nook adds them up. Copilot CLI, Cursor CLI and Aider don't keep any, so their usage isn't counted.

Nook reads only process names, arguments and these local logs, and only for state and token counts. It never sends any of it anywhere.

## What's inside

Hover the notch to open it, then pick a tab. Move the pointer away to close it. Nook remembers the last tab you used.

<table>
  <tr>
    <td width="50%"><img src="docs/expanded.png" alt="Agents tab"></td>
    <td width="50%"><img src="docs/github.png" alt="Pull requests tab"></td>
  </tr>
  <tr>
    <td><b>✦ Agents</b><br>Every open agent by folder, tagged with its AI, sorted so the one that needs you comes first. Session (5 h) and weekly Claude limits with time to reset. Tokens used today and over 30 days across Claude Code, Codex, Gemini and OpenCode, your top model, and a line of dots showing each AI's share (hover it for the numbers).</td>
    <td><b>Pull requests</b><br>Cards for <i>To review</i> and <i>Yours</i>, with diff size and CI (✓ passing, ◌ running, ✕ failing, with an outline). On a PR to review, <b>✦ Review</b> opens Claude Code with <code>/ponytail:ponytail-review</code> on it, and <b>✓</b> approves it with two clicks.</td>
  </tr>
  <tr>
    <td><img src="docs/focus.png" alt="Focus tab: timer"></td>
    <td><img src="docs/pomodoro.png" alt="Focus tab: pomodoro"></td>
  </tr>
  <tr>
    <td><b>Timer</b><br>Big dot-matrix digits. Drag across a 1–60 minute ruler made of dots. Each minute gives a light tap on Force Touch trackpads and a quiet tick. Closed, a dot square drains with the time left, and an amber line of dots runs under the notch.</td>
    <td><b>Pomodoro &amp; Stopwatch</b><br>Set the focus length on the same ruler. Breaks are 5 min (15 after every 4th round) and turn mint. When focus ends, Spotify, Music and YouTube pause and a chime plays. The end of a break is just a soft ping.</td>
  </tr>
  <tr>
    <td><img src="docs/music.png" alt="Now Playing tab"></td>
    <td><img src="docs/system.png" alt="System tab"></td>
  </tr>
  <tr>
    <td><b>Now Playing</b><br>Spotify or Apple Music, with the artwork redrawn as a 20×20 grid of dots and a dot equalizer in the cover's brightest colour, seekable progress, previous / play / next. System volume and sound output (speakers, AirPods, AirPlay) are on the same screen. Closed, the same 3×3 dot equalizer moves while music plays.</td>
    <td><b>System</b><br>CPU, GPU, memory and network as live dot-matrix graphs, plus battery and free disk space. The numbers roll into place as they change.</td>
  </tr>
  <tr>
    <td><img src="docs/files.png" alt="Downloads tab"></td>
    <td valign="top"><b>Downloads</b><br>Your latest downloads as a grid. Click to open, ⌥-click to show in Finder, or drag a file straight into any app.</td>
  </tr>
</table>

## Install

**Requirements:** macOS 15 or later.

### Download

1. Download **[Nook.dmg](https://github.com/Met96/nook/releases/latest/download/Nook.dmg)** from the [latest release](https://github.com/Met96/nook/releases/latest).
2. Open it and drag **Nook** onto **Applications**.
3. Nook isn't notarized by Apple, so the first launch is blocked. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Nook. You only do this once. Or run:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Nook.app
   ```

### Build from source

Needs Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/Met96/nook.git
cd nook
./build.sh
```

This compiles Nook, installs it to `/Applications` and launches it. After that, open it from Spotlight like any other app.

- **Start at login:** System Settings → General → Login Items → **+** → Nook
- **Quit:** open the notch and click the power button
- **Uninstall:** `pkill -x Nook; rm -rf /Applications/Nook.app`

## Setup

### Claude: no API key needed

Nook never asks for an Anthropic API key, and it never ships with one. It reuses the Claude Code login on **your** Mac:

1. Install [Claude Code](https://claude.com/claude-code) and sign in once (`claude`, then `/login`).
2. Launch Nook. When macOS asks to let it read the **"Claude Code-credentials"** Keychain item, choose **Always Allow**.

Agents and token stats work without this step, because they come from `~/.claude`. Only the session and weekly limits need Keychain access.

### GitHub pull requests (optional)

Nook uses the [GitHub CLI](https://cli.github.com) login, so there's no token to paste:

```sh
brew install gh
gh auth login
```

Without `gh`, the Pull requests tab just stays empty.

### Other agents' tokens: nothing to set up

Codex, Gemini CLI and OpenCode tokens are read from their own logs on your Mac, with no API keys and no logins. If you've used one of them in the last 30 days, its tokens show up in the Tokens card.

### Needs you for Copilot, Aider and other agents

Codex, Gemini CLI and OpenCode need no setup. Any other agent that can run a command when it's waiting for you can tell Nook with this one line:

```sh
mkdir -p ~/.nook/waiting && touch ~/.nook/waiting/$PPID
```

`$PPID` is the agent that ran the hook. Nook shows it as **Needs you** until it starts working again, then removes the file.

- **GitHub Copilot CLI:** add the line as a command hook on its `notification` event, filtered to `permission_prompt`. Hooks go in `~/.copilot/hooks` or `.github/hooks`.
- **Aider:** start it with `aider --notifications --notifications-command 'mkdir -p ~/.nook/waiting && touch ~/.nook/waiting/$PPID'`. Aider runs this whenever it waits for your input, so it shows **Needs you** at the end of every turn as well as at confirmations.
- **Any agent:** if its hook can run a shell command when it asks for permission, use the line above.

### Permissions you'll see

| Prompt | Why | Required |
|---|---|---|
| Keychain: "Claude Code-credentials" | Read your Claude Code login to fetch your limits | For limits only |
| Automation: Spotify / Music | Show and control what's playing, and pause it when focus ends | Optional |
| Files: Downloads folder | List your latest downloads | Optional |

You can change them anytime in **System Settings → Privacy & Security**.

## Light on battery

Closed, Nook uses about **0.2% CPU**, even while agents are thinking and music is playing, so it won't show up under "Using Significant Energy". Open, most tabs stay under 1%. The System tab is the exception at about 7–10% while it's on screen, because the rolling numbers are blurred on the CPU.

- **Animations run in the window server.** The dots and the equalizer are Core Animation layers, so macOS animates them while Nook itself stays asleep.
- **Only the open tab refreshes.** System stats, the player and Downloads update only while their tab is on screen. When the notch is closed, Nook only checks every 5 s whether music is playing, and only if Spotify or Music is open.
- **Token stats are incremental.** Claude Code, Codex and Gemini logs only grow, so Nook reads just the new lines. The first scan after launch reads 30 days once, which is a short spike. OpenCode is one read-only SQLite query a minute.
- **Needs you is checked only when it can change.** Nook opens another agent's log only while that agent is quiet, and re-queries OpenCode only when its database file changes.
- **Other agents are checked once.** A process's name never changes, so Nook only identifies each new process once; after that a check is a list of PIDs.
- **Few wake-ups.** Agents every 3 s, PRs and limits every 5 min, with timer slack so macOS can batch them.

## Privacy

Everything runs on your Mac. Nook makes exactly three kinds of network calls:

- `api.anthropic.com`: your own usage limits, with your own Claude Code login
- GitHub, through your `gh` CLI: your open PRs, and approvals you click
- Spotify's image server: artwork for the track playing in Spotify

Other agents' logs (Codex, Gemini, OpenCode) are read locally, and only for token counts and whether a tool call is pending. No analytics, no servers, no accounts.

## Good to know

- **Limits use an undocumented endpoint** (the one Claude Code's `/usage` uses). If Anthropic changes it, limits show `–` until Nook is updated. Everything else keeps working.
- **Other agents' logs are undocumented too.** If Codex, Gemini or OpenCode change their format, their tokens read 0 and their agents show working or idle only, until Nook is updated. Codex compresses logs older than 7 days, and Nook skips those, so the Codex part of the 30-day total really covers 7 days. Older Codex versions without `token_usage_record` lines aren't counted.
- **Needs you is a best guess for other agents.** A tool that runs quietly, such as a command waiting on the network, looks the same as a permission prompt. Claude Code's state is exact.
- **Claude Code states come from Claude Code itself.** It records each running session's status (`busy`, `waiting`, `idle`) in `~/.claude/sessions/`. That file is undocumented too; if it changes, agents read 0 until Nook is updated.
- **Now Playing covers Spotify and Apple Music only.** Since macOS 15.4, apps can't read what a browser is playing. Pausing YouTube when focus ends still works through macOS's private MediaRemote framework, when Apple allows it.
- **No notch?** Nook sits at the top center of your main screen instead.

## Develop

Everything is in one file, `main.swift`. Run `make hooks` once after cloning, then:

| Command | What it does |
|---|---|
| `make install` | Build, install to `/Applications` and launch (same as `./build.sh`) |
| `make build` | Build `build/Nook.app` only |
| `make test` | Compile and run the self-test (`Nook --selftest`): formatting, dot font, agent matching and sorting, Codex and Gemini log parsing, album colour |
| `make precommit` | The self-test plus a scan of staged changes for API keys and tokens |
| `make snapshot` | Render every tab with sample data into `docs/` |
| `make hooks` | Run `precommit` on every commit and build + test on every push |
| `make dmg` | Build `build/Nook.dmg`, the drag-to-Applications installer |
| `make release` | Tag `v$(VERSION)`, push the tag and publish `Nook.dmg` as a GitHub release (needs `gh`) |
| `make version V=2.1.0` | Set the version |

**Versioning:** the version lives in `VERSION` ([semver](https://semver.org)) and goes into the app's Info.plist at build time; the build number is the commit count. Hover the power button to see which version you're running. To release: `make version V=x.y.z`, commit, then `make release`. It builds the DMG, tags and pushes `vx.y.z`, and attaches `Nook.dmg` to a GitHub release, which is where the [Download](#download) link points.

To change the icon, edit `icon.swift`, delete `AppIcon.icns` and rebuild.

## Support

Nook is free and open source. If it saves you a few context switches a day, you can buy me a coffee. It keeps the project going ☕

<p align="center">
  <a href="https://buymeacoffee.com/mattiamarescotti"><img src="https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20coffee&emoji=%E2%98%95&slug=mattiamarescotti&button_colour=000000&font_colour=ffffff&font_family=Inter&outline_colour=ffffff&coffee_colour=ffffff" alt="Buy Me a Coffee" height="50"></a>
</p>

## License

[MIT](LICENSE) © Mattia Marescotti

Nook is an independent project, not affiliated with or endorsed by Anthropic.
