# Hyperbox installer for Windows: irm https://hyperbox.email/install.ps1 | iex
#
# It takes the release's Setup.exe for this PC's processor (x64, or ARM64: a beta), checks it
# against the release's SHA256SUMS, and runs it with no dialogs. Setup.exe installs Hyperbox for
# this user (%LocalAppData%\Hyperbox, no administrator), with the Microsoft C++ runtime when the
# PC lacks it, a Start menu and a desktop shortcut; the app then updates itself. It looks only at
# that install: an older one is updated, the same or a newer one left as it is. docs/install.md
# has the same steps by hand. Everything runs from the last line, so a cut download runs nothing.
#
# `iex` passes no arguments, so the options are environment variables (all optional):
#   $env:HYPERBOX_VERSION = 'X.Y.Z'    install this release, not the latest
#   $env:HYPERBOX_UNINSTALL = '1'      remove Hyperbox; the mail, settings and secrets stay
#   $env:HYPERBOX_FORCE = '1'          install also when the same or a newer version is installed
#   $env:HYPERBOX_RELEASE_BASE_URL     a mirror of https://github.com/RadiatorTwo/hyperbox/releases,
#                                      with the same layout: latest/download/<file>,
#                                      download/vX.Y.Z/<file>
#   $env:NO_COLOR = '1'                no colors and no animation
# A downloaded copy takes them as parameters too: .\install.ps1 -Version X.Y.Z -Uninstall -Force
#
# In a console that takes escape codes (Windows 10 and 11), it animates as install.sh does: the
# icon, spinners, a progress bar. Windows PowerShell 5.1 reads this file in the ANSI code page, so
# it is ASCII only and makes every other sign from its code. The console's own font (Consolas)
# has only some signs; Windows Terminal's has them all.
param(
    [string]$Version = $env:HYPERBOX_VERSION,
    [switch]$Uninstall = ($env:HYPERBOX_UNINSTALL -eq '1'),
    [switch]$Force = ($env:HYPERBOX_FORCE -eq '1')
)

$Repo = 'RadiatorTwo/hyperbox'
# Setup.exe's install: its folder and its entry in Settings > Apps (Velopack, packaging/windows).
$InstallDir = Join-Path $env:LOCALAPPDATA 'Hyperbox'
$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Hyperbox'

# --- output -------------------------------------------------------------------------------------

$E = [char]27
$Reset = "$E[0m"
$Bold = "$E[1m"

# Animations and colors when the console takes escape codes and the output is not a pipe or a file.
function Initialize-Output {
    $script:Fancy = $false
    $script:Cols = 80
    $vt = $false
    try { $vt = [bool]$Host.UI.SupportsVirtualTerminal } catch { }
    $redirected = $true
    try { $redirected = [Console]::IsOutputRedirected } catch { }
    try { $script:Cols = [int]$Host.UI.RawUI.WindowSize.Width } catch { }
    if ($script:Cols -lt 20) { $script:Cols = 80 }
    if (-not $vt -or $redirected -or $env:NO_COLOR) { return }
    $script:Fancy = $true
    # Windows Terminal's font has every sign; the console's Consolas lacks the braille and stars.
    $rich = [bool]$env:WT_SESSION
    $script:Accent = Get-Rgb 138 128 255
    $script:Green = "$E[32m"
    $script:Yellow = "$E[33m"
    $script:Red = "$E[31m"
    # The console draws no faint text: a grey that reads on its blue and on black.
    if ($rich) { $script:Dim = "$E[2m" } else { $script:Dim = Get-Rgb 150 150 170 }
    $script:Hide = "$E[?25l"
    $script:Show = "$E[?25h"
    if ($rich) {
        $script:Spin = 0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F | ForEach-Object { [string][char]$_ }
        $script:Signs = @{ say = [string][char]0x203A; ok = [string][char]0x2713; warn = [string][char]0x25B2; err = [string][char]0x2717 }
        $script:Corners = 0x256D, 0x256E, 0x2570, 0x256F | ForEach-Object { [char]$_ }
        $script:Stars = [string][char]0x2727, [string][char]0x2726
        $script:Partial = 0x258F, 0x258E, 0x258D, 0x258C, 0x258B, 0x258A, 0x2589 | ForEach-Object { [string][char]$_ }
    } else {
        $script:Spin = 0x2591, 0x2592, 0x2593, 0x2588, 0x2593, 0x2592 | ForEach-Object { [string][char]$_ }
        $script:Signs = @{ say = '>'; ok = [string][char]0x221A; warn = '!'; err = 'x' }
        $script:Corners = 0x250C, 0x2510, 0x2514, 0x2518 | ForEach-Object { [char]$_ }
        $script:Stars = '+', '*'
        $script:Partial = '', '', '', [string][char]0x258C, [string][char]0x258C, [string][char]0x258C, [string][char]0x258C
    }
}

