# Terminal Battlegrounds

A short terminal fight between KJ and The Strongest Hero.

They introduce themselves, then trade a few signature moves. The Strongest Hero opens with Consecutive Punches. KJ answers with Ravage. The Hero sets Death Counter and stops the finishing blow short. KJ awakens with 20 Series. The ending is a clash: Serious Punch against 20-20-20 Dropkick. The attacks cancel out, both fighters are left standing, and the card reads DRAW.

Each fighter calls the move by name. There are no health bars or HUD.

![Terminal Battlegrounds demo](assets/demo.gif)

The fighters are original half-block pixel art. Each terminal cell holds two pixels, so the bodies, capes, hair, and clash effects can fill the frame. This is a personal showcase toy, with no game assets.

## Run it on Windows

```powershell
irm https://raw.githubusercontent.com/j0xg/terminal-battlegrounds/main/terminal-battlegrounds.ps1 -OutFile tb.ps1
powershell -ExecutionPolicy Bypass -File .\tb.ps1
```

Run it from an open PowerShell window. Double-clicking or using 'Run with PowerShell' closes the window instantly.

## Try it

Works in Windows PowerShell 5.1 and PowerShell 7+ (`pwsh`), in the classic console window and in Windows Terminal. No extra modules.

Use a window of at least 72×22. Bigger looks better. Quit with `Ctrl+C` or `Q`.

### Windows PowerShell 5.1

From the repo folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\terminal-battlegrounds.ps1
```

Or download the script and run it:

```powershell
irm https://raw.githubusercontent.com/j0xg/terminal-battlegrounds/main/terminal-battlegrounds.ps1 -OutFile terminal-battlegrounds.ps1
powershell -ExecutionPolicy Bypass -File .\terminal-battlegrounds.ps1
```

### PowerShell 7

```bash
git clone https://github.com/j0xg/terminal-battlegrounds.git
cd terminal-battlegrounds
pwsh -File ./terminal-battlegrounds.ps1
```

You can also stay in the current session:

```powershell
irm https://raw.githubusercontent.com/j0xg/terminal-battlegrounds/main/terminal-battlegrounds.ps1 | iex
```

If a run fails, the error is printed after the terminal is restored. Add `-Diagnose` to print the PowerShell version, console size, and VT status.

## Options

```powershell
powershell -ExecutionPolicy Bypass -File .\terminal-battlegrounds.ps1 -Speed 1.5
pwsh -File ./terminal-battlegrounds.ps1 -Scene Ultimate
pwsh -File ./terminal-battlegrounds.ps1 -Loop
pwsh -File ./terminal-battlegrounds.ps1 -NoColor
pwsh -File ./terminal-battlegrounds.ps1 -Diagnose
```

| Option | What it does |
| --- | --- |
| `-Speed` | Playback speed. `1` is default, `2` is twice as fast. Range `0.25` to `8`. |
| `-Loop` | Replay until you quit. |
| `-NoColor` | Skip ANSI color. |
| `-Scene` | `Full` (default), `Intro`, `Combo` (the three exchanges), or `Ultimate` (awakening, clash, and DRAW). |
| `-Diagnose` | Print host and console details, and keep a log if the run fails. |
| `-Width` / `-Height` | Force the canvas size. `0` uses the terminal size. |

`Get-Help .\terminal-battlegrounds.ps1 -Full` lists the same details.

## Moves

The Strongest Hero: Consecutive Punches, Death Counter, Serious Punch.

KJ: Ravage, 20 Series, 20-20-20 Dropkick.

Visual notes for those moves are in [docs/move-reference.md](docs/move-reference.md).

## Note

Fan-made homage. Not affiliated with Roblox, The Strongest Battlegrounds, or the game's creators. All art in this repo is original pixel art.

## License

[MIT](LICENSE)
