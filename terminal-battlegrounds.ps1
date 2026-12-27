#Requires -Version 5.1
<#
.SYNOPSIS
    Terminal Battlegrounds - a KJ-inspired pixel fight in your terminal.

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
# Pixel framebuffer. Each terminal cell is two vertical pixels.
# ---------------------------------------------------------------------------

$script:PW = 80
$script:PH = 48
$script:Pix = $null
$script:Overlay = $null
$script:OverlayFg = $null
$script:ColorMode = 'true'
$script:Zoom = 1.0
$script:Tick = 0
$script:PalRgb = $null
$script:PalSgrFg = $null
$script:PalSgrBg = $null
$script:PixEngine = $null

function Initialize-Palette {
    # index, r, g, b
    $rgb = @(
        @(12, 16, 28),     # 0 sky
        @(22, 30, 48),     # 1 sky band
        @(48, 52, 64),     # 2 ground
        @(36, 38, 46),     # 3 ground shade
        @(232, 196, 160),  # 4 hero skin
        @(255, 224, 190),  # 5 hero shine
        @(244, 208, 48),   # 6 suit
        @(196, 156, 24),   # 7 suit shade
        @(244, 246, 250),  # 8 cape
        @(188, 196, 210),  # 9 cape shade
        @(196, 36, 36),    # 10 glove
        @(120, 20, 20),    # 11 glove shade
        @(214, 164, 128),  # 12 kj skin
        @(176, 122, 92),   # 13 kj shade
        @(28, 24, 32),     # 14 hair
        @(118, 126, 158),  # 15 hair light
        @(32, 36, 48),     # 16 pants
        @(220, 48, 36),    # 17 aura
        @(255, 120, 32),   # 18 aura hot
        @(255, 236, 140),  # 19 spark
        @(255, 255, 255),  # 20 white
        @(8, 8, 10),       # 21 black
        @(255, 220, 80),   # 22 beam gold
        @(255, 72, 40),    # 23 beam red
        @(150, 132, 110),  # 24 dust
        @(90, 78, 64),     # 25 crack
        @(255, 64, 64),    # 26 death
        @(180, 210, 255),  # 27 moon
        @(70, 84, 110),    # 28 skyline
        @(255, 180, 60)    # 29 impact
    )
    $script:PalRgb = $rgb
    $e = $script:Esc
    $fg = New-Object 'string[]' $rgb.Count
    $bg = New-Object 'string[]' $rgb.Count
    for ($i = 0; $i -lt $rgb.Count; $i++) {
        $r = $rgb[$i][0]; $g = $rgb[$i][1]; $b = $rgb[$i][2]
        if ($script:ColorMode -eq 'true') {
            $fg[$i] = $e + '[38;2;' + $r + ';' + $g + ';' + $b + 'm'
            $bg[$i] = $e + '[48;2;' + $r + ';' + $g + ';' + $b + 'm'
        } elseif ($script:ColorMode -eq '256') {
            $idx = Convert-To256 $r $g $b
            $fg[$i] = $e + '[38;5;' + $idx + 'm'
            $bg[$i] = $e + '[48;5;' + $idx + 'm'
        } else {
            $fg[$i] = ''
            $bg[$i] = ''
        }
    }
    $script:PalSgrFg = $fg
    $script:PalSgrBg = $bg
}

function Convert-To256([int]$R, [int]$G, [int]$B) {
    $ri = [int][Math]::Round($R / 51.0)
    $gi = [int][Math]::Round($G / 51.0)
    $bi = [int][Math]::Round($B / 51.0)
    if ($ri -gt 5) { $ri = 5 }
    if ($gi -gt 5) { $gi = 5 }
    if ($bi -gt 5) { $bi = 5 }
    return 16 + (36 * $ri) + (6 * $gi) + $bi
}

function Select-ColorMode {
    if (-not $script:UseColor) {
        $script:ColorMode = 'none'
        return
    }
    $mode = 'true'
    if ($env:TB_COLOR -eq '256') { $mode = '256' }
    elseif ($env:TB_COLOR -eq '16') { $mode = '256' }
    elseif ($env:COLORTERM -and ($env:COLORTERM -notmatch 'truecolor|24bit') -and -not (Test-WindowsHost)) {
        if ($env:TERM -notmatch '256color|direct') { $mode = '256' }
    }
    $script:ColorMode = $mode
}

function Initialize-PixEngine {
    if ($script:PixEngine) { return }
    $src = @'
using System;
using System.Text;

public class TbPix {
    public int W;
    public int H;
    public int Cols;
    public int Rows;
    public byte[] Pix;
    public char[] Overlay;
    public byte[] OverlayFg;
    public string[] Fg;
    public string[] Bg;
    public bool Color;
    public bool Unicode;
    public string Esc;

    public void Init(int cols, int rows) {
        Cols = cols;
        Rows = rows;
        W = cols;
        H = rows * 2;
        Pix = new byte[W * H];
        Overlay = new char[cols * rows];
        OverlayFg = new byte[cols * rows];
        Clear();
    }

    public void Clear() {
        Array.Clear(Pix, 0, Pix.Length);
        for (int i = 0; i < Overlay.Length; i++) {
            Overlay[i] = ' ';
            OverlayFg[i] = 20;
        }
    }

    public void Set(int x, int y, byte c) {
        if (x < 0 || y < 0 || x >= W || y >= H) return;
        Pix[y * W + x] = c;
    }

    public void FillRect(int x, int y, int w, int h, byte c) {
        int x2 = x + w;
        int y2 = y + h;
        if (x < 0) x = 0;
        if (y < 0) y = 0;
        if (x2 > W) x2 = W;
        if (y2 > H) y2 = H;
        for (int yy = y; yy < y2; yy++) {
            int row = yy * W;
            for (int xx = x; xx < x2; xx++) Pix[row + xx] = c;
        }
    }

    public void FillEllipse(int cx, int cy, int rx, int ry, byte c) {
        if (rx < 1) rx = 1;
        if (ry < 1) ry = 1;
        for (int yy = -ry; yy <= ry; yy++) {
            for (int xx = -rx; xx <= rx; xx++) {
                double nx = xx / (double)rx;
                double ny = yy / (double)ry;
                if (nx * nx + ny * ny <= 1.05) Set(cx + xx, cy + yy, c);
            }
        }
    }

    public void ThickLine(int x0, int y0, int x1, int y1, int thick, byte c) {
        int dx = Math.Abs(x1 - x0);
        int dy = Math.Abs(y1 - y0);
        int sx = x0 < x1 ? 1 : -1;
        int sy = y0 < y1 ? 1 : -1;
        int err = dx - dy;
        int x = x0;
        int y = y0;
        while (true) {
            FillEllipse(x, y, thick, thick, c);
            if (x == x1 && y == y1) break;
            int e2 = 2 * err;
            if (e2 > -dy) { err -= dy; x += sx; }
            if (e2 < dx) { err += dx; y += sy; }
        }
    }

    public void SetOverlay(int col, int row, string text, byte fg) {
        if (row < 0 || row >= Rows || text == null) return;
        for (int i = 0; i < text.Length; i++) {
            int x = col + i;
            if (x < 0 || x >= Cols) continue;
            Overlay[row * Cols + x] = text[i];
            OverlayFg[row * Cols + x] = fg;
        }
    }

    byte Sample(int x, int y) {
        if (x < 0 || y < 0 || x >= W || y >= H) return 0;
        return Pix[y * W + x];
    }

    public string Emit(int shakeX, int shakeY, double zoom) {
        if (zoom < 1.0) zoom = 1.0;
        StringBuilder sb = new StringBuilder(Cols * Rows * 18);
        char half = Unicode ? '\u2580' : '#';
        char full = Unicode ? '\u2588' : '#';
        char low = Unicode ? '\u2584' : '#';
        if (Esc != null && Esc.Length > 0) sb.Append(Esc).Append("[H");
        for (int row = 0; row < Rows; row++) {
            if (Esc != null && Esc.Length > 0) sb.Append(Esc).Append('[').Append(row + 1).Append(";1H");
            int lastFg = -1;
            int lastBg = -1;
            for (int col = 0; col < Cols; col++) {
                int oi = row * Cols + col;
                char och = Overlay[oi];
                if (och != ' ') {
                    int fg = OverlayFg[oi];
                    if (Color && fg != lastFg) {
                        sb.Append(Fg[fg]);
                        lastFg = fg;
                        lastBg = -2;
                    }
                    sb.Append(och);
                    continue;
                }
                int srcCol = col - shakeX;
                int topY = row * 2 - shakeY * 2;
                int botY = topY + 1;
                if (zoom > 1.01) {
                    double cx = W / 2.0;
                    double cy = H / 2.0;
                    srcCol = (int)Math.Round(cx + ((col - Cols / 2.0) / zoom)) - shakeX;
                    topY = (int)Math.Round(cy + (((row * 2) - H / 2.0) / zoom)) - shakeY * 2;
                    botY = (int)Math.Round(cy + (((row * 2 + 1) - H / 2.0) / zoom)) - shakeY * 2;
                }
                byte top = Sample(srcCol, topY);
                byte bot = Sample(srcCol, botY);
                if (!Color) {
                    if (top == 0 && bot == 0) sb.Append(' ');
                    else if (top == bot) sb.Append(full);
                    else if (bot == 0) sb.Append(half);
                    else if (top == 0) sb.Append(low);
                    else sb.Append(full);
                    continue;
                }
                if (top == bot) {
                    if (lastBg != top) {
                        sb.Append(Bg[top]);
                        lastBg = top;
                        lastFg = -2;
                    }
                    sb.Append(' ');
                } else {
                    if (lastFg != top) { sb.Append(Fg[top]); lastFg = top; }
                    if (lastBg != bot) { sb.Append(Bg[bot]); lastBg = bot; }
                    sb.Append(half);
                }
            }
            if (Color) sb.Append(Esc).Append("[0m");
            if (Esc != null && Esc.Length > 0) sb.Append(Esc).Append("[K");
        }
        return sb.ToString();
    }
}

'@
    Add-Type -TypeDefinition $src -ErrorAction Stop | Out-Null
    $script:PixEngine = New-Object TbPix
}

