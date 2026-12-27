#Requires -Version 5.1
<#
.SYNOPSIS
    Terminal Battlegrounds - a KJ-inspired ASCII fight in your terminal.

.DESCRIPTION
    A fan-made homage fight scene: The Strongest Hero and KJ introduce
    themselves, trade Consecutive Punches, Ravage, and Death Counter,
    then collide Serious Punch with 20-20-20 Dropkick and end in a draw.
    Original ASCII art only. Not affiliated with Roblox or The Strongest Battlegrounds.

.PARAMETER Speed
    Playback speed. 1.0 is default, 2.0 is twice as fast. Range 0.25 to 8.

.PARAMETER Loop
    Replay the fight until Ctrl+C.

.PARAMETER NoColor
    Draw with plain characters and no ANSI color.

.PARAMETER Scene
    Full (default), Intro, Combo, or Ultimate.

.PARAMETER Width
    Force canvas width. 0 uses the terminal width.

.PARAMETER Height
    Force canvas height. 0 uses the terminal height.

.PARAMETER Diagnose
    Print host, console, and VT details. On failure, also write a log file.

.EXAMPLE
    pwsh ./terminal-battlegrounds.ps1

.EXAMPLE
    pwsh ./terminal-battlegrounds.ps1 -Speed 1.5 -Scene Ultimate

.EXAMPLE
    irm https://raw.githubusercontent.com/j0xg/terminal-battlegrounds/main/terminal-battlegrounds.ps1 | iex
#>
[CmdletBinding()]
param(
    [ValidateRange(0.25, 8.0)]
    [double]$Speed = 1.0,

    [switch]$Loop,

    [switch]$NoColor,

    [ValidateSet('Full', 'Intro', 'Combo', 'Ultimate')]
    [string]$Scene = 'Full',

    [int]$Width = 0,

    [int]$Height = 0,

    [switch]$Diagnose
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Terminal helpers
# ---------------------------------------------------------------------------

$script:Esc = [string][char]27
$script:Restored = $false
$script:Abort = $false
$script:UseColor = $true
$script:UseUnicode = $true
$script:UseAnsi = $true
$script:AltScreen = $false
$script:PrevCursorVisible = $true
$script:PrevOutEncoding = $null
$script:PrevTreatCtrlC = $false
$script:CancelHandler = $null
$script:Speed = $Speed
$script:ShakeX = 0
$script:ShakeY = 0
$script:FlashTint = $null
$script:CW = 80
$script:CH = 24
$script:CharRows = $null
$script:FgRows = $null
$script:Compact = $false
$script:VtEnabled = $false
$script:VtDetail = ''
$script:DiagLog = $null
$script:LastError = $null
$script:KeysDrained = $false

function Test-WindowsHost {
    return ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSVersion.Major -lt 6)
}

function Write-Diag([string]$Message) {
    if (-not $Diagnose) { return }
    $line = ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
    try {
        if ($script:DiagLog) {
            Add-Content -LiteralPath $script:DiagLog -Value $line -Encoding ASCII
        }
    } catch { }
}

function Enable-WindowsAnsi {
    $script:VtEnabled = $false
    $script:VtDetail = ''
    if (-not (Test-WindowsHost)) {
        $script:VtEnabled = $true
        $script:VtDetail = 'non-Windows host'
        return $true
    }
    try {
        $typeName = 'TerminalBattlegroundsNative'
        $existing = $null
        try { $existing = [type]$typeName } catch { $existing = $null }
        if (-not $existing) {
            $sig = @'
using System;
using System.Runtime.InteropServices;
public static class TerminalBattlegroundsNative {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
}
'@
            Add-Type -TypeDefinition $sig -ErrorAction Stop | Out-Null
        }
        $stdout = [TerminalBattlegroundsNative]::GetStdHandle(-11)
        if ($stdout -eq [IntPtr]::Zero -or $stdout -eq [IntPtr](-1)) {
            $script:VtDetail = 'GetStdHandle failed'
            return $false
        }
        [uint32]$mode = 0
        if (-not [TerminalBattlegroundsNative]::GetConsoleMode($stdout, [ref]$mode)) {
            $script:VtDetail = 'GetConsoleMode failed'
            return $false
        }
        # ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING
        [uint32]$desired = $mode -bor 0x0001 -bor 0x0004
        if (-not [TerminalBattlegroundsNative]::SetConsoleMode($stdout, $desired)) {
            $script:VtDetail = ('SetConsoleMode failed, mode=0x{0:X}' -f $mode)
            return $false
        }
        [uint32]$check = 0
        if (-not [TerminalBattlegroundsNative]::GetConsoleMode($stdout, [ref]$check)) {
            $script:VtDetail = 'GetConsoleMode recheck failed'
            return $false
        }
        if (($check -band 0x0004) -eq 0) {
            $script:VtDetail = ('VT bit not set, mode=0x{0:X}' -f $check)
            return $false
        }
        $script:VtEnabled = $true
        $script:VtDetail = ('VT enabled, mode=0x{0:X}' -f $check)
        return $true
    } catch {
        $script:VtDetail = $_.Exception.Message
        return $false
    }
}

function Test-AnsiSupport {
    if ($NoColor) { return $false }
    if ($env:NO_COLOR) { return $false }
    if ($env:TERM -eq 'dumb') { return $false }
    try {
        if ([Console]::IsOutputRedirected) { return $false }
    } catch { }
    if (Test-WindowsHost) {
        # Windows PowerShell 5.1 has no SupportsVirtualTerminal. Trust the VT bit we set.
        if (-not $script:VtEnabled) { return $false }
        return $true
    }
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        try {
            if (-not $Host.UI.SupportsVirtualTerminal) { return $false }
        } catch { }
    }
    return $true
}

function Get-TermSize {
    $w = 0
    $h = 0
    try {
        $cw = [int][Console]::WindowWidth
        $ch = [int][Console]::WindowHeight
        if ($cw -gt 0) { $w = $cw }
        if ($ch -gt 0) { $h = $ch }
    } catch { }
    try {
        $rw = [int]$Host.UI.RawUI.WindowSize.Width
        $rh = [int]$Host.UI.RawUI.WindowSize.Height
        # Prefer the visible window, never the scrollback buffer.
        if ($rw -gt 0) {
            if ($w -le 0 -or $rw -lt $w) { $w = $rw }
        }
        if ($rh -gt 0) {
            if ($h -le 0 -or $rh -lt $h) { $h = $rh }
        }
    } catch { }
    try {
        $bw = [int][Console]::BufferWidth
        if ($bw -gt 0 -and $w -gt $bw) { $w = $bw }
    } catch { }
    if ($Width -gt 0) { $w = $Width }
    if ($Height -gt 0) { $h = $Height }
    if ($w -le 0) { $w = 80 }
    if ($h -le 0) { $h = 24 }
    # A write that fills the last column wraps on conhost and on many terminals,
    # which scrolls the frame away. Keep the Windows PowerShell 5.1 guard, and
    # apply the same guard whenever the canvas matches the real window width.
    if ($Width -le 0 -and $w -gt 1) { $w = $w - 1 }
    return @{ W = $w; H = $h }
}

function Write-Raw([string]$Text) {
    try {
        [Console]::Out.Write($Text)
    } catch {
        Write-Host -NoNewline $Text
    }
}

function Restore-Terminal {
    if ($script:Restored) { return }
    $script:Restored = $true
    $e = $script:Esc
    try {
        # Always attempt VT restore sequences if we entered the alternate screen.
        # Leaving the user inside it hides the prompt and any error text.
        if ($script:AltScreen -or $script:UseAnsi) {
            Write-Raw ($e + '[0m' + $e + '[?25h')
            if ($script:AltScreen) {
                Write-Raw ($e + '[?1049l')
            }
        }
    } catch { }
    try { [Console]::CursorVisible = $true } catch { }
    try {
        if ($null -ne $script:PrevOutEncoding) {
            [Console]::OutputEncoding = $script:PrevOutEncoding
        }
    } catch { }
    try { [Console]::TreatControlCAsInput = $script:PrevTreatCtrlC } catch { }
}