function Out-Raw([string]$Text) { $Host.UI.Write($Text) }
function Get-Rgb([double]$R, [double]$G, [double]$B, [int]$Layer = 38) {
    return "$E[$Layer;2;$([int][math]::Floor($R + 0.5));$([int][math]::Floor($G + 0.5));$([int][math]::Floor($B + 0.5))m"
}
# Step I of N on the icon's front, from its light rim to its face.
function Get-Gradient([int]$I, [int]$N) { return Get-Rgb (169 - 63 * $I / $N) (162 - 71 * $I / $N) (255 - 10 * $I / $N) }
function Get-Mix([double]$A, [double]$B, [double]$T) { return $A + ($B - $A) * $T }

function Show-Header {
    Write-Host ''
    if (-not $script:Fancy) {
        Write-Host '  Hyperbox' -ForegroundColor Magenta -NoNewline
        Write-Host ' - hyper fast email client for the modern human, written in Rust'
        Write-Host ''
        return
    }
    if ($script:Cols -ge 52) {
        Show-Intro
    } else {
        $h = [string][char]0x2500
        Out-Raw "   $($script:Accent)$([char]0x250C)$($h * 7)$([char]0x2510)$Reset`n"
        Out-Raw "   $($script:Accent)$([char]0x2502) $([char]0x250C)$($h * 3)$([char]0x2510) $([char]0x2502)$Reset  ${Bold}Hyperbox$Reset installer`n"
        Out-Raw "   $($script:Accent)$([char]0x2514)$h$([char]0x2534)$($h * 3)$([char]0x2534)$h$([char]0x2518)$Reset  $($script:Dim)hyperbox.email$Reset`n"
    }
    Write-Host ''
}