function Initialize-Pixels([int]$Cols, [int]$Rows) {
    Initialize-PixEngine
    $script:CW = $Cols
    $script:CH = $Rows
    $script:PW = $Cols
    $script:PH = $Rows * 2
    $eng = $script:PixEngine
    $eng.Color = [bool]$script:UseColor
    $eng.Unicode = [bool]$script:UseUnicode
    if ($script:UseAnsi) { $eng.Esc = $script:Esc } else { $eng.Esc = '' }
    $eng.Fg = $script:PalSgrFg
    $eng.Bg = $script:PalSgrBg
    $eng.Init($Cols, $Rows)
    $script:Compact = ($Cols -lt 100) -or ($Rows -lt 28)
}

function Clear-Pixels {
    $script:PixEngine.Clear()
}

function Set-Pix([int]$X, [int]$Y, [byte]$C) {
    $script:PixEngine.Set($X, $Y, $C)
}

function Fill-Rect([int]$X, [int]$Y, [int]$W, [int]$H, [byte]$C) {
    $script:PixEngine.FillRect($X, $Y, $W, $H, $C)
}

function Fill-Ellipse([int]$CX, [int]$CY, [int]$RX, [int]$RY, [byte]$C) {
    $script:PixEngine.FillEllipse($CX, $CY, $RX, $RY, $C)
}

function Draw-ThickLine([int]$X0, [int]$Y0, [int]$X1, [int]$Y1, [int]$Thick, [byte]$C) {
    $script:PixEngine.ThickLine($X0, $Y0, $X1, $Y1, $Thick, $C)
}

function Set-Overlay([int]$Col, [int]$Row, [string]$Text, [byte]$Fg) {
    $script:PixEngine.SetOverlay($Col, $Row, $Text, $Fg)
}

function Show-Frame {
    $text = $script:PixEngine.Emit([int]$script:ShakeX, [int]$script:ShakeY, [double]$script:Zoom)
    if ($script:UseAnsi) {
        Write-Raw $text
        return
    }
    for ($row = 0; $row -lt $script:CH; $row++) {
        $start = $row * $script:CW
        if (($start + $script:CW) -gt $text.Length) { break }
        $line = $text.Substring($start, $script:CW)
        try {
            [Console]::SetCursorPosition(0, $row)
            [Console]::Write($line)
        } catch {
            Write-Raw ($line + [Environment]::NewLine)
        }
    }
}

# ---------------------------------------------------------------------------
# Scene drawing
# ---------------------------------------------------------------------------

$script:Fight = $null

function New-Fight {
    $ground = $script:PH - 4
    $figH = [int]($script:PH * 0.78)
    if ($figH -gt 52) { $figH = 52 }
    if ($figH -lt 34) { $figH = 34 }
    if ($figH -gt ($ground - 4)) { $figH = $ground - 4 }
    return @{
        Ground = $ground
        FigH = $figH
        KJX = 18
        HeroX = $script:PW - 42
        KJLift = 0
        KJPose = 'idle'
        HeroPose = 'idle'
        KJFace = 1
        HeroFace = -1
        Speaker = ''
        Line = ''
        Aura = 0
        HeroGlow = 0
        Cracks = 0
        Dust = 0
        Beam = 0
        BeamPush = 0
        Death = 0
        FlashWhite = $false
    }
}

function Draw-Sky {
    $ground = $script:PH - 4
    if ($null -ne $script:Fight) { $ground = [int]$script:Fight.Ground }
    $band = [int]($ground * 0.55)
    Fill-Rect 0 0 $script:PW $band 0
    Fill-Rect 0 $band $script:PW ($ground - $band) 1
    # moon
    Fill-Ellipse ($script:PW - 10) 8 4 4 27
    Fill-Ellipse ($script:PW - 8) 7 3 3 0
    # skyline
    $base = $ground - 8
    for ($x = 0; $x -lt $script:PW; $x += 14) {
        Fill-Rect $x ($base + 3) 10 5 28
        Fill-Rect ($x + 3) $base 4 4 28
    }
}

function Draw-GroundPix {
    $g = $script:PH - 4
    if ($null -ne $script:Fight) { $g = [int]$script:Fight.Ground }
    Fill-Rect 0 $g $script:PW ($script:PH - $g) 2
    Fill-Rect 0 $g $script:PW 1 3
    if ($null -ne $script:Fight -and [int]$script:Fight.Cracks -gt 0) {
        $cx = [int]($script:PW / 2)
        for ($i = 0; $i -lt [int]$script:Fight.Cracks; $i++) {
            Draw-ThickLine ($cx - 8 - $i * 3) ($g + 1) ($cx - 2 - $i) ($g + 3) 0 25
            Draw-ThickLine ($cx + 6 + $i * 3) ($g + 1) ($cx + 1 + $i) ($g + 3) 0 25
        }
    }
}

