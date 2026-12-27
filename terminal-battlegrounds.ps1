#Requires -Version 5.1
<#
.SYNOPSIS
    Terminal Battlegrounds - a KJ-inspired ASCII fight in your terminal.

.DESCRIPTION
    A fan-made homage fight scene: face-off, dash, punch combo, launcher,
    20 Series awakening, Collateral Ruin, and a KO. Original ASCII art only.
    Not affiliated with Roblox or The Strongest Battlegrounds.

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
    # conhost wraps when a write fills the last column, which scrolls the frame away.
    if ((Test-WindowsHost) -and $Width -le 0 -and $w -gt 1) { $w = $w - 1 }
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
            Banner = ''; Shadow = ''
        }
        return $plain
    }
    return @{
        Reset   = $e + '[0m'
        Dim     = $e + '[38;5;245m'
        Title   = $e + '[38;5;51m'
        KJ      = $e + '[38;5;220m'
        KJDark  = $e + '[38;5;178m'
        Cape    = $e + '[38;5;255m'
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
        $srcY = $row - $shakeY
        if ($script:UseAnsi) {
            [void]$sb.Append($e + '[' + ($row + 1) + ';1H')
        }

        $last = ''
        for ($col = 0; $col -lt $script:CW; $col++) {
            $srcX = $col - $shakeX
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
            HBar   = [string][char]0x2588
            HEmpty = [string][char]0x2591
            Ground = [string][char]0x2580
            Spark  = '*'
            Star   = '+'
        }
    }
    return @{
        HBar   = '#'
        HEmpty = '-'
        Ground = '='
        Spark  = '*'
        Star   = '+'
    }
}

$script:KJ = @{
    Idle = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |\    ',
        '  ~  |  | \   ',
        '     |  |     ',
        '    _|  |_    '
    )
    IdleBob = @(
        '              ',
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |\    ',
        '     |  |     ',
        '    _|  |_    '
    )
    Dash = @(
        '    ____      ',
        '   /    \     ',
        '  | o  o |    ',
        '  |  --  |    ',
        '   \____/     ',
        '  ~/|  |\     ',
        ' ~  |  | \__  ',
        '    |  |      ',
        '   _|  |_     '
    )
    Punch1 = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |\___ ',
        '  ~  |  |     ',
        '     |  |     ',
        '    _|  |_    '
    )
    Punch2 = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '  _~/|  |     ',
        ' /   |  |\___ ',
        '     |  |     ',
        '    _|  |_    '
    )
    Punch3 = @(
        '     ____     ',
        '    /    \    ',
        '   | -  - |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |\    ',
        '  ~  |  | === ',
        '     |  |     ',
        '    _|  |_    '
    )
    Upper = @(
        '     ____  /  ',
        '    /    \/   ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |     ',
        '  ~  |  |     ',
        '     |  |     ',
        '    _|  |_    '
    )
    Stance = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '  /  |  |  \  ',
        ' |   |  |   | ',
        '     |  |     ',
        '    _|  |_    '
    )
    Thrust = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |     ',
        '  ~  |  |==== ',
        '     |  |==== ',
        '    _|  |_    '
    )
    Win = @(
        '     ____     ',
        '    /    \    ',
        '   | ^  ^ |   ',
        '   |  --  |   ',
        '    \____/    ',
        '  \  |  |  /  ',
        '   \ |  | /   ',
        '     |  |     ',
        '    _|  |_    '
    )
}