# The brand's icon (crates/desktop/data/icons/brand/hyperbox.svg) at 12x12 pixels builds up from
# its base, then the floor of the box lights up; beside it the wordmark (10 pixels high) writes
# itself in behind a bright edge. A cell holds two pixels (upper and lower half block). A console
# under 80 columns gets the name in text. The same as install.sh's intro.
function Show-Intro {
    $pal = @{
        a = 238, 237, 254; b = 167, 160, 243; c = 149, 142, 220; d = 131, 120, 251
        e = 111, 97, 245; f = 107, 92, 246; g = 102, 87, 238; h = 97, 82, 235
        i = 77, 64, 190; j = 64, 48, 195; k = 60, 44, 193; l = 50, 35, 172
    }
    $icon = '.....cc.....', '...cillic...', '.bhllccllib.', 'dbicaaaacidh', 'eedbaaaabejj', 'eeefdbbhkkjj',
        'feeeffjkjjjj', 'ffffffjkkkkj', 'geggfgjkkkjk', '.ggfghjkjkk.', '...hgfjkk...', '.....il.....'
    $word = '##................................##..................',
        '##................................##..................',
        '######.##..##.######.######.#####.######.######.##..##',
        '######.##..##.######.##..##.#####.######.######.##..##',
        '##..##.##..##.##..##.######.##....##..##.##..##..####.',
        '##..##.##..##.##..##.##.....##....##..##.##..##..####.',
        '##..##.######.######.######.##....######.######.##..##',
        '##..##.######.######.######.##....######.######.##..##',
        '...........##.##......................................',
        '.......######.##......................................'
    $tag1 = 'Hyper fast email client'
    $tag2 = 'for the modern human,'
    $tag3 = 'written in Rust.'
    $upper = [char]0x2580
    $lower = [char]0x2584
    $full = [char]0x2588
    $wide = $script:Cols -ge 80
    $last = 28
    $ih = $icon.Count
    $iw = $icon[0].Length
    $ww = $word[0].Length
    $wh = $word.Count
    # One more row under the icon for the last line of text.
    $rows = $ih / 2 + 1
    $rng = New-Object Random 7
    $due = New-Object 'double[,]' $iw, $ih
    $lit = New-Object 'bool[,]' $iw, $ih
    for ($y = 0; $y -lt $ih; $y++) {
        for ($x = 0; $x -lt $iw; $x++) {
            $due[$x, $y] = ($ih - 1 - $y) * 0.55 + $rng.NextDouble() * 3
            $c = [string]$icon[$y][$x]
            $lit[$x, $y] = $c -ne '.' -and (0.3 * $pal[$c][0] + 0.59 * $pal[$c][1] + 0.11 * $pal[$c][2]) -gt 170
        }
    }
    # The pixel's color at frame F, or nothing while it does not show. A new pixel flashes.
    function Get-Pixel([int]$X, [int]$Y, [int]$F) {
        if ($Y -ge $ih) { return $null }
        $c = [string]$icon[$Y][$X]
        if ($c -eq '.' -or $F -lt $due[$X, $Y]) { return $null }
        $r, $g, $b = $pal[$c]
        if ($lit[$X, $Y]) {
            $k = [math]::Min(1, [math]::Max(0, ($F - 9) / 8))
            $r = Get-Mix 52 $r $k; $g = Get-Mix 38 $g $k; $b = Get-Mix 170 $b $k
        }
        $a = $F - $due[$X, $Y]
        if ($a -lt 2) {
            $k = 0.7 * (1 - $a / 2)
            $r = Get-Mix $r 255 $k; $g = Get-Mix $g 255 $k; $b = Get-Mix $b 255 $k
        }
        return , @($r, $g, $b)
    }
    function Get-Typed([string]$Text, [int]$F, [int]$Start) {
        $n = $Text.Length
        if ($F -lt $last) { $n = [math]::Min($n, ($F - $Start) * 4) }
        if ($n -le 0) { return '' }
        return $Text.Substring(0, $n)
    }
    # One row of cells of the wordmark: the bright edge cools to the text color behind it.
    function Get-WordRow([int]$R, [int]$F) {
        if ($R -eq $wh / 2) { return $script:Dim + (Get-Typed "$tag1 $tag2" $F 14) }
        if ($R -eq $wh / 2 + 1) { return $script:Dim + (Get-Typed $tag3 $F 22) }
        if ($R -gt $wh / 2) { return '' }
        $front = ($F - 7) * 4.5
        $sb = New-Object Text.StringBuilder
        $cur = ''
        for ($x = 0; $x -lt $ww -and $x -le $front; $x++) {
            $t = $word[2 * $R][$x] -eq '#'
            $b = $word[2 * $R + 1][$x] -eq '#'
            if ($t -and $b) { $ch = $full } elseif ($t) { $ch = $upper } elseif ($b) { $ch = $lower } else { $ch = ' ' }
            $d = $front - $x
            if ($d -lt 10) { $want = Get-Rgb (Get-Mix 235 138 ($d / 10)) (Get-Mix 232 128 ($d / 10)) 255 } else { $want = "$E[39m" }
            if ($ch -ne ' ' -and $want -ne $cur) { [void]$sb.Append($want); $cur = $want }
            [void]$sb.Append($ch)
        }
        return $sb.ToString()
    }
    function Get-TextRow([int]$R, [int]$F) {
        switch ($R) {
            1 { return $Bold + (Get-Typed 'Hyperbox' $F 7) }
            2 { return $script:Dim + (Get-Typed $tag1 $F 10) }
            3 { return $script:Dim + (Get-Typed $tag2 $F 12) }
            4 { return $script:Dim + (Get-Typed $tag3 $F 14) }
            6 { return $script:Accent + (Get-Typed 'hyperbox.email' $F 16) }
        }
        return ''
    }

    Out-Raw $script:Hide
    for ($f = 0; $f -le $last; $f++) {
        $out = New-Object Text.StringBuilder
        if ($f) { [void]$out.Append("$E[${rows}A") }
        for ($r = 0; $r -lt $rows; $r++) {
            [void]$out.Append("`r  ")
            for ($x = 0; $x -lt $iw; $x++) {
                $t = Get-Pixel $x (2 * $r) $f
                $b = Get-Pixel $x (2 * $r + 1) $f
                if ($t -and $b) {
                    [void]$out.Append((Get-Rgb $t[0] $t[1] $t[2]) + (Get-Rgb $b[0] $b[1] $b[2] 48) + $upper + $Reset)
                } elseif ($t) {
                    [void]$out.Append((Get-Rgb $t[0] $t[1] $t[2]) + $upper + $Reset)
                } elseif ($b) {
                    [void]$out.Append((Get-Rgb $b[0] $b[1] $b[2]) + $lower + $Reset)
                } else {
                    [void]$out.Append(' ')
                }
            }
            [void]$out.Append('    ')
            if ($wide) { [void]$out.Append((Get-WordRow $r $f)) } else { [void]$out.Append((Get-TextRow $r $f)) }
            [void]$out.Append("$Reset$E[K`n")
        }
        Out-Raw $out.ToString()
        if ($f -lt $last) { Start-Sleep -Milliseconds 30 }
    }
    Out-Raw $script:Show
}