function Get-Bob {
    if (([int]$script:Tick % 16) -lt 8) { return 0 }
    return 1
}

function Draw-Hero([int]$X, [string]$Pose) {
    $ground = [int]$script:Fight.Ground
    $h = [int]$script:Fight.FigH
    $bob = 0
    if ($Pose -eq 'idle' -or $Pose -eq 'tired') { $bob = Get-Bob }
    $feet = $ground - 1 - $bob
    $face = [int]$script:Fight.HeroFace
    $lean = 0
    $arm = 0
    $cape = 6
    if ($Pose -eq 'wind') { $lean = -2; $arm = -4; $cape = 8 }
    elseif ($Pose -eq 'punch') { $lean = 3; $arm = 12; $cape = 10 }
    elseif ($Pose -eq 'smear') { $lean = 4; $arm = 16; $cape = 12 }
    elseif ($Pose -eq 'barrageA' -or $Pose -eq 'barrageB') { $lean = 3; $arm = 12; $cape = 11 }
    elseif ($Pose -eq 'counter') { $lean = 0; $arm = 2; $cape = 7 }
    elseif ($Pose -eq 'spare') { $lean = 2; $arm = 11; $cape = 8 }
    elseif ($Pose -eq 'serious') { $lean = -3; $arm = -6; $cape = 11 }
    elseif ($Pose -eq 'thrust') { $lean = 5; $arm = 18; $cape = 14 }
    elseif ($Pose -eq 'hurt') { $lean = -3; $arm = -2 }
    elseif ($Pose -eq 'tired') { $lean = 1; $arm = 1 }

    $cx = $X + 12 + ($lean * $face)
    $headY = $feet - $h + 8
    $hipY = $feet - 14
    $shoulderY = $headY + 10

    # cape behind, trailing opposite the facing direction
    $back = -$face
    Fill-Ellipse ($cx + $back * 6) ($shoulderY + 8) (5 + [int]($cape / 3)) 10 9
    Fill-Rect ($cx + $back * 4) ($shoulderY + 2) 8 ($hipY - $shoulderY + 4) 8
    Draw-ThickLine ($cx + $back * 2) ($shoulderY + 2) ($cx + $back * $cape) ($hipY + 6) 2 8

    # legs
    Draw-ThickLine ($cx - 3) $hipY ($cx - 4) $feet 2 7
    Draw-ThickLine ($cx + 3) $hipY ($cx + 5) $feet 2 6
    Fill-Rect ($cx - 7) ($feet - 1) 5 2 21
    Fill-Rect ($cx + 3) ($feet - 1) 5 2 21

    # torso
    Fill-Rect ($cx - 6) $shoulderY 13 ($hipY - $shoulderY + 1) 6
    Fill-Rect ($cx - 6) $shoulderY 3 ($hipY - $shoulderY) 7
    Fill-Rect ($cx - 2) ($hipY - 2) 8 3 21

    if ($Pose -eq 'barrageA' -or $Pose -eq 'barrageB') {
        # Two-fisted barrage: one red glove fully extended, the other chambered.
        # Ghost gloves from both arms sit at several heights, behind the live fists.
        $leadHigh = ($Pose -eq 'barrageA')
        $highY = $shoulderY - 5
        $lowY = $shoulderY + 12
        $leadY = $lowY
        $chamberY = $highY
        if ($leadHigh) { $leadY = $highY; $chamberY = $lowY }
        $leadX = $cx + $face * 18
        $chamberX = $cx - $face * 7
        # afterimages trail back from both arms, spaced so each fist stays separate
        $ghosts = @(
            @{ X = $cx + $face * 4; Y = $highY - 7; C = [byte]11 },
            @{ X = $cx + $face * 9; Y = $highY - 4; C = [byte]10 },
            @{ X = $cx + $face * 13; Y = $highY - 1; C = [byte]11 },
            @{ X = $cx + $face * 6; Y = $shoulderY + 3; C = [byte]10 },
            @{ X = $cx + $face * 3; Y = $lowY - 2; C = [byte]11 },
            @{ X = $cx + $face * 8; Y = $lowY + 1; C = [byte]10 },
            @{ X = $cx + $face * 12; Y = $lowY + 4; C = [byte]11 }
        )
        foreach ($g in $ghosts) {
            Fill-Ellipse ([int]$g.X) ([int]$g.Y) 2 2 ([byte]$g.C)
        }
        # both arms stay visible: one cocked back, one punching
        Draw-ThickLine ($cx - $face * 1) ($shoulderY + 2) $chamberX $chamberY 2 6
        Fill-Ellipse $chamberX $chamberY 4 3 10
        Fill-Ellipse $chamberX $chamberY 2 2 11
        Draw-ThickLine ($cx + $face * 5) ($shoulderY + 3) $leadX $leadY 2 6
        Fill-Ellipse $leadX $leadY 4 3 10
        Fill-Ellipse $leadX $leadY 2 2 11
        Draw-ThickLine ($leadX - $face * 6) $leadY ($leadX - $face * 12) $leadY 1 19
    } elseif ($Pose -eq 'wind') {
        # both fists pulled back for the barrage wind-up
        Draw-ThickLine ($cx - $face * 4) ($shoulderY + 1) ($cx - $face * 9) ($shoulderY - 1) 2 6
        Fill-Ellipse ($cx - $face * 10) ($shoulderY - 1) 3 3 10
        Draw-ThickLine ($cx - $face * 4) ($shoulderY + 5) ($cx - $face * 9) ($shoulderY + 8) 2 6
        Fill-Ellipse ($cx - $face * 10) ($shoulderY + 8) 3 3 10
    } elseif ($Pose -eq 'counter') {
        # Death Counter wind-up: red glove cocked back, not yet at the face
        Draw-ThickLine ($cx - $face * 5) ($shoulderY + 2) ($cx - $face * 8) ($shoulderY + 10) 2 6
        Fill-Ellipse ($cx - $face * 8) ($shoulderY + 11) 2 2 10
        Draw-ThickLine ($cx + $face * 4) ($shoulderY + 2) ($cx - $face * 2) ($shoulderY - 4) 2 6
        Fill-Ellipse ($cx - $face * 3) ($shoulderY - 5) 3 3 10
        Fill-Ellipse ($cx - $face * 3) ($shoulderY - 5) 1 1 11
    } elseif ($Pose -eq 'spare') {
        # Spare: the red fist stops an inch short of KJ's face
        Draw-ThickLine ($cx - $face * 5) ($shoulderY + 2) ($cx - $face * 8) ($shoulderY + 10) 2 6
        Fill-Ellipse ($cx - $face * 8) ($shoulderY + 11) 2 2 10
        $kjFaceX = [int]$script:Fight.KJX + 8
        if ([int]$script:Fight.KJFace -gt 0) { $kjFaceX = [int]$script:Fight.KJX + 20 }
        $fistX = $kjFaceX - $face * 8
        $fistY = $shoulderY + 1
        Draw-ThickLine ($cx + $face * 5) ($shoulderY + 2) $fistX $fistY 2 6
        Fill-Ellipse $fistX $fistY 4 4 10
        Fill-Ellipse $fistX $fistY 2 2 11
    } else {
        # back arm
        Draw-ThickLine ($cx - $face * 5) ($shoulderY + 2) ($cx - $face * 8) ($shoulderY + 10) 2 6
        Fill-Ellipse ($cx - $face * 8) ($shoulderY + 11) 2 2 10

        # punch arm toward facing direction
        $fistX = $cx + $face * (8 + $arm)
        $fistY = $shoulderY + 4
        if ($Pose -eq 'serious') { $fistY = $shoulderY + 1; $fistX = $cx - $face * 2 }
        if ($Pose -eq 'thrust' -or $Pose -eq 'punch' -or $Pose -eq 'smear') { $fistY = $shoulderY + 3 }
        Draw-ThickLine ($cx + $face * 5) ($shoulderY + 2) $fistX $fistY 2 6
        if ($Pose -eq 'thrust') {
            Fill-Ellipse $fistX $fistY 4 4 10
            Fill-Ellipse $fistX $fistY 2 2 11
        } else {
            Fill-Ellipse $fistX $fistY 3 3 10
        }
        if ($Pose -eq 'smear') {
            Draw-ThickLine ($fistX - $face * 6) $fistY ($fistX - $face * 14) $fistY 1 19
            Draw-ThickLine ($fistX - $face * 4) ($fistY + 2) ($fistX - $face * 12) ($fistY + 2) 1 20
        }
    }

    # bald head
    Fill-Ellipse $cx $headY 7 8 4
    Fill-Ellipse ($cx - 2) ($headY - 3) 3 2 5
    $eye = $cx + $face * 2
    Set-Pix ($eye) ($headY) 21
    Set-Pix ($eye + $face * 3) ($headY) 21
    if ($Pose -eq 'hurt' -or $Pose -eq 'tired') {
        Set-Pix $eye ($headY) 21
        Set-Pix ($eye + 1) ($headY) 21
    }
    # mouth
    Set-Pix ($cx + $face) ($headY + 3) 11

}