function Clear-StartupKeys {
    # Windows PowerShell leaves the launching Enter key-up in the console buffer.
    # Drain it, and anything typed ahead, before the animation starts reading keys.
    try { Start-Sleep -Milliseconds 60 } catch { }
    $until = [datetime]::UtcNow.AddMilliseconds(180)
    try {
        while ([datetime]::UtcNow -lt $until) {
            $saw = $false
            while ([Console]::KeyAvailable) {
                $saw = $true
                $null = [Console]::ReadKey($true)
            }
            if (-not $saw) { Start-Sleep -Milliseconds 20 }
        }
    } catch { }
    $script:KeysDrained = $true
}

function Initialize-Terminal {
    $script:Restored = $false
    $script:Abort = $false
    $script:AltScreen = $false
    $null = Enable-WindowsAnsi

    $script:UseAnsi = Test-AnsiSupport
    $script:UseColor = $script:UseAnsi -and (-not $NoColor)

    try {
        $script:PrevOutEncoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
        $script:UseUnicode = $true
    } catch {
        $script:UseUnicode = $false
    }

    try { $script:PrevCursorVisible = [Console]::CursorVisible } catch { $script:PrevCursorVisible = $true }
    try { $script:PrevTreatCtrlC = [Console]::TreatControlCAsInput } catch { $script:PrevTreatCtrlC = $false }
    # Read Ctrl+C as a key so we can restore the terminal ourselves.
    try { [Console]::TreatControlCAsInput = $true } catch { }

    Clear-StartupKeys

    if ($script:UseAnsi) {
        $e = $script:Esc
        Write-Raw ($e + '[?1049h' + $e + '[?25l' + $e + '[2J' + $e + '[H')
        $script:AltScreen = $true
        try { [Console]::CursorVisible = $false } catch { }
    } else {
        try { Clear-Host } catch { }
        try { [Console]::CursorVisible = $false } catch { }
        try { [Console]::SetCursorPosition(0, 0) } catch { }
    }

    Write-Diag ('ansi={0} color={1} unicode={2} vt={3}' -f $script:UseAnsi, $script:UseColor, $script:UseUnicode, $script:VtDetail)
}

function Read-AbortKeys {
    if (-not $script:KeysDrained) { return }
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            # Ignore the key-up / Enter that launched the script if it arrives late.
            if ($key.Key -eq [ConsoleKey]::Enter) { continue }
            $ctrl = [int]$key.Modifiers -band [int][ConsoleModifiers]::Control
            if ($key.Key -eq [ConsoleKey]::C -and $ctrl) { $script:Abort = $true }
            elseif ($key.Key -eq [ConsoleKey]::Escape) { $script:Abort = $true }
            elseif ($key.Key -eq [ConsoleKey]::Q) { $script:Abort = $true }
        }
    } catch { }
}

function Wait-Frame([int]$Milliseconds) {
    Read-AbortKeys
    if ($script:Abort) { throw [System.OperationCanceledException]::new('Stopped') }
    $ms = [int][Math]::Round($Milliseconds / $script:Speed)
    if ($ms -lt 1) { $ms = 1 }
    $left = $ms
    while ($left -gt 0) {
        Read-AbortKeys
        if ($script:Abort) { throw [System.OperationCanceledException]::new('Stopped') }
        $slice = 20
        if ($left -lt $slice) { $slice = $left }
        Start-Sleep -Milliseconds $slice
        $left -= $slice
    }
}

# ---------------------------------------------------------------------------
# Palette
# ---------------------------------------------------------------------------

function New-Palette {
    $e = $script:Esc
    if (-not $script:UseColor) {
        $plain = @{
            Reset = ''; Dim = ''; Title = ''; KJ = ''; KJDark = ''; Cape = ''
            Foe = ''; FoeHurt = ''; Spark = ''; Impact = ''; Aura = ''; AuraHot = ''
            Ground = ''; UI = ''; HP = ''; HPMid = ''; HPLow = ''; HPBack = ''
            White = ''; Gold = ''; Combo = ''; KO = ''; Flash = ''; Dust = ''
            Banner = ''; Shadow = ''; Suit = ''; Hair = ''; Ink = ''
        }
        return $plain
    }
    return @{
        Reset   = $e + '[0m'
        Dim     = $e + '[38;5;245m'
        Title   = $e + '[38;5;51m'
        KJ      = $e + '[38;5;252m'
        KJDark  = $e + '[38;5;245m'
        Cape    = $e + '[38;5;255m'
        Suit    = $e + '[38;5;220m'
        Hair    = $e + '[38;5;195m'
        Ink     = $e + '[38;5;238m'
        Foe     = $e + '[38;5;75m'
        FoeHurt = $e + '[38;5;203m'
        Spark   = $e + '[38;5;227m'
        Impact  = $e + '[38;5;196m'
        Aura    = $e + '[38;5;160m'
        AuraHot = $e + '[38;5;202m'
        Ground  = $e + '[38;5;243m'
        UI      = $e + '[38;5;250m'
        HP      = $e + '[38;5;46m'
        HPMid   = $e + '[38;5;226m'
        HPLow   = $e + '[38;5;196m'
        HPBack  = $e + '[38;5;245m'
        White   = $e + '[38;5;231m'
        Gold    = $e + '[38;5;214m'
        Combo   = $e + '[38;5;213m'
        KO      = $e + '[38;5;196m'
        Flash   = $e + '[38;5;231m'
        Dust    = $e + '[38;5;180m'
        Banner  = $e + '[38;5;51m'
        Shadow  = $e + '[38;5;67m'
    }
}

$script:Palette = $null

function Get-Color([string]$Name) {
    if ($script:FlashTint -and $Name -ne 'Reset') { return $script:FlashTint }
    if ($script:Palette.ContainsKey($Name)) { return $Name }
    return 'White'
}

# ---------------------------------------------------------------------------
# Canvas
# ---------------------------------------------------------------------------

function Initialize-Canvas([int]$W, [int]$H) {
    $script:CW = $W
    $script:CH = $H
    $script:Compact = ($W -lt 92) -or ($H -lt 28)
    $script:CharRows = New-Object 'object[]' $H
    $script:FgRows = New-Object 'object[]' $H
    for ($y = 0; $y -lt $H; $y++) {
        $chars = New-Object 'char[]' $W
        $fgs = New-Object 'string[]' $W
        for ($x = 0; $x -lt $W; $x++) {
            $chars[$x] = [char]' '
            $fgs[$x] = 'Dim'
        }
        $script:CharRows[$y] = $chars
        $script:FgRows[$y] = $fgs
    }
}

function Clear-Canvas {
    $space = [char]' '
    for ($y = 0; $y -lt $script:CH; $y++) {
        $chars = $script:CharRows[$y]
        $fgs = $script:FgRows[$y]
        for ($x = 0; $x -lt $script:CW; $x++) {
            $chars[$x] = $space
            $fgs[$x] = 'Dim'
        }
    }
}

function Plot([int]$X, [int]$Y, $Ch, [string]$Fg) {
    if ($Y -lt 0 -or $Y -ge $script:CH) { return }
    if ($X -lt 0 -or $X -ge $script:CW) { return }
    $c = [char]$Ch
    if ($c -eq [char]' ') { return }
    $script:CharRows[$Y][$X] = $c
    $script:FgRows[$Y][$X] = (Get-Color $Fg)
}

function PlotForce([int]$X, [int]$Y, $Ch, [string]$Fg) {
    if ($Y -lt 0 -or $Y -ge $script:CH) { return }
    if ($X -lt 0 -or $X -ge $script:CW) { return }
    $script:CharRows[$Y][$X] = [char]$Ch
    $script:FgRows[$Y][$X] = (Get-Color $Fg)
}

function Draw-Text([int]$X, [int]$Y, [string]$Text, [string]$Fg) {
    if ([string]::IsNullOrEmpty($Text)) { return }
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -ne [char]' ') {
            Plot ($X + $i) $Y $ch $Fg
        }
    }
}

