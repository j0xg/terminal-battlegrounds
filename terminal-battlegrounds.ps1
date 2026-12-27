#Requires -Version 5.1
<#
.SYNOPSIS
    Terminal Battlegrounds - a KJ-inspired ASCII fight in your terminal.

.DESCRIPTION
    A fan-made homage fight scene: The Strongest Hero and KJ introduce
    themselves, the Hero controls the base exchange, Serious Mode sets up
    Death Counter, and KJ's 20-20-20 Dropkick breaks through it.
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
    Sweep = @(
        '     ____     ',
        '    /    \    ',
        '   | o  o |   ',
        '   |  --  |   ',
        '    \____/    ',
        '   ~/|  |     ',
        '  ~  |  |___  ',
        '     |  |     ',
        '    _|  |_    '
    )
    Kick = @(
        '     ____     ',
        '    /    \    ',
        '   | -  - |   ',
        '   |  --  |   ',
        '    \____/====',
        '   ~/|  |     ',
        '  ~  |  |     ',
        '     |  |     ',
        '    _|  |_    '
    )
    Hurt = @(
        '     ____     ',
        '    /    \    ',
        '   | x  x |   ',
        '   |  ~~  |   ',
        '    \____/    ',
        '    |  |      ',
        '   ~/|  |\    ',
        '     |  |     ',
        '    _|  |_    '
    )
}

$script:Foe = @{
    Idle = @(
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        '   /|  |\~   ',
        '  / |  | ~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    IdleBob = @(
        '             ',
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        '   /|  |\~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    Hurt = @(
        '    ____     ',
        '   /    \    ',
        '  | x  x |   ',
        '  |  ~~  |   ',
        '   \____/    ',
        '    |  |     ',
        '   /|  |\~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    Guard = @(
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        '  /||  ||\~  ',
        '    |  |     ',
        '    |  |     ',
        '   _|  |_    '
    )
    Punch = @(
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        ' __/|  |\~   ',
        '    |  | ~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    Air = @(
        '   \____/    ',
        '   |x  x|    ',
        '   | ~~ |    ',
        '  /|    |\~  ',
        '    |  |     ',
        '   /    \    ',
        '             ',
        '             ',
        '             '
    )
    Launch = @(
        '             ',
        '   \____/    ',
        '   |o  o|    ',
        '   | -- |    ',
        '  /|    |\~  ',
        '    |  |     ',
        '   /    \    ',
        '             ',
        '             '
    )
    Down = @(
        '             ',
        '             ',
        '             ',
        '             ',
        '             ',
        '  ______     ',
        ' / x  x \__  ',
        ' \______/    ',
        '             '
    )
    Shove = @(
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        ' __/|  |\~   ',
        '/   |  | ~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    Upper = @(
        '    ____ /   ',
        '   /    \/   ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        '   /|  |     ',
        '  / |  |\~   ',
        '    |  |     ',
        '   _|  |_    '
    )
    Serious = @(
        '    ____     ',
        '   /    \    ',
        '  | -  - |   ',
        '  |  --  |   ',
        '   \____/    ',
        '   /|__|\    ',
        '    |  |     ',
        '    |  |     ',
        '   _|  |_    '
    )
    Counter = @(
        '    ____     ',
        '   /    \    ',
        '  | o  o |   ',
        '  |  --  |   ',
        '   \____/    ',
        '  /||  ||\   ',
        '    |  |     ',
        '    |  |     ',
        '   _|  |_    '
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
    '| |_) / ___ \| |   | | | |___| |__| |_| |  _ <| |_| | |_| | |\  | |_| |___) |',
    '|____/_/   \_\_|   |_| |_____|_____\____|_| \_\\___/ \___/|_| \_|____/|____/ '
)

$script:TitleSmall = @(
    ' TERMINAL BATTLEGROUNDS ',
    'KJ vs THE STRONGEST HERO'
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
        Speaker   = ''
        Line      = ''
        Caption   = ''
        CaptionFg = 'Gold'
        Particles = New-Object System.Collections.ArrayList
        DimStage  = $false
        Aura      = 0
        HeroAura  = 0
        ShowWall  = $false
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
        $ground = 999
        if ($script:State -and $script:State.ContainsKey('GroundY')) { $ground = [int]$script:State.GroundY }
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
    $steps = [Math]::Max(12, $R * 6)
    for ($i = 0; $i -lt $steps; $i++) {
        $ang = (2.0 * [Math]::PI * $i) / $steps
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $R * 1.6)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $R * 0.7)
        if ($y -lt 6) { continue }
        if ($script:State -and $script:State.ContainsKey('GroundY') -and $y -ge [int]$script:State.GroundY) { continue }
        $ch = '.'
        if ($i % 3 -eq 0) { $ch = '*' }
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
    if ($x -lt 2) { $x = 2 }
    if (($x + $boxW) -gt ($script:CW - 2)) { $x = $script:CW - $boxW - 2 }
    if ($x -lt 1) { $x = 1 }
    $y = $AnchorY
    if ($y -lt 1) { $y = 1 }
    if (($y + 3) -ge $script:CH) { $y = $script:CH - 4 }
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
    # One bubble at a time, parked in the top band so it never covers a fighter.
    if ($script:State.Line) {
        $who = [string]$script:State.Speaker
        $text = [string]$script:State.Line
        if ($who) { $text = $who + ': ' + $text }
        $fg = 'White'
        $anchorX = [int]$script:State.KJX + 7
        if ($who -eq 'Hero') {
            $fg = 'Foe'
            $anchorX = [int]$script:State.FoeX + 6
        } elseif ($who -eq 'KJ') {
            $fg = 'Gold'
        }
        Draw-Bubble $anchorX 1 $text $fg
        return
    }
    if ($script:State.Caption) {
        $cap = [string]$script:State.Caption
        Draw-Bubble ([int]($script:CW / 2)) 1 $cap $script:State.CaptionFg
    }
}