function Get-KJFootSpan {
    $span = [int]([int]$script:Fight.FigH * 1.02)
    if ($span -lt 42) { $span = 42 }
    if ($span -gt 48) { $span = 48 }
    return $span
}

function Get-KJDropkickFootX {
    # Leading boot sole, the rightmost pixel of the flying kick.
    return ([int]$script:Fight.KJX + (Get-KJFootSpan))
}

function Get-HeroThrustFistX {
    # Matches Draw-Hero thrust: face -1, lean 5, arm 18.
    return ([int]$script:Fight.HeroX - 19)
}

function Get-DropkickContactX {
    # Leading sole meets the near face of the Serious Punch glove.
    return ((Get-HeroThrustFistX) - 4)
}

function Draw-KJDropkick([int]$X) {
    # Flying dropkick, side view, facing right:
    # hair and head trail at the back, torso leans back, two pant legs
    # run forward, and both boot soles are the leading edge.
    # Arms hang under the chest and never reach the boots.
    $ground = [int]$script:Fight.Ground
    $lift = [int]$script:Fight.KJLift
    $span = Get-KJFootSpan
    $flutter = 0
    if (([int]$script:Tick % 8) -lt 4) { $flutter = 1 }
    $footY = $ground - 16 - $lift + $flutter
    $headX = $X + 8
    $headY = $footY - 14
    $chestX = $X + 18
    $chestY = $footY - 8
    $hipX = $X + 28
    $hipY = $footY - 1
    $soleX = $X + $span
    $ankleX = $soleX - 12
    $aura = [int]$script:Fight.Aura
    if ($aura -lt 1) { $aura = 4 }

    # comet aura streaming behind the body, away from the feet
    Fill-Ellipse ($headX - 14) ($chestY + 5) (16 + $aura) (8 + [int]($aura / 2)) 17
    Fill-Ellipse ($headX - 6) ($chestY + 4) (11 + $aura) 6 18
    Draw-ThickLine ($headX - 24) $headY ($headX - 4) ($headY + 3) 1 18
    Draw-ThickLine ($headX - 26) ($chestY + 6) ($headX - 6) ($chestY + 5) 1 17
    Draw-ThickLine ($headX - 20) ($chestY + 12) ($headX - 2) ($chestY + 8) 1 23
    Set-Pix ($headX - 18) ($headY - 4) 18
    Set-Pix ($headX - 22) ($chestY + 10) 19

    # long hair trails behind and above the head
    Fill-Ellipse ($headX - 4) ($headY - 1) 8 6 15
    Draw-ThickLine ($headX - 2) ($headY - 3) ($headX - 18) ($headY - 12) 2 15
    Draw-ThickLine ($headX - 1) $headY ($headX - 20) ($headY - 1) 2 14
    Draw-ThickLine ($headX - 2) ($headY + 3) ($headX - 16) ($headY + 9) 2 15
    Draw-ThickLine $headX ($headY - 6) ($headX - 10) ($headY - 14) 1 15

    # arms tucked under the torso, fists hanging below the chest, never reaching the boots
    Draw-ThickLine ($chestX - 1) ($chestY + 3) ($chestX - 4) ($chestY + 9) 2 12
    Fill-Ellipse ($chestX - 5) ($chestY + 10) 2 2 13
    Draw-ThickLine ($chestX + 2) ($chestY + 4) ($chestX) ($chestY + 10) 2 12
    Fill-Ellipse ($chestX) ($chestY + 11) 2 2 13

    # torso leaning back, head higher than the hips
    Draw-ThickLine $chestX $chestY $hipX $hipY 4 12
    Fill-Ellipse $chestX $chestY 6 5 12
    Fill-Ellipse ($chestX - 2) ($chestY - 1) 3 2 13
    Fill-Ellipse ($chestX + 2) ($chestY + 1) 3 2 13
    Fill-Rect ($hipX - 5) ($hipY - 4) 10 7 15

    # two straight legs, forked apart, feet leading
    $kneeX = [int](($hipX + $ankleX) / 2)
    Draw-ThickLine ($hipX + 1) ($hipY - 4) $kneeX ($footY - 7) 3 15
    Draw-ThickLine $kneeX ($footY - 7) $ankleX ($footY - 7) 3 15
    Draw-ThickLine ($hipX + 1) ($hipY + 4) $kneeX ($footY + 7) 3 9
    Draw-ThickLine $kneeX ($footY + 7) $ankleX ($footY + 7) 3 9
    Draw-ThickLine ($hipX + 1) ($hipY - 6) $ankleX ($footY - 9) 1 14
    Draw-ThickLine ($hipX + 1) ($hipY + 6) $ankleX ($footY + 9) 1 14

    # boots in profile: black upper with a light cuff, heel, and a pale sole facing the opponent
    foreach ($bootY in @(($footY - 7), ($footY + 7))) {
        Fill-Rect ($soleX - 12) ($bootY - 4) 10 8 9
        Fill-Rect ($soleX - 11) ($bootY - 3) 8 6 21
        Fill-Rect ($soleX - 11) ($bootY - 3) 2 6 15
        Fill-Rect ($soleX - 13) ($bootY + 1) 3 3 21
        Fill-Rect ($soleX - 3) ($bootY - 4) 3 8 20
        Fill-Rect ($soleX - 3) ($bootY - 4) 3 1 9
        Fill-Rect ($soleX - 3) ($bootY + 3) 3 1 9
        Set-Pix ($soleX - 1) $bootY 20
    }

    # head at the rear, looking toward the kick
    Fill-Ellipse $headX $headY 6 6 12
    Set-Pix ($headX + 2) $headY 21
    Set-Pix ($headX + 4) $headY 21
    Set-Pix ($headX + 3) ($headY + 3) 21
}