function Draw-TextForce([int]$X, [int]$Y, [string]$Text, [string]$Fg) {
    if ([string]::IsNullOrEmpty($Text)) { return }
    for ($i = 0; $i -lt $Text.Length; $i++) {
        PlotForce ($X + $i) $Y $Text[$i] $Fg
    }
}

function Clear-Rect([int]$X, [int]$Y, [int]$W, [int]$H) {
    for ($r = 0; $r -lt $H; $r++) {
        for ($c = 0; $c -lt $W; $c++) {
            PlotForce ($X + $c) ($Y + $r) ' ' 'Dim'
        }
    }
}

function Draw-Sprite([int]$X, [int]$Y, [string[]]$Lines, [string]$Fg) {
    if ($null -eq $Lines) { return }
    $w = 0
    foreach ($ln in $Lines) {
        if ($null -ne $ln -and $ln.Length -gt $w) { $w = $ln.Length }
    }
    # Clear the body box so sparks and aura cannot show through the sprite.
    Clear-Rect $X $Y $w $Lines.Count
    for ($r = 0; $r -lt $Lines.Count; $r++) {
        $line = $Lines[$r]
        if ($null -eq $line) { continue }
        for ($c = 0; $c -lt $line.Length; $c++) {
            $ch = $line[$c]
            if ($ch -ne [char]' ') {
                Plot ($X + $c) ($Y + $r) $ch $Fg
            }
        }
    }
}

function Fill-Canvas([char]$Ch, [string]$Fg) {
    for ($y = 0; $y -lt $script:CH; $y++) {
        for ($x = 0; $x -lt $script:CW; $x++) {
            $script:CharRows[$y][$x] = $Ch
            $script:FgRows[$y][$x] = (Get-Color $Fg)
        }
    }
}

function Show-Canvas {
    $e = $script:Esc
    $sb = New-Object System.Text.StringBuilder (($script:CW + 16) * $script:CH)
    $shakeX = [int]$script:ShakeX
    $shakeY = [int]$script:ShakeY

    if ($script:UseAnsi) {
        [void]$sb.Append($e + '[H')
    }

    for ($row = 0; $row -lt $script:CH; $row++) {
        # Keep the dialogue band still so shake cannot clip or smear callouts.
        $srcY = $row
        $rowShakeX = 0
        if ($row -ge 5) {
            $srcY = $row - $shakeY
            $rowShakeX = $shakeX
        }
        if ($script:UseAnsi) {
            [void]$sb.Append($e + '[' + ($row + 1) + ';1H')
        }

        $last = ''
        for ($col = 0; $col -lt $script:CW; $col++) {
            $srcX = $col - $rowShakeX
            $ch = [char]' '
            $fg = 'Dim'
            if ($srcY -ge 0 -and $srcY -lt $script:CH -and $srcX -ge 0 -and $srcX -lt $script:CW) {
                $ch = $script:CharRows[$srcY][$srcX]
                $fg = $script:FgRows[$srcY][$srcX]
            }
            if ($script:UseColor) {
                if ($fg -ne $last) {
                    if ($script:Palette.ContainsKey($fg)) {
                        [void]$sb.Append($script:Palette[$fg])
                    } else {
                        [void]$sb.Append($script:Palette['White'])
                    }
                    $last = $fg
                }
            }
            [void]$sb.Append($ch)
        }

        if ($script:UseColor) { [void]$sb.Append($script:Palette['Reset']) }
        if ($script:UseAnsi) { [void]$sb.Append($e + '[K') }
    }

    if ($script:UseAnsi) {
        Write-Raw $sb.ToString()
        return
    }

    # conhost without VT: paint each row in place so the buffer does not scroll.
    $plain = $sb.ToString()
    $rowWidth = $script:CW
    for ($row = 0; $row -lt $script:CH; $row++) {
        $start = $row * $rowWidth
        if (($start + $rowWidth) -gt $plain.Length) { break }
        $line = $plain.Substring($start, $rowWidth)
        try {
            [Console]::SetCursorPosition(0, $row)
            [Console]::Write($line)
        } catch {
            Write-Raw ($line + [Environment]::NewLine)
        }
    }
}

# ---------------------------------------------------------------------------
# Art
# ---------------------------------------------------------------------------

function Get-Glyphs {
    if ($script:UseUnicode) {
        return @{
            Ground = [string][char]0x2580
            Spark  = '*'
            Star   = '+'
        }
    }
    return @{
        Ground = '='
        Spark  = '*'
        Star   = '+'
    }
}

function New-Sprite([string[]]$Rows) {
    return $Rows
}

# 16x12. KJ faces right. Hero faces left.
$script:KJ = @{
    Idle = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |\   ',
        '  / |      | \  ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    IdleB = @(
        '                ',
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |\   ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    Crouch = @(
        '                ',
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '  / |      |    ',
        ' /  |      |\   ',
        '    |      | \  ',
        '   _|      |_   ',
        '  /          \  ',
        '                '
    )
    Gut = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |    ',
        '  / |      |==> ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    PunchA = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   -  -   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |    ',
        '  / |      |>>> ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    PunchB = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '    |      |\   ',
        ' <<<|      | \  ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    Upper = @(
        '   /^\  /^\  /  ',
        '  /  \/\/  \/   ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |    ',
        '  / |      |    ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    Spin = @(
        '    /^\  /^\    ',
        '   /  \/\/  \   ',
        '  |   o  o   |  ',
        '  |    --    |  ',
        '   \________/   ',
        '  --|      |--  ',
        '    |      |    ',
        '   /|      |\   ',
        '    |      |    ',
        '   _|      |_   ',
        '  /          \  ',
        '                '
    )
    Kick = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   -  -   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |    ',
        '  / |      |    ',
        '    |      |=== ',
        '    |      |    ',
        '   _|      |    ',
        '  / |           ',
        '    |           '
    )
    Awaken = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '  / |      | \  ',
        ' /  |      |  \ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    DropWind = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   o  o   |   ',
        ' |    --    |   ',
        '  \________/    ',
        ' \  |      |  / ',
        '  \ |      | /  ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /          \  ',
        '                '
    )
    Dash = @(
        '  /^\  /^\      ',
        ' /  \/\/  \     ',
        '|   o  o   |    ',
        '|    --    |    ',
        ' \________/     ',
        '  /|      |\    ',
        ' / |      | \__ ',
        '   |      |     ',
        '   |      |     ',
        '  _|      |_    ',
        ' /           \  ',
        '                '
    )
    DropPunch = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   -  -   |   ',
        ' |    --    |   ',
        '  \________/    ',
        '   /|      |    ',
        '  / |      |##> ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    DropKick = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   -  -   |   ',
        ' |    --    |   ',
        '  \________/====',
        '   /|      |    ',
        '  / |      |    ',
        '    |      |    ',
        '   /        \   ',
        '                ',
        '                ',
        '                '
    )
    Hurt = @(
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   x  x   |   ',
        ' |    ~~    |   ',
        '  \________/    ',
        '    |      |    ',
        '   /|      |\   ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  / |      | \  ',
        '    |      |    '
    )
    Air = @(
        '                ',
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   x  x   |   ',
        ' |    ~~    |   ',
        '  \________/    ',
        '   /|      |\   ',
        '    |      |    ',
        '   /        \   ',
        '                ',
        '                ',
        '                '
    )
    Tired = @(
        '                ',
        '   /^\  /^\     ',
        '  /  \/\/  \    ',
        ' |   -  -   |   ',
        ' |    __    |   ',
        '  \________/    ',
        '    |      |    ',
        '   /|      |\   ',
        '    |      |    ',
        '   _|      |_   ',
        '  /          \  ',
        '                '
    )
}