$script:Foe = @{
    Idle = @(
        '   ______   ',
        '  /      \  ',
        ' |  o  o  | ',
        ' |   --   | ',
        '  \______/  ',
        '  /|    |\  ',
        ' / |    | \ ',
        '   |    |   ',
        '  _|    |_  '
    )
    IdleBob = @(
        '            ',
        '   ______   ',
        '  /      \  ',
        ' |  o  o  | ',
        ' |   --   | ',
        '  \______/  ',
        '  /|    |\  ',
        '   |    |   ',
        '  _|    |_  '
    )
    Hurt = @(
        '   ______   ',
        '  /      \  ',
        ' |  x  x  | ',
        ' |   ~~   | ',
        '  \______/  ',
        '   |    |   ',
        '  /|    |\  ',
        '   |    |   ',
        '  _|    |_  '
    )
    Guard = @(
        '   ______   ',
        '  /      \  ',
        ' |  o  o  | ',
        ' |   --   | ',
        '  \______/  ',
        ' /||    ||\ ',
        '   |    |   ',
        '   |    |   ',
        '  _|    |_  '
    )
    Air = @(
        '  \______/  ',
        '   |x  x|   ',
        '   | ~~ |   ',
        '  /|    |\  ',
        '    |  |    ',
        '   /    \   ',
        '            ',
        '            ',
        '            '
    )
    Launch = @(
        '            ',
        '  \______/  ',
        '   |o  o|   ',
        '   | -- |   ',
        '  /|    |\  ',
        '    |  |    ',
        '   /    \   ',
        '            ',
        '            '
    )
    Down = @(
        '            ',
        '            ',
        '            ',
        '            ',
        '            ',
        '  ______    ',
        ' / x  x \__ ',
        ' \______/   ',
        '            '
    )
}

$script:TitleArt = @(
    '              _____ _____ ____  __  __ ___ _   _    _    _                   ',
    '             |_   _| ____|  _ \|  \/  |_ _| \ | |  / \  | |                  ',
    '               | | |  _| | |_) | |\/| || ||  \| | / _ \ | |                  ',
    '               | | | |___|  _ <| |  | || || |\  |/ ___ \| |___               ',
    '               |_| |_____|_| \_\_|  |_|___|_| \_/_/   \_\_____|              ',
    ' ____   _  _____ _____ _     _____ ____ ____   ___  _   _ _   _ ____  ____   ',
    '| __ ) / \|_   _|_   _| |   | ____/ ___|  _ \ / _ \| | | | \ | |  _ \/ ___|  ',
    '|  _ \/ _ \ | |   | | | |   |  _|| |  _| |_) | | | | | | |  \| | | | \___ \  ',
    '| |_) / ___ \| |   | | | |___| |__| |_| |  _ <| |_| | |_| | |\  | |_| |___) | ',
    '|____/_/   \_\_|   |_| |_____|_____\____|_| \_\\___/ \___/|_| \_|____/|____/  '
)

$script:TitleSmall = @(
    'TERMINAL BATTLEGROUNDS',
    '     KJ  vs  RAZE     '
)

$script:KOArt = @(
    ' _  __   ___  ',
    '| |/ /  / _ \ ',
    '| '' /  | | | |',
    '| . \  | |_| |',
    '|_|\_\  \___/ '
)

$script:KOBig = @(
    '##    ##   #######  ',
    '##   ##   ##     ## ',
    '##  ##    ##     ## ',
    '#####     ##     ## ',
    '##  ##    ##     ## ',
    '##   ##   ##     ## ',
    '##    ##   #######  '
)

# ---------------------------------------------------------------------------
# Fight state
# ---------------------------------------------------------------------------

$script:State = $null

function New-FightState {
    $ground = $script:CH - 4
    $kjH = 9
    $kjY = $ground - $kjH
    if ($kjY -lt 4) { $kjY = 4 }
    $left = 4
    $right = $script:CW - 18
    if ($right -lt 28) { $right = 28 }
    return @{
        GroundY   = $ground
        KJX       = $left
        KJY       = $kjY
        FoeX      = $right
        FoeY      = $kjY
        KJPose    = 'Idle'
        FoePose   = 'Idle'
        KJHP      = 100.0
        FoeHP     = 100.0
        KJHPShow  = 100.0
        FoeHPShow = 100.0
        Combo     = 0
        Banner    = ''
        BannerFg  = 'Banner'
        Status    = ''
        Particles = New-Object System.Collections.ArrayList
        ShowHud   = $true
        DimStage  = $false
        Aura      = 0
        Rings     = New-Object System.Collections.ArrayList
    }
}

function Get-KJSprite {
    $pose = $script:State.KJPose
    if ($script:KJ.ContainsKey($pose)) { return $script:KJ[$pose] }
    return $script:KJ['Idle']
}

function Get-FoeSprite {
    $pose = $script:State.FoePose
    if ($script:Foe.ContainsKey($pose)) { return $script:Foe[$pose] }
    return $script:Foe['Idle']
}