function Draw-KJ([int]$X, [string]$Pose) {
    if ($Pose -eq 'dropkick') {
        Draw-KJDropkick $X
        return
    }
    $ground = [int]$script:Fight.Ground
    $h = [int]$script:Fight.FigH
    $bob = 0
    if ($Pose -eq 'idle' -or $Pose -eq 'tired' -or $Pose -eq 'aura') { $bob = Get-Bob }
    $feet = $ground - 1 - $bob
    $face = [int]$script:Fight.KJFace
    $lean = 0
    $arm = 0
    $kick = 0
    if ($Pose -eq 'crouch') { $lean = 2; $arm = -2 }
    elseif ($Pose -eq 'gut') { $lean = 4; $arm = 11 }
    elseif ($Pose -eq 'back') { $lean = -3; $arm = 0 }
    elseif ($Pose -eq 'flurry') { $lean = 3; $arm = 10 }
    elseif ($Pose -eq 'flurry2') { $lean = 3; $arm = 13 }
    elseif ($Pose -eq 'upper') { $lean = 2; $arm = 6 }
    elseif ($Pose -eq 'spin') { $lean = 0; $arm = 4 }
    elseif ($Pose -eq 'kick') { $lean = 4; $kick = 14; $arm = 2 }
    elseif ($Pose -eq 'aura') { $lean = 0; $arm = 3 }
    elseif ($Pose -eq 'dropwind') { $lean = -3; $arm = -5 }
    elseif ($Pose -eq 'dash') { $lean = 6; $arm = 8 }
    elseif ($Pose -eq 'droppunch') { $lean = 5; $arm = 14 }
    elseif ($Pose -eq 'hurt') { $lean = -4 }
    elseif ($Pose -eq 'tired') { $lean = 1 }

    $cx = $X + 12 + ($lean * $face)
    $headY = $feet - $h + 9
    if ($Pose -eq 'crouch') { $headY += 3; $feet += 0 }
    $hipY = $feet - 14
    $shoulderY = $headY + 11

    if ([int]$script:Fight.Aura -gt 0) {
        $lvl = [int]$script:Fight.Aura
        Fill-Ellipse $cx ($headY + 12) (12 + $lvl) (16 + $lvl) 17
        Fill-Ellipse $cx ($headY + 10) (8 + $lvl) (12 + $lvl) 18
    }

    # long hair, light enough to read against the night sky
    Fill-Ellipse ($cx - $face * 1) ($headY - 1) 9 8 15
    Fill-Ellipse ($cx - $face * 2) ($headY + 1) 7 7 14
    Draw-ThickLine ($cx - $face * 5) ($headY + 2) ($cx - $face * 9) ($shoulderY + 10) 2 15
    Draw-ThickLine ($cx - $face * 3) ($headY + 3) ($cx - $face * 7) ($shoulderY + 14) 2 14
    Draw-ThickLine ($cx + $face * 2) ($headY - 5) ($cx + $face * 7) ($headY - 10) 1 15
    Draw-ThickLine ($cx - 1) ($headY - 6) ($cx - $face * 2) ($headY - 11) 1 15
    Draw-ThickLine ($cx + $face * 4) ($headY - 2) ($cx + $face * 8) ($headY + 4) 1 15

    # legs / kick
    if ($kick -gt 0) {
        Draw-ThickLine ($cx - 2) $hipY ($cx - 3) ($feet - 2) 2 16
        Draw-ThickLine ($cx + 2) $hipY ($cx + $face * $kick) ($hipY + 2) 2 16
        Fill-Ellipse ($cx + $face * ($kick + 2)) ($hipY + 2) 2 2 21
    } else {
        Draw-ThickLine ($cx - 3) $hipY ($cx - 4) $feet 2 16
        Draw-ThickLine ($cx + 3) $hipY ($cx + 4) $feet 2 16
        Fill-Rect ($cx - 6) ($feet - 1) 4 2 21
        Fill-Rect ($cx + 2) ($feet - 1) 4 2 21
    }

    # bare muscular torso
    Fill-Rect ($cx - 6) $shoulderY 13 ($hipY - $shoulderY) 12
    Fill-Ellipse ($cx - 3) ($shoulderY + 4) 3 3 13
    Fill-Ellipse ($cx + 3) ($shoulderY + 4) 3 3 13
    Fill-Rect ($cx - 5) ($hipY - 1) 11 3 16

    # arms
    Draw-ThickLine ($cx - $face * 5) ($shoulderY + 2) ($cx - $face * 8) ($shoulderY + 11) 2 12
    $fistX = $cx + $face * (8 + $arm)
    $fistY = $shoulderY + 5
    if ($Pose -eq 'upper') { $fistY = $shoulderY - 6; $fistX = $cx + $face * 6 }
    if ($Pose -eq 'dropwind') { $fistX = $cx - $face * 4; $fistY = $shoulderY + 2 }
    Draw-ThickLine ($cx + $face * 5) ($shoulderY + 2) $fistX $fistY 2 12
    Fill-Ellipse $fistX $fistY 2 2 13
    if ($Pose -eq 'dash' -or $Pose -eq 'flurry2' -or $Pose -eq 'droppunch') {
        Draw-ThickLine ($fistX - $face * 5) $fistY ($fistX - $face * 13) ($fistY + 1) 1 19
    }

    # face
    Fill-Ellipse $cx $headY 6 6 12
    Set-Pix ($cx + $face * 2) ($headY) 21
    Set-Pix ($cx + $face * 4) ($headY) 21
    Set-Pix ($cx + $face * 2) ($headY + 3) 21
}

function Draw-RingPix([int]$CX, [int]$CY, [int]$R, [byte]$C) {
    if ($R -le 0) { return }
    $steps = [Math]::Max(18, $R * 6)
    for ($i = 0; $i -lt $steps; $i++) {
        $ang = (2.0 * [Math]::PI * $i) / $steps
        $x = [int][Math]::Round($CX + [Math]::Cos($ang) * $R)
        $y = [int][Math]::Round($CY + [Math]::Sin($ang) * $R * 0.7)
        Set-Pix $x $y $C
        Set-Pix ($x + 1) $y $C
    }
}

function Get-ClashY {
    $ground = [int]$script:Fight.Ground
    if ([string]$script:Fight.KJPose -eq 'dropkick') {
        return ($ground - 16 - [int]$script:Fight.KJLift)
    }
    return ($ground - 18)
}