$script:Hero = @{
    Idle = @(
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |~~  ',
        ' ~  |      |  ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    IdleB = @(
        '                ',
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |~~  ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    Wind = @(
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |\   ',
        ' ~  |      | \  ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    PunchA = @(
        '    .------.    ',
        '   /        \   ',
        '  |   -  -   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '<==\|      |~~  ',
        ' ~  |      |  ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    PunchB = @(
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |/   ',
        ' ~  |      |<== ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    Clasp = @(
        '    .------.    ',
        '   /        \   ',
        '  |   -  -   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|  /\  |~~  ',
        ' ~  | /  \ |  ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    Counter = @(
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |~~  ',
        ' ~ /|      |\ ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    PunchWind = @(
        '    .------.    ',
        '   /        \   ',
        '  |   o  o   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |    ',
        ' ~  |      |\   ',
        '    |      | \  ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    PunchOut = @(
        '    .------.    ',
        '   /        \   ',
        '  |   -  -   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '<###|      |~~  ',
        ' ~  |      |  ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    Hurt = @(
        '    .------.    ',
        '   /        \   ',
        '  |   x  x   |  ',
        '  |    ~~    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |~~  ',
        ' ~  |      |  ~ ',
        '    |      |    ',
        '    |      |    ',
        '   _|      |_   ',
        '  /_|      |_\  '
    )
    Air = @(
        '                ',
        '    .------.    ',
        '   /        \   ',
        '  |   x  x   |  ',
        '  |    ~~    |  ',
        '   \________/   ',
        '   /|      |\   ',
        '    |      |    ',
        '   /        \   ',
        '                ',
        '                ',
        '                '
    )
    Tired = @(
        '                ',
        '    .------.    ',
        '   /        \   ',
        '  |   -  -   |  ',
        '  |    __    |  ',
        '   \________/   ',
        '    |      |    ',
        '  ~~|      |~~  ',
        ' ~  |      |  ~ ',
        '    |      |    ',
        '   _|      |_   ',
        '  /          \  '
    )
}

$script:TitleArt = @(
    'TERMINAL BATTLEGROUNDS',
    'KJ  vs  THE STRONGEST HERO'
)

# ---------------------------------------------------------------------------
# Fight state
# ---------------------------------------------------------------------------

$script:State = $null
$script:SpriteH = 12
$script:SpriteW = 16

function New-FightState {
    $ground = $script:CH - 3
    $top = $ground - $script:SpriteH
    if ($top -lt 6) { $top = 6 }
    $left = 3
    $right = $script:CW - 20
    if ($right -lt 28) { $right = 28 }
    return @{
        GroundY   = $ground
        KJX       = $left
        KJY       = $top
        HeroX     = $right
        HeroY     = $top
        KJPose    = 'Idle'
        HeroPose  = 'Idle'
        Speaker   = ''
        Line      = ''
        Particles = New-Object System.Collections.ArrayList
        Rings     = New-Object System.Collections.ArrayList
        Cracks    = New-Object System.Collections.ArrayList
        Aura      = 0
        HeroAura  = 0
        Smoke     = 0
        SkyClear  = $false
    }
}

function Get-KJSprite {
    $pose = [string]$script:State.KJPose
    if ($script:KJ.ContainsKey($pose)) { return $script:KJ[$pose] }
    return $script:KJ['Idle']
}

function Get-HeroSprite {
    $pose = [string]$script:State.HeroPose
    if ($script:Hero.ContainsKey($pose)) { return $script:Hero[$pose] }
    return $script:Hero['Idle']
}

function Add-Particle([int]$X, [int]$Y, [int]$VX, [int]$VY, [int]$Life, [string]$Ch, [string]$Fg) {
    [void]$script:State.Particles.Add(@{
        X = $X; Y = $Y; VX = $VX; VY = $VY; Life = $Life; Ch = $Ch; Fg = $Fg
    })
}

function Add-Burst([int]$X, [int]$Y, [int]$Count, [string]$Fg) {
    $glyphs = @('*', '+', '.', 'x', '`', '''')
    for ($i = 0; $i -lt $Count; $i++) {
        $vx = Get-Random -Minimum -3 -Maximum 4
        $vy = Get-Random -Minimum -2 -Maximum 2
        $life = Get-Random -Minimum 3 -Maximum 7
        $ch = $glyphs[(Get-Random -Minimum 0 -Maximum $glyphs.Count)]
        Add-Particle $X $Y $vx $vy $life $ch $Fg
    }
}

function Add-Dust([int]$X, [int]$Y, [int]$Count) {
    for ($i = 0; $i -lt $Count; $i++) {
        Add-Particle ($X + (Get-Random -Minimum -2 -Maximum 3)) $Y (Get-Random -Minimum -2 -Maximum 3) -1 5 '.' 'Dust'
    }
}

function Add-Debris([int]$X, [int]$Y, [int]$Count) {
    for ($i = 0; $i -lt $Count; $i++) {
        $ch = '#'
        if ($i % 2 -eq 0) { $ch = '%' }
        Add-Particle $X $Y (Get-Random -Minimum -4 -Maximum 5) (Get-Random -Minimum -3 -Maximum 0) 8 $ch 'Dust'
    }
}

function Add-Crack([int]$X) {
    [void]$script:State.Cracks.Add($X)
}

function Step-Particles {
    $alive = New-Object System.Collections.ArrayList
    $ground = [int]$script:State.GroundY
    foreach ($p in $script:State.Particles) {
        $p.X = [int]$p.X + [int]$p.VX
        $p.Y = [int]$p.Y + [int]$p.VY
        $p.Life = [int]$p.Life - 1
        if ([int]$p.VY -lt 2) { $p.VY = [int]$p.VY + 1 }
        if ([int]$p.Life -gt 0 -and [int]$p.Y -lt $ground) { [void]$alive.Add($p) }
    }
    $script:State.Particles = $alive

    $rings = New-Object System.Collections.ArrayList
    foreach ($r in $script:State.Rings) {
        $r.R = [int]$r.R + [int]$r.VR
        $r.Life = [int]$r.Life - 1
        if ([int]$r.Life -gt 0) { [void]$rings.Add($r) }
    }
    $script:State.Rings = $rings
}

function Draw-Ring([int]$CX, [int]$CY, [int]$R, [string]$Fg) {
    if ($R -le 0) { return }
    $steps = [Math]::Max(14, $R * 7)
    $ground = [int]$script:State.GroundY
    for ($i = 0; $i -lt $steps; $i++) {
        $ang = (2.0 * [Math]::PI * $i) / $steps
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $R * 1.7)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $R * 0.65)
        if ($y -lt 6 -or $y -ge $ground) { continue }
        $ch = '.'
        if ($i % 3 -eq 0) { $ch = '*' }
        if ($i % 5 -eq 0) { $ch = '+' }
        Plot $x $y $ch $Fg
    }
}

function Draw-Bubble([int]$AnchorX, [int]$AnchorY, [string]$Text, [string]$Fg) {
    if ([string]::IsNullOrEmpty($Text)) { return }
    $inner = $Text
    $maxInner = $script:CW - 6
    if ($inner.Length -gt $maxInner) { $inner = $inner.Substring(0, $maxInner) }
    $boxW = $inner.Length + 4
    $x = $AnchorX - [int]($boxW / 2)
    if ($x -lt 1) { $x = 1 }
    if (($x + $boxW) -gt ($script:CW - 1)) { $x = $script:CW - $boxW - 1 }
    if ($x -lt 1) { $x = 1 }
    $y = $AnchorY
    if ($y -lt 0) { $y = 0 }
    $rule = '+' + ('-' * ($boxW - 2)) + '+'
    Clear-Rect $x $y $boxW 4
    Draw-TextForce $x $y $rule 'UI'
    Draw-TextForce $x ($y + 1) ('| ' + $inner + ' |') $Fg
    Draw-TextForce $x ($y + 2) $rule 'UI'
    $tailX = $AnchorX
    if ($tailX -lt ($x + 2)) { $tailX = $x + 2 }
    if ($tailX -gt ($x + $boxW - 3)) { $tailX = $x + $boxW - 3 }
    Draw-TextForce $tailX ($y + 3) '\/' 'UI'
}

function Draw-Overlay {
    if (-not $script:State.Line) { return }
    $who = [string]$script:State.Speaker
    $text = [string]$script:State.Line
    if ($who) { $text = $who + ': ' + $text }
    $fg = 'White'
    $anchorX = [int]$script:State.KJX + 8
    if ($who -eq 'Hero') {
        $fg = 'Suit'
        $anchorX = [int]$script:State.HeroX + 8
    } elseif ($who -eq 'KJ') {
        $fg = 'Hair'
    }
    Draw-Bubble $anchorX 0 $text $fg
}

function Draw-AuraCloud([int]$CX, [int]$CY, [int]$Level, [string]$FgA, [string]$FgB) {
    if ($Level -le 0) { return }
    $marks = @(':', '.', '*', '+', '''')
    $count = 5 + ($Level * 3)
    $ground = [int]$script:State.GroundY
    for ($i = 0; $i -lt $count; $i++) {
        $ang = (($i * 47) + ($Level * 13)) % 628 / 100.0
        $rad = 4 + (($i + $Level) % (2 + $Level))
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $rad * 1.4)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $rad * 0.75)
        if ($y -lt 6 -or $y -ge $ground) { continue }
        $fg = $FgA
        if ($i % 2 -eq 0) { $fg = $FgB }
        Plot $x $y $marks[$i % $marks.Count] $fg
    }
}

