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

| Agent | Dot | Detected by | States |
|---|---|---|---|
| [Claude Code](https://claude.com/claude-code) | 🟠 orange | its session records in `~/.claude/sessions` | working, needs you, idle |
| [Codex CLI](https://github.com/openai/codex) | ⚪ white | the `codex` process | working, idle |
| [Gemini CLI](https://github.com/google-gemini/gemini-cli) | 🔵 blue | the `gemini` process | working, idle |
| [GitHub Copilot CLI](https://github.com/github/copilot-cli) | 🟣 purple | the `copilot` process | working, idle |
| [Cursor CLI](https://cursor.com/cli) | 🩵 cyan | the `cursor-agent` process | working, idle |
| [OpenCode](https://opencode.ai) | 🟡 yellow | the `opencode` process | working, idle |
| [Aider](https://aider.chat) | 🟢 green | the `aider` process | working, idle |

Only Claude Code tells Nook when it's waiting for you. For the others, Nook looks at CPU: an agent that used more than 1% since the last check is working, otherwise it's idle (so one waiting on a permission reads as idle). Nook only checks process names and arguments. It never reads what the agents are doing.

## What's inside

Hover the notch to open it, then pick a tab. Move the pointer away to close it. Nook remembers the last tab you used.

<table>
  <tr>
    <td width="50%"><img src="docs/expanded.png" alt="Agents tab"></td>
    <td width="50%"><img src="docs/github.png" alt="Pull requests tab"></td>
  </tr>
  <tr>
    <td><b>✦ Agents</b><br>Every open agent by folder, tagged with its AI, sorted so the one that needs you comes first. Session (5 h) and weekly limits with time to reset. Tokens used today and over 30 days, and your top model.</td>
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

**Requirements:** macOS 15 or later, and Xcode Command Line Tools (`xcode-select --install`).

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
- **Token stats are incremental.** Claude Code logs only grow, so Nook reads just the new lines. The first scan after launch reads 30 days once, which is a short spike.
- **Other agents are checked once.** A process's name never changes, so Nook only identifies each new process once; after that a check is a list of PIDs.
- **Few wake-ups.** Agents every 3 s, PRs and limits every 5 min, with timer slack so macOS can batch them.

## Privacy

Everything runs on your Mac. Nook makes exactly three kinds of network calls:

- `api.anthropic.com`: your own usage limits, with your own Claude Code login
- GitHub, through your `gh` CLI: your open PRs, and approvals you click
- Spotify's image server: artwork for the track playing in Spotify

No analytics, no servers, no accounts.

## Good to know

- **Limits use an undocumented endpoint** (the one Claude Code's `/usage` uses). If Anthropic changes it, limits show `–` until Nook is updated. Everything else keeps working.
- **Claude Code states come from Claude Code itself.** It records each running session's status (`busy`, `waiting`, `idle`) in `~/.claude/sessions/`. That file is undocumented too; if it changes, agents read 0 until Nook is updated.
- **Now Playing covers Spotify and Apple Music only.** Since macOS 15.4, apps can't read what a browser is playing. Pausing YouTube when focus ends still works through macOS's private MediaRemote framework, when Apple allows it.
- **No notch?** Nook sits at the top center of your main screen instead.

## Develop

Everything is in one file, `main.swift`. Run `make hooks` once after cloning, then:

| Command | What it does |
|---|---|
| `make install` | Build, install to `/Applications` and launch (same as `./build.sh`) |
| `make build` | Build `build/Nook.app` only |
| `make test` | Compile and run the self-test (`Nook --selftest`): formatting, dot font, agent matching and sorting, album colour |
| `make precommit` | The self-test plus a scan of staged changes for API keys and tokens |
| `make snapshot` | Render every tab with sample data into `docs/` |
| `make hooks` | Run `precommit` on every commit and build + test on every push |
| `make version V=2.1.0` | Set the version |

**Versioning:** the version lives in `VERSION` ([semver](https://semver.org)) and goes into the app's Info.plist at build time; the build number is the commit count. Hover the power button to see which version you're running. To release: `make version V=x.y.z`, commit, then `git tag vx.y.z && git push --tags`.

To change the icon, edit `icon.swift`, delete `AppIcon.icns` and rebuild.

## Support

Nook is free and open source. If it saves you a few context switches a day, you can buy me a coffee. It keeps the project going ☕

<p align="center">
  <a href="https://buymeacoffee.com/mattiamarescotti"><img src="https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20coffee&emoji=%E2%98%95&slug=mattiamarescotti&button_colour=000000&font_colour=ffffff&font_family=Inter&outline_colour=ffffff&coffee_colour=ffffff" alt="Buy Me a Coffee" height="50"></a>
</p>

## License

[MIT](LICENSE) © Mattia Marescotti

Nook is an independent project, not affiliated with or endorsed by Anthropic.
