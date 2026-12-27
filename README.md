# Terminal Battlegrounds

A KJ-inspired fight, rendered entirely in your terminal.

The Strongest Hero and KJ meet under a night sky and introduce themselves. In the base exchange the Hero controls the fight with Consecutive Punches, Shove, Uppercut, and Normal Punch. KJ calls Ravage and Swift Sweep, but those startups get interrupted and he eats the combo.

The Hero then awakens with Serious Mode, threatens Omni Directional Punch, and sets Death Counter. KJ answers with 20 Series and a 20-20-20 Dropkick that goes straight through the counter. He finishes with Five Seasons and Collateral Ruin, and the screen ends on KO.

Every move is called out by the fighter using it. There are no health bars or HUD.

![Terminal Battlegrounds demo](assets/demo.gif)

This is a personal showcase toy: original ASCII art, no game assets, just a fan homage you can run in under a minute.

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
| `-Scene` | `Full` (default), `Intro`, `Combo` (base exchange), or `Ultimate` (awakenings through KO). |
| `-Diagnose` | Print host and console details, and keep a log if the run fails. |
| `-Width` / `-Height` | Force the canvas size. `0` uses the terminal size. |

`Get-Help .\terminal-battlegrounds.ps1 -Full` lists the same details.

## Moves

The Strongest Hero: Consecutive Punches, Shove, Uppercut, Normal Punch, Serious Mode, Omni Directional Punch, Death Counter.

KJ: Ravage, Swift Sweep, 20 Series, 20-20-20 Dropkick, Five Seasons, Collateral Ruin.

## Note

Fan-made homage. Not affiliated with Roblox, The Strongest Battlegrounds, or the game's creators. All art in this repo is original ASCII.

## License

[MIT](LICENSE)