function Draw-Backdrop {
    $gy = [int]$script:State.GroundY
    if (-not $script:State.SkyClear) {
        $starCount = [Math]::Max(8, [int]($script:CW / 9))
        for ($i = 0; $i -lt $starCount; $i++) {
            $sx = 3 + (($i * 17) % [Math]::Max(1, $script:CW - 6))
            $sy = 6 + (($i * 5) % [Math]::Max(1, $gy - 16))
            if ($sy -ge 6 -and $sy -lt ($gy - 13)) { Plot $sx $sy '.' 'UI' }
        }
        $mx = $script:CW - 11
        if (($gy - 13) -gt 9) {
            Draw-TextForce $mx 6 '.--.' 'UI'
            Draw-TextForce ($mx - 1) 7 '(    )' 'White'
            Draw-TextForce $mx 8 '''--''' 'UI'
        }
    }
    Draw-Skyline
}

function Draw-Skyline {
    $gy = [int]$script:State.GroundY
    $skylineY = $gy - 14
    if ($skylineY -le 8) { return }
    $sky = '     /\       /\     ___/\      /\   '
    $base = '____/  \_____/  \___/  \___/  \__'
    $x = 1
    while ($x -lt ($script:CW - 2)) {
        Draw-Text $x $skylineY $sky 'Shadow'
        Draw-Text $x ($skylineY + 1) $base 'Shadow'
        $x += 36
    }
}

function Draw-Ground {
    $g = Get-Glyphs
    $gy = [int]$script:State.GroundY
    for ($x = 0; $x -lt $script:CW; $x++) {
        PlotForce $x $gy $g.Ground 'Ground'
    }
    foreach ($cx in $script:State.Cracks) {
        $x = [int]$cx
        PlotForce $x $gy '\' 'Dust'
        if ($x + 1 -lt $script:CW) { PlotForce ($x + 1) $gy '/' 'Dust' }
    }
}

function Draw-SpeedLines([int]$X, [int]$Y, [int]$Dir) {
    for ($i = 1; $i -le 5; $i++) {
        $sx = $X - ($Dir * $i * 2)
        Plot $sx ($Y + 4) '-' 'White'
        Plot ($sx - $Dir) ($Y + 6) '=' 'Dim'
    }
}

function Draw-Fighter([int]$X, [int]$Y, [string[]]$Lines, [string]$Body, [string]$Accent, [string]$AccentChars) {
    $w = $script:SpriteW
    Clear-Rect $X $Y $w $Lines.Count
    for ($r = 0; $r -lt $Lines.Count; $r++) {
        $line = $Lines[$r]
        for ($c = 0; $c -lt $line.Length; $c++) {
            $ch = $line[$c]
            if ($ch -eq [char]' ') { continue }
            $fg = $Body
            if ($AccentChars.IndexOf($ch) -ge 0) { $fg = $Accent }
            Plot ($X + $c) ($Y + $r) $ch $fg
        }
    }
}

function Clamp-Fighters {
    $maxK = $script:CW - $script:SpriteW - 1
    if ([int]$script:State.KJX -gt $maxK) { $script:State.KJX = $maxK }
    if ([int]$script:State.HeroX -gt $maxK) { $script:State.HeroX = $maxK }
    if ([int]$script:State.KJY -lt 6) { $script:State.KJY = 6 }
    if ([int]$script:State.HeroY -lt 6) { $script:State.HeroY = 6 }
    $kjx = [int]$script:State.KJX
    $hx = [int]$script:State.HeroX
    if ($kjx -ge 1 -and $hx -le ($script:CW - 17) -and $hx -gt $kjx) {
        if ($hx -lt ($kjx + 17)) { $script:State.HeroX = $kjx + 17 }
    }
}

function Draw-Fight {
    Clear-Canvas
    Draw-Backdrop
    Draw-AuraCloud ([int]$script:State.KJX + 8) ([int]$script:State.KJY + 6) ([int]$script:State.Aura) 'Aura' 'AuraHot'
    Draw-AuraCloud ([int]$script:State.HeroX + 8) ([int]$script:State.HeroY + 6) ([int]$script:State.HeroAura) 'White' 'Suit'

    foreach ($r in $script:State.Rings) {
        $fg = 'AuraHot'
        if ([int]$r.Life -lt 3) { $fg = 'Aura' }
        if ($r.ContainsKey('Fg')) { $fg = [string]$r.Fg }
        Draw-Ring ([int]$r.X) ([int]$r.Y) ([int]$r.R) $fg
    }
    foreach ($p in $script:State.Particles) {
        Plot ([int]$p.X) ([int]$p.Y) $p.Ch $p.Fg
    }
    Draw-Skyline

    $kjBody = 'KJ'
    if ([int]$script:State.Aura -gt 0) { $kjBody = 'AuraHot' }
    if ($script:State.KJPose -eq 'Hurt' -or $script:State.KJPose -eq 'Air') { $kjBody = 'FoeHurt' }
    Draw-Fighter ([int]$script:State.KJX) ([int]$script:State.KJY) (Get-KJSprite) $kjBody 'Hair' '^/'

    $heroBody = 'Suit'
    if ([int]$script:State.HeroAura -gt 0) { $heroBody = 'White' }
    if ($script:State.HeroPose -eq 'Hurt' -or $script:State.HeroPose -eq 'Air') { $heroBody = 'FoeHurt' }
    Draw-Fighter ([int]$script:State.HeroX) ([int]$script:State.HeroY) (Get-HeroSprite) $heroBody 'Cape' '~'

    if ([int]$script:State.Smoke -gt 0) {
        $gy = [int]$script:State.GroundY
        for ($i = 0; $i -lt (8 + [int]$script:State.Smoke * 3); $i++) {
            $sx = 4 + (($i * 11) % [Math]::Max(1, $script:CW - 8))
            $sy = $gy - 2 - ($i % 4)
            Plot $sx $sy '.' 'Dust'
            Plot ($sx + 1) $sy ':' 'Dim'
        }
    }

    Draw-Ground
    Draw-Overlay
    Show-Canvas
}

function Present-Fight([int]$Ms) {
    Step-Particles
    Clamp-Fighters
    Draw-Fight
    Wait-Frame $Ms
}

function Clear-Speech {
    $script:State.Line = ''
    $script:State.Speaker = ''
}

function Show-Callout([string]$Speaker, [string]$Line, [int]$HoldMs) {
    $script:State.Speaker = $Speaker
    $script:State.Line = $Line
    $left = $HoldMs
    while ($left -gt 0) {
        $slice = 80
        if ($left -lt $slice) { $slice = $left }
        Present-Fight $slice
        $left -= $slice
    }
}