function Draw-AuraCloud([int]$CX, [int]$CY, [int]$Level, [string]$FgA, [string]$FgB) {
    if ($Level -le 0) { return }
    $marks = @(':', '.', '*', '+', '''')
    $count = 6 + ($Level * 3)
    # Stable offsets so the aura does not strobe from frame to frame.
    for ($i = 0; $i -lt $count; $i++) {
        $ang = (($i * 47) + ($Level * 13)) % 628 / 100.0
        $rad = 3 + (($i + $Level) % (2 + $Level))
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $rad * 1.5)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $rad * 0.8)
        if ($y -lt 6) { continue }
        if ($script:State.ContainsKey('GroundY') -and $y -ge [int]$script:State.GroundY) { continue }
        $fg = $FgA
        if ($i % 2 -eq 0) { $fg = $FgB }
        Plot $x $y $marks[$i % $marks.Count] $fg
    }
}

function Draw-Aura {
    Draw-AuraCloud ([int]$script:State.KJX + 6) ([int]$script:State.KJY + 4) ([int]$script:State.Aura) 'Aura' 'AuraHot'
    Draw-AuraCloud ([int]$script:State.FoeX + 6) ([int]$script:State.FoeY + 4) ([int]$script:State.HeroAura) 'White' 'Title'
}

function Draw-Backdrop {
    $gy = [int]$script:State.GroundY
    $skyTop = 5
    $skyBot = $gy - 8
    if ($skyBot -le $skyTop) { return }

    # Sparse night sky
    $starCount = [Math]::Max(8, [int]($script:CW / 8))
    for ($i = 0; $i -lt $starCount; $i++) {
        $sx = 3 + (($i * 17) % [Math]::Max(1, $script:CW - 6))
        $sy = $skyTop + (($i * 5) % [Math]::Max(1, $skyBot - $skyTop))
        if ($sy -ge 6 -and $sy -lt $skyBot -and $sy -lt ([int]$script:State.KJY - 1)) {
            Plot $sx $sy '.' 'UI'
        }
    }

    # Moon sits under the dialogue band.
    $mx = $script:CW - 12
    $my = 7
    if ($my -ge 6 -and ($my + 2) -lt $skyBot -and ($my + 2) -lt [int]$script:State.KJY) {
        Clear-Rect ($mx - 1) $my 6 3
        Draw-TextForce $mx $my '.--.' 'UI'
        Draw-TextForce ($mx - 1) ($my + 1) '(    )' 'White'
        Draw-TextForce $mx ($my + 2) '''--''' 'UI'
    }

    Draw-Skyline
}

function Draw-Skyline {
    $gy = [int]$script:State.GroundY
    $skyTop = 5
    $skylineY = $gy - 12
    if ($skylineY -le ($skyTop + 2)) { return }
    $sky = '      /\        /\      ____/\        /\    '
    $base = '_____/  \______/  \______/  \______/  \___'
    $x = 2
    while ($x -lt ($script:CW - 2)) {
        Draw-TextForce $x $skylineY $sky 'Shadow'
        Draw-TextForce $x ($skylineY + 1) $base 'Shadow'
        $x += 42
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
        if ([int]$script:State.FoeY -lt 6) { $script:State.FoeY = 6 }
    }
    if ([int]$script:State.KJY -lt 6) { $script:State.KJY = 6 }
    if ([int]$script:State.KJX -gt ($script:CW - 16)) { $script:State.KJX = $script:CW - 16 }

    # Once both fighters are on stage, keep a readable gap so sprites do not erase each other.
    $kjx = [int]$script:State.KJX
    $fx = [int]$script:State.FoeX
    if ($kjx -ge 1 -and $fx -le ($script:CW - 14) -and $fx -gt $kjx) {
        $minGap = 16
        if ($fx -lt ($kjx + $minGap)) {
            $script:State.FoeX = $kjx + $minGap
            $fx = [int]$script:State.FoeX
        }
        $maxFoe = $script:CW - 15
        if ($fx -gt $maxFoe) {
            $script:State.FoeX = $maxFoe
            if ([int]$script:State.KJX -gt ($maxFoe - $minGap)) {
                $script:State.KJX = [Math]::Max(1, $maxFoe - $minGap)
            }
        }
    }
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
        if ([int]$p.Y -ge [int]$script:State.GroundY) { continue }
        Plot ([int]$p.X) ([int]$p.Y) $p.Ch $p.Fg
    }

    Draw-Skyline

    if ($script:State.ShowWall) {
        $wx = $script:CW - 3
        $top = [int]$script:State.GroundY - 11
        if ($top -lt 6) { $top = 6 }
        for ($y = $top; $y -lt [int]$script:State.GroundY; $y++) {
            Draw-TextForce $wx $y '|#' 'Shadow'
        }
    }

    $kjFg = 'KJ'
    if ([int]$script:State.Aura -gt 0) { $kjFg = 'AuraHot' }
    if ($script:State.KJPose -eq 'Hurt') { $kjFg = 'FoeHurt' }
    Draw-Sprite ([int]$script:State.KJX) ([int]$script:State.KJY) (Get-KJSprite) $kjFg

    $foeFg = 'Foe'
    if ([int]$script:State.HeroAura -gt 0) { $foeFg = 'White' }
    if ($script:State.FoePose -eq 'Hurt' -or $script:State.FoePose -eq 'Air' -or $script:State.FoePose -eq 'Down') {
        $foeFg = 'FoeHurt'
    }
    Draw-Sprite ([int]$script:State.FoeX) ([int]$script:State.FoeY) (Get-FoeSprite) $foeFg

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

function Set-Caption([string]$Text, [string]$Fg) {
    $script:State.Caption = $Text
    $script:State.CaptionFg = $Fg
    $script:State.Line = ''
    $script:State.Speaker = ''
}

function Clear-Speech {
    $script:State.Caption = ''
    $script:State.Line = ''
    $script:State.Speaker = ''
}

function Clear-Effects {
    $script:State.Particles = New-Object System.Collections.ArrayList
    $script:State.Rings = New-Object System.Collections.ArrayList
    $script:ShakeX = 0
    $script:ShakeY = 0
    $script:FlashTint = $null
}

function Show-Callout([string]$Speaker, [string]$Line, [int]$HoldMs) {
    $script:State.Speaker = $Speaker
    $script:State.Line = $Line
    $script:State.Caption = ''
    $left = $HoldMs
    while ($left -gt 0) {
        $slice = 160
        if ($left -lt $slice) { $slice = $left }
        Present-Fight $slice
        $left -= $slice
    }
}

function Stand-Fighters {
    $ground = [int]$script:State.GroundY
    $script:State.KJY = $ground - 9
    $script:State.FoeY = $ground - 9
    if ([int]$script:State.KJY -lt 6) { $script:State.KJY = 6 }
    if ([int]$script:State.FoeY -lt 6) { $script:State.FoeY = 6 }
}

function Show-Line([string]$Speaker, [string]$Line, [int]$HoldMs) {
    $script:State.Speaker = $Speaker
    $script:State.Line = $Line
    $script:State.Caption = ''
    $left = $HoldMs
    $bob = 0
    while ($left -gt 0) {
        if (($bob % 2) -eq 0) {
            $script:State.KJPose = 'Idle'
            $script:State.FoePose = 'Idle'
        } else {
            $script:State.KJPose = 'IdleBob'
            $script:State.FoePose = 'IdleBob'
        }
        $slice = 180
        if ($left -lt $slice) { $slice = $left }
        Present-Fight $slice
        $left -= $slice
        $bob++
    }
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
            $artW = 0
            foreach ($ln in $art) { if ($ln.Length -gt $artW) { $artW = $ln.Length } }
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
            $sub = 'KJ vs The Strongest Hero'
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
    $script:State.KJPose = 'Idle'
    $script:State.FoePose = 'Idle'
    Present-Fight 200
}

function Play-Talk {
    if ($null -eq $script:State) {
        $script:State = New-FightState
    }
    Show-Line 'Hero' "I'm The Strongest Hero." 1600
    Show-Line 'KJ' "I'm KJ." 1200
    Show-Line 'Hero' "Then show me what you've got." 1600
    Show-Line 'KJ' "Watch closely." 1300
    $script:State.Line = ''
    $script:State.Speaker = ''
    $script:State.FoePose = 'Guard'
    Present-Fight 300
}

function Close-Gap {
    Clear-Speech
    $script:State.FoePose = 'Idle'
    $script:State.KJPose = 'Idle'
    $target = [int]$script:State.KJX + 17
    $from = [int]$script:State.FoeX
    if ($from -le $target) { return }
    $steps = 8
    for ($i = 1; $i -le $steps; $i++) {
        $script:State.FoeX = [int]($from + ($target - $from) * ($i / $steps))
        if ($i % 2 -eq 0) { $script:State.FoePose = 'IdleBob' } else { $script:State.FoePose = 'Idle' }
        Present-Fight 36
    }
    $script:State.FoeX = $target
    $script:State.FoePose = 'Guard'
    Present-Fight 80
}

function Play-BaseExchange {
    if ($null -eq $script:State) { $script:State = New-FightState }
    Close-Gap

    $script:State.KJPose = 'Idle'
    $script:State.FoePose = 'Punch'
    Show-Callout 'Hero' 'Consecutive Punches!' 1100
    $script:State.FoePose = 'Punch'
    $hits = @('Punch', 'Shove', 'Punch', 'Upper', 'Punch', 'Shove')
    for ($h = 0; $h -lt $hits.Count; $h++) {
        $script:State.FoePose = $hits[$h]
        $script:State.KJPose = 'Hurt'
        Add-Burst ([int]$script:State.KJX + 12) ([int]$script:State.KJY + 4) 7 'Spark'
        if ($h % 2 -eq 0) { Invoke-Flash 'Flash' 20 }
        Present-Fight 70
    }
    Present-Fight 280

    $script:State.KJPose = 'Punch1'
    $script:State.FoePose = 'Guard'
    Show-Callout 'KJ' 'Ravage!' 1000
    Present-Fight 220
    $script:State.FoePose = 'Shove'
    Show-Callout 'Hero' 'Shove!' 1000
    $script:State.FoePose = 'Shove'
    $script:State.KJPose = 'Hurt'
    $script:State.KJX = [Math]::Max(2, [int]$script:State.KJX - 4)
    $script:State.FoeX = [Math]::Max([int]$script:State.KJX + 15, [int]$script:State.FoeX - 2)
    Add-Burst ([int]$script:State.KJX + 12) ([int]$script:State.KJY + 4) 12 'Impact'
    Invoke-Shake 2 3 28
    Present-Fight 360

    $script:State.KJPose = 'Sweep'
    $script:State.FoePose = 'Idle'
    Show-Callout 'KJ' 'Swift Sweep!' 1000
    Present-Fight 200
    $script:State.FoePose = 'Upper'
    Show-Callout 'Hero' 'Uppercut!' 1000
    $script:State.FoePose = 'Upper'
    $script:State.KJPose = 'Hurt'
    $script:State.KJY = [Math]::Max(6, [int]$script:State.KJY - 3)
    Add-Burst ([int]$script:State.KJX + 6) ([int]$script:State.KJY + 2) 12 'Impact'
    Invoke-Shake 2 3 28
    Present-Fight 280
    Stand-Fighters
    $script:State.KJPose = 'Hurt'

    $script:State.FoePose = 'Punch'
    $script:State.KJPose = 'Hurt'
    Show-Callout 'Hero' 'Normal Punch!' 1100
    $script:State.FoePose = 'Punch'
    Present-Fight 180
    $script:State.KJPose = 'Hurt'
    $fly = [Math]::Max(2, [int]$script:State.KJX - 8)
    $from = [int]$script:State.KJX
    for ($i = 1; $i -le 6; $i++) {
        $script:State.KJX = [int]($from + ($fly - $from) * ($i / 6))
        $script:State.KJY = [Math]::Max(6, ([int]$script:State.GroundY - 9) - (2 - [Math]::Abs(3 - $i)))
        Present-Fight 40
    }
    Stand-Fighters
    $script:State.KJX = 4
    $script:State.KJPose = 'Hurt'
    $script:State.FoePose = 'Idle'
    Add-Burst 8 ([int]$script:State.GroundY - 1) 10 'Dust'
    Invoke-Shake 2 3 28
    Clear-Speech
    Present-Fight 420
    Clear-Effects
}

function Play-HeroAwakening {
    if ($null -eq $script:State) { $script:State = New-FightState }
    Stand-Fighters
    $script:State.KJPose = 'Hurt'
    $script:State.FoePose = 'Serious'
    Show-Callout 'Hero' 'Serious Mode!' 1200
    for ($a = 1; $a -le 7; $a++) {
        $script:State.HeroAura = $a
        Add-Burst ([int]$script:State.FoeX + 6) ([int]$script:State.FoeY + 4) 3 'White'
        Present-Fight 55
    }
    Invoke-Whiteout 50
    Invoke-Shake 2 4 28

    Show-Callout 'Hero' 'Omni Directional Punch!' 1300
    $script:State.FoePose = 'Serious'
    for ($i = 0; $i -lt 6; $i++) {
        Add-Burst ([int]$script:State.FoeX + 4) ([int]$script:State.GroundY - 2) 4 'Dust'
        Present-Fight 70
    }
    Present-Fight 240

    Show-Callout 'Hero' 'Death Counter.' 1300
    $script:State.FoePose = 'Counter'
    $script:State.KJPose = 'Idle'
    Present-Fight 500
}

function Show-DeathLetters([int]$Count) {
    $word = 'DEATH'
    $shown = $word.Substring(0, [Math]::Min($Count, $word.Length))
    $label = ($shown.ToCharArray() -join ' ')
    $ox = [int](($script:CW - 9) / 2)
    Clear-Rect ($ox - 1) 6 11 1
    Draw-TextForce $ox 6 $label 'KO'
}

function Play-DropkickBypass {
    if ($null -eq $script:State) {
        $script:State = New-FightState
        $script:State.FoeX = [int]$script:State.KJX + 16
        $script:State.HeroAura = 6
        $script:State.FoePose = 'Counter'
    }

    Show-Callout 'KJ' '20 Series!' 1200
    $script:State.KJPose = 'Stance'
    for ($a = 1; $a -le 8; $a++) {
        $script:State.Aura = $a
        Add-Burst ([int]$script:State.KJX + 6) ([int]$script:State.KJY + 4) 4 'AuraHot'
        Present-Fight 50
    }
    Invoke-Whiteout 55
    Invoke-Shake 2 4 28

    Show-Callout 'KJ' '20-20-20 Dropkick!' 1200
    $script:State.KJPose = 'Dash'
    $from = [int]$script:State.KJX
    $to = [int]$script:State.FoeX - 16
    if ($to -lt ($from + 3)) { $to = $from + 6 }
    for ($i = 1; $i -le 6; $i++) {
        $script:State.KJX = [int]($from + ($to - $from) * ($i / 6))
        Draw-Fight
        Show-DeathLetters ([Math]::Min(5, $i))
        Show-Canvas
        Wait-Frame 90
        Step-Particles
    }
    $script:State.KJX = $to
    $script:State.KJPose = 'Punch1'
    $script:State.FoePose = 'Hurt'
    Draw-Fight
    Show-DeathLetters 5
    Show-Canvas
    Wait-Frame 700

    $script:State.KJPose = 'Kick'
    Add-Burst ([int]$script:State.FoeX + 3) ([int]$script:State.FoeY + 3) 16 'Impact'
    Invoke-Flash 'Flash' 28
    Invoke-Shake 3 4 26
    Draw-Fight
    Draw-TextForce ([int](($script:CW - 9) / 2)) 6 'D E   ' 'Dust'
    Show-Canvas
    Wait-Frame 160
    Clear-Speech
    $script:State.FoePose = 'Hurt'
    $script:State.HeroAura = 2
    Present-Fight 200

    Show-Callout 'Hero' 'Death Counter...?!' 1500
    Show-Callout 'KJ' "Doesn't work on this one." 1600
    Clear-Speech
    Present-Fight 200
}

function Play-FiveSeasons {
    Show-Callout 'KJ' 'Five Seasons!' 1200
    $script:State.KJPose = 'Upper'
    $script:State.KJY = [Math]::Max(6, [int]$script:State.KJY - 2)
    Present-Fight 180
    $script:State.FoePose = 'Hurt'
    for ($fist = 0; $fist -lt 5; $fist++) {
        $fx = [int]$script:State.FoeX + 1 + ($fist % 3)
        Draw-Fight
        Draw-TextForce $fx 7 '####' 'Gold'
        Draw-TextForce ($fx + 1) 8 '|##|' 'Gold'
        Show-Canvas
        Wait-Frame 90
        Add-Burst ([int]$script:State.FoeX + 4) ([int]$script:State.FoeY + 2) 8 'Spark'
        Invoke-Flash 'Flash' 18
        Present-Fight 70
    }
    Stand-Fighters
    $script:State.KJPose = 'Stance'
    $script:State.FoePose = 'Hurt'
    Present-Fight 280
}

function Play-Finisher {
    Show-Callout 'KJ' 'Collateral Ruin!' 1200
    $script:State.KJPose = 'Stance'
    $script:State.FoePose = 'Hurt'
    Present-Fight 200
    $script:State.KJPose = 'Thrust'
    $cx = [int]$script:State.KJX + 8
    $cy = [int]$script:State.KJY + 4
    for ($r = 1; $r -le 10; $r++) {
        [void]$script:State.Rings.Add(@{ X = $cx; Y = $cy; R = $r; VR = 1; Life = 8 })
        Add-Burst $cx $cy 5 'AuraHot'
        Present-Fight 40
    }
    Invoke-Whiteout 70
    Invoke-Shake 3 7 26
    $script:State.FoePose = 'Air'
    $script:State.FoeX = [Math]::Min($script:CW - 16, [int]$script:State.FoeX + 3)
    $script:State.FoeY = [Math]::Max(6, [int]$script:State.FoeY - 2)
    Add-Burst ([int]$script:State.FoeX + 4) ([int]$script:State.FoeY + 2) 16 'Impact'
    Present-Fight 120

    Clear-Speech
    while ([int]$script:State.FoeY -lt ([int]$script:State.GroundY - 9)) {
        $script:State.FoeY = [int]$script:State.FoeY + 1
        $script:State.FoePose = 'Air'
        Present-Fight 36
    }
    Stand-Fighters
    $script:State.FoePose = 'Down'
    $script:State.Aura = 2
    Add-Burst ([int]$script:State.FoeX + 5) ([int]$script:State.GroundY - 1) 12 'Dust'
    Invoke-Shake 2 4 30
    Clear-Effects
    $script:State.Aura = 0
    $script:State.HeroAura = 0
}

function Draw-KOBanner([string]$Fg) {
    $art = $script:KOBig
    if ($script:Compact) { $art = $script:KOArt }
    $aw = 0
    foreach ($ln in $art) { if ($ln.Length -gt $aw) { $aw = $ln.Length } }
    $gapTop = 6
    $gapBot = [int]$script:State.KJY - 1
    $avail = $gapBot - $gapTop + 1
    if ($avail -lt ($art.Count + 1)) {
        Clear-Rect 0 $gapTop $script:CW ([Math]::Max(1, $avail))
        $label = 'KO'
        Draw-TextForce ([int](($script:CW - $label.Length) / 2)) $gapTop $label $Fg
        $win = 'KJ WINS'
        if (($gapTop + 1) -le $gapBot) {
            Draw-TextForce ([int](($script:CW - $win.Length) / 2)) ($gapTop + 1) $win 'Gold'
        }
        return
    }
    $ox = [int](($script:CW - $aw) / 2)
    $oy = $gapTop
    $winY = $oy + $art.Count
    if ($winY -gt $gapBot) { $winY = $gapBot }
    Clear-Rect 0 $oy $script:CW (($winY - $oy) + 1)
    for ($r = 0; $r -lt $art.Count; $r++) {
        $line = $art[$r]
        $pad = [int](($aw - $line.Length) / 2)
        Draw-TextForce ($ox + $pad) ($oy + $r) $line $Fg
    }
    $win = 'KJ WINS'
    Draw-TextForce ([int](($script:CW - $win.Length) / 2)) $winY $win 'Gold'
}

function Play-KO {
    if ($null -eq $script:State) { $script:State = New-FightState }
    Stand-Fighters
    $script:State.KJPose = 'Win'
    $script:State.FoePose = 'Down'
    $script:State.Aura = 0
    $script:State.HeroAura = 0
    Clear-Speech

    for ($i = 0; $i -lt 6; $i++) {
        Draw-Fight
        $fg = 'KO'
        if ($i % 2 -eq 0) { $fg = 'White' }
        Draw-KOBanner $fg
        Show-Canvas
        Wait-Frame 100
    }

    for ($i = 0; $i -lt 10; $i++) {
        Draw-Fight
        Draw-KOBanner 'KO'
        Show-Canvas
        Wait-Frame 90
    }

    $script:State.Speaker = 'KJ'
    $script:State.Line = "That's the end."
    $script:State.Caption = ''
    for ($i = 0; $i -lt 16; $i++) {
        Draw-Fight
        Draw-KOBanner 'KO'
        Show-Canvas
        Wait-Frame 100
    }
    Wait-Frame 500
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
            Play-BaseExchange
        }
        'Ultimate' {
            Play-Faceoff
            Play-Talk
            Play-HeroAwakening
            Play-DropkickBypass
            Play-FiveSeasons
            Play-Finisher
            Play-KO
        }
        default {
            Play-Title
            Play-Faceoff
            Play-Talk
            Play-BaseExchange
            Play-HeroAwakening
            Play-DropkickBypass
            Play-FiveSeasons
            Play-Finisher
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