function Draw-Beam {
    $y = Get-ClashY
    $footX = Get-KJDropkickFootX
    $heroFist = Get-HeroThrustFistX
    $contact = [int](($footX + $heroFist) / 2)
    # red energy comes off the boot soles, above and below the feet so the boots stay readable
    for ($i = 0; $i -le 14; $i++) {
        $x = $footX - $i
        if ($x -lt 1) { break }
        $wave = 2 + (($i + [int]$script:Tick) % 3)
        Set-Pix $x ($y - 12 - $wave) 23
        Set-Pix $x ($y - 11 - $wave) 18
        Set-Pix $x ($y + 12 + $wave) 23
        Set-Pix $x ($y + 13 + $wave) 17
        if ($i -lt 4) {
            Set-Pix ($footX + 1) ($y - 10 + $i) 18
            Set-Pix ($footX + 1) ($y + 8 - $i) 23
        }
    }
    for ($x = $footX; $x -le ($contact + 1); $x++) {
        Set-Pix $x ($y - 8) 23
        Set-Pix $x ($y + 8) 18
    }
    # gold pressure comes off the Serious Punch, clear of the glove
    $goldEnd = $heroFist + 12
    if ($goldEnd -gt ($script:PW - 2)) { $goldEnd = $script:PW - 2 }
    for ($x = ($heroFist + 5); $x -le $goldEnd; $x++) {
        $thick = 2 + (($x + [int]$script:Tick) % 3)
        Set-Pix $x ($y - 6 - $thick) 22
        Set-Pix $x ($y + 6 + $thick) 22
        if (($x + [int]$script:Tick) % 3 -eq 0) { Set-Pix $x ($y + 10 + $thick) 20 }
    }
}

function Draw-ClashCore {
    $footX = Get-KJDropkickFootX
    $heroFist = Get-HeroThrustFistX
    $contact = [int](($footX + $heroFist) / 2)
    $y = Get-ClashY
    # small flash between the soles and the glove, not a cover over either
    Fill-Ellipse $contact ($y - 7) 2 2 29
    Fill-Ellipse $contact ($y + 7) 2 2 18
    Set-Pix $contact $y 20
    Set-Pix ($contact + 1) ($y - 1) 26
}

function Draw-DustCloud {
    $n = [int]$script:Fight.Dust
    if ($n -le 0) { return }
    $ground = [int]$script:Fight.Ground
    for ($i = 0; $i -lt (10 + $n * 4); $i++) {
        $x = 6 + (($i * 17 + [int]$script:Tick) % [Math]::Max(1, $script:PW - 12))
        $y = $ground - 4 - ($i % (3 + $n))
        Fill-Ellipse $x $y 3 2 24
    }
}

function Draw-DeathMark {
    $n = [int]$script:Fight.Death
    if ($n -le 0) { return }
    $word = 'DEATH'
    $shown = $n
    if ($shown -gt 5) { $shown = 5 }
    $glyph = @{
        D = @('11110','10001','10001','10001','11110')
        E = @('11111','10000','11110','10000','11111')
        A = @('01110','10001','11111','10001','10001')
        T = @('11111','00100','00100','00100','00100')
        H = @('10001','10001','11111','10001','10001')
    }
    $scale = 2
    $letterW = 6 * $scale
    $originX = [int](($script:PW - (5 * $letterW)) / 2)
    $originY = 3
    for ($gi = 0; $gi -lt $shown; $gi++) {
        $rows = $glyph[$word[$gi].ToString()]
        for ($ry = 0; $ry -lt 5; $ry++) {
            for ($rx = 0; $rx -lt 5; $rx++) {
                if ($rows[$ry][$rx] -eq [char]'1') {
                    Fill-Rect ($originX + ($gi * $letterW) + ($rx * $scale)) ($originY + ($ry * $scale)) $scale $scale 26
                }
            }
        }
    }
}

function Draw-Bubble {
    if (-not $script:Fight.Line) { return }
    $who = [string]$script:Fight.Speaker
    $text = [string]$script:Fight.Line
    if ($text.Length -gt ($script:CW - 4)) { $text = $text.Substring(0, $script:CW - 4) }
    $anchorPx = [int]($script:Fight.KJX + 12)
    $fg = [byte]20
    if ($who -eq 'Hero') {
        $anchorPx = [int]($script:Fight.HeroX + 12)
        $fg = [byte]6
    } elseif ($who -eq 'KJ') {
        $fg = [byte]18
    }
    $col = [int]($anchorPx - ($text.Length / 2))
    if ($col -lt 1) { $col = 1 }
    if (($col + $text.Length) -ge $script:CW) { $col = $script:CW - $text.Length - 1 }
    $headRow = [int]((([int]$script:Fight.Ground - [int]$script:Fight.FigH) / 2) - 1)
    if ($headRow -lt 2) { $headRow = 2 }
    $boxW = $text.Length + 2
    $boxCol = $col - 1
    if ($boxCol -lt 0) { $boxCol = 0 }
    Fill-Rect ($boxCol) (($headRow - 1) * 2) ($boxW) 6 21
    Set-Overlay $col $headRow $text $fg
    $tail = [int]($anchorPx)
    if ($tail -lt 1) { $tail = 1 }
    if ($tail -ge ($script:CW - 1)) { $tail = $script:CW - 2 }
    Set-Overlay $tail ($headRow + 1) 'v' $fg
}

function Draw-Scene {
    Clear-Pixels
    if ($script:Fight.FlashWhite) {
        Fill-Rect 0 0 $script:PW $script:PH 20
        Show-Frame
        return
    }
    Draw-Sky
    if ([string]$script:Fight.KJPose -eq 'dropkick') {
        Draw-Hero ([int]$script:Fight.HeroX) ([string]$script:Fight.HeroPose)
        Draw-KJ ([int]$script:Fight.KJX) ([string]$script:Fight.KJPose)
    } else {
        Draw-KJ ([int]$script:Fight.KJX) ([string]$script:Fight.KJPose)
        Draw-Hero ([int]$script:Fight.HeroX) ([string]$script:Fight.HeroPose)
    }
    if ([int]$script:Fight.Beam -gt 0) {
        Draw-Beam
        Draw-ClashCore
    }
    $pose = [string]$script:Fight.HeroPose
    if ($pose -eq 'punch' -or $pose -eq 'smear' -or $pose -eq 'thrust' -or $pose -eq 'barrageA' -or $pose -eq 'barrageB') {
        $sx = [int]$script:Fight.KJX + 18
        $sy = [int]$script:Fight.Ground - [int]([int]$script:Fight.FigH * 0.55)
        if ([string]$script:Fight.KJPose -eq 'dropkick') {
            $sx = Get-KJDropkickFootX
            $sy = (Get-ClashY)
        }
        if ($pose -eq 'barrageA' -or $pose -eq 'barrageB') {
            # hit sparks on KJ's body, left of the gloves so both red fists stay readable
            $hitX = [int]$script:Fight.KJX + 8
            $hitY = $sy
            if ($pose -eq 'barrageA') { $hitY = $sy - 6 } else { $hitY = $sy + 5 }
            Fill-Ellipse $hitX $hitY 2 2 19
            Set-Pix ($hitX - 2) ($hitY - 2) 20
            Set-Pix ($hitX + 2) ($hitY + 2) 29
            Set-Pix ($hitX - 1) ($hitY + 3) 19
            Set-Pix ($hitX + 1) ($hitY - 3) 20
        } else {
            Fill-Ellipse $sx $sy 3 3 19
            Fill-Ellipse ($sx + 3) ($sy - 2) 1 1 20
            Set-Pix ($sx - 2) ($sy + 2) 29
        }
    }
    $kpose = [string]$script:Fight.KJPose
    if ($kpose -eq 'gut' -or $kpose -eq 'flurry' -or $kpose -eq 'flurry2' -or $kpose -eq 'kick' -or $kpose -eq 'droppunch') {
        $sx = [int]$script:Fight.HeroX + 4
        $sy = [int]$script:Fight.Ground - [int]([int]$script:Fight.FigH * 0.5)
        Fill-Ellipse $sx $sy 3 3 19
        Set-Pix ($sx + 3) ($sy - 1) 20
    }
    if ($kpose -eq 'dropkick') {
        $sx = Get-KJDropkickFootX
        $sy = Get-ClashY
        # sparks just past the soles so the boots stay readable
        Set-Pix ($sx + 2) ($sy - 9) 19
        Set-Pix ($sx + 3) ($sy + 9) 20
        Set-Pix ($sx + 1) ($sy - 11) 18
        Set-Pix ($sx + 2) ($sy + 11) 18
    }
    Draw-DustCloud
    Draw-GroundPix
    Draw-DeathMark
    Draw-Bubble
    Show-Frame
}