function Show-Talk([string]$Speaker, [string]$Line, [int]$HoldMs) {
    $script:State.Speaker = $Speaker
    $script:State.Line = $Line
    $left = $HoldMs
    $bob = 0
    while ($left -gt 0) {
        if (($bob % 2) -eq 0) {
            if ($script:State.KJPose -eq 'Idle' -or $script:State.KJPose -eq 'IdleB') { $script:State.KJPose = 'Idle' }
            if ($script:State.HeroPose -eq 'Idle' -or $script:State.HeroPose -eq 'IdleB') { $script:State.HeroPose = 'Idle' }
        } else {
            if ($script:State.KJPose -eq 'Idle' -or $script:State.KJPose -eq 'IdleB') { $script:State.KJPose = 'IdleB' }
            if ($script:State.HeroPose -eq 'Idle' -or $script:State.HeroPose -eq 'IdleB') { $script:State.HeroPose = 'IdleB' }
        }
        $slice = 120
        if ($left -lt $slice) { $slice = $left }
        Present-Fight $slice
        $left -= $slice
        $bob++
    }
}

function Invoke-Shake([int]$Intensity, [int]$Frames, [int]$Ms) {
    for ($i = 0; $i -lt $Frames; $i++) {
        $script:ShakeX = Get-Random -Minimum (-$Intensity) -Maximum ($Intensity + 1)
        $script:ShakeY = Get-Random -Minimum -1 -Maximum 2
        Present-Fight $Ms
    }
    $script:ShakeX = 0
    $script:ShakeY = 0
}

function Invoke-Flash([string]$Tint, [int]$Ms) {
    $script:FlashTint = $Tint
    Draw-Fight
    Wait-Frame $Ms
    $script:FlashTint = $null
}

function Invoke-Impact([int]$X, [int]$Y) {
    Invoke-Flash 'Flash' 36
    Add-Burst $X $Y 10 'Spark'
    Add-RingAt $X $Y 'White'
    Invoke-Shake 2 3 32
}

function Add-RingAt([int]$X, [int]$Y, [string]$Fg) {
    [void]$script:State.Rings.Add(@{ X = $X; Y = $Y; R = 1; VR = 1; Life = 7; Fg = $Fg })
}

function Invoke-Whiteout([int]$Ms) {
    $ch = [char]'#'
    if ($script:UseUnicode) { $ch = [char]0x2588 }
    Fill-Canvas $ch 'Flash'
    Show-Canvas
    Wait-Frame $Ms
}

function Stand-Fighters {
    $top = [int]$script:State.GroundY - $script:SpriteH
    if ($top -lt 6) { $top = 6 }
    $script:State.KJY = $top
    $script:State.HeroY = $top
}

function Hold-Pose([int]$Ms) {
    Present-Fight $Ms
}

# ---------------------------------------------------------------------------
# Scenes
# ---------------------------------------------------------------------------

function Play-Title {
    $frames = 14
    for ($f = 0; $f -lt $frames; $f++) {
        Clear-Canvas
        $art = $script:TitleArt
        $artW = 0
        foreach ($ln in $art) { if ($ln.Length -gt $artW) { $artW = $ln.Length } }
        $ox = [int](($script:CW - $artW) / 2)
        if ($ox -lt 0) { $ox = 0 }
        $oy = [int](($script:CH - 6) / 2)
        if ($oy -lt 1) { $oy = 1 }
        $reveal = [int](($f + 1) / $frames * $artW) + 1
        for ($r = 0; $r -lt $art.Count; $r++) {
            $line = $art[$r]
            $shown = $line
            if ($shown.Length -gt $reveal) { $shown = $shown.Substring(0, $reveal) }
            $fg = 'Title'
            if ($r -eq 1) { $fg = 'Gold' }
            Draw-Text $ox ($oy + $r) $shown $fg
        }
        if ($f -gt 8) {
            $sub = 'a short fight  -  original ASCII'
            Draw-Text ([int](($script:CW - $sub.Length) / 2)) ($oy + 4) $sub 'Dim'
        }
        Show-Canvas
        Wait-Frame 40
    }
    Wait-Frame 400
}

function Play-Faceoff {
    $script:State = New-FightState
    $endKJ = [int]$script:State.KJX
    $endHero = [int]$script:State.HeroX
    $script:State.KJX = -14
    $script:State.HeroX = $script:CW + 2
    $steps = 12
    for ($i = 1; $i -le $steps; $i++) {
        $t = $i / $steps
        $script:State.KJX = [int](-14 + ($endKJ + 14) * $t)
        $script:State.HeroX = [int](($script:CW + 2) + ($endHero - ($script:CW + 2)) * $t)
        if ($i % 2 -eq 0) {
            $script:State.KJPose = 'IdleB'
            $script:State.HeroPose = 'IdleB'
        } else {
            $script:State.KJPose = 'Idle'
            $script:State.HeroPose = 'Idle'
        }
        Present-Fight 40
    }
    $script:State.KJX = $endKJ
    $script:State.HeroX = $endHero
    $script:State.KJPose = 'Idle'
    $script:State.HeroPose = 'Idle'
    Present-Fight 160
}

function Play-Talk {
    if ($null -eq $script:State) { $script:State = New-FightState }
    Show-Talk 'Hero' "I'm The Strongest Hero." 1200
    Show-Talk 'KJ' "I'm KJ." 1000
    Show-Talk 'Hero' 'Show me something real.' 1200
    Show-Talk 'KJ' 'Watch closely.' 1000
    Clear-Speech
    Present-Fight 200
}

function Close-Gap {
    Clear-Speech
    $target = [int]$script:State.KJX + 18
    $from = [int]$script:State.HeroX
    if ($from -le $target) { return }
    for ($i = 1; $i -le 8; $i++) {
        $script:State.HeroX = [int]($from + ($target - $from) * ($i / 8))
        if ($i % 2 -eq 0) { $script:State.HeroPose = 'IdleB' } else { $script:State.HeroPose = 'Idle' }
        Present-Fight 36
    }
    $script:State.HeroX = $target
    $script:State.HeroPose = 'Idle'
    Present-Fight 80
}

function Play-Consecutive {
    if ($null -eq $script:State) { $script:State = New-FightState }
    Close-Gap
    $script:State.HeroPose = 'Wind'
    $script:State.KJPose = 'Idle'
    Show-Callout 'Hero' 'Consecutive Punches!' 1000

    $script:State.HeroPose = 'Wind'
    Hold-Pose 180
    $hitX = [int]$script:State.KJX + 14
    $hitY = [int]$script:State.KJY + 5
    for ($h = 0; $h -lt 8; $h++) {
        if ($h % 2 -eq 0) { $script:State.HeroPose = 'PunchA' } else { $script:State.HeroPose = 'PunchB' }
        $script:State.KJPose = 'Hurt'
        Draw-Fight
        Draw-SpeedLines ([int]$script:State.HeroX) ([int]$script:State.HeroY) -1
        Show-Canvas
        Wait-Frame 36
        Invoke-Flash 'Flash' 28
        Add-Burst $hitX $hitY 5 'Spark'
        Hold-Pose 70
    }
    Invoke-Shake 2 3 30
    $script:State.HeroPose = 'Idle'
    $script:State.KJPose = 'Hurt'
    Hold-Pose 280
    $script:State.KJPose = 'Idle'
    Clear-Speech
    Present-Fight 200
}