function Say([string]$Text) {
    if ($script:Fancy) { Out-Raw "  $($script:Accent)$($script:Signs.say)$Reset $Text`n" } else { Write-Host "  $Text" }
}
# A step that is done.
function Ok([string]$Text) {
    if ($script:Fancy) { Out-Raw "  $($script:Green)$($script:Signs.ok)$Reset $Text`n" } else { Write-Host "  $Text" -ForegroundColor Green }
}
function Note([string]$Text) { Write-Host "    $Text" }
function Warn([string]$Text) {
    if ($script:Fancy) { Out-Raw "  $($script:Yellow)$($script:Signs.warn)$Reset $Text`n" } else { Write-Host "  $Text" -ForegroundColor Yellow }
}
# Stops the installer.
function Fail([string]$What, [string]$Next) {
    if ($script:Fancy) { Out-Raw "  $($script:Red)$($script:Signs.err)$Reset $What`n" } else { Write-Host "  $What" -ForegroundColor Red }
    if ($Next) { Note $Next }
    throw 'Hyperbox was not installed.'
}

# A spinner and LABEL with a light that runs over it, until DONE says the work is over. The work
# runs on its own (a .NET task, a process) meanwhile.
function Wait-Work([string]$Label, [scriptblock]$Done) {
    if (-not $script:Fancy) {
        while (-not (& $Done)) { Start-Sleep -Milliseconds 50 }
        return
    }
    Out-Raw $script:Hide
    $i = 0
    while (-not (& $Done)) {
        $light = $i % ($Label.Length + 12) - 4
        $sb = New-Object Text.StringBuilder
        [void]$sb.Append("`r  $($script:Accent)$($script:Spin[$i % $script:Spin.Count])$Reset ")
        for ($j = 0; $j -lt $Label.Length; $j++) {
            if ($j -ge $light - 1 -and $j -le $light + 1) { [void]$sb.Append($Reset) } else { [void]$sb.Append($script:Dim) }
            [void]$sb.Append($Label[$j])
        }
        [void]$sb.Append("$Reset$E[K")
        Out-Raw $sb.ToString()
        $i++
        Start-Sleep -Milliseconds 80
    }
    Out-Raw "`r$Reset$E[K$($script:Show)"
}