function Present([int]$Ms) {
    $script:Tick = [int]$script:Tick + 1
    Draw-Scene
    Wait-Frame $Ms
}

function Hold-Scene([int]$Ms) {
    $left = $Ms
    while ($left -gt 0) {
        $slice = 40
        if ($left -lt $slice) { $slice = $left }
        Present $slice
        $left -= $slice
    }
}

function Say([string]$Who, [string]$Line, [int]$Ms) {
    $script:Fight.Speaker = $Who
    $script:Fight.Line = $Line
    Hold-Scene $Ms
}

function Clear-Say {
    $script:Fight.Speaker = ''
    $script:Fight.Line = ''
}

function Tween-X([string]$Who, [int]$To, [int]$Frames, [int]$Ms) {
    $key = 'KJX'
    if ($Who -eq 'Hero') { $key = 'HeroX' }
    $from = [int]$script:Fight[$key]
    for ($i = 1; $i -le $Frames; $i++) {
        $script:Fight[$key] = [int]($from + ($To - $from) * ($i / [double]$Frames))
        Present $Ms
    }
    $script:Fight[$key] = $To
}

function Invoke-Shake([int]$Amp, [int]$Frames) {
    for ($i = 0; $i -lt $Frames; $i++) {
        $script:ShakeX = Get-Random -Minimum (-$Amp) -Maximum ($Amp + 1)
        $script:ShakeY = Get-Random -Minimum -1 -Maximum 2
        Present 32
    }
    $script:ShakeX = 0
    $script:ShakeY = 0
}

function Flash-White([int]$Ms) {
    $script:Fight.FlashWhite = $true
    Draw-Scene
    Wait-Frame $Ms
    $script:Fight.FlashWhite = $false
}

# ---------------------------------------------------------------------------
# Fight
# ---------------------------------------------------------------------------

function Play-Title {
    for ($f = 0; $f -lt 16; $f++) {
        Clear-Pixels
        Draw-Sky
        Draw-GroundPix
        $title = 'TERMINAL BATTLEGROUNDS'
        $sub = 'KJ  vs  THE STRONGEST HERO'
        $shown = [int](($f + 1) / 16.0 * $title.Length)
        if ($shown -gt $title.Length) { $shown = $title.Length }
        Set-Overlay ([int](($script:CW - $title.Length) / 2)) ([int]($script:CH / 2) - 1) $title.Substring(0, $shown) 22
        if ($f -gt 10) {
            Set-Overlay ([int](($script:CW - $sub.Length) / 2)) ([int]($script:CH / 2) + 1) $sub 6
        }
        Show-Frame
        Wait-Frame 36
    }
    Wait-Frame 400
}

function Play-Intro {
    $script:Fight = New-Fight
    $script:Fight.KJX = -20
    $script:Fight.HeroX = $script:PW + 4
    Tween-X 'KJ' 16 10 36
    # hero walks in from the right; tween manually
    $from = [int]$script:Fight.HeroX
    $to = $script:PW - 40
    for ($i = 1; $i -le 10; $i++) {
        $script:Fight.HeroX = [int]($from + ($to - $from) * ($i / 10.0))
        Present 36
    }
    Say 'Hero' "I'm The Strongest Hero." 1000
    Say 'KJ' "I'm KJ." 900
    Say 'Hero' 'Show me something real.' 1000
    Say 'KJ' 'Watch closely.' 900
    Clear-Say
    Hold-Scene 200
}

function Close-In {
    # Leave a gap so both fists, and the afterimages behind them, stay readable.
    $target = [int]$script:Fight.KJX + 30
    Tween-X 'Hero' $target 8 34
}

function Play-Consecutive {
    Close-In
    $script:Fight.HeroPose = 'wind'
    Say 'Hero' 'Consecutive Punches!' 900
    $script:Fight.HeroPose = 'wind'
    Hold-Scene 160
    $kjHome = [int]$script:Fight.KJX
    for ($i = 0; $i -lt 16; $i++) {
        if ($i % 2 -eq 0) { $script:Fight.HeroPose = 'barrageA' } else { $script:Fight.HeroPose = 'barrageB' }
        $script:Fight.KJPose = 'hurt'
        $nudge = 0
        if ($i % 2 -eq 0) { $nudge = -1 }
        $script:Fight.KJX = $kjHome + $nudge
        Present 36
        if ($i % 4 -eq 0) { Flash-White 12 }
        Hold-Scene 28
    }
    Invoke-Shake 2 4
    $script:Fight.HeroPose = 'idle'
    $script:Fight.KJPose = 'idle'
    $script:Fight.KJX = $kjHome
    Clear-Say
    Hold-Scene 240
}

function Play-Ravage {
    $script:Fight.KJPose = 'crouch'
    Say 'KJ' 'Ravage!' 900
    Hold-Scene 140
    $script:Fight.KJPose = 'gut'
    $script:Fight.HeroPose = 'hurt'
    Present 40
    Flash-White 28
    Invoke-Shake 2 3
    # launch
    $script:Fight.HeroPose = 'hurt'
    Hold-Scene 120
    $script:Fight.KJPose = 'back'
    $script:Fight.KJX = [int]$script:Fight.KJX - 4
    Hold-Scene 140
    $script:Fight.KJX = [int]$script:Fight.KJX + 4
    $script:Fight.KJPose = 'flurry'
    Present 36
    $script:Fight.KJPose = 'flurry2'
    Flash-White 22
    Present 36
    for ($i = 0; $i -lt 4; $i++) {
        if ($i % 2 -eq 0) { $script:Fight.KJPose = 'flurry' } else { $script:Fight.KJPose = 'flurry2' }
        Present 32
    }
    $script:Fight.KJPose = 'upper'
    Flash-White 26
    Invoke-Shake 2 3
    Hold-Scene 120
    $script:Fight.KJPose = 'spin'
    Hold-Scene 120
    $script:Fight.KJPose = 'kick'
    Present 40
    Flash-White 28
    $script:Fight.HeroX = [int]$script:Fight.HeroX + 6
    Invoke-Shake 3 4
    $script:Fight.Cracks = 2
    Hold-Scene 180
    $script:Fight.KJPose = 'idle'
    $script:Fight.HeroPose = 'idle'
    $script:Fight.HeroX = [int]$script:Fight.HeroX - 4
    Clear-Say
    Hold-Scene 200
}

