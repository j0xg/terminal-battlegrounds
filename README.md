# Terminal Battlegrounds

A KJ-inspired fight, rendered entirely in your terminal.

Two ASCII fighters square up. One dashes in, throws a fast punch combo with impact sparks, launches the other into the air, then finishes with a 20 Series barrage and a Collateral Ruin blast. Health bars drain, the screen shakes, and a big KO lands at the end.

![Terminal Battlegrounds demo](assets/demo.gif)

This is a personal showcase toy: original ASCII art, no game assets, just a fan homage you can run in a few seconds.

## Try it

PowerShell 7+ (`pwsh`) on Windows, macOS, or Linux. No extra modules.

```bash
git clone https://github.com/j0xg/terminal-battlegrounds.git
cd terminal-battlegrounds
pwsh ./terminal-battlegrounds.ps1
```

Or from a terminal, without cloning:

```powershell
irm https://raw.githubusercontent.com/j0xg/terminal-battlegrounds/main/terminal-battlegrounds.ps1 | iex
```

Windows PowerShell 5.1 works in Windows Terminal. If ANSI color is missing, the fight still plays in plain characters. Use a window of at least 72×22; bigger looks better.

Quit with `Ctrl+C` or `Q`.

## Options

```powershell
pwsh ./terminal-battlegrounds.ps1 -Speed 1.5
pwsh ./terminal-battlegrounds.ps1 -Scene Ultimate
pwsh ./terminal-battlegrounds.ps1 -Loop
pwsh ./terminal-battlegrounds.ps1 -NoColor
```

| Option | What it does |
| --- | --- |
| `-Speed` | Playback speed. `1` is default, `2` is twice as fast. Range `0.25` to `8`. |
| `-Loop` | Replay until you quit. |
| `-NoColor` | Skip ANSI color. |
| `-Scene` | `Full` (default), `Intro`, `Combo`, or `Ultimate`. |

`Get-Help ./terminal-battlegrounds.ps1 -Full` lists the same details.

## Note

Fan-made homage. Not affiliated with Roblox, The Strongest Battlegrounds, or the game's creators. All art in this repo is original ASCII.

## License

[MIT](LICENSE)