# A size in MB with one decimal.
function Get-Mb([double]$Bytes) { return ('{0:0.0} MB' -f ($Bytes / 1MB)) }

# One frame of the download: two lines, drawn over the last frame.
function Show-Progress($State) {
    $width = $State.Width
    $sb = New-Object Text.StringBuilder
    if ($State.Frame) { [void]$sb.Append("$E[1A") }
    [void]$sb.Append("`r  $($script:Accent)$($script:Spin[$State.Frame % $script:Spin.Count])$Reset ${Bold}Downloading $($State.Label)$Reset$E[K`n`r    ")
    $block = [char]0x2588
    $line = [string][char]0x2500
    $i = 0
    if ($State.Total -gt 0) {
        $units = [math]::Min($width * 8, [math]::Floor($State.Got * $width * 8 / $State.Total))
        $full = [math]::Floor($units / 8)
        $light = $State.Frame % ($full + 16) - 8
        for (; $i -lt $full; $i++) {
            if ($i -ge $light - 1 -and $i -le $light + 1) { [void]$sb.Append((Get-Rgb 226 223 255)) } else { [void]$sb.Append($State.Colors[$i]) }
            [void]$sb.Append($block)
        }
        $part = $script:Partial[($units % 8) - 1]
        if ($i -lt $width -and $units % 8 -gt 0 -and $part) {
            [void]$sb.Append($State.Colors[$i] + $part)
            $i++
        }
        $info = '{0,3}%  {1} / {2}' -f [math]::Floor($State.Got * 100 / $State.Total), (Get-Mb $State.Got), (Get-Mb $State.Total)
    } else {
        # No size: a light that goes to and fro.
        $pos = $State.Frame % (2 * $width - 12)
        if ($pos -ge $width - 6) { $pos = 2 * $width - 12 - $pos }
        for (; $i -lt $width; $i++) {
            if ($i -ge $pos -and $i -lt $pos + 6) { [void]$sb.Append($State.Colors[$i] + $block) } else { [void]$sb.Append("$Reset$($script:Dim)$line") }
        }
        $info = Get-Mb $State.Got
    }
    [void]$sb.Append("$Reset$($script:Dim)")
    for (; $i -lt $width; $i++) { [void]$sb.Append($line) }
    [void]$sb.Append($Reset)
    if ($State.Speed -gt 0 -and $script:Cols -ge 80) {
        $dot = "  $($script:Dim)$([char]0xB7)$Reset  "
        $info += "$dot$(Get-Mb $State.Speed)/s"
        if ($State.Total -gt $State.Got) {
            $left = [math]::Floor(($State.Total - $State.Got) / $State.Speed)
            if ($left -ge 60) { $info += "$dot$([math]::Floor($left / 60))m $('{0:00}' -f ($left % 60))s" } else { $info += "$dot${left}s" }
        }
    }
    [void]$sb.Append("  $info$E[K")
    Out-Raw $sb.ToString()
    $State.Frame++
}