function Play-DeathCounter {
    $script:Fight.HeroPose = 'counter'
    $script:Fight.HeroGlow = 1
    Say 'Hero' 'Serious Mode!' 900
    Say 'Hero' 'Death Counter.' 900
    $script:Fight.KJPose = 'dash'
    Tween-X 'KJ' ([int]$script:Fight.HeroX - 26) 6 32
    # vanish and reappear behind
    Flash-White 30
    $kjNow = [int]$script:Fight.KJX
    $heroNow = $kjNow - 44
    if ($heroNow -lt 2) {
        $shift = 2 - $heroNow
        $kjNow += $shift
        $heroNow = 2
        $script:Fight.KJX = $kjNow
    }
    $script:Fight.HeroX = $heroNow
    $script:Fight.HeroFace = 1
    $script:Fight.KJFace = -1
    $script:Fight.KJPose = 'hurt'
    $script:Fight.HeroPose = 'counter'
    Hold-Scene 160
    Clear-Say
    for ($n = 1; $n -le 5; $n++) {
        $script:Fight.Death = $n
        Hold-Scene 140
    }
    $script:Fight.Death = 5
    # Spare: the red fist stops an inch from KJ's face, then a freeze.
    $script:Fight.HeroPose = 'spare'
    $script:Fight.KJPose = 'hurt'
    $script:Zoom = 1.0
    Hold-Scene 640
    $script:Fight.Death = 0
    Say 'Hero' '...Nah. One punch would end this too fast.' 1400
    Say 'KJ' 'Big mistake.' 1000
    # reset sides
    $script:Fight.HeroFace = -1
    $script:Fight.KJFace = 1
    $script:Fight.KJX = 16
    $script:Fight.HeroX = $script:PW - 42
    $script:Fight.KJPose = 'idle'
    $script:Fight.HeroPose = 'idle'
    $script:Fight.HeroGlow = 0
    Clear-Say
    Hold-Scene 180
}

function Play-Twenty {
    $script:Fight.KJPose = 'aura'
    Say 'KJ' '20 Series!' 900
    for ($a = 1; $a -le 6; $a++) {
        $script:Fight.Aura = $a
        Invoke-Shake 1 1
        Hold-Scene 50
    }
    $script:Fight.Aura = 6
    Clear-Say
    Hold-Scene 160
}

function Play-Clash {
    $script:Fight.HeroPose = 'serious'
    $script:Fight.KJPose = 'dropwind'
    Say 'Hero' 'Serious Punch!' 900
    Say 'KJ' '20-20-20 Dropkick!' 900
    Clear-Say

    # stage 1 already in wind poses
    Hold-Scene 180
    # stage 2 rush punch
    $script:Fight.KJPose = 'dash'
    $mid = [int]($script:PW / 2)
    Tween-X 'KJ' ($mid - 22) 7 30
    $script:Fight.KJPose = 'droppunch'
    Flash-White 30
    Hold-Scene 80
    # stage 3 flying dropkick: leap, body goes flat, feet lead
    $script:Fight.KJPose = 'crouch'
    Hold-Scene 70
    $script:Fight.HeroPose = 'thrust'
    $script:Fight.HeroX = $mid + 28
    $script:Fight.KJPose = 'dropkick'
    $span = Get-KJFootSpan
    $fromX = [int]$script:Fight.KJX
    $contact = Get-DropkickContactX
    $toX = $contact - $span
    for ($i = 1; $i -le 12; $i++) {
        $t = $i / 12.0
        $script:Fight.KJLift = [int](12 * $t)
        $script:Fight.KJX = [int]($fromX + ($toX - $fromX) * $t)
        Present 32
    }
    $script:Fight.KJLift = 12
    $script:Fight.KJX = $toX
    $script:Zoom = 1.0
    Hold-Scene 280

    # beam struggle: KJ stays airborne in the kick, energy off the feet
    $script:Fight.Beam = 1
    $script:Fight.Cracks = 3
    for ($i = 0; $i -lt 48; $i++) {
        $push = [int]([Math]::Sin($i / 3.0) * 6)
        $script:Fight.BeamPush = $push
        $script:Fight.HeroX = $mid + 28 + $push
        $script:Fight.KJX = (Get-DropkickContactX) - $span
        $liftBob = 0
        if (($i % 6) -lt 3) { $liftBob = 1 }
        $script:Fight.KJLift = 12 + $liftBob
        if ($i % 4 -eq 0) { Invoke-Shake 2 1 } else { Present 40 }
        if ($i -eq 18) { $script:Fight.Cracks = 5 }
    }
    Flash-White 90
    $script:Fight.Beam = 0
    $script:Zoom = 1.0
    $script:Fight.Dust = 5
    for ($d = 5; $d -ge 1; $d--) {
        $script:Fight.Dust = $d
        Hold-Scene 120
    }
    $script:Fight.Dust = 0
    $script:Fight.KJLift = 0
    $script:Fight.KJX = 14
    $script:Fight.HeroX = $script:PW - 40
    $script:Fight.KJPose = 'tired'
    $script:Fight.HeroPose = 'tired'
    $script:Fight.Aura = 0
    Hold-Scene 280
}

function Draw-BigDraw {
    Clear-Pixels
    Draw-Sky
    Draw-KJ 14 'tired'
    Draw-Hero ($script:PW - 40) 'tired'
    Draw-GroundPix
    $word = 'DRAW'
    $scale = 2
    if ($script:CW -ge 110) { $scale = 3 }
    $glyph = @{
        D = @('11110','10001','10001','10001','11110')
        R = @('11110','10001','11110','10100','10001')
        A = @('01110','10001','11111','10001','10001')
        W = @('10001','10001','10101','10101','01010')
    }
    $originX = [int](($script:PW - (4 * 6 * $scale)) / 2)
    $originY = 6
    for ($gi = 0; $gi -lt 4; $gi++) {
        $rows = $glyph[$word[$gi].ToString()]
        for ($ry = 0; $ry -lt 5; $ry++) {
            for ($rx = 0; $rx -lt 5; $rx++) {
                if ($rows[$ry][$rx] -eq [char]'1') {
                    Fill-Rect ($originX + ($gi * 6 * $scale) + $rx * $scale) ($originY + $ry * $scale) $scale $scale 22
                }
            }
        }
    }
    Show-Frame
}

function Play-Draw {
    Say 'Hero' 'Not bad.' 900
    Say 'KJ' 'Next time.' 800
    Say 'Hero' 'Next time.' 800
    Clear-Say
    for ($i = 0; $i -lt 16; $i++) {
        Draw-BigDraw
        Wait-Frame 70
    }
    Wait-Frame 500
}

function Play-Scene([string]$Name) {
    $size = Get-TermSize
    Select-ColorMode
    Initialize-Palette
    Initialize-Pixels $size.W $size.H
    $script:ShakeX = 0
    $script:ShakeY = 0
    $script:Zoom = 1.0
    $script:Tick = 0
    $script:Fight = $null

    switch ($Name) {
        'Intro' {
            Play-Title
            Play-Intro
        }
        'Combo' {
            Play-Intro
            Play-Consecutive
            Play-Ravage
            Play-DeathCounter
        }
        'Ultimate' {
            Play-Intro
            Play-Twenty
            Play-Clash
            Play-Draw
        }
        default {
            Play-Title
            Play-Intro
            Play-Consecutive
            Play-Ravage
            Play-DeathCounter
            Play-Twenty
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