function Add-Particle([int]$X, [int]$Y, [int]$VX, [int]$VY, [int]$Life, [string]$Ch, [string]$Fg) {
    [void]$script:State.Particles.Add(@{
        X = $X; Y = $Y; VX = $VX; VY = $VY; Life = $Life; Ch = $Ch; Fg = $Fg
    })
}

function Add-Burst([int]$X, [int]$Y, [int]$Count, [string]$Fg) {
    $glyphs = @('*', '+', '''', '.', 'x', '`')
    for ($i = 0; $i -lt $Count; $i++) {
        $vx = Get-Random -Minimum -3 -Maximum 4
        $vy = Get-Random -Minimum -2 -Maximum 3
        $life = Get-Random -Minimum 3 -Maximum 8
        $ch = $glyphs[(Get-Random -Minimum 0 -Maximum $glyphs.Count)]
        Add-Particle $X $Y $vx $vy $life $ch $Fg
    }
}

function Step-Particles {
    $alive = New-Object System.Collections.ArrayList
    foreach ($p in $script:State.Particles) {
        $p.X = [int]$p.X + [int]$p.VX
        $p.Y = [int]$p.Y + [int]$p.VY
        $p.Life = [int]$p.Life - 1
        if ([int]$p.VY -lt 2) { $p.VY = [int]$p.VY + 1 }
        if ([int]$p.Life -gt 0) { [void]$alive.Add($p) }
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
    $steps = [Math]::Max(12, $R * 6)
    for ($i = 0; $i -lt $steps; $i++) {
        $ang = (2.0 * [Math]::PI * $i) / $steps
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $R * 1.6)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $R * 0.7)
        $ch = '.'
        if ($i % 3 -eq 0) { $ch = '*' }
        Plot $x $y $ch $Fg
    }
}

function Get-HPColor([double]$Hp) {
    if ($Hp -le 25) { return 'HPLow' }
    if ($Hp -le 55) { return 'HPMid' }
    return 'HP'
}

function Draw-HealthBar([int]$X, [int]$Y, [int]$BarW, [double]$Hp, [string]$Label, [switch]$RightAlign) {
    $g = Get-Glyphs
    if ($BarW -lt 6) { $BarW = 6 }
    $filled = [int][Math]::Round(($Hp / 100.0) * $BarW)
    if ($filled -lt 0) { $filled = 0 }
    if ($filled -gt $BarW) { $filled = $BarW }
    $hpColor = Get-HPColor $Hp
    $pct = '{0,3}%' -f [int][Math]::Round($Hp)

    if ($RightAlign) {
        Draw-Text $X $Y $pct 'UI'
        $bx = $X + 5
        for ($i = 0; $i -lt $BarW; $i++) {
            $idx = $BarW - 1 - $i
            if ($i -lt $filled) {
                Plot ($bx + $idx) $Y $g.HBar $hpColor
            } else {
                Plot ($bx + $idx) $Y $g.HEmpty 'HPBack'
            }
        }
        Draw-Text ($bx + $BarW + 1) $Y $Label 'Foe'
    } else {
        Draw-Text $X $Y $Label 'Gold'
        $bx = $X + $Label.Length + 1
        for ($i = 0; $i -lt $BarW; $i++) {
            if ($i -lt $filled) {
                Plot ($bx + $i) $Y $g.HBar $hpColor
            } else {
                Plot ($bx + $i) $Y $g.HEmpty 'HPBack'
            }
        }
        Draw-Text ($bx + $BarW + 1) $Y $pct 'UI'
    }
}

function Draw-Hud {
    if (-not $script:State.ShowHud) { return }
    $title = ' TERMINAL BATTLEGROUNDS '
    $tx = [int](($script:CW - $title.Length) / 2)
    Draw-Text $tx 0 $title 'Title'

    $barW = [int](($script:CW - 28) / 2)
    if ($barW -gt 22) { $barW = 22 }
    if ($barW -lt 8) { $barW = 8 }

    Draw-HealthBar 1 1 $barW $script:State.KJHPShow 'KJ'
    $foeLabel = 'RAZE'
    $rightBarX = $script:CW - $barW - $foeLabel.Length - 7
    if ($rightBarX -lt ($barW + 12)) { $rightBarX = $barW + 12 }
    Draw-HealthBar $rightBarX 1 $barW $script:State.FoeHPShow $foeLabel -RightAlign

    $vs = 'VS'
    Draw-Text ([int](($script:CW - 2) / 2)) 1 $vs 'White'

    if ($script:State.Combo -gt 1) {
        $comboText = ('{0} HIT COMBO' -f $script:State.Combo)
        Draw-Text 2 ($script:CH - 2) $comboText 'Combo'
    }
    if ($script:State.Status) {
        $st = [string]$script:State.Status
        Draw-Text ([int](($script:CW - $st.Length) / 2)) ($script:CH - 2) $st 'UI'
    }
    $hint = 'Ctrl+C / Q quit'
    Draw-Text ($script:CW - $hint.Length - 1) ($script:CH - 1) $hint 'Dim'

    if ($script:State.Banner) {
        $b = [string]$script:State.Banner
        $bx = [int](($script:CW - $b.Length) / 2)
        Clear-Rect ($bx - 1) 3 ($b.Length + 2) 1
        Draw-TextForce $bx 3 $b $script:State.BannerFg
    }
}

function Draw-Aura {
    $level = [int]$script:State.Aura
    if ($level -le 0) { return }
    $cx = [int]$script:State.KJX + 6
    $cy = [int]$script:State.KJY + 4
    $marks = @(':', '.', '*', '+', '''')
    $count = 8 + ($level * 6)
    for ($i = 0; $i -lt $count; $i++) {
        $ang = (Get-Random -Minimum 0 -Maximum 628) / 100.0
        $rad = 3 + (Get-Random -Minimum 0 -Maximum (2 + $level))
        $x = [int][Math]::Round($cx + [Math]::Cos($ang) * $rad * 1.5)
        $y = [int][Math]::Round($cy + [Math]::Sin($ang) * $rad * 0.8)
        $fg = 'Aura'
        if ($i % 2 -eq 0) { $fg = 'AuraHot' }
        Plot $x $y $marks[$i % $marks.Count] $fg
    }
}

function Draw-Backdrop {
    $gy = [int]$script:State.GroundY
    $skyTop = 5
    $skyBot = $gy - 8
    if ($skyBot -le $skyTop) { return }

    # Sparse night sky
    $stars = @(
        @(6, 6), @(18, 8), @(27, 5), @(41, 7), @(55, 6), @(68, 8), @(79, 5), @(90, 7),
        @(12, 10), @(33, 11), @(48, 9), @(62, 11), @(74, 10), @(86, 12)
    )
    foreach ($s in $stars) {
        $sx = [int]$s[0]
        $sy = [int]$s[1]
        if ($sx -lt $script:CW -and $sy -lt $skyBot) {
            Plot $sx $sy '.' 'UI'
        }
    }

    # Moon
    $mx = $script:CW - 12
    $my = 6
    if ($my + 2 -lt $skyBot) {
        Clear-Rect ($mx - 1) $my 6 3
        Draw-TextForce $mx $my '.--.' 'UI'
        Draw-TextForce ($mx - 1) ($my + 1) '(    )' 'White'
        Draw-TextForce $mx ($my + 2) '''--''' 'UI'
    }

    # Distant skyline sitting above the fighters
    $skylineY = $gy - 12
    if ($skylineY -gt ($skyTop + 2)) {
        $sky = '      /\        /\      ____/\        /\    '
        $x = 2
        while ($x -lt ($script:CW - 2)) {
            Draw-Text $x $skylineY $sky 'Shadow'
            Draw-Text $x ($skylineY + 1) '_____/  \______/  \______/  \______/  \___' 'Shadow'
            $x += 42
        }
    }
}

function Draw-Ground {
    $g = Get-Glyphs
    $gy = [int]$script:State.GroundY
    for ($x = 0; $x -lt $script:CW; $x++) {
        PlotForce $x $gy $g.Ground 'Ground'
    }
}

function Clamp-Fighters {
    $maxX = $script:CW - 15
    if ($maxX -lt 8) { $maxX = 8 }
    # Allow off-stage during the walk-in, but keep airborne bodies readable.
    if ($script:State.FoePose -eq 'Air' -or $script:State.FoePose -eq 'Launch' -or $script:State.FoePose -eq 'Down') {
        if ([int]$script:State.FoeX -gt $maxX) { $script:State.FoeX = $maxX }
        if ([int]$script:State.FoeX -lt 1) { $script:State.FoeX = 1 }
        if ([int]$script:State.FoeY -lt 4) { $script:State.FoeY = 4 }
    }
    if ([int]$script:State.KJX -gt ($script:CW - 16)) { $script:State.KJX = $script:CW - 16 }
}

function Draw-Fight {
    Clear-Canvas
    Draw-Backdrop
    Draw-Aura

    foreach ($r in $script:State.Rings) {
        $fg = 'AuraHot'
        if ([int]$r.Life -lt 3) { $fg = 'Aura' }
        Draw-Ring ([int]$r.X) ([int]$r.Y) ([int]$r.R) $fg
    }

    foreach ($p in $script:State.Particles) {
        Plot ([int]$p.X) ([int]$p.Y) $p.Ch $p.Fg
    }

    $kjFg = 'KJ'
    if ([int]$script:State.Aura -gt 0) { $kjFg = 'AuraHot' }
    Draw-Sprite ([int]$script:State.KJX) ([int]$script:State.KJY) (Get-KJSprite) $kjFg

    $foeFg = 'Foe'
    if ($script:State.FoePose -eq 'Hurt' -or $script:State.FoePose -eq 'Air' -or $script:State.FoePose -eq 'Down') {
        $foeFg = 'FoeHurt'
    }
    Draw-Sprite ([int]$script:State.FoeX) ([int]$script:State.FoeY) (Get-FoeSprite) $foeFg

    Draw-Ground
    Draw-Hud
    Show-Canvas
}

function Tick-HP {
    $script:State.KJHPShow += ($script:State.KJHP - $script:State.KJHPShow) * 0.35
    $script:State.FoeHPShow += ($script:State.FoeHP - $script:State.FoeHPShow) * 0.35
    if ([Math]::Abs($script:State.KJHPShow - $script:State.KJHP) -lt 0.4) {
        $script:State.KJHPShow = $script:State.KJHP
    }
    if ([Math]::Abs($script:State.FoeHPShow - $script:State.FoeHP) -lt 0.4) {
        $script:State.FoeHPShow = $script:State.FoeHP
    }
}

function Present-Fight([int]$Ms) {
    Tick-HP
    Step-Particles
    Clamp-Fighters
    Draw-Fight
    Wait-Frame $Ms
}

function Invoke-Shake([int]$Intensity, [int]$Frames, [int]$Ms) {
    for ($i = 0; $i -lt $Frames; $i++) {
        $script:ShakeX = Get-Random -Minimum (-$Intensity) -Maximum ($Intensity + 1)
        $script:ShakeY = Get-Random -Minimum (-[Math]::Max(1, [int]($Intensity / 2))) -Maximum ([Math]::Max(1, [int]($Intensity / 2)) + 1)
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

function Invoke-Whiteout([int]$Ms) {
    $ch = [char]'#'
    if ($script:UseUnicode) { $ch = [char]0x2588 }
    Fill-Canvas $ch 'Flash'
    Show-Canvas
    Wait-Frame $Ms
}

# ---------------------------------------------------------------------------
# Scenes
# ---------------------------------------------------------------------------

function Play-Title {
    $frames = 18
    for ($f = 0; $f -lt $frames; $f++) {
        Clear-Canvas
        $art = $script:TitleArt
        $artW = 0
        foreach ($ln in $art) { if ($ln.Length -gt $artW) { $artW = $ln.Length } }
        if ($script:Compact -or $script:CW -lt 80) {
            $art = $script:TitleSmall
            $artW = 24
        }
        $ox = [int](($script:CW - $artW) / 2)
        if ($ox -lt 0) { $ox = 0 }
        $oy = [int](($script:CH - $art.Count - 6) / 2)
        if ($oy -lt 1) { $oy = 1 }

        $reveal = [int](($f + 1) / $frames * $artW) + 2
        for ($r = 0; $r -lt $art.Count; $r++) {
            $line = $art[$r]
            $shown = $line
            if ($shown.Length -gt $reveal) { $shown = $shown.Substring(0, $reveal) }
            $fg = 'Title'
            if ($r -ge 5) { $fg = 'Gold' }
            Draw-Text $ox ($oy + $r) $shown $fg
        }

        if ($f -gt 10) {
            $sub = 'a KJ-inspired terminal fight'
            Draw-Text ([int](($script:CW - $sub.Length) / 2)) ($oy + $art.Count + 2) $sub 'UI'
            $sub2 = 'fan-made homage  -  original ASCII'
            Draw-Text ([int](($script:CW - $sub2.Length) / 2)) ($oy + $art.Count + 3) $sub2 'Dim'
        }
        Show-Canvas
        Wait-Frame 45
    }
    Wait-Frame 900
}

function Play-Faceoff {
    $script:State = New-FightState
    $script:State.ShowHud = $true
    $script:State.Banner = ''
    $startKJ = -12
    $startFoe = $script:CW + 2
    $endKJ = [int]$script:State.KJX
    $endFoe = [int]$script:State.FoeX
    $script:State.KJX = $startKJ
    $script:State.FoeX = $startFoe

    $steps = 14
    for ($i = 1; $i -le $steps; $i++) {
        $t = $i / $steps
        $script:State.KJX = [int]($startKJ + ($endKJ - $startKJ) * $t)
        $script:State.FoeX = [int]($startFoe + ($endFoe - $startFoe) * $t)
        if ($i % 2 -eq 0) {
            $script:State.KJPose = 'IdleBob'
            $script:State.FoePose = 'IdleBob'
        } else {
            $script:State.KJPose = 'Idle'
            $script:State.FoePose = 'Idle'
        }
        Present-Fight 40
    }

    $script:State.KJX = $endKJ
    $script:State.FoeX = $endFoe
    for ($i = 0; $i -lt 10; $i++) {
        if ($i % 2 -eq 0) {
            $script:State.KJPose = 'Idle'
            $script:State.FoePose = 'Guard'
        } else {
            $script:State.KJPose = 'IdleBob'
            $script:State.FoePose = 'Idle'
        }
        $script:State.Banner = 'ROUND 1'
        $script:State.BannerFg = 'White'
        Present-Fight 70
    }

    $script:State.Banner = 'FIGHT!'
    $script:State.BannerFg = 'Impact'
    Invoke-Flash 'Flash' 50
    Present-Fight 280
    $script:State.Banner = ''
}

function Play-Dash {
    $script:State.Status = 'DASH'
    $from = [int]$script:State.KJX
    $to = [int]$script:State.FoeX - 15
    if ($to -lt ($from + 4)) { $to = $from + 8 }
    $steps = 8
    $script:State.KJPose = 'Dash'
    for ($i = 1; $i -le $steps; $i++) {
        $prev = [int]$script:State.KJX
        $script:State.KJX = [int]($from + ($to - $from) * ($i / $steps))
        Add-Particle $prev ([int]$script:State.KJY + 6) -1 0 4 '.' 'Dust'
        Add-Particle ($prev + 2) ([int]$script:State.GroundY - 1) -2 0 3 ',' 'Dust'
        # afterimage
        Draw-Fight
        Draw-Sprite $prev ([int]$script:State.KJY) $script:KJ['Dash'] 'KJDark'
        Show-Canvas
        Wait-Frame 28
        Step-Particles
        Tick-HP
    }
    $script:State.KJX = $to
    $script:State.Status = ''
    Present-Fight 40
}

function Play-Combo {
    if ($null -eq $script:State) {
        $script:State = New-FightState
        $script:State.KJX = [int]$script:State.FoeX - 15
    }
    $script:State.Status = 'WEAK SEASONS'
    $poses = @('Punch1', 'Punch2', 'Punch3', 'Punch1', 'Punch2', 'Punch1', 'Punch3', 'Punch2')
    $dmgs = @(6, 6, 7, 6, 7, 6, 8, 10)
    for ($h = 0; $h -lt $poses.Count; $h++) {
        $script:State.KJPose = $poses[$h]
        $script:State.FoePose = 'Hurt'
        $script:State.Combo = $h + 1
        $hitX = [int]$script:State.KJX + 13
        $hitY = [int]$script:State.KJY + 4
        Add-Burst $hitX $hitY 10 'Spark'
        Add-Burst $hitX $hitY 5 'Impact'
        $script:State.FoeHP = [Math]::Max(28.0, $script:State.FoeHP - $dmgs[$h])
        $script:State.FoeX = [int]$script:State.FoeX + 1
        if ($h % 2 -eq 0) { Invoke-Flash 'Flash' 28 }
        Present-Fight 55
        $script:State.FoePose = 'Guard'
        $script:State.KJPose = 'Idle'
        Present-Fight 35
        $script:State.FoeX = [int]$script:State.FoeX - 1
    }
    $script:State.Status = ''
    $script:State.KJPose = 'Stance'
    $script:State.FoePose = 'Hurt'
    Present-Fight 180
}

function Play-Launcher {
    $script:State.Status = 'LAUNCHER'
    $script:State.KJPose = 'Upper'
    $script:State.FoePose = 'Hurt'
    $hitX = [int]$script:State.FoeX + 4
    $hitY = [int]$script:State.FoeY + 3
    Add-Burst $hitX $hitY 14 'Spark'
    $script:State.FoeHP = [Math]::Max(18.0, $script:State.FoeHP - 12)
    Invoke-Flash 'Gold' 40
    Invoke-Shake 2 4 30

    $baseY = [int]$script:State.FoeY
    $script:State.FoePose = 'Launch'
    for ($i = 1; $i -le 7; $i++) {
        $script:State.FoeY = $baseY - $i
        $script:State.FoeX = [int]$script:State.FoeX + 1
        Add-Particle $hitX ($baseY + 4 - $i) 0 -1 4 '*' 'Spark'
        Present-Fight 40
    }
    $script:State.KJPose = 'Stance'
    $script:State.Status = ''
    Present-Fight 120
}

function Play-Ultimate {
    if ($null -eq $script:State) {
        $script:State = New-FightState
        $script:State.KJX = [int]$script:State.FoeX - 15
        $script:State.FoeY = [int]$script:State.FoeY - 5
        $script:State.FoePose = 'Air'
        $script:State.FoeHP = 22
        $script:State.FoeHPShow = 22
        $script:State.Combo = 8
    }

    $script:State.Banner = '20 SERIES'
    $script:State.BannerFg = 'AuraHot'
    $script:State.Status = 'AWAKENING'
    $script:State.KJPose = 'Stance'
    for ($a = 1; $a -le 8; $a++) {
        $script:State.Aura = $a
        Add-Burst ([int]$script:State.KJX + 6) ([int]$script:State.KJY + 4) 4 'AuraHot'
        Present-Fight 50
    }
    Invoke-Whiteout 60
    Invoke-Shake 2 5 28
    $script:State.Banner = 'TWENTY SERIES'
    $script:State.Status = 'BARRAGE'
    Present-Fight 220

    $poses = @('Punch1', 'Punch2', 'Punch3', 'Punch1', 'Punch2')
    for ($h = 0; $h -lt 16; $h++) {
        $script:State.KJPose = $poses[$h % $poses.Count]
        $script:State.FoePose = 'Air'
        $script:State.Combo = 9 + $h
        $script:State.FoeX = [int]$script:State.FoeX + ((Get-Random -Minimum -1 -Maximum 2))
        $script:State.FoeY = [int]$script:State.FoeY + ((Get-Random -Minimum -1 -Maximum 2))
        $minY = 5
        $maxY = [int]$script:State.GroundY - 10
        if ($script:State.FoeY -lt $minY) { $script:State.FoeY = $minY }
        if ($script:State.FoeY -gt $maxY) { $script:State.FoeY = $maxY }
        $hitX = [int]$script:State.FoeX + 5
        $hitY = [int]$script:State.FoeY + 2
        Add-Burst $hitX $hitY 8 'Spark'
        Add-Particle $hitX $hitY 0 0 2 '#' 'White'
        $script:State.FoeHP = [Math]::Max(4.0, $script:State.FoeHP - 1.1)
        if ($h % 3 -eq 0) { Invoke-Flash 'Flash' 18 }
        Present-Fight 32
    }

    $script:State.Banner = 'COLLATERAL RUIN'
    $script:State.BannerFg = 'Impact'
    $script:State.Status = ''
    $script:State.KJPose = 'Stance'
    Present-Fight 200
    $script:State.KJPose = 'Thrust'
    $cx = [int]$script:State.KJX + 8
    $cy = [int]$script:State.KJY + 4
    for ($r = 1; $r -le 10; $r++) {
        [void]$script:State.Rings.Add(@{ X = $cx; Y = $cy; R = $r; VR = 1; Life = 8 })
        Add-Burst $cx $cy 6 'AuraHot'
        Present-Fight 36
    }
    Invoke-Whiteout 70
    Invoke-Shake 3 8 26
    $script:State.FoeHP = 0
    $script:State.FoePose = 'Air'
    $script:State.FoeX = [Math]::Min($script:CW - 14, [int]$script:State.FoeX + 6)
    $script:State.FoeY = [Math]::Max(5, [int]$script:State.FoeY - 2)
    Add-Burst ([int]$script:State.FoeX + 4) ([int]$script:State.FoeY + 2) 18 'Impact'
    Present-Fight 80

    # fall
    $script:State.Banner = ''
    $script:State.Aura = 3
    while ([int]$script:State.FoeY -lt ([int]$script:State.GroundY - 9)) {
        $script:State.FoeY = [int]$script:State.FoeY + 1
        $script:State.FoePose = 'Air'
        Present-Fight 35
    }
    $script:State.FoePose = 'Down'
    $script:State.FoeY = [int]$script:State.GroundY - 9
    Add-Burst ([int]$script:State.FoeX + 5) ([int]$script:State.GroundY - 1) 12 'Dust'
    Invoke-Shake 2 4 30
}

function Play-KO {
    $script:State.KJPose = 'Win'
    $script:State.FoePose = 'Down'
    $script:State.Aura = 0
    $script:State.Combo = 0
    $script:State.Status = ''
    $script:State.FoeHP = 0

    for ($i = 0; $i -lt 6; $i++) {
        Draw-Fight
        $art = $script:KOBig
        if ($script:Compact) { $art = $script:KOArt }
        $aw = $art[0].Length
        $ox = [int](($script:CW - $aw) / 2)
        $oy = 5
        $fg = 'KO'
        if ($i % 2 -eq 0) { $fg = 'White' }
        Clear-Rect ($ox - 1) $oy ($aw + 2) ($art.Count + 2)
        for ($r = 0; $r -lt $art.Count; $r++) {
            Draw-TextForce $ox ($oy + $r) $art[$r] $fg
        }
        $win = 'KJ WINS'
        Draw-TextForce ([int](($script:CW - $win.Length) / 2)) ($oy + $art.Count + 1) $win 'Gold'
        Show-Canvas
        Wait-Frame 90
    }

    for ($i = 0; $i -lt 16; $i++) {
        Tick-HP
        Draw-Fight
        $art = $script:KOBig
        if ($script:Compact) { $art = $script:KOArt }
        $aw = $art[0].Length
        $ox = [int](($script:CW - $aw) / 2)
        $oy = 5
        Clear-Rect ($ox - 1) $oy ($aw + 2) ($art.Count + 2)
        for ($r = 0; $r -lt $art.Count; $r++) {
            Draw-TextForce $ox ($oy + $r) $art[$r] 'KO'
        }
        $win = 'KJ WINS'
        Draw-TextForce ([int](($script:CW - $win.Length) / 2)) ($oy + $art.Count + 1) $win 'Gold'
        Show-Canvas
        Wait-Frame 80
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
        }
        'Combo' {
            Play-Faceoff
            Play-Dash
            Play-Combo
            Play-Launcher
            Play-KO
        }
        'Ultimate' {
            Play-Faceoff
            Play-Ultimate
            Play-KO
        }
        default {
            Play-Title
            Play-Faceoff
            Play-Dash
            Play-Combo
            Play-Launcher
            Play-Ultimate
            Play-KO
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