# Downloads URI to PATH with a progress bar (a light runs over it), the size, the speed and the
# time left. Stops when the transfer stalls for a minute. Returns the size and the time.
function Get-File([string]$Uri, [string]$Path, [string]$Label) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $task = $script:Http.GetAsync($Uri, [Net.Http.HttpCompletionOption]::ResponseHeadersRead)
    Wait-Work "Downloading $Label" { $task.IsCompleted }
    $response = $task.GetAwaiter().GetResult()
    [void]$response.EnsureSuccessStatusCode()
    $total = 0
    if ($response.Content.Headers.ContentLength) { $total = [long]$response.Content.Headers.ContentLength }
    # The bar takes the width that the numbers leave; a narrow console gets no speed and time.
    if ($script:Cols -ge 80) { $width = $script:Cols - 58 } else { $width = $script:Cols - 33 }
    $width = [math]::Max(10, [math]::Min(40, $width))
    $state = @{ Label = $Label; Width = $width; Total = $total; Got = 0; Frame = 0; Speed = 0
        Colors = @(for ($i = 0; $i -lt $width; $i++) { Get-Gradient $i $width }) }
    if ($script:Fancy) { Out-Raw $script:Hide } else { Say "Downloading $Label..." }
    $in = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $out = [IO.File]::Create($Path)
    try {
        $buffer = New-Object byte[] 262144
        $drawn = -1000
        $markTime = 0
        $markBytes = 0
        $stalled = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $read = $in.ReadAsync($buffer, 0, $buffer.Length)
            while (-not $read.Wait(100)) {
                if ($stalled.Elapsed.TotalSeconds -ge 60) { throw 'The download stalled.' }
                if ($script:Fancy) { Show-Progress $state; $drawn = $clock.ElapsedMilliseconds }
            }
            $n = $read.Result
            if ($n -le 0) { break }
            $out.Write($buffer, 0, $n)
            $state.Got += $n
            $stalled.Restart()
            $now = $clock.ElapsedMilliseconds
            if ($now - $markTime -ge 500) {
                $rate = ($state.Got - $markBytes) * 1000 / ($now - $markTime)
                if ($state.Speed) { $state.Speed = (2 * $state.Speed + $rate) / 3 } else { $state.Speed = $rate }
                $markTime = $now
                $markBytes = $state.Got
            }
            if ($script:Fancy -and $now - $drawn -ge 100) { Show-Progress $state; $drawn = $now }
        }
        if ($script:Fancy) { $state.Total = $state.Got; Show-Progress $state }
    } finally {
        $out.Dispose()
        $in.Dispose()
        $response.Dispose()
        if ($script:Fancy) {
            if ($state.Frame) { Out-Raw "`r$E[1A$E[J" }
            Out-Raw $script:Show
        }
    }
    return $state.Got, $clock.Elapsed.TotalSeconds
}

# A text file of the release, with a spinner.
function Get-Text([string]$Uri, [string]$Label) {
    $task = $script:Http.GetStringAsync($Uri)
    Wait-Work $Label { $task.IsCompleted }
    return $task.GetAwaiter().GetResult()
}

# The last words, in a box in the brand colors; the star twinkles. The text is ASCII.
function Show-Card([string]$Title, [string[]]$Lines) {
    $w = ($Lines + $Title | Measure-Object -Property Length -Maximum).Maximum + 10
    if (-not $script:Fancy -or $w + 4 -gt $script:Cols) {
        Ok $Title
        foreach ($text in $Lines) { Note $text }
        return
    }
    $edge = New-Object Text.StringBuilder
    for ($i = 0; $i -lt $w; $i++) { [void]$edge.Append((Get-Gradient $i $w) + [char]0x2500) }
    $left = (Get-Gradient 0 $w) + [char]0x2502
    $right = (Get-Gradient ($w - 1) $w) + [char]0x2502
    $tl, $tr, $bl, $br = $script:Corners
    $card = @("$(Get-Gradient 0 $w)$tl$edge$(Get-Gradient ($w - 1) $w)$tr", "$left$Reset$(' ' * $w)$right",
        "$left$Reset  $($script:Accent)$($script:Stars[1])$Reset  $Bold$Title$Reset$(' ' * ($w - 5 - $Title.Length))$right",
        "$left$Reset$(' ' * $w)$right")
    foreach ($text in $Lines) { $card += "$left$Reset     $text$(' ' * ($w - 5 - $text.Length))$right" }
    $card += "$left$Reset$(' ' * $w)$right", "$(Get-Gradient 0 $w)$bl$edge$(Get-Gradient ($w - 1) $w)$br"
    Out-Raw $script:Hide
    foreach ($line in $card) {
        Out-Raw "  $line$Reset`n"
        Start-Sleep -Milliseconds 25
    }
    $up = $Lines.Count + 4
    for ($i = 0; $i -lt 6; $i++) {
        Out-Raw "$E[${up}A`r$E[5C$($script:Accent)$($script:Stars[$i % 2])$Reset$E[${up}B"
        Start-Sleep -Milliseconds 90
    }
    Out-Raw "`r$($script:Show)"
}