function Play-Ravage {
    $script:State.KJPose = 'Crouch'
    $script:State.HeroPose = 'Idle'
    Show-Callout 'KJ' 'Ravage!' 1000

    $script:State.KJPose = 'Crouch'
    Hold-Pose 160
    $script:State.KJPose = 'Gut'
    Draw-Fight
    Draw-SpeedLines ([int]$script:State.KJX + 12) ([int]$script:State.KJY) 1
    Show-Canvas
    Wait-Frame 40
    $script:State.HeroPose = 'Hurt'
    Invoke-Impact ([int]$script:State.HeroX + 2) ([int]$script:State.HeroY + 6)
    Hold-Pose 90

    $script:State.HeroPose = 'Air'
    $script:State.HeroY = [int]$script:State.HeroY - 3
    $script:State.KJPose = 'Idle'
    $script:State.KJX = [Math]::Max(2, [int]$script:State.KJX - 3)
    Hold-Pose 160

    $script:State.KJX = [int]$script:State.KJX + 3
    $script:State.KJPose = 'PunchA'
    Invoke-Impact ([int]$script:State.HeroX + 2) ([int]$script:State.HeroY + 4)
    Hold-Pose 70
    $script:State.KJPose = 'PunchB'
    Add-Burst ([int]$script:State.HeroX + 2) ([int]$script:State.HeroY + 4) 6 'Spark'
    Hold-Pose 70
    for ($i = 0; $i -lt 4; $i++) {
        if ($i % 2 -eq 0) { $script:State.KJPose = 'PunchA' } else { $script:State.KJPose = 'PunchB' }
        Invoke-Flash 'Flash' 24
        Hold-Pose 50
    }
    $script:State.KJPose = 'Upper'
    $script:State.HeroY = [Math]::Max(6, [int]$script:State.HeroY - 2)
    Invoke-Impact ([int]$script:State.HeroX + 3) ([int]$script:State.HeroY + 3)
    Hold-Pose 120

    $script:State.KJPose = 'Spin'
    Hold-Pose 140
    $script:State.KJPose = 'Kick'
    Draw-Fight
    Draw-SpeedLines ([int]$script:State.KJX + 12) ([int]$script:State.KJY) 1
    Show-Canvas
    Wait-Frame 40
    $script:State.HeroX = [Math]::Min($script:CW - 18, [int]$script:State.HeroX + 3)
    Invoke-Impact ([int]$script:State.HeroX + 2) ([int]$script:State.HeroY + 4)
    Invoke-Shake 3 4 28
    Hold-Pose 80

    while ([int]$script:State.HeroY -lt ([int]$script:State.GroundY - $script:SpriteH)) {
        $script:State.HeroY = [int]$script:State.HeroY + 1
        $script:State.HeroPose = 'Air'
        Present-Fight 36
    }
    Stand-Fighters
    $script:State.HeroPose = 'Hurt'
    Add-Dust ([int]$script:State.HeroX + 6) ([int]$script:State.GroundY - 1) 8
    Add-Crack ([int]$script:State.HeroX + 4)
    Invoke-Shake 2 3 30
    Hold-Pose 260
    $script:State.KJPose = 'Idle'
    $script:State.HeroPose = 'Idle'
    Clear-Speech
    Present-Fight 180
}

function Show-DeathWord([int]$Count) {
    $word = 'DEATH'
    $shown = ''
    for ($i = 0; $i -lt $Count -and $i -lt 5; $i++) {
        if ($i -gt 0) { $shown += ' ' }
        $shown += $word[$i]
    }
    $ox = [int](($script:CW - 9) / 2)
    Clear-Rect ($ox - 1) 6 12 1
    Draw-TextForce $ox 6 $shown 'KO'
}

function Play-DeathCounter {
    $script:State.HeroPose = 'Clasp'
    $script:State.KJPose = 'Idle'
    Show-Callout 'Hero' 'Serious Mode!' 1000
    for ($a = 1; $a -le 6; $a++) {
        $script:State.HeroAura = $a
        Add-RingAt ([int]$script:State.HeroX + 8) ([int]$script:State.HeroY + 6) 'White'
        Present-Fight 50
    }
    Invoke-Whiteout 40

    $script:State.HeroPose = 'Counter'
    Show-Callout 'Hero' 'Death Counter.' 1000
    Hold-Pose 200

    $script:State.KJPose = 'Dash'
    $from = [int]$script:State.KJX
    $to = [int]$script:State.HeroX - 17
    for ($i = 1; $i -le 5; $i++) {
        $script:State.KJX = [int]($from + ($to - $from) * ($i / 5))
        Present-Fight 36
    }
    $script:State.KJX = $to

    # Teleport behind the attacker, with a full sprite of space between them.
    if ([int]$script:State.KJX -lt 20) { $script:State.KJX = 20 }
    $script:State.HeroX = [int]$script:State.KJX - 18
    if ([int]$script:State.HeroX -lt 1) {
        $script:State.HeroX = 1
        $script:State.KJX = 19
    }
    $script:State.HeroPose = 'Counter'
    $script:State.KJPose = 'Hurt'
    Invoke-Flash 'Flash' 40
    Hold-Pose 160

    Clear-Speech
    for ($n = 1; $n -le 5; $n++) {
        Clamp-Fighters
        Draw-Fight
        Show-DeathWord $n
        Show-Canvas
        Wait-Frame 120
    }
    Clamp-Fighters
    Draw-Fight
    $mark = 'X'
    if ($script:UseUnicode) { $mark = [string][char]0x6B7B }
    Draw-TextForce ([int](($script:CW - 2) / 2)) 6 $mark 'KO'
    Show-Canvas
    Wait-Frame 240

    # Spare: the fist stops short.
    for ($size = 1; $size -le 4; $size++) {
        Draw-Fight
        $fx = [int](($script:CW - ($size * 2)) / 2)
        Draw-TextForce $fx 8 ('#' * ($size * 2)) 'Impact'
        Show-Canvas
        Wait-Frame 70
    }
    Invoke-Impact ([int]$script:State.KJX + 8) ([int]$script:State.KJY + 5)
    Add-RingAt ([int]($script:CW / 2)) ([int]$script:State.GroundY - 6) 'Impact'
    Hold-Pose 200
    Show-Callout 'Hero' 'Not yet.' 1100

    $script:State.HeroX = $script:CW - 22
    if ([int]$script:State.HeroX -lt ([int]$script:State.KJX + 18)) {
        $script:State.HeroX = [int]$script:State.KJX + 18
    }
    $script:State.KJX = 4
    Stand-Fighters
    $script:State.KJPose = 'Idle'
    $script:State.HeroPose = 'Idle'
    $script:State.HeroAura = 2
    Clear-Speech
    Present-Fight 200
}

function Play-AwakenKJ {
    $script:State.KJPose = 'Awaken'
    Show-Callout 'KJ' '20 Series!' 1000
    for ($a = 1; $a -le 7; $a++) {
        $script:State.Aura = $a
        Add-Burst ([int]$script:State.KJX + 8) ([int]$script:State.KJY + 5) 3 'AuraHot'
        Present-Fight 46
    }
    $script:State.KJPose = 'DropPunch'
    Add-RingAt ([int]$script:State.KJX + 10) ([int]$script:State.KJY + 6) 'AuraHot'
    Invoke-Shake 2 3 28
    Hold-Pose 220
    $script:State.KJPose = 'Awaken'
    Clear-Speech
    Present-Fight 160
}

function Play-Clash {
    $script:State.HeroPose = 'PunchWind'
    $script:State.KJPose = 'DropWind'
    Show-Callout 'Hero' 'Serious Punch!' 1050
    Show-Callout 'KJ' '20-20-20 Dropkick!' 1050
    Clear-Speech

    # Stage 1: both wind up. Startup wind pushes dust out.
    Add-Dust ([int]$script:State.HeroX) ([int]$script:State.GroundY - 1) 6
    Add-Dust ([int]$script:State.KJX + 10) ([int]$script:State.GroundY - 1) 6
    Hold-Pose 220

    # Stage 2: KJ rushes and lands the black-flash punch, then the clash takes the kick.
    $script:State.KJPose = 'Dash'
    $from = [int]$script:State.KJX
    $mid = [int](($script:CW - 16) / 2)
    for ($i = 1; $i -le 6; $i++) {
        $script:State.KJX = [int]($from + (($mid - 8) - $from) * ($i / 6))
        Draw-Fight
        Draw-SpeedLines ([int]$script:State.KJX + 12) ([int]$script:State.KJY) 1
        Show-Canvas
        Wait-Frame 32
    }
    $script:State.KJPose = 'DropPunch'
    Invoke-Flash 'Flash' 30
    Add-Burst ($mid) ([int]$script:State.KJY + 5) 8 'Spark'
    Hold-Pose 80

    # Stage 3: flying kick meets the serious punch.
    $script:State.KJPose = 'DropKick'
    $script:State.HeroPose = 'PunchOut'
    $script:State.HeroX = $mid + 2
    $script:State.KJX = $mid - 14
    Draw-Fight
    Draw-SpeedLines $mid ([int]$script:State.KJY) 1
    Show-Canvas
    Wait-Frame 90

    $cx = [int]($script:CW / 2)
    $cy = [int]$script:State.GroundY - 7
    for ($p = 0; $p -lt 8; $p++) {
        Add-RingAt $cx $cy 'White'
        Add-RingAt $cx $cy 'AuraHot'
        Add-Debris $cx ([int]$script:State.GroundY - 1) 3
        Invoke-Shake 2 1 40
        Hold-Pose 70
    }
    Invoke-Whiteout 80
    Invoke-Shake 3 6 28
    $script:State.SkyClear = $true
    Add-Crack ($cx - 4)
    Add-Crack ($cx + 2)
    Add-Debris $cx ([int]$script:State.GroundY - 1) 10
    Invoke-Whiteout 50

    $script:State.Smoke = 4
    $script:State.KJX = 4
    $script:State.HeroX = $script:CW - 22
    Stand-Fighters
    $script:State.KJPose = 'Tired'
    $script:State.HeroPose = 'Tired'
    for ($s = 4; $s -ge 1; $s--) {
        $script:State.Smoke = $s
        Present-Fight 100
    }
    $script:State.Smoke = 0
    $script:State.Aura = 0
    $script:State.HeroAura = 0
    Clear-Speech
    Present-Fight 200
}