# The processor of Windows itself. An x64 PowerShell on an ARM PC runs under emulation and says
# AMD64 in its own environment; the system's environment in the registry has the real one.
function Get-HyperboxArch {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
    $arch = (Get-ItemProperty -Path $key -Name PROCESSOR_ARCHITECTURE -ErrorAction SilentlyContinue).PROCESSOR_ARCHITECTURE
    if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    switch ($arch) {
        'AMD64' { return 'x86_64' }
        'ARM64' { return 'arm64' }
        default { return $null }
    }
}

function Find-Line([string]$Text, [string]$Pattern) {
    return ($Text -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match $Pattern } | Select-Object -First 1)
}

function Get-InstalledVersion {
    $entry = Get-ItemProperty -Path $UninstallKey -ErrorAction SilentlyContinue
    if ($entry -and $entry.DisplayVersion) { return [string]$entry.DisplayVersion }
    return $null
}

function Install-Hyperbox {
    Initialize-Output
    try {
        Install-Steps
    } finally {
        if ($script:Fancy) { Out-Raw "$Reset$($script:Show)" }
        if ($script:Http) { $script:Http.Dispose() }
    }
}

function Install-Steps {
    Show-Header

    # Windows PowerShell 5.1 offers TLS 1.0 first, and GitHub needs 1.2.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Add-Type -AssemblyName System.Net.Http
    $script:Http = New-Object Net.Http.HttpClient

    if ($env:OS -ne 'Windows_NT') {
        Fail 'This installer is for Windows.' 'On Linux and macOS: curl -fsSL https://hyperbox.email/install.sh | sh'
    }

    if ($Uninstall) {
        $update = Join-Path $InstallDir 'Update.exe'
        if (-not (Test-Path $update)) { Say 'Hyperbox is not installed; nothing to remove.'; return }
        $p = Start-Process -FilePath $update -ArgumentList 'uninstall', '--silent' -PassThru
        # The exit code reads only with a handle taken before the process ends.
        $null = $p.Handle
        Wait-Work 'Removing Hyperbox' { $p.HasExited }
        $p.WaitForExit()
        if ($p.ExitCode -ne 0) {
            Fail "Hyperbox's uninstaller stopped with code $($p.ExitCode)." 'Remove it in Settings > Apps > Installed apps > Hyperbox.'
        }
        Ok 'Hyperbox is removed.'
        Note "Your mail and settings stay in $env:USERPROFILE\.hyperbox; the secrets stay in the Credential Manager."
        Write-Host ''
        return
    }

    $arch = Get-HyperboxArch
    if (-not $arch) {
        Fail "Hyperbox has no build for this processor ($env:PROCESSOR_ARCHITECTURE)." "It runs on x64 and ARM64 PCs. Tell us what you use: https://github.com/$Repo/issues"
    }
    # The system's ICU (icu.dll) came in Windows 10 1903 (build 18362); the ARM64 build needs
    # Windows 11 (build 22000).
    $build = [Environment]::OSVersion.Version.Build
    $needs = 18362
    if ($arch -eq 'arm64') { $needs = 22000 }
    if ($build -lt $needs) {
        if ($arch -eq 'arm64') { Fail 'Hyperbox for ARM64 needs Windows 11.' 'Update Windows, then run this again.' }
        Fail 'Hyperbox needs Windows 10 version 1903 or later.' 'Update Windows, then run this again.'
    }

    $releases = $env:HYPERBOX_RELEASE_BASE_URL
    if (-not $releases) { $releases = "https://github.com/$Repo/releases" }
    $releases = $releases.TrimEnd('/')
    $wanted = $Version
    if ($wanted) {
        $wanted = $wanted.TrimStart('v')
        if ($wanted -notmatch '^\d+\.\d+\.\d+$') { Fail "Version `"$Version`" is not X.Y.Z." 'For example: $env:HYPERBOX_VERSION = ''0.1.0''' }
        $base = "$releases/download/v$wanted"
        $label = "Hyperbox $wanted"
    } else {
        $base = "$releases/latest/download"
        $label = 'the latest Hyperbox'
    }

    try {
        $sums = Get-Text "$base/SHA256SUMS" "Finding $label"
    } catch {
        if ($wanted) { Fail "Hyperbox could not download release $wanted." "Check the version on https://github.com/$Repo/releases and your network, then run this again." }
        Fail "Hyperbox could not download the list of files from $releases." 'Check your network, then run this again.'
    }
    $pattern = '^([0-9a-fA-F]{64}) +\*?(Hyperbox-(\d+\.\d+\.\d+)-windows-' + $arch + '-Setup\.exe)$'
    $line = Find-Line $sums $pattern
    # Releases before 0.1.63 kept the Windows sums only in SHA256SUMS-windows-<arch>.
    if (-not $line) {
        try { $line = Find-Line (Get-Text "$base/SHA256SUMS-windows-$arch" "Finding $label") $pattern } catch { $line = $null }
    }
    if (-not $line) {
        Fail "This release has no Setup.exe for $arch." "See https://github.com/$Repo/releases"
    }
    $null = $line -match $pattern
    $expected = $Matches[1].ToLower()
    $file = $Matches[2]
    $release = $Matches[3]
    $name = "Hyperbox $release"
    if ($arch -eq 'arm64') { $name += ' (ARM64)' }
    Ok "Found $name."

    $installed = Get-InstalledVersion
    if ($installed -and -not $Force) {
        try { $newer = [version]$release -gt [version]$installed } catch { $newer = $true }
        if (-not $newer) {
            if ($installed -eq $release) { Say "Hyperbox $installed is installed: the latest. Nothing to do." } else { Say "Hyperbox $installed is installed, newer than ${release}. Nothing to do." }
            Note 'It updates itself. To install again: $env:HYPERBOX_FORCE = ''1'''
            Write-Host ''
            return
        }
    }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('hyperbox-install-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $setup = Join-Path $tmp $file
        try {
            $got, $took = Get-File "$base/$file" $setup $name
        } catch {
            Fail "Hyperbox could not download $file." 'Check your network, then run this again.'
        }
        Ok ('Downloaded {0} ({1} in {2:0.0} s).' -f $name, (Get-Mb $got), $took)
        $hash = (Get-FileHash -Algorithm SHA256 -Path $setup).Hash.ToLower()
        if ($hash -ne $expected) {
            Fail "$file does not match SHA256SUMS: the download is damaged or was changed." "Nothing was installed. Run this again; if it happens again, tell us: https://github.com/$Repo/issues"
        }
        Ok 'Checksum OK.'

        $log = Join-Path $tmp 'setup.log'
        $p = Start-Process -FilePath $setup -ArgumentList '--silent', '--log', "`"$log`"" -PassThru
        $null = $p.Handle
        if ($installed) { $doing = "Updating Hyperbox $installed to $release" } else { $doing = "Installing $name" }
        Wait-Work $doing { $p.HasExited }
        $p.WaitForExit()
        if ($p.ExitCode -ne 0) {
            $kept = Join-Path ([IO.Path]::GetTempPath()) 'hyperbox-setup.log'
            if (Test-Path $log) { Copy-Item $log $kept -Force }
            Fail "Setup.exe stopped with code $($p.ExitCode)." "Its log is $kept. Download the installer by hand from https://hyperbox.email/download"
        }
        Ok "Installed $name in $InstallDir"
    } finally {
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Show-Card "$name is ready." @(
        'Start it from the Start menu or the desktop.',
        'It updates itself.',
        'To remove it: Settings > Apps > Installed apps > Hyperbox.')
    if ($arch -eq 'arm64') {
        Write-Host ''
        Warn "The ARM64 build is a beta: tell us what does not work: https://github.com/$Repo/issues"
    }
    Write-Host ''
}

Install-Hyperbox