function Play-Draw {
    $script:State.KJPose = 'Tired'
    $script:State.HeroPose = 'Tired'
    Show-Talk 'Hero' 'Not bad.' 1100
    Show-Talk 'KJ' 'Next time.' 1200
    Show-Talk 'Hero' 'Next time.' 1200
    Clear-Speech

    $card = @(
        ' ____  ____      _    _    _ ',
        '|  _ \|  _ \    / \  | |  | |',
        '| | | | |_) |  / _ \ | |/\| |',
        '| |_| |  _ <  / ___ \|  /\  |',
        '|____/|_| \_\/_/   \_\/  \/ '
    )
    for ($i = 0; $i -lt 10; $i++) {
        Draw-Fight
        $aw = $card[0].Length
        $ox = [int](($script:CW - $aw) / 2)
        $oy = 6
        $fighterTop = [int]$script:State.KJY
        if (($oy + 6) -ge $fighterTop) {
            Clear-Rect 0 5 $script:CW 3
            $fg = 'Gold'
            if ($i % 2 -eq 0) { $fg = 'White' }
            Draw-TextForce ([int](($script:CW - 4) / 2)) 6 'DRAW' $fg
            Show-Canvas
            Wait-Frame 90
            continue
        }
        Clear-Rect 0 $oy $script:CW 7
        $fg = 'Gold'
        if ($i % 2 -eq 0) { $fg = 'White' }
        for ($r = 0; $r -lt $card.Count; $r++) {
            Draw-TextForce $ox ($oy + $r) $card[$r] $fg
        }
        $sub = 'DRAW'
        Draw-TextForce ([int](($script:CW - $sub.Length) / 2)) ($oy + 6) $sub 'Suit'
        Show-Canvas
        Wait-Frame 90
    }
    Wait-Frame 600
}

function Play-Scene([string]$Name) {
    $size = Get-TermSize
    Initialize-Canvas $size.W $size.H
    $script:ShakeX = 0
    $script:ShakeY = 0
    $script:FlashTint = $null
    $script:State = $null

    switch ($Name) {
        'Intro' {
            Play-Title
            Play-Faceoff
            Play-Talk
        }
        'Combo' {
            Play-Faceoff
            Play-Talk
            Play-Consecutive
            Play-Ravage
            Play-DeathCounter
        }
        'Ultimate' {
            Play-Faceoff
            Play-Talk
            Play-AwakenKJ
            Play-Clash
            Play-Draw
        }
        default {
            Play-Title
            Play-Faceoff
            Play-Talk
            Play-Consecutive
            Play-Ravage
            Play-DeathCounter
            Play-AwakenKJ
            Play-Clash
            Play-Draw
        }
    }
}


function Show-TooSmall([int]$W, [int]$H) {
    $msg = "Need at least 72x22  (now ${W}x${H}). Resize and run again."
    if ($script:UseAnsi) {
        Write-Raw ($script:Esc + '[2J' + $script:Esc + '[H')
    }
    Write-Host $msg
}

function Show-NeedTerminal {
    Write-Host ''
    Write-Host 'Terminal Battlegrounds needs a real console window, not a redirected pipe.'
    Write-Host 'Windows PowerShell:  powershell -ExecutionPolicy Bypass -File .\terminal-battlegrounds.ps1'
    Write-Host 'PowerShell 7:        pwsh -File ./terminal-battlegrounds.ps1'
    Write-Host ''
}

function Get-DiagText {
    $size = Get-TermSize
    $lines = @(
        ('PSVersion: {0}' -f $PSVersionTable.PSVersion),
        ('Host: {0}' -f $Host.Name),
        ('OS: {0}' -f $env:OS),
        ('Window: {0}x{1}' -f $size.W, $size.H),
        ('Ansi: {0}' -f $script:UseAnsi),
        ('VT: {0}' -f $script:VtDetail),
        ('AltScreen: {0}' -f $script:AltScreen)
    )
    try { $lines += ('ConsoleWindow: {0}x{1}' -f [Console]::WindowWidth, [Console]::WindowHeight) } catch { }
    try { $lines += ('ConsoleBuffer: {0}x{1}' -f [Console]::BufferWidth, [Console]::BufferHeight) } catch { }
    try { $lines += ('Redirected: {0}' -f [Console]::IsOutputRedirected) } catch { }
    return ($lines -join [Environment]::NewLine)
}

function Write-VisibleError([string]$Message, $ErrorRecord) {
    Restore-Terminal
    Write-Host ''
    Write-Host 'Terminal Battlegrounds failed:'
    Write-Host $Message
    if ($ErrorRecord) {
        try { Write-Host $ErrorRecord.ScriptStackTrace } catch { }
        try { Write-Host ('At: {0}' -f $ErrorRecord.InvocationInfo.PositionMessage) } catch { }
    }
    if ($Diagnose) {
        Write-Host ''
        Write-Host (Get-DiagText)
        if ($script:DiagLog) {
            Write-Host ('Diagnose log: {0}' -f $script:DiagLog)
        }
    } else {
        Write-Host 'Re-run with -Diagnose for host and console details.'
    }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$redirected = $false
try { $redirected = [Console]::IsOutputRedirected } catch { $redirected = $false }
if ($redirected -and $Width -le 0) {
    Show-NeedTerminal
    exit 0
}

$size = Get-TermSize
if ($size.W -lt 72 -or $size.H -lt 22) {
    Show-TooSmall $size.W $size.H
    exit 1
}

$script:Palette = $null
$exitCode = 0
if ($Diagnose) {
    try {
        $script:DiagLog = Join-Path ([System.IO.Path]::GetTempPath()) 'terminal-battlegrounds-diagnose.log'
        Set-Content -LiteralPath $script:DiagLog -Value 'Terminal Battlegrounds diagnose' -Encoding ASCII
    } catch {
        $script:DiagLog = $null
    }
    Write-Host (Get-DiagText)
}

try {
    Initialize-Terminal
    $script:Palette = New-Palette
    do {
        Play-Scene $Scene
        if ($Loop -and -not $script:Abort) {
            Wait-Frame 700
        }
    } while ($Loop -and -not $script:Abort)
} catch [System.OperationCanceledException] {
    $exitCode = 0
    Write-Diag 'stopped by user'
} catch {
    $exitCode = 1
    $script:LastError = $_
    Write-Diag ('error: ' + $_.Exception.Message)
} finally {
    Restore-Terminal
}

if ($script:LastError) {
    Write-VisibleError $script:LastError.Exception.Message $script:LastError
}

if ($Diagnose -and -not $script:LastError) {
    Write-Host 'Diagnose: animation finished.'
    if ($script:DiagLog) { Write-Host ('Diagnose log: {0}' -f $script:DiagLog) }
}

if ($exitCode -ne 0) { exit $exitCode }
