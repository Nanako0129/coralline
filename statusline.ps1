#Requires -Version 5.1
<#
  coralline - native Windows PowerShell statusline for Claude Code.

  This runtime implements the main bar and optional float producer without Bash,
  jq, WSL, or PowerShell 7. Config is read from the same coralline.conf through a
  narrow, non-executing Bash-word parser. Burn uses validated TSV history and
  synced limit state uses compact directories, matching Bash; --subagent renders
  native panel rows.
#>

$SubagentMode = $args.Count -gt 0 -and [string]$args[0] -ceq '--subagent'

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$StrictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$InputStream = [Console]::OpenStandardInput()
if ($SubagentMode) {
    # Read one byte beyond the limit before allocating a decoded string. This
    # distinguishes an exact-cap stream from a longer one without unbounded I/O.
    $inputCap = 4194304
    $inputBytes = [byte[]]::new($inputCap + 1)
    $inputLength = 0
    try {
        while ($inputLength -lt $inputBytes.Length) {
            $read = $InputStream.Read($inputBytes, $inputLength, $inputBytes.Length - $inputLength)
            if ($read -le 0) { break }
            $inputLength += $read
        }
        if ($inputLength -gt $inputCap) { [Environment]::Exit(0) }
        $rawInput = $StrictUtf8.GetString($inputBytes, 0, $inputLength)
    } catch { [Environment]::Exit(0) }
} else {
    $InputReader = [System.IO.StreamReader]::new($InputStream, $StrictUtf8, $false, 4096, $false)
    try { $rawInput = $InputReader.ReadToEnd() } catch { $rawInput = '' }
    $InputReader.Dispose()
}

$OutputStream = [Console]::OpenStandardOutput()
$OutputWriter = [System.IO.StreamWriter]::new($OutputStream, $Utf8NoBom, 4096, $false)
$OutputWriter.NewLine = "`n"
$OutputWriter.AutoFlush = $true
$OutputEncoding = $Utf8NoBom
[Console]::OutputEncoding = $Utf8NoBom

function Glyph([int]$Codepoint) {
    return [System.Char]::ConvertFromUtf32($Codepoint)
}

function Remove-ControlChars([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return [regex]::Replace($Value, '[\u0000-\u001f\u007f-\u009f]', '')
}

function Copy-Config([System.Collections.IDictionary]$Source) {
    $copy = [ordered]@{}
    foreach ($key in $Source.Keys) { $copy[$key] = [string]$Source[$key] }
    return ,$copy
}

$HomeDir = [string]$HOME
if ([string]::IsNullOrEmpty($HomeDir)) { $HomeDir = [Environment]::GetFolderPath('UserProfile') }
$ScriptDir = [System.IO.Path]::GetDirectoryName($MyInvocation.MyCommand.Path)
$ScriptPath = [string]$MyInvocation.MyCommand.Path
# Base for every cross-session store below. Follows CLAUDE_CONFIG_DIR so two
# Claude config directories keep separate burn/limit state instead of
# overwriting each other; unset, it is the historical %USERPROFILE%\.claude.
$CoralineDir = [string]$env:CLAUDE_CONFIG_DIR
if ([string]::IsNullOrEmpty($CoralineDir)) { $CoralineDir = [System.IO.Path]::Combine($HomeDir, '.claude') }
$CoralineDir = [System.IO.Path]::Combine($CoralineDir, 'coralline')
$DefaultFloatFile = [System.IO.Path]::Combine($CoralineDir, 'float.txt')
$DefaultBurnFile = [string]$env:CORALLINE_BURN_FILE
if ([string]::IsNullOrEmpty($DefaultBurnFile)) {
    $DefaultBurnFile = [System.IO.Path]::Combine($CoralineDir, 'burn-5h.tsv')
}
$DefaultRl5File = [string]$env:CORALLINE_RL5H_FILE
if ([string]::IsNullOrEmpty($DefaultRl5File)) {
    $DefaultRl5File = [System.IO.Path]::Combine($CoralineDir, 'limit-5h.tsv')
}
$DefaultRl7File = [string]$env:CORALLINE_RL7D_FILE
if ([string]::IsNullOrEmpty($DefaultRl7File)) {
    $DefaultRl7File = [System.IO.Path]::Combine($CoralineDir, 'limit-7d.tsv')
}

$Defaults = [ordered]@{
    VL_STYLE = 'pill'
    VL_LEAN_SEP = ''
    VL_LEAN_BG = ''
    VL_LEAN_FG = ''
    VL_LEAN_CAP_R = ''
    VL_LEAN_CAP_L = ''
    VL_LAYOUT = 'fixed'
    VL_MAX_LINES = '3'
    VL_WRAP_MARGIN = '4'
    VL_SEGMENTS = 'dir git model ctx limit5h limit7d cost clock'
    VL_SEGMENTS2 = ''
    VL_SEGMENTS3 = ''
    VL_BAR_WIDTH = '5'
    VL_BAR_FILL = (Glyph 0x25B0)
    VL_BAR_EMPTY = (Glyph 0x25B1)
    VL_CTX_GLYPH = (Glyph 0x2B21)
    VL_PROJECT_GLYPH = (Glyph 0x2B22)
    VL_CACHE_GLYPH = (Glyph 0x26C1)
    VL_CLOCK = '12h'
    VL_CLOCK_SECONDS = '1'
    VL_PATH_DEPTH = '4'
    VL_DISPLAY_HOME = ''
    VL_NAME_MAX = '0'
    VL_COST_DECIMALS = '2'
    VL_CTX_ALWAYS_SHOW = '0'
    VL_CTX_CACHE_TOKENS = '1'
    VL_COST_ALWAYS_SHOW = '0'
    VL_MODEL_STRIP_EFFORT = '0'
    VL_WARN_PCT = '50'
    VL_HOT_PCT = '75'
    VL_ASCII = '0'
    VL_FLOAT = '0'
    VL_FLOAT_SEGMENTS = 'model ctx cost'
    VL_FLOAT_SEP = ('  ' + (Glyph 0x00B7) + '  ')
    VL_FLOAT_FILE = $DefaultFloatFile
    VL_NOCOLOR = '0'

    VL_SUB_SEGMENTS = 'name model ctx elapsed'
    VL_BG_SUB_NAME = ''
    VL_BG_SUB_MODEL = ''
    VL_BG_SUB_CTX = ''
    VL_BG_SUB_ELAPSED = ''
    VL_BG_SUB_EFFORT = ''
    VL_FG_SUB_TEXT = ''
    VL_FG_SUB_OK = ''
    VL_FG_SUB_HOT = ''
    VL_FG_SUB_DIM = ''
    _VL_SUB_BG_NAME = ''
    _VL_SUB_FG_TEXT = ''
    _VL_SUB_FG_OK = ''
    _VL_SUB_FG_HOT = ''
    _VL_SUB_FG_DIM = ''
    _VL_SUB_FP = ''
    _VL_SUB_BAR = ''

    CORALLINE_BURN_WINDOW = '600'
    VL_BURN_GLYPH = (Glyph 0x2197)
    VL_BG_BURN = ''
    BURN_FILE = $DefaultBurnFile
    BURN_TRIM = '1500'
    BURN_SLACK = '500'
    VL_LIMIT_SYNC = '0'
    RL5H_FILE = $DefaultRl5File
    RL7D_FILE = $DefaultRl7File
    RL_MAX_5H = '21600'
    RL_MAX_7D = '691200'

    VL_CAP_L = (Glyph 0xE0B6)
    VL_CAP_R = (Glyph 0xE0B4)
    VL_SEP = (Glyph 0xE0B0)

    VL_BG_DIR = '81,166,199'
    VL_BG_PROJECT = ''
    VL_BG_GIT_OK = '65'
    VL_BG_STASH = ''
    VL_BG_GIT_DIRTY = '130'
    VL_BG_MODEL = '173'
    VL_BG_CTX = '238'
    VL_BG_5H = '237'
    VL_BG_7D = '236'
    VL_BG_COST = '212,125,145'
    VL_BG_CLOCK = '70,80,110'
    VL_BG_LINES = '240'
    VL_BG_STYLE = '96'
    VL_BG_DURATION = '60'
    VL_BG_EFFORT = '141'
    VL_BG_NODE = ''
    VL_BG_PYTHON = ''
    VL_BG_CACHE = ''
    VL_BG_TOKS = ''
    VL_BG_TTFT = ''
    VL_BG_SUBAGENTS = ''
    VL_VIM_STYLE = 'short'
    VL_BG_VIM_NORMAL = ''
    VL_BG_VIM_INSERT = ''
    VL_BG_VIM_VISUAL = ''
    VL_BG_BAR = ''
    VL_NODE_GLYPH = (Glyph 0xE718)
    VL_PY_GLYPH = (Glyph 0xE73C)
    VL_TOKS_GLYPH = (Glyph 0xF0E4)
    VL_TTFT_GLYPH = (Glyph 0xF251)
    VL_RUNTIME_PROBE = '0'

    VL_FG_TEXT = '231'
    VL_FG_DIM = '245'
    VL_FG_OK = '114'
    VL_FG_WARN = '179'
    VL_FG_HOT = '167'
}

$PathConfigKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($key in @('VL_FLOAT_FILE', 'BURN_FILE', 'RL5H_FILE', 'RL7D_FILE', 'VL_DISPLAY_HOME')) { [void]$PathConfigKeys.Add($key) }
$ConfigKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($key in $Defaults.Keys) { [void]$ConfigKeys.Add([string]$key) }

function Add-Utf8Text([System.Collections.Generic.List[byte]]$Bytes, [string]$Text) {
    try {
        $encoded = $StrictUtf8.GetBytes($Text)
        $Bytes.AddRange($encoded)
        return $true
    } catch { return $false }
}

function Read-WordChar([string]$Text, [ref]$Index) {
    $i = [int]$Index.Value
    if ($i -ge $Text.Length) { return $null }
    $count = 1
    if ([char]::IsHighSurrogate($Text[$i])) {
        if (($i + 1) -ge $Text.Length -or -not [char]::IsLowSurrogate($Text[$i + 1])) { return $null }
        $count = 2
    } elseif ([char]::IsLowSurrogate($Text[$i])) { return $null }
    $piece = $Text.Substring($i, $count)
    $Index.Value = $i + $count
    return $piece
}

# Characters that end a run of literal word text in each quoting context. Decoding a
# whole run with one strict GetBytes call is exactly the per-character Read-WordChar
# plus Add-Utf8Text loop: both fail on an unpaired surrogate and on nothing else, and
# no stop character is a surrogate, so a run never splits a pair. It exists because a
# PowerShell 5.1 function call costs ~40 us (measured), and the per-character loop
# made two per config character: 940 calls per render on a themed config.
$ShellWordStops = [char[]]@(' ', "`t", "'", '"', '$', '\', '`', ';', '|', '&', '<', '>', '(', ')')
$ShellDoubleQuoteStops = [char[]]@('"', '\', '$', '`')
$ShellAnsiQuoteStops = [char[]]@("'", '\')

function Add-Utf8Run([System.Collections.Generic.List[byte]]$Bytes, [string]$Text, [int]$Start, [int]$End) {
    try {
        $Bytes.AddRange($StrictUtf8.GetBytes($Text.Substring($Start, $End - $Start)))
        return $true
    } catch { return $false }
}

function Decode-ShellWord([string]$Text, [bool]$PathContext) {
    if ($null -eq $Text) { return [pscustomobject]@{ Success = $false; Value = '' } }
    $bytes = [System.Collections.Generic.List[byte]]::new()
    $i = 0
    $started = $false

    if ($Text.Length -eq 0) { return [pscustomobject]@{ Success = $true; Value = '' } }
    if ($Text[0] -eq ' ' -or $Text[0] -eq "`t") {
        $rest = $Text.TrimStart(' ', "`t")
        if ($rest.Length -eq 0 -or $rest[0] -eq '#') {
            return [pscustomobject]@{ Success = $true; Value = '' }
        }
        return [pscustomobject]@{ Success = $false; Value = '' }
    }

    while ($i -lt $Text.Length) {
        $ch = $Text[$i]
        if ($ch -eq ' ' -or $ch -eq "`t") { break }
        $started = $true

        if ($ch -eq "'") {
            $i++
            $close = $Text.IndexOf("'", $i)
            if ($close -lt 0) { return [pscustomobject]@{ Success = $false; Value = '' } }
            if (-not (Add-Utf8Run $bytes $Text $i $close)) { return [pscustomobject]@{ Success = $false; Value = '' } }
            $i = $close + 1
            continue
        }

        if ($ch -eq '"') {
            $i++
            $closed = $false
            while ($i -lt $Text.Length) {
                $ch = $Text[$i]
                if ($ch -eq '"') { $i++; $closed = $true; break }
                if ($ch -eq '\') {
                    $i++
                    if ($i -ge $Text.Length) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    $next = $Text[$i]
                    if ($next -eq '"' -or $next -eq '\' -or $next -eq '$' -or $next -eq '`') {
                        if (-not (Add-Utf8Text $bytes ([string]$next))) { return [pscustomobject]@{ Success = $false; Value = '' } }
                        $i++
                        continue
                    }
                    # In Bash double quotes, a backslash before an ordinary
                    # character remains literal together with that character.
                    if (-not (Add-Utf8Text $bytes '\')) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    $ri = [ref]$i
                    $piece = Read-WordChar $Text $ri
                    if ($null -eq $piece -or -not (Add-Utf8Text $bytes $piece)) {
                        return [pscustomobject]@{ Success = $false; Value = '' }
                    }
                    $i = $ri.Value
                    continue
                }
                if ($ch -eq '$') {
                    if (-not $PathContext) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    if ($Text.Substring($i).StartsWith('${HOME}', [System.StringComparison]::Ordinal)) { $i += 7 }
                    elseif (
                        $Text.Substring($i).StartsWith('$HOME', [System.StringComparison]::Ordinal) -and
                        ($i + 5 -ge $Text.Length -or [string]$Text[$i + 5] -notmatch '[A-Za-z0-9_]')
                    ) { $i += 5 }
                    else { return [pscustomobject]@{ Success = $false; Value = '' } }
                    if (-not (Add-Utf8Text $bytes $HomeDir)) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    continue
                }
                if ($ch -eq '`') { return [pscustomobject]@{ Success = $false; Value = '' } }
                $stop = $Text.IndexOfAny($ShellDoubleQuoteStops, $i)
                if ($stop -lt 0) { return [pscustomobject]@{ Success = $false; Value = '' } }
                if (-not (Add-Utf8Run $bytes $Text $i $stop)) { return [pscustomobject]@{ Success = $false; Value = '' } }
                $i = $stop
            }
            if (-not $closed) { return [pscustomobject]@{ Success = $false; Value = '' } }
            continue
        }

        if ($ch -eq '$' -and ($i + 1) -lt $Text.Length -and $Text[$i + 1] -eq "'") {
            $i += 2
            $closed = $false
            while ($i -lt $Text.Length) {
                $ch = $Text[$i]
                if ($ch -eq "'") { $i++; $closed = $true; break }
                if ($ch -ne '\') {
                    $stop = $Text.IndexOfAny($ShellAnsiQuoteStops, $i)
                    if ($stop -lt 0) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    if (-not (Add-Utf8Run $bytes $Text $i $stop)) { return [pscustomobject]@{ Success = $false; Value = '' } }
                    $i = $stop
                    continue
                }

                $i++
                if ($i -ge $Text.Length) { return [pscustomobject]@{ Success = $false; Value = '' } }
                $esc = $Text[$i]
                $i++
                $byteValue = -1
                switch ($esc) {
                    'a' { $byteValue = 7 }
                    'b' { $byteValue = 8 }
                    'e' { $byteValue = 27 }
                    'E' { $byteValue = 27 }
                    'f' { $byteValue = 12 }
                    'n' { $byteValue = 10 }
                    'r' { $byteValue = 13 }
                    't' { $byteValue = 9 }
                    'v' { $byteValue = 11 }
                    '\' { $byteValue = 92 }
                    "'" { $byteValue = 39 }
                    '"' { $byteValue = 34 }
                    default {
                        if ($esc -ge '0' -and $esc -le '7') {
                            $digits = [string]$esc
                            while ($digits.Length -lt 3 -and $i -lt $Text.Length -and $Text[$i] -ge '0' -and $Text[$i] -le '7') {
                                $digits += $Text[$i]
                                $i++
                            }
                            try { $byteValue = [Convert]::ToInt32($digits, 8) } catch { $byteValue = -1 }
                            if ($byteValue -gt 255) { $byteValue = -1 }
                        } elseif ($esc -eq 'x') {
                            $digits = ''
                            while ($digits.Length -lt 2 -and $i -lt $Text.Length -and $Text[$i] -match '[0-9A-Fa-f]') {
                                $digits += $Text[$i]
                                $i++
                            }
                            if ($digits.Length -eq 0) { return [pscustomobject]@{ Success = $false; Value = '' } }
                            try { $byteValue = [Convert]::ToInt32($digits, 16) } catch { $byteValue = -1 }
                        } elseif ($esc -eq 'u' -or $esc -eq 'U') {
                            $need = 4
                            if ($esc -eq 'U') { $need = 8 }
                            if (($i + $need) -gt $Text.Length) { return [pscustomobject]@{ Success = $false; Value = '' } }
                            $digits = $Text.Substring($i, $need)
                            if ($digits -notmatch ('^[0-9A-Fa-f]{' + $need + '}$')) { return [pscustomobject]@{ Success = $false; Value = '' } }
                            $i += $need
                            try { $cp = [Convert]::ToInt32($digits, 16) } catch { return [pscustomobject]@{ Success = $false; Value = '' } }
                            if ($cp -gt 0x10FFFF -or ($cp -ge 0xD800 -and $cp -le 0xDFFF)) {
                                return [pscustomobject]@{ Success = $false; Value = '' }
                            }
                            if (-not (Add-Utf8Text $bytes ([char]::ConvertFromUtf32($cp)))) {
                                return [pscustomobject]@{ Success = $false; Value = '' }
                            }
                            continue
                        } else { return [pscustomobject]@{ Success = $false; Value = '' } }
                    }
                }
                if ($byteValue -lt 0 -or $byteValue -gt 255) { return [pscustomobject]@{ Success = $false; Value = '' } }
                [void]$bytes.Add([byte]$byteValue)
            }
            if (-not $closed) { return [pscustomobject]@{ Success = $false; Value = '' } }
            continue
        }

        if ($ch -eq '\') {
            $i++
            if ($i -ge $Text.Length) { return [pscustomobject]@{ Success = $false; Value = '' } }
            $ri = [ref]$i
            $piece = Read-WordChar $Text $ri
            if ($null -eq $piece) { return [pscustomobject]@{ Success = $false; Value = '' } }
            $i = $ri.Value
            if (-not (Add-Utf8Text $bytes $piece)) { return [pscustomobject]@{ Success = $false; Value = '' } }
            continue
        }

        if ($ch -eq '$') {
            if (-not $PathContext) { return [pscustomobject]@{ Success = $false; Value = '' } }
            if ($Text.Substring($i).StartsWith('${HOME}', [System.StringComparison]::Ordinal)) { $i += 7 }
            elseif (
                $Text.Substring($i).StartsWith('$HOME', [System.StringComparison]::Ordinal) -and
                ($i + 5 -ge $Text.Length -or [string]$Text[$i + 5] -notmatch '[A-Za-z0-9_]')
            ) { $i += 5 }
            else { return [pscustomobject]@{ Success = $false; Value = '' } }
            if (-not (Add-Utf8Text $bytes $HomeDir)) { return [pscustomobject]@{ Success = $false; Value = '' } }
            continue
        }

        if ($ch -eq '`' -or $ch -eq ';' -or $ch -eq '|' -or $ch -eq '&' -or $ch -eq '<' -or $ch -eq '>' -or $ch -eq '(' -or $ch -eq ')') {
            return [pscustomobject]@{ Success = $false; Value = '' }
        }

        $stop = $Text.IndexOfAny($ShellWordStops, $i)
        if ($stop -lt 0) { $stop = $Text.Length }
        if (-not (Add-Utf8Run $bytes $Text $i $stop)) { return [pscustomobject]@{ Success = $false; Value = '' } }
        $i = $stop
    }

    if (-not $started) { return [pscustomobject]@{ Success = $false; Value = '' } }
    $wordEnd = $i
    while ($i -lt $Text.Length -and ($Text[$i] -eq ' ' -or $Text[$i] -eq "`t")) { $i++ }
    if ($i -lt $Text.Length -and $Text[$i] -ne '#') { return [pscustomobject]@{ Success = $false; Value = '' } }

    try { $value = $StrictUtf8.GetString($bytes.ToArray()) } catch { return [pscustomobject]@{ Success = $false; Value = '' } }
    $otherTilde = $false
    if ($PathContext -and $Text[0] -eq '~') {
        # An unquoted ~name, ~+ or ~- is a path only Bash can resolve (another user's
        # home, $PWD, $OLDPWD). Report it apart from a syntax error, so the caller can
        # skip this one path and keep the rest of the file. A quote, escape or $ in
        # the prefix stops the expansion in Bash too: those words stay literal.
        $otherTilde = $Text.Substring(0, $wordEnd) -cmatch '\A~[^/"''\\$]+(/|\z)'
        if ($wordEnd -eq 1) { $value = $HomeDir }
        elseif ($wordEnd -gt 1 -and $Text[1] -eq '/') {
            $value = $HomeDir.TrimEnd('\', '/') + $value.Substring(1)
        }
    }
    return [pscustomobject]@{ Success = $true; Value = $value; OtherTilde = $otherTilde }
}

function Test-DosDeviceComponent([string]$Component) {
    if ([string]::IsNullOrEmpty($Component)) { return $false }
    $name = $Component.TrimEnd('.', ' ')
    $dot = $name.IndexOf('.')
    if ($dot -ge 0) { $name = $name.Substring(0, $dot) }
    return $name -match '^(?i:CON|PRN|AUX|NUL|CLOCK\$|COM[1-9]|LPT[1-9])$'
}

function Test-LocalPathSyntax([string]$Path, [ref]$Normalized) {
    if ([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 4096) { return $false }
    if ($Path -match '[\u0000-\u001f\u007f-\u009f]') { return $false }
    if ($Path.StartsWith('\\', [System.StringComparison]::Ordinal) -or $Path.StartsWith('//', [System.StringComparison]::Ordinal)) { return $false }
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal) -or $Path.StartsWith('\\.\', [System.StringComparison]::Ordinal) -or $Path.StartsWith('//?/', [System.StringComparison]::Ordinal) -or $Path.StartsWith('//./', [System.StringComparison]::Ordinal)) { return $false }

    $p = $Path
    if ($p -match '^/([A-Za-z])(?:/|$)') {
        $drive = $Matches[1].ToUpperInvariant()
        $p = $drive + ':\' + $p.Substring(2).TrimStart('/')
    }
    $p = $p.Replace('/', '\')
    if ($p.StartsWith('\', [System.StringComparison]::Ordinal)) { return $false }

    $colon = $p.IndexOf(':')
    if ($colon -ge 0 -and ($colon -ne 1 -or $p.Length -lt 3 -or -not [char]::IsLetter($p[0]) -or $p[2] -ne '\' -or $p.IndexOf(':', 2) -ge 0)) { return $false }
    try { $root = [System.IO.Path]::GetPathRoot($p) } catch { return $false }
    $rest = $p
    if (-not [string]::IsNullOrEmpty($root)) { $rest = $p.Substring($root.Length) }
    foreach ($component in $rest.Split(@('\'), [System.StringSplitOptions]::RemoveEmptyEntries)) {
        if ($component -eq '.' -or $component -eq '..') { continue }
        if ($component.EndsWith('.') -or $component.EndsWith(' ')) { return $false }
        if ($component -match '[<>"\|\?\*:]') { return $false }
        if (Test-DosDeviceComponent $component) { return $false }
    }
    $Normalized.Value = $p
    return $true
}

function ConvertTo-LocalFullPath([string]$Path, [string]$BaseDir) {
    if ([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 4096) { return $null }
    $p = ''
    $normalized = $null
    if (-not (Test-LocalPathSyntax $Path ([ref]$normalized))) { return $null }
    $p = $normalized
    try {
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = [System.IO.Path]::Combine($BaseDir, $p) }
        $full = [System.IO.Path]::GetFullPath($p)
    } catch { return $null }
    if ([string]::IsNullOrEmpty($full) -or $full.Length -gt 4096 -or $full.StartsWith('\\', [System.StringComparison]::Ordinal)) { return $null }
    return $full
}

function Test-PathInside([string]$Path, [string]$Root) {
    if ([string]::IsNullOrEmpty($Path) -or [string]::IsNullOrEmpty($Root)) { return $false }
    $trimmed = $Root.TrimEnd('\')
    if ($trimmed.Length -eq 2 -and $trimmed[1] -eq ':') { $trimmed += '\' }
    if ($Path.Equals($trimmed, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = $trimmed
    if (-not $prefix.EndsWith('\', [System.StringComparison]::Ordinal)) { $prefix += '\' }
    return $Path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-NoReparseComponents([string]$Path) {
    try { $root = [System.IO.Path]::GetPathRoot($Path) } catch { return $false }
    if ([string]::IsNullOrEmpty($root)) { return $false }
    $parts = $Path.Substring($root.Length).Split(@('\'), [System.StringSplitOptions]::RemoveEmptyEntries)
    $current = $root
    for ($i=0; $i -lt $parts.Length; $i++) {
        $current = [System.IO.Path]::Combine($current, $parts[$i])
        try { $attrs = [System.IO.File]::GetAttributes($current) }
        catch [System.IO.FileNotFoundException] { return $true }
        catch [System.IO.DirectoryNotFoundException] { return $true }
        catch { return $false }
        if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        if ($i -lt ($parts.Length - 1) -and ($attrs -band [System.IO.FileAttributes]::Directory) -eq 0) { return $false }
    }
    return $true
}

function Test-SafeRegularFile([string]$Path) {
    if (-not (Test-NoReparseComponents $Path)) { return $false }
    try { $attrs = [System.IO.File]::GetAttributes($Path) } catch { return $false }
    if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) { return $false }
    return $true
}

function Read-StrictUtf8File([string]$Path) {
    try {
        $attrs = [System.IO.File]::GetAttributes($Path)
        if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) { return $null }
        $info = [System.IO.FileInfo]::new($Path)
        if ($info.Length -gt 1048576) { return $null }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $text = $StrictUtf8.GetString($bytes)
        if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
        return $text
    } catch { return $null }
}

function Import-ConfigFile(
    [string]$Path,
    [System.Collections.IDictionary]$BaseConfig,
    [System.Collections.Generic.HashSet[string]]$BaseAssignments,
    [hashtable]$State,
    [int]$Depth,
    [string[]]$ApprovedRoots
) {
    $failed = [pscustomobject]@{ Success = $false; Config = $BaseConfig; Assignments = $BaseAssignments }
    if ($Depth -gt 8) { return $failed }
    if ($State.Visited.Contains($Path)) { return $failed }
    [void]$State.Visited.Add($Path)
    if (-not (Test-SafeRegularFile $Path)) { return $failed }
    $text = Read-StrictUtf8File $Path
    if ($null -eq $text) { return $failed }

    $candidate = Copy-Config $BaseConfig
    $candidateAssignments = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($assignedName in $BaseAssignments) { [void]$candidateAssignments.Add($assignedName) }
    $rootFloatAuthorized = $false
    $stack = [System.Collections.ArrayList]::new()
    $active = $true
    $valid = $true
    $lines = [regex]::Split($text, "`r`n|`n|`r")

    foreach ($line in $lines) {
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#', [System.StringComparison]::Ordinal)) { continue }
        $statement = $line.TrimStart(' ', "`t")

        if ($t -match '^if[ \t]+\[[ \t]+"\$\{REMORA_ACTIVE:-0\}"[ \t]+(=|!=)[ \t]+"([^"\r\n]*)"[ \t]+\];[ \t]+then$') {
            $op = $Matches[1]
            $literal = $Matches[2]
            $envValue = [string]$env:REMORA_ACTIVE
            if ([string]::IsNullOrEmpty($envValue)) { $envValue = '0' }
            $condition = $envValue -ceq $literal
            if ($op -eq '!=') { $condition = -not $condition }
            $frame = [pscustomobject]@{ ParentActive = $active; Condition = $condition; ElseSeen = $false }
            [void]$stack.Add($frame)
            $active = $active -and $condition
            continue
        }
        if ($t -match '^if(?:[ \t]|$)') { $valid = $false; break }
        if ($t -eq 'else') {
            if ($stack.Count -eq 0) { $valid = $false; break }
            $frame = $stack[$stack.Count - 1]
            if ($frame.ElseSeen) { $valid = $false; break }
            $frame.ElseSeen = $true
            $active = $frame.ParentActive -and (-not $frame.Condition)
            continue
        }
        if ($t -eq 'fi') {
            if ($stack.Count -eq 0) { $valid = $false; break }
            $frame = $stack[$stack.Count - 1]
            $active = $frame.ParentActive
            $stack.RemoveAt($stack.Count - 1)
            continue
        }
        if (-not $active) { continue }

        if ($statement -eq '.' -or $statement -match '^\.[ \t]+') {
            if ([int]$State.IncludeCount -ge 16) { continue }
            $State.IncludeCount = [int]$State.IncludeCount + 1
            $wordText = ''
            if ($statement.Length -gt 1) { $wordText = $statement.Substring(1).TrimStart(' ', "`t") }
            $decoded = Decode-ShellWord $wordText $true
            if (-not $decoded.Success -or $decoded.OtherTilde) { continue }
            $includePath = ConvertTo-LocalFullPath $decoded.Value ([System.IO.Path]::GetDirectoryName($Path))
            if ([string]::IsNullOrEmpty($includePath)) { continue }
            if (-not [System.IO.Path]::GetExtension($includePath).Equals('.conf', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $inside = $false
            foreach ($root in $ApprovedRoots) {
                if (Test-PathInside $includePath $root) { $inside = $true; break }
            }
            if (-not $inside) { continue }
            $child = Import-ConfigFile $includePath $candidate $candidateAssignments $State ($Depth + 1) $ApprovedRoots
            if ($child.Success) {
                $candidate = $child.Config
                $candidateAssignments = $child.Assignments
            }
            continue
        }

        if ($statement -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
            $name = $Matches[1]
            $raw = $Matches[2]
            $pathContext = $PathConfigKeys.Contains($name) -or $name -ieq 'VL_FLOAT_FILE'
            $decoded = Decode-ShellWord $raw $pathContext
            if (-not $decoded.Success) { $valid = $false; break }
            # Kept as a literal, ~alice/burn.tsv would resolve under the current directory.
            if ($decoded.OtherTilde) { continue }
            if ($pathContext -and $decoded.Value -match '[\x00-\x1f\u007f-\u009f]') { $valid = $false; break }
            if ($name -ieq 'VL_FLOAT_FILE') {
                if ($Depth -eq 0 -and $name -ceq 'VL_FLOAT_FILE') {
                    $candidate['VL_FLOAT_FILE'] = $decoded.Value
                    [void]$candidateAssignments.Add($name)
                    $rootFloatAuthorized = $true
                }
                continue
            }
            # Bash variable names are case-sensitive. OrderedDictionary is not,
            # so ignore unknown and case-variant keys instead of letting them
            # overwrite a supported setting.
            if ($ConfigKeys.Contains($name)) {
                $candidate[$name] = $decoded.Value
                [void]$candidateAssignments.Add($name)
            }
            continue
        }

        $valid = $false
        break
    }

    if ($stack.Count -ne 0) { $valid = $false }
    if (-not $valid) { return $failed }
    return [pscustomobject]@{
        Success = $true
        Config = $candidate
        Assignments = $candidateAssignments
        FloatFileAuthorized = ($Depth -eq 0 -and $rootFloatAuthorized)
    }
}

$Cfg = Copy-Config $Defaults
$ConfigAssignments = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$FloatFileRootAuthorized = $false
$ConfigInput = [string]$env:CORALLINE_CONFIG
if ([string]::IsNullOrEmpty($ConfigInput)) { $ConfigInput = [System.IO.Path]::Combine($HomeDir, '.claude\coralline.conf') }
$ConfigPath = ConvertTo-LocalFullPath $ConfigInput ([Environment]::CurrentDirectory)
if (-not [string]::IsNullOrEmpty($ConfigPath)) {
    $ConfigRoot = [System.IO.Path]::GetDirectoryName($ConfigPath)
    $ThemesRoot = ConvertTo-LocalFullPath ([System.IO.Path]::Combine($ScriptDir, 'themes')) $ScriptDir
    $approved = @($ConfigRoot)
    if (-not [string]::IsNullOrEmpty($ThemesRoot)) { $approved += $ThemesRoot }
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $state = @{ IncludeCount = 0; Visited = $visited }
    $parsed = Import-ConfigFile $ConfigPath $Cfg $ConfigAssignments $state 0 $approved
    if ($parsed.Success) {
        $Cfg = $parsed.Config
        $ConfigAssignments = $parsed.Assignments
        $FloatFileRootAuthorized = [bool]$parsed.FloatFileAuthorized
    }
}
$ConfigVisitedPaths = @()
if ($null -ne $visited) {
    foreach ($visitedPath in $visited) { $ConfigVisitedPaths += [string]$visitedPath }
}

$Invariant = [System.Globalization.CultureInfo]::InvariantCulture
$IntegerStyle = [System.Globalization.NumberStyles]::Integer
$FloatStyle = [System.Globalization.NumberStyles]::Float

# Canonical integer-knob parse (mirrors Bash's knob_bounded): the raw value
# must match \A[0-9]{1,MaxLen}\z (no sign, no whitespace, no exponent — a
# digits-only check, not TryParse, which accepts all of those under
# NumberStyles.Integer) and must lie in [Min, Max]; anything else takes the
# fallback. Leading zeros are read as decimal, never octal.
function Get-BoundedInt([string]$Raw, [int]$Fallback, [int]$Min, [int]$Max, [int]$MaxLen) {
    # \A and \z, not ^ and $: .NET's $ also matches before a final newline, so
    # $'9\n' would pass and parse as 9 while Bash falls back.
    if ($null -eq $Raw -or $Raw -notmatch "\A[0-9]{1,$MaxLen}\z") { return $Fallback }
    $value = [int]::Parse($Raw, $IntegerStyle, $Invariant)
    if ($value -lt $Min -or $value -gt $Max) { return $Fallback }
    return $value
}

function Try-BoundedDouble([string]$Raw, [double]$Min, [double]$Max, [ref]$Result) {
    $value = 0.0
    if ([string]::IsNullOrEmpty($Raw)) { return $false }
    if (-not [double]::TryParse($Raw, $FloatStyle, $Invariant, [ref]$value)) { return $false }
    if ([double]::IsNaN($value) -or [double]::IsInfinity($value) -or $value -lt $Min -or $value -gt $Max) { return $false }
    $Result.Value = $value
    return $true
}

function Test-Color([string]$Spec) {
    if ([string]::IsNullOrEmpty($Spec)) { return $true }
    if ($Spec -match '^([0-9]{1,3})$') {
        $n = 0
        return [int]::TryParse($Matches[1], $IntegerStyle, $Invariant, [ref]$n) -and $n -ge 0 -and $n -le 255
    }
    if ($Spec -match '^([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3})$') {
        foreach ($part in @($Matches[1], $Matches[2], $Matches[3])) {
            $n = 0
            if (-not [int]::TryParse($part, $IntegerStyle, $Invariant, [ref]$n) -or $n -lt 0 -or $n -gt 255) { return $false }
        }
        return $true
    }
    return $false
}

$Cfg.VL_BAR_WIDTH = [string](Get-BoundedInt $Cfg.VL_BAR_WIDTH ([int]$Defaults.VL_BAR_WIDTH) 0 64 2)
$Cfg.VL_PATH_DEPTH = [string](Get-BoundedInt $Cfg.VL_PATH_DEPTH ([int]$Defaults.VL_PATH_DEPTH) 1 256 3)
$Cfg.VL_NAME_MAX = [string](Get-BoundedInt $Cfg.VL_NAME_MAX ([int]$Defaults.VL_NAME_MAX) 0 4096 4)
$Cfg.VL_COST_DECIMALS = [string](Get-BoundedInt $Cfg.VL_COST_DECIMALS ([int]$Defaults.VL_COST_DECIMALS) 0 9 1)
$Cfg.VL_WARN_PCT = [string](Get-BoundedInt $Cfg.VL_WARN_PCT ([int]$Defaults.VL_WARN_PCT) 0 100 3)
$Cfg.VL_HOT_PCT = [string](Get-BoundedInt $Cfg.VL_HOT_PCT ([int]$Defaults.VL_HOT_PCT) 0 100 3)
$Cfg.VL_MAX_LINES = [string](Get-BoundedInt $Cfg.VL_MAX_LINES ([int]$Defaults.VL_MAX_LINES) 1 64 2)
$Cfg.VL_WRAP_MARGIN = [string](Get-BoundedInt $Cfg.VL_WRAP_MARGIN ([int]$Defaults.VL_WRAP_MARGIN) 0 32767 5)
$Cfg.CORALLINE_BURN_WINDOW = [string](Get-BoundedInt $Cfg.CORALLINE_BURN_WINDOW 600 60 86400 5)
$Cfg.BURN_TRIM = [string](Get-BoundedInt $Cfg.BURN_TRIM 1500 1 3000 4)
$Cfg.BURN_SLACK = [string](Get-BoundedInt $Cfg.BURN_SLACK 500 0 1000 4)
if ([int]$Cfg.VL_HOT_PCT -lt [int]$Cfg.VL_WARN_PCT) {
    $Cfg.VL_WARN_PCT = $Defaults.VL_WARN_PCT
    $Cfg.VL_HOT_PCT = $Defaults.VL_HOT_PCT
}

# Config never supplies terminal controls. The renderer is the sole ANSI source.
# This runs after the integer knobs above are validated, so a value such as
# $'9\r' is refused as Bash's knob_bounded refuses it, instead of being
# stripped to 9 first. The vim style is settled here for the same reason.
if (-not [string]::Equals([string]$Cfg.VL_VIM_STYLE, 'full', [System.StringComparison]::Ordinal)) { $Cfg.VL_VIM_STYLE = 'short' }
foreach ($key in @($Cfg.Keys)) { $Cfg[$key] = Remove-ControlChars ([string]$Cfg[$key]) }
foreach ($key in @($Cfg.Keys | Where-Object { $_ -like 'VL_BG_*' -or $_ -like 'VL_FG_*' })) {
    if (-not (Test-Color $Cfg[$key])) { $Cfg[$key] = $Defaults[$key] }
}
foreach ($key in @('_VL_SUB_BG_NAME', '_VL_SUB_FG_TEXT', '_VL_SUB_FG_OK', '_VL_SUB_FG_HOT', '_VL_SUB_FG_DIM')) {
    if (-not (Test-Color $Cfg[$key])) { $Cfg[$key] = '' }
}
if (-not (Test-Color $Cfg.VL_LEAN_BG)) { $Cfg.VL_LEAN_BG = '' }
if (-not (Test-Color $Cfg.VL_LEAN_FG)) { $Cfg.VL_LEAN_FG = '' }

$Cfg.VL_STYLE = switch -CaseSensitive ([string]$Cfg.VL_STYLE) {
    'pill' { 'pill'; break }
    'lean' { 'lean'; break }
    'classic' { 'classic'; break }
    default { 'pill' }
}
$Cfg.VL_LAYOUT = switch -CaseSensitive ([string]$Cfg.VL_LAYOUT) {
    'fixed' { 'fixed'; break }
    'auto' { 'auto'; break }
    default { 'fixed' }
}

# Adopt bundled subagent inks only while the palette and painted ground still
# match the theme that supplied them. Exact assignment tracking preserves Bash's
# distinction between an unset public knob and an explicitly empty override.
$stockSubFingerprint = '81,166,199|231|114|167|245'
$stockSubBar = '|'
$candidateFingerprint = $stockSubFingerprint
$candidateBar = $stockSubBar
if ($ConfigAssignments.Contains('_VL_SUB_FP')) { $candidateFingerprint = [string]$Cfg._VL_SUB_FP }
if ($ConfigAssignments.Contains('_VL_SUB_BAR')) { $candidateBar = [string]$Cfg._VL_SUB_BAR }
$adoptSubPalette = -not $ConfigAssignments.Contains('VL_BG_SUB_NAME') -and [string]::IsNullOrEmpty([string]$Cfg.VL_LEAN_FG)
if ($Cfg.VL_STYLE -ceq 'lean') {
    if ([string]::IsNullOrEmpty([string]$Cfg.VL_LEAN_BG)) { $adoptSubPalette = $false }
    if (([string]$Cfg.VL_BG_BAR + '|' + [string]$Cfg.VL_LEAN_BG) -cne $candidateBar) { $adoptSubPalette = $false }
} elseif ($Cfg.VL_STYLE -ceq 'classic') {
    if (([string]$Cfg.VL_BG_BAR + '|' + [string]$Cfg.VL_LEAN_BG) -cne $candidateBar) { $adoptSubPalette = $false }
}
$liveSubFingerprint = [string]$Cfg.VL_BG_DIR + '|' + [string]$Cfg.VL_FG_TEXT + '|' + [string]$Cfg.VL_FG_OK + '|' + [string]$Cfg.VL_FG_HOT + '|' + [string]$Cfg.VL_FG_DIM
if ($liveSubFingerprint -cne $candidateFingerprint) { $adoptSubPalette = $false }
if ($adoptSubPalette) {
    if (-not $ConfigAssignments.Contains('VL_BG_SUB_NAME')) {
        $Cfg.VL_BG_SUB_NAME = if ($ConfigAssignments.Contains('_VL_SUB_BG_NAME')) { $Cfg._VL_SUB_BG_NAME } else { '68,68,68' }
    }
    if (-not $ConfigAssignments.Contains('VL_FG_SUB_TEXT')) {
        $Cfg.VL_FG_SUB_TEXT = if ($ConfigAssignments.Contains('_VL_SUB_FG_TEXT')) { $Cfg._VL_SUB_FG_TEXT } else { '255,255,255' }
    }
    if (-not $ConfigAssignments.Contains('VL_FG_SUB_OK')) {
        $Cfg.VL_FG_SUB_OK = if ($ConfigAssignments.Contains('_VL_SUB_FG_OK')) { $Cfg._VL_SUB_FG_OK } else { '' }
    }
    if (-not $ConfigAssignments.Contains('VL_FG_SUB_HOT')) {
        $Cfg.VL_FG_SUB_HOT = if ($ConfigAssignments.Contains('_VL_SUB_FG_HOT')) { $Cfg._VL_SUB_FG_HOT } else { '231,157,157' }
    }
    if (-not $ConfigAssignments.Contains('VL_FG_SUB_DIM')) {
        $Cfg.VL_FG_SUB_DIM = if ($ConfigAssignments.Contains('_VL_SUB_FG_DIM')) { $Cfg._VL_SUB_FG_DIM } else { '177,177,177' }
    }
}

# Bash applies ASCII first, then classic's lean defaults, then lean overrides.
if ($Cfg.VL_ASCII -eq '1') {
    $Cfg.VL_CAP_L = ''
    $Cfg.VL_CAP_R = ''
    $Cfg.VL_SEP = ''
    $Cfg.VL_BAR_FILL = '#'
    $Cfg.VL_BAR_EMPTY = '-'
    $Cfg.VL_NODE_GLYPH = 'node'
    $Cfg.VL_PY_GLYPH = 'py'
    $Cfg.VL_TOKS_GLYPH = ''  # the pill already says tok/s; no word needed
    $Cfg.VL_TTFT_GLYPH = 'ttft'  # a bare "2.4s" would not say what it measures
}
if ($Cfg.VL_STYLE -eq 'classic') {
    $Cfg.VL_STYLE = 'lean'
    if ([string]::IsNullOrEmpty($Cfg.VL_LEAN_BG)) { $Cfg.VL_LEAN_BG = if ([string]::IsNullOrEmpty($Cfg.VL_BG_BAR)) { '238' } else { $Cfg.VL_BG_BAR } }
    if ([string]::IsNullOrEmpty($Cfg.VL_LEAN_CAP_R)) { $Cfg.VL_LEAN_CAP_R = $Cfg.VL_SEP }
}
if ($Cfg.VL_STYLE -eq 'lean') {
    $Cfg.VL_CAP_L = ''
    $Cfg.VL_CAP_R = ''
    $Cfg.VL_FG_TEXT = $Cfg.VL_LEAN_FG
}

$NoColor = $Cfg.VL_NOCOLOR -eq '1'
$Esc = [char]27
$Rst = "$Esc[0m"
$Bold = "$Esc[1m"
$Norm = "$Esc[22m"
$G = @{
    Branch = Glyph 0x2387
    Diamond = Glyph 0x25C6
    Flag = Glyph 0x2691
    Dot = Glyph 0x2299
    Pencil = Glyph 0x270E
    Hourglass = Glyph 0x29D6
    Psi = Glyph 0x03C8
    Ahead = Glyph 0x21E1
    Behind = Glyph 0x21E3
    Ellipsis = Glyph 0x2026
    Up = Glyph 0x2191
    Down = Glyph 0x2193
    Reset = Glyph 0x21BA
    Check = Glyph 0x2713
    BurnTo = Glyph 0x21E2
    Sub = Glyph 0x21C9
}

function Get-Fg([string]$Spec) {
    if ($NoColor -or [string]::IsNullOrEmpty($Spec)) { return '' }
    if ($Spec.Contains(',')) {
        $p = $Spec.Split(',')
        return "$Esc[38;2;$($p[0]);$($p[1]);$($p[2])m"
    }
    return "$Esc[38;5;${Spec}m"
}

function Get-Bg([string]$Spec) {
    if ($NoColor -or [string]::IsNullOrEmpty($Spec)) { return '' }
    if ($Spec.Contains(',')) {
        $p = $Spec.Split(',')
        return "$Esc[48;2;$($p[0]);$($p[1]);$($p[2])m"
    }
    return "$Esc[48;5;${Spec}m"
}

function New-Bar([int]$Pct, [int]$Width) {
    if ($Pct -lt 0) { $Pct = 0 }
    if ($Pct -gt 100) { $Pct = 100 }
    $filled = [int][math]::Floor(($Pct * $Width + 50) / 100)
    if ($filled -lt 0) { $filled = 0 }
    if ($filled -gt $Width) { $filled = $Width }
    $sb = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt $filled; $i++) { [void]$sb.Append($Cfg.VL_BAR_FILL) }
    for ($i = $filled; $i -lt $Width; $i++) { [void]$sb.Append($Cfg.VL_BAR_EMPTY) }
    return $sb.ToString()
}

function Format-Tok([string]$Raw) {
    if ([string]::IsNullOrEmpty($Raw)) { return '0' }
    if ($Raw -notmatch '^[0-9]+$') { return $Raw }
    $n = 0L
    if (-not [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$n)) { return '0' }
    if ($n -ge 1000000) {
        $scale = 1000000L
        $tenthScale = 100000L
        $suffix = 'M'
    } elseif ($n -ge 1000) {
        $scale = 1000L
        $tenthScale = 100L
        $suffix = 'k'
    } else { return [string]$n }
    $remainder = 0L
    $whole = [Math]::DivRem($n, $scale, [ref]$remainder)
    $unused = 0L
    $tenth = [Math]::DivRem($remainder, $tenthScale, [ref]$unused)
    return ('{0}.{1}{2}' -f $whole, $tenth, $suffix)
}

function Get-PctValue([string]$Raw, [ref]$Result) {
    if ([string]::IsNullOrEmpty($Raw)) { return $false }
    $value = 0.0
    if (-not (Try-BoundedDouble $Raw -1000000 1000000 ([ref]$value))) { $value = 0 }
    if ($value -lt 0) { $value = 0 }
    if ($value -gt 100) { $value = 100 }
    $Result.Value = [int][math]::Round($value, [System.MidpointRounding]::ToEven)
    return $true
}

function Get-PctFg([int]$Pct) {
    if ($Pct -ge [int]$Cfg.VL_HOT_PCT) { return $Cfg.VL_FG_HOT }
    if ($Pct -ge [int]$Cfg.VL_WARN_PCT) { return $Cfg.VL_FG_WARN }
    return $Cfg.VL_FG_OK
}

function Get-Trunc([string]$S, [int]$Max) {
    if ($null -eq $S) { return '' }
    if ($Max -le 0) { return $S }
    $offsets = [System.Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $S.Length) {
        [void]$offsets.Add($i)
        if ([char]::IsHighSurrogate($S[$i]) -and ($i + 1) -lt $S.Length -and [char]::IsLowSurrogate($S[$i + 1])) { $i += 2 }
        else { $i++ }
    }
    $count = $offsets.Count
    if ($count -le $Max) { return $S }
    if ($Max -lt 3) {
        $end = if ($Max -lt $count) { $offsets[$Max] } else { $S.Length }
        return $S.Substring(0, $end)
    }
    $head = [int][math]::Floor(($Max - 1) / 2)
    $tail = $Max - 1 - $head
    $headEnd = if ($head -lt $count) { $offsets[$head] } else { $S.Length }
    $tailStart = $offsets[$count - $tail]
    return $S.Substring(0, $headEnd) + $G.Ellipsis + $S.Substring($tailStart)
}

function New-StrictJsonNode([string]$Kind, $Value) {
    return [pscustomobject]@{ Kind = $Kind; Value = $Value }
}

function Skip-StrictJsonWhitespace([hashtable]$State) {
    while ($State.Index -lt $State.Text.Length) {
        $ch = $State.Text[$State.Index]
        if ($ch -ne ' ' -and $ch -ne "`t" -and $ch -ne "`n" -and $ch -ne "`r") { break }
        $State.Index++
    }
}

function Read-StrictJsonString([hashtable]$State) {
    if ($State.Index -ge $State.Text.Length -or $State.Text[$State.Index] -ne '"') {
        $State.Valid = $false
        return $null
    }
    $State.Index++
    $builder = [System.Text.StringBuilder]::new()
    :jsonStringCharacters while ($State.Index -lt $State.Text.Length) {
        $ch = $State.Text[$State.Index]
        $State.Index++
        if ($ch -eq '"') { return $builder.ToString() }
        if ($ch -eq '\') {
            if ($State.Index -ge $State.Text.Length) { $State.Valid = $false; return $null }
            $escape = $State.Text[$State.Index]
            $State.Index++
            switch -CaseSensitive ([string]$escape) {
                '"' { [void]$builder.Append('"'); continue jsonStringCharacters }
                '\' { [void]$builder.Append('\'); continue jsonStringCharacters }
                '/' { [void]$builder.Append('/'); continue jsonStringCharacters }
                'b' { [void]$builder.Append([char]8); continue jsonStringCharacters }
                'f' { [void]$builder.Append([char]12); continue jsonStringCharacters }
                'n' { [void]$builder.Append([char]10); continue jsonStringCharacters }
                'r' { [void]$builder.Append([char]13); continue jsonStringCharacters }
                't' { [void]$builder.Append([char]9); continue jsonStringCharacters }
                'u' {
                    if (($State.Index + 4) -gt $State.Text.Length) { $State.Valid = $false; return $null }
                    $hex = $State.Text.Substring($State.Index, 4)
                    if ($hex -notmatch '\A[0-9A-Fa-f]{4}\z') { $State.Valid = $false; return $null }
                    $State.Index += 4
                    try { $code = [Convert]::ToInt32($hex, 16) } catch { $State.Valid = $false; return $null }
                    if ($code -ge 0xD800 -and $code -le 0xDBFF) {
                        if (($State.Index + 6) -gt $State.Text.Length -or $State.Text[$State.Index] -ne '\' -or $State.Text[$State.Index + 1] -cne 'u') {
                            $State.Valid = $false
                            return $null
                        }
                        $lowHex = $State.Text.Substring($State.Index + 2, 4)
                        if ($lowHex -notmatch '\A[0-9A-Fa-f]{4}\z') { $State.Valid = $false; return $null }
                        try { $low = [Convert]::ToInt32($lowHex, 16) } catch { $State.Valid = $false; return $null }
                        if ($low -lt 0xDC00 -or $low -gt 0xDFFF) { $State.Valid = $false; return $null }
                        [void]$builder.Append([char]$code)
                        [void]$builder.Append([char]$low)
                        $State.Index += 6
                        continue jsonStringCharacters
                    }
                    if ($code -ge 0xDC00 -and $code -le 0xDFFF) { $State.Valid = $false; return $null }
                    [void]$builder.Append([char]$code)
                    continue jsonStringCharacters
                }
                default { $State.Valid = $false; return $null }
            }
        }
        $codepoint = [int][char]$ch
        if ($codepoint -le 0x1F) { $State.Valid = $false; return $null }
        if ([char]::IsHighSurrogate($ch)) {
            if ($State.Index -ge $State.Text.Length -or -not [char]::IsLowSurrogate($State.Text[$State.Index])) {
                $State.Valid = $false
                return $null
            }
            [void]$builder.Append($ch)
            [void]$builder.Append($State.Text[$State.Index])
            $State.Index++
            continue jsonStringCharacters
        }
        if ([char]::IsLowSurrogate($ch)) { $State.Valid = $false; return $null }
        [void]$builder.Append($ch)
    }
    $State.Valid = $false
    return $null
}

function Read-StrictJsonNumber([hashtable]$State) {
    $start = [int]$State.Index
    if ($State.Text[$State.Index] -eq '-') {
        $State.Index++
        if ($State.Index -ge $State.Text.Length) { $State.Valid = $false; return $null }
    }
    if ($State.Text[$State.Index] -eq '0') {
        $State.Index++
    } elseif ($State.Text[$State.Index] -ge '1' -and $State.Text[$State.Index] -le '9') {
        $State.Index++
        while ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -ge '0' -and $State.Text[$State.Index] -le '9') { $State.Index++ }
    } else {
        $State.Valid = $false
        return $null
    }
    if ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq '.') {
        $State.Index++
        $fractionStart = [int]$State.Index
        while ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -ge '0' -and $State.Text[$State.Index] -le '9') { $State.Index++ }
        if ($State.Index -eq $fractionStart) { $State.Valid = $false; return $null }
    }
    if ($State.Index -lt $State.Text.Length -and ($State.Text[$State.Index] -eq 'e' -or $State.Text[$State.Index] -eq 'E')) {
        $State.Index++
        if ($State.Index -lt $State.Text.Length -and ($State.Text[$State.Index] -eq '+' -or $State.Text[$State.Index] -eq '-')) { $State.Index++ }
        $exponentStart = [int]$State.Index
        while ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -ge '0' -and $State.Text[$State.Index] -le '9') { $State.Index++ }
        if ($State.Index -eq $exponentStart) { $State.Valid = $false; return $null }
    }
    return $State.Text.Substring($start, $State.Index - $start)
}

function Read-StrictJsonValueStart(
    [hashtable]$State,
    [System.Collections.Generic.List[object]]$Stack
) {
    if ($State.Index -ge $State.Text.Length) { $State.Valid = $false; return $null }
    if ([int]$State.NodeCount -ge 32768) { $State.Valid = $false; return $null }
    $State.NodeCount = [int]$State.NodeCount + 1
    $ch = $State.Text[$State.Index]
    if ($ch -eq '"') {
        $value = Read-StrictJsonString $State
        if (-not $State.Valid) { return $null }
        return New-StrictJsonNode 'string' $value
    }
    if ($ch -eq '{') {
        if ($Stack.Count -ge 128) { $State.Valid = $false; return $null }
        $State.Index++
        $members = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::Ordinal)
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $node = New-StrictJsonNode 'object' $members
        [void]$Stack.Add([pscustomobject]@{ Type='object'; State='keyOrEnd'; Node=$node; Seen=$seen; Key='' })
        return $node
    }
    if ($ch -eq '[') {
        if ($Stack.Count -ge 128) { $State.Valid = $false; return $null }
        $State.Index++
        $items = [System.Collections.Generic.List[object]]::new()
        $node = New-StrictJsonNode 'array' $items
        [void]$Stack.Add([pscustomobject]@{ Type='array'; State='valueOrEnd'; Node=$node })
        return $node
    }
    if ($ch -eq '-' -or ($ch -ge '0' -and $ch -le '9')) {
        $number = Read-StrictJsonNumber $State
        if (-not $State.Valid) { return $null }
        return New-StrictJsonNode 'number' $number
    }
    if (($State.Index + 4) -le $State.Text.Length -and $State.Text.Substring($State.Index, 4) -ceq 'true') {
        $State.Index += 4
        return New-StrictJsonNode 'bool' $true
    }
    if (($State.Index + 5) -le $State.Text.Length -and $State.Text.Substring($State.Index, 5) -ceq 'false') {
        $State.Index += 5
        return New-StrictJsonNode 'bool' $false
    }
    if (($State.Index + 4) -le $State.Text.Length -and $State.Text.Substring($State.Index, 4) -ceq 'null') {
        $State.Index += 4
        return New-StrictJsonNode 'null' $null
    }
    $State.Valid = $false
    return $null
}

function Read-StrictJsonValue([hashtable]$State) {
    $stack = [System.Collections.Generic.List[object]]::new()
    $root = Read-StrictJsonValueStart $State $stack
    if (-not $State.Valid) { return $null }
    while ($stack.Count -gt 0 -and $State.Valid) {
        $frame = $stack[$stack.Count - 1]
        Skip-StrictJsonWhitespace $State
        if ($frame.Type -ceq 'object') {
            if ($frame.State -ceq 'keyOrEnd' -or $frame.State -ceq 'key') {
                if ($frame.State -ceq 'keyOrEnd' -and $State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq '}') {
                    $State.Index++
                    $stack.RemoveAt($stack.Count - 1)
                    continue
                }
                if ($State.Index -ge $State.Text.Length -or $State.Text[$State.Index] -ne '"') { $State.Valid = $false; break }
                $key = Read-StrictJsonString $State
                if (-not $State.Valid -or -not $frame.Seen.Add($key)) { $State.Valid = $false; break }
                $frame.Key = $key
                $frame.State = 'colon'
                continue
            }
            if ($frame.State -ceq 'colon') {
                if ($State.Index -ge $State.Text.Length -or $State.Text[$State.Index] -ne ':') { $State.Valid = $false; break }
                $State.Index++
                $frame.State = 'value'
                continue
            }
            if ($frame.State -ceq 'value') {
                Skip-StrictJsonWhitespace $State
                $node = Read-StrictJsonValueStart $State $stack
                if (-not $State.Valid) { break }
                $frame.Node.Value.Add([string]$frame.Key, $node)
                $frame.State = 'commaOrEnd'
                continue
            }
            if ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq ',') {
                $State.Index++
                $frame.State = 'key'
                continue
            }
            if ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq '}') {
                $State.Index++
                $stack.RemoveAt($stack.Count - 1)
                continue
            }
            $State.Valid = $false
            break
        }

        if ($frame.State -ceq 'valueOrEnd' -or $frame.State -ceq 'value') {
            if ($frame.State -ceq 'valueOrEnd' -and $State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq ']') {
                $State.Index++
                $stack.RemoveAt($stack.Count - 1)
                continue
            }
            $node = Read-StrictJsonValueStart $State $stack
            if (-not $State.Valid) { break }
            [void]$frame.Node.Value.Add($node)
            $frame.State = 'commaOrEnd'
            continue
        }
        if ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq ',') {
            $State.Index++
            $frame.State = 'value'
            continue
        }
        if ($State.Index -lt $State.Text.Length -and $State.Text[$State.Index] -eq ']') {
            $State.Index++
            $stack.RemoveAt($stack.Count - 1)
            continue
        }
        $State.Valid = $false
    }
    if (-not $State.Valid) { return $null }
    return $root
}

function Read-StrictJsonStream([string]$Text) {
    $state = @{ Text=$Text; Index=0; Valid=$true; NodeCount=0 }
    $last = $null
    $count = 0
    Skip-StrictJsonWhitespace $state
    while ($state.Index -lt $state.Text.Length -and $state.Valid) {
        $last = Read-StrictJsonValue $state
        if (-not $state.Valid) { break }
        $count++
        Skip-StrictJsonWhitespace $state
    }
    return [pscustomobject]@{ Success=($state.Valid -and $count -gt 0 -and $state.Index -eq $state.Text.Length); Count=$count; Last=$last }
}

function Get-StrictJsonMember($Node, [string]$Name) {
    if ($null -eq $Node -or $Node.Kind -cne 'object') { return $null }
    $value = $null
    if (-not $Node.Value.TryGetValue($Name, [ref]$value)) { return $null }
    return $value
}

function Convert-StrictJsonNumber([string]$Raw) {
    # jq's decimal tostring preserves coefficient scale. It switches to
    # scientific form when the decimal quantum is positive or adjusts below -6.
    $match = [regex]::Match($Raw, '\A(-?)([0-9]+)(?:\.([0-9]+))?(?:[eE]([+-]?[0-9]+))?\z')
    if (-not $match.Success) { return $null }
    $sign = $match.Groups[1].Value
    $fraction = $match.Groups[3].Value
    $exponentText = if ($match.Groups[4].Success) { $match.Groups[4].Value } else { '0' }
    $explicitExponent = [bigint]::Zero
    if (-not [bigint]::TryParse($exponentText, $IntegerStyle, $Invariant, [ref]$explicitExponent)) { return $null }

    $quantum = $explicitExponent - [bigint]([int]$fraction.Length)
    $coefficient = ($match.Groups[2].Value + $fraction).TrimStart('0')
    if ([string]::IsNullOrEmpty($coefficient)) { $coefficient = '0' }
    $maxAdjusted = [bigint]999999999
    $minQuantum = [bigint](-1147483646)
    $adjusted = $quantum + [bigint]([int]$coefficient.Length - 1)

    if ($coefficient -ceq '0') {
        if ($quantum -gt $maxAdjusted) { $quantum = $maxAdjusted }
        elseif ($quantum -lt $minQuantum) { $quantum = $minQuantum }
        $adjusted = $quantum
    } else {
        if ($adjusted -gt $maxAdjusted) { return $sign + '1.7976931348623157e+308' }
        if ($quantum -lt $minQuantum) {
            $discard = $minQuantum - $quantum
            if ($discard -gt [bigint]([int]$coefficient.Length)) {
                $coefficient = '0'
            } else {
                $discardCount = [int]$discard
                $retainedCount = $coefficient.Length - $discardCount
                $retainedText = if ($retainedCount -gt 0) { $coefficient.Substring(0, $retainedCount) } else { '0' }
                $rounded = [bigint]::Zero
                if (-not [bigint]::TryParse($retainedText, $IntegerStyle, $Invariant, [ref]$rounded)) { return $null }
                if ($coefficient[$retainedCount] -ge '5') { $rounded += [bigint]::One }
                $coefficient = $rounded.ToString($Invariant)
            }
            $quantum = $minQuantum
            $adjusted = $quantum + [bigint]([int]$coefficient.Length - 1)
        }
    }

    if ($quantum -gt [bigint]::Zero -or $adjusted -lt [bigint](-6)) {
        $mantissa = [string]$coefficient[0]
        if ($coefficient.Length -gt 1) { $mantissa += '.' + $coefficient.Substring(1) }
        $shownExponent = $adjusted.ToString($Invariant)
        if ($adjusted -ge [bigint]::Zero) { $shownExponent = '+' + $shownExponent }
        return $sign + $mantissa + 'E' + $shownExponent
    }

    $point = [int]([bigint]([int]$coefficient.Length) + $quantum)
    if ($point -eq $coefficient.Length) { return $sign + $coefficient }
    if ($point -gt 0) {
        return $sign + $coefficient.Substring(0, $point) + '.' + $coefficient.Substring($point)
    }
    return $sign + '0.' + (('0' * (-$point)) -join '') + $coefficient
}

function Convert-StrictJsonScalar($Node, [int]$ByteCap) {
    if ($null -eq $Node) { return [pscustomobject]@{ Valid=$false; Value='' } }
    switch -CaseSensitive ([string]$Node.Kind) {
        'null' { $value = ''; break }
        'string' { $value = [string]$Node.Value; break }
        'number' {
            $rawNumber = [string]$Node.Value
            try {
                if ($StrictUtf8.GetByteCount($rawNumber) -gt $ByteCap) { return [pscustomobject]@{ Valid=$false; Value='' } }
            } catch { return [pscustomobject]@{ Valid=$false; Value='' } }
            $value = Convert-StrictJsonNumber $rawNumber
            if ($null -eq $value) { return [pscustomobject]@{ Valid=$false; Value='' } }
            break
        }
        'bool' { $value = if ([bool]$Node.Value) { 'true' } else { 'false' }; break }
        default { return [pscustomobject]@{ Valid=$false; Value='' } }
    }
    $value = Remove-ControlChars $value
    try {
        if ($StrictUtf8.GetByteCount($value) -gt $ByteCap) { return [pscustomobject]@{ Valid=$false; Value='' } }
    } catch { return [pscustomobject]@{ Valid=$false; Value='' } }
    return [pscustomobject]@{ Valid=$true; Value=$value }
}

function ConvertTo-StrictJsonString([string]$Value) {
    $builder = [System.Text.StringBuilder]::new()
    [void]$builder.Append('"')
    :jsonEscapeCharacters for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        $code = [int][char]$ch
        switch ($code) {
            8 { [void]$builder.Append('\b'); continue jsonEscapeCharacters }
            9 { [void]$builder.Append('\t'); continue jsonEscapeCharacters }
            10 { [void]$builder.Append('\n'); continue jsonEscapeCharacters }
            12 { [void]$builder.Append('\f'); continue jsonEscapeCharacters }
            13 { [void]$builder.Append('\r'); continue jsonEscapeCharacters }
            34 { [void]$builder.Append('\"'); continue jsonEscapeCharacters }
            92 { [void]$builder.Append('\\'); continue jsonEscapeCharacters }
        }
        if ($code -lt 0x20) {
            [void]$builder.Append(('\u{0:x4}' -f $code))
            continue
        }
        [void]$builder.Append($ch)
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Read-BoundedStrictUtf8RegularFile([string]$Path, [int]$ByteCap) {
    if (-not (Test-SafeRegularFile $Path)) { return $null }
    try {
        $info = [System.IO.FileInfo]::new($Path)
        if ($info.Length -gt $ByteCap) { return $null }
        $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
        try {
            $bytes = [byte[]]::new($ByteCap + 1)
            $length = 0
            while ($length -lt $bytes.Length) {
                $read = $stream.Read($bytes, $length, $bytes.Length - $length)
                if ($read -le 0) { break }
                $length += $read
            }
            if ($length -gt $ByteCap) { return $null }
            return $StrictUtf8.GetString($bytes, 0, $length)
        } finally { $stream.Dispose() }
    } catch { return $null }
}

function Get-SubagentSidecarPath([string]$Transcript, [string]$Id) {
    if ([string]::IsNullOrEmpty($Transcript) -or $Transcript.Length -gt 4096) { return $null }
    if ([string]::IsNullOrEmpty($Id) -or $Id -match '[<>:"/\\|?*]') { return $null }
    $path = $Transcript.Replace('/', '\')
    if ($path -notmatch '\A[A-Za-z]:\\') { return $null }
    if (-not $path.EndsWith('.jsonl', [System.StringComparison]::Ordinal)) { return $null }
    if ($path.StartsWith('\\', [System.StringComparison]::Ordinal) -or $path.StartsWith('\\?\', [System.StringComparison]::Ordinal) -or $path.StartsWith('\\.\', [System.StringComparison]::Ordinal)) { return $null }
    if ($path.IndexOf(':', 2) -ge 0 -or $path -match '[\u0000-\u001f\u007f-\u009f]') { return $null }
    $rest = $path.Substring(3)
    if ([string]::IsNullOrEmpty($rest)) { return $null }
    $components = $rest.Split('\')
    foreach ($component in $components) {
        if ([string]::IsNullOrEmpty($component) -or $component -eq '.' -or $component -eq '..') { return $null }
        if ($component.EndsWith('.') -or $component.EndsWith(' ') -or ($component -match '[<>":|?*]')) { return $null }
        if (Test-DosDeviceComponent $component) { return $null }
    }
    try {
        $fullTranscript = [System.IO.Path]::GetFullPath($path)
        if ($fullTranscript.Length -gt 4096 -or [System.IO.Path]::GetPathRoot($fullTranscript).Length -ne 3) { return $null }
        $base = $fullTranscript.Substring(0, $fullTranscript.Length - 6)
        if ([string]::IsNullOrEmpty($base)) { return $null }
        $expectedDir = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($base, 'subagents'))
        $candidate = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($expectedDir, ('agent-' + $Id + '.meta.json')))
    } catch { return $null }
    if ($expectedDir.Length -gt 4096 -or $candidate.Length -gt 4096) { return $null }
    if (-not [System.IO.Path]::GetDirectoryName($candidate).Equals($expectedDir, [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    if (-not (Test-PathInside $candidate $expectedDir) -or $candidate.Equals($expectedDir, [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    if (-not (Test-NoReparseComponents $fullTranscript) -or -not (Test-NoReparseComponents $expectedDir) -or -not (Test-NoReparseComponents $candidate)) { return $null }
    return $candidate
}

function Get-SubagentEffort([string]$Transcript, [string]$Id) {
    # Mirrors subagent_effort in statusline.sh: the effort Claude Code recorded on
    # the first assistant line of the task transcript, which sits beside the
    # validated sidecar. Only newline-terminated lines count, as with Bash `read`.
    # ponytail: reads a 1 MiB prefix; the first assistant line was within 200 KB
    # on every measured transcript, raise the cap if that stops holding.
    $sidecar = Get-SubagentSidecarPath $Transcript $Id
    if ([string]::IsNullOrEmpty($sidecar)) { return '' }
    $path = $sidecar.Substring(0, $sidecar.Length - 10) + '.jsonl'
    if (-not (Test-SafeRegularFile $path)) { return '' }
    $bytes = [byte[]]::new(1048576)
    $length = 0
    try {
        $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
        try {
            while ($length -lt $bytes.Length) {
                $read = $stream.Read($bytes, $length, $bytes.Length - $length)
                if ($read -le 0) { break }
                $length += $read
            }
        } finally { $stream.Dispose() }
    } catch { return '' }
    $lines = [System.Text.Encoding]::UTF8.GetString($bytes, 0, $length).Split([char]10)
    $max = [Math]::Min(64, $lines.Count - 1)
    for ($i = 0; $i -lt $max; $i++) {
        $line = $lines[$i]
        if (-not $line.Contains('"type":"assistant"')) { continue }
        $anchor = $line.IndexOf('","perTurnEffort":', [System.StringComparison]::Ordinal)
        if ($anchor -lt 0) { return '' }
        $head = $line.Substring(0, $anchor)
        $key = $head.LastIndexOf('"effort":"', [System.StringComparison]::Ordinal)
        if ($key -lt 0) { return '' }
        $level = $head.Substring($key + 10)
        if ($level -ceq 'low' -or $level -ceq 'medium' -or $level -ceq 'high' -or $level -ceq 'xhigh' -or $level -ceq 'max') { return $level }
        return ''
    }
    return ''
}

function Get-SubagentRole([string]$Transcript, [string]$Id) {
    $path = Get-SubagentSidecarPath $Transcript $Id
    if ([string]::IsNullOrEmpty($path)) { return '' }
    $text = Read-BoundedStrictUtf8RegularFile $path 65536
    if ($null -eq $text) { return '' }
    $parsed = Read-StrictJsonStream $text
    if (-not $parsed.Success -or $parsed.Count -ne 1 -or $null -eq $parsed.Last -or $parsed.Last.Kind -cne 'object') { return '' }
    $roleResult = Convert-StrictJsonScalar (Get-StrictJsonMember $parsed.Last 'agentType') 16384
    if (-not $roleResult.Valid -or $roleResult.Value -notmatch '\A[A-Za-z0-9._:]+\z') { return '' }
    return [string]$roleResult.Value
}

function Get-SubagentModelShort([string]$Model) {
    if (-not $Model.StartsWith('claude-', [System.StringComparison]::Ordinal)) { return $Model }
    $value = $Model.Substring(7)
    # Context suffix, e.g. claude-opus-5-5[1m]; mirrors model_short in statusline.sh.
    if ($value.EndsWith(']', [System.StringComparison]::Ordinal) -and $value.LastIndexOf('[') -ge 0) { $value = $value.Substring(0, $value.LastIndexOf('[')) }
    if ($value -match '-[0-9]{8}\z') { $value = $value.Substring(0, $value.Length - 9) }
    $dash = $value.IndexOf('-')
    if ($dash -le 0 -or $dash -ge ($value.Length - 1)) { return $Model }
    $family = $value.Substring(0, $dash)
    $version = $value.Substring($dash + 1)
    if ($version -notmatch '\A[0-9-]+\z') { return $Model }
    # Any family of plain lowercase letters is capitalized, so a new one (fable,
    # then mythos) needs no entry here; mirrors model_short in statusline.sh.
    if ($family -cnotmatch '\A[a-z]+\z') { return $Model }
    $family = $family.Substring(0, 1).ToUpperInvariant() + $family.Substring(1)
    return $family + ' ' + $version.Replace('-', '.')
}

function Try-SubagentUnsigned([string]$Raw, [ref]$Value) {
    if ($Raw -notmatch '\A[0-9]{1,16}\z') { return $false }
    $parsed = 0L
    if (-not [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$parsed) -or $parsed -gt 9999999999999999L) { return $false }
    $Value.Value = $parsed
    return $true
}

function Get-SubagentEpoch([string]$Raw) {
    if ($Raw -match '\A[0-9]{1,16}\z') {
        $value = 0L
        if (-not [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$value)) { return $null }
        if ($Raw.Length -ge 13) {
            $unused = 0L
            $value = [Math]::DivRem($value, 1000L, [ref]$unused)
        }
        if ($value -lt 0 -or $value -gt 253402300799L) { return $null }
        return $value
    }
    # Canonical grammar is YYYY-MM-DDTHH:mm:ss[.digits]Z. Fractions are
    # validated but intentionally discarded because elapsed renders seconds.
    if ($Raw -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z\z') { return $null }
    $year = 0
    $month = 0
    $day = 0
    $hour = 0
    $minute = 0
    $second = 0
    if (
        -not [int]::TryParse($Raw.Substring(0, 4), $IntegerStyle, $Invariant, [ref]$year) -or
        -not [int]::TryParse($Raw.Substring(5, 2), $IntegerStyle, $Invariant, [ref]$month) -or
        -not [int]::TryParse($Raw.Substring(8, 2), $IntegerStyle, $Invariant, [ref]$day) -or
        -not [int]::TryParse($Raw.Substring(11, 2), $IntegerStyle, $Invariant, [ref]$hour) -or
        -not [int]::TryParse($Raw.Substring(14, 2), $IntegerStyle, $Invariant, [ref]$minute) -or
        -not [int]::TryParse($Raw.Substring(17, 2), $IntegerStyle, $Invariant, [ref]$second)
    ) { return $null }
    if ($month -lt 1 -or $month -gt 12 -or $hour -gt 23 -or $minute -gt 59 -or $second -gt 59) { return $null }
    $monthDays = @(31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
    if (($year % 4) -eq 0 -and (($year % 100) -ne 0 -or ($year % 400) -eq 0)) {
        $monthDays[1] = 29
    }
    if ($day -lt 1 -or $day -gt $monthDays[$month - 1]) { return $null }

    $shiftedYear = [long]$year
    if ($month -le 2) { $shiftedYear-- }
    $eraNumerator = $shiftedYear
    if ($shiftedYear -lt 0) { $eraNumerator -= 399L }
    $unused = 0L
    $era = [Math]::DivRem($eraNumerator, 400L, [ref]$unused)
    $yearOfEra = $shiftedYear - ($era * 400L)
    $adjustedMonth = [long]$month + 9L
    if ($month -gt 2) { $adjustedMonth = [long]$month - 3L }
    $dayOfYear = [Math]::DivRem((153L * $adjustedMonth) + 2L, 5L, [ref]$unused) + [long]$day - 1L
    $quarters = [Math]::DivRem($yearOfEra, 4L, [ref]$unused)
    $centuries = [Math]::DivRem($yearOfEra, 100L, [ref]$unused)
    $dayOfEra = ($yearOfEra * 365L) + $quarters - $centuries + $dayOfYear
    $days = ($era * 146097L) + $dayOfEra - 719468L
    $epoch = ($days * 86400L) + ([long]$hour * 3600L) + ([long]$minute * 60L) + [long]$second
    if ($epoch -gt 253402300799L) { return $null }
    return $epoch
}

function Format-SubagentDuration([long]$Seconds) {
    $hours = [Math]::Floor($Seconds / 3600)
    $minutes = [Math]::Floor(($Seconds % 3600) / 60)
    $secondsLeft = $Seconds % 60
    if ($hours -gt 0) { return ('{0}h{1:00}m{2:00}s' -f $hours, $minutes, $secondsLeft) }
    if ($minutes -gt 0) { return ('{0}m{1:00}s' -f $minutes, $secondsLeft) }
    return "${Seconds}s"
}

function Add-SubagentSegment(
    [System.Collections.Generic.List[string]]$Backgrounds,
    [System.Collections.Generic.List[string]]$Texts,
    [string]$Background,
    [string]$Text
) {
    [void]$Backgrounds.Add($Background)
    [void]$Texts.Add($Text)
}

function Render-SubagentSegments(
    [System.Collections.Generic.List[string]]$Backgrounds,
    [System.Collections.Generic.List[string]]$Texts
) {
    if ($Backgrounds.Count -eq 0) { return '' }
    if ($Cfg.VL_STYLE -ceq 'lean') {
        $leanBackground = ''
        if (-not [string]::IsNullOrEmpty([string]$Cfg.VL_LEAN_BG)) { $leanBackground = Get-Bg $Cfg.VL_LEAN_BG }
        $out = ''
        if (-not [string]::IsNullOrEmpty($leanBackground) -and -not [string]::IsNullOrEmpty([string]$Cfg.VL_LEAN_CAP_L)) {
            $out = $Rst + (Get-Fg $Cfg.VL_LEAN_BG) + $Cfg.VL_LEAN_CAP_L
        }
        for ($i = 0; $i -lt $Backgrounds.Count; $i++) {
            $out += $Rst + $leanBackground + (Get-Fg $Backgrounds[$i]) + $Texts[$i]
            if ($i -lt ($Backgrounds.Count - 1)) { $out += $Rst + $leanBackground + $Cfg.VL_LEAN_SEP }
        }
        if (-not [string]::IsNullOrEmpty($leanBackground) -and -not [string]::IsNullOrEmpty([string]$Cfg.VL_LEAN_CAP_R)) {
            $out += $Rst + (Get-Fg $Cfg.VL_LEAN_BG) + $Cfg.VL_LEAN_CAP_R
        }
        return $out + $Rst
    }
    $out = $Rst + (Get-Fg $Backgrounds[0]) + $Cfg.VL_CAP_L
    for ($i = 0; $i -lt $Backgrounds.Count; $i++) {
        $out += (Get-Bg $Backgrounds[$i]) + $Texts[$i]
        if ($i -lt ($Backgrounds.Count - 1)) {
            $out += (Get-Bg $Backgrounds[$i + 1]) + (Get-Fg $Backgrounds[$i]) + $Cfg.VL_SEP
        }
    }
    return $out + $Rst + (Get-Fg $Backgrounds[$Backgrounds.Count - 1]) + $Cfg.VL_CAP_R + $Rst
}

function Invoke-SubagentMode([string]$InputText) {
    $stream = Read-StrictJsonStream $InputText
    if (-not $stream.Success -or $null -eq $stream.Last -or $stream.Last.Kind -cne 'object') { return }
    $tasks = Get-StrictJsonMember $stream.Last 'tasks'
    if ($null -eq $tasks -or $tasks.Kind -cne 'array' -or $tasks.Value.Count -gt 1024) { return }
    $transcriptResult = Convert-StrictJsonScalar (Get-StrictJsonMember $stream.Last 'transcript_path') 16384
    $transcript = ''
    if ($transcriptResult.Valid -and $transcriptResult.Value.Length -le 4096) { $transcript = [string]$transcriptResult.Value }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $lines = [System.Collections.Generic.List[string]]::new()

    foreach ($task in $tasks.Value) {
        if ($null -eq $task -or $task.Kind -cne 'object') { continue }
        $idResult = Convert-StrictJsonScalar (Get-StrictJsonMember $task 'id') 16384
        if (-not $idResult.Valid -or [string]::IsNullOrEmpty([string]$idResult.Value)) { continue }
        $id = [string]$idResult.Value
        $fields = @{}
        foreach ($fieldName in @('name','label','description','type','status','startTime','model','contextWindowSize','tokenCount')) {
            $result = Convert-StrictJsonScalar (Get-StrictJsonMember $task $fieldName) 16384
            if ($result.Valid) { $fields[$fieldName] = [string]$result.Value } else { $fields[$fieldName] = '' }
        }
        $role = ''
        if ($fields.type -ceq 'local_agent') { $role = Get-SubagentRole $transcript $id }
        $backgrounds = [System.Collections.Generic.List[string]]::new()
        $texts = [System.Collections.Generic.List[string]]::new()
        $segmentList = [string]$Cfg.VL_SUB_SEGMENTS
        $segmentNames = @()
        if (-not [string]::IsNullOrWhiteSpace($segmentList)) { $segmentNames = @([regex]::Split($segmentList.Trim(), '\s+')) }

        foreach ($segmentName in $segmentNames) {
            switch -CaseSensitive ($segmentName) {
                'name' {
                    $identity = if (-not [string]::IsNullOrEmpty($fields.name)) { $fields.name } else { $role }
                    $detail = if (-not [string]::IsNullOrEmpty($fields.label)) { $fields.label } else { $fields.description }
                    if (-not [string]::IsNullOrEmpty($fields.name) -and -not [string]::IsNullOrEmpty($role) -and $fields.name -cne $role) {
                        $identity = $fields.name + ' (' + $role + ')'
                    }
                    if (-not [string]::IsNullOrEmpty($identity)) {
                        $label = $identity
                        if (-not [string]::IsNullOrEmpty($detail) -and $detail -cne $fields.name -and $detail -cne $role) { $label += ' ' + [char]0x00B7 + ' ' + $detail }
                    } elseif (-not [string]::IsNullOrEmpty($detail)) { $label = $detail }
                    else { $label = $fields.type }
                    if ([string]::IsNullOrEmpty($label)) { break }
                    switch -CaseSensitive ($fields.status) {
                        { $_ -ceq 'running' -or $_ -ceq 'in_progress' -or $_ -ceq 'active' } {
                            $color = if ([string]::IsNullOrEmpty([string]$Cfg.VL_FG_SUB_TEXT)) { $Cfg.VL_FG_TEXT } else { $Cfg.VL_FG_SUB_TEXT }
                            break
                        }
                        { $_ -ceq 'completed' -or $_ -ceq 'success' -or $_ -ceq 'done' } {
                            $color = if ([string]::IsNullOrEmpty([string]$Cfg.VL_FG_SUB_OK)) { $Cfg.VL_FG_OK } else { $Cfg.VL_FG_SUB_OK }
                            break
                        }
                        { $_ -ceq 'failed' -or $_ -ceq 'error' -or $_ -ceq 'cancelled' } {
                            $color = if ([string]::IsNullOrEmpty([string]$Cfg.VL_FG_SUB_HOT)) { $Cfg.VL_FG_HOT } else { $Cfg.VL_FG_SUB_HOT }
                            break
                        }
                        default { $color = if ([string]::IsNullOrEmpty([string]$Cfg.VL_FG_SUB_DIM)) { $Cfg.VL_FG_DIM } else { $Cfg.VL_FG_SUB_DIM } }
                    }
                    $shown = Get-Trunc $label ([int]$Cfg.VL_NAME_MAX)
                    $background = if ([string]::IsNullOrEmpty([string]$Cfg.VL_BG_SUB_NAME)) { $Cfg.VL_BG_DIR } else { $Cfg.VL_BG_SUB_NAME }
                    Add-SubagentSegment $backgrounds $texts $background ($Bold + (Get-Fg $color) + ' ' + $shown + ' ' + $Norm)
                    break
                }
                'model' {
                    if ([string]::IsNullOrEmpty($fields.model)) { break }
                    $background = if ([string]::IsNullOrEmpty([string]$Cfg.VL_BG_SUB_MODEL)) { $Cfg.VL_BG_MODEL } else { $Cfg.VL_BG_SUB_MODEL }
                    Add-SubagentSegment $backgrounds $texts $background ($Bold + (Get-Fg $Cfg.VL_FG_TEXT) + ' ' + $G.Diamond + ' ' + (Get-SubagentModelShort $fields.model) + ' ' + $Norm)
                    break
                }
                'effort' {
                    if ($fields.type -cne 'local_agent') { break }
                    $level = Get-SubagentEffort $transcript $id
                    if ([string]::IsNullOrEmpty($level)) { break }
                    if ($level -ceq 'medium') { $level = 'med' }
                    $background = if ([string]::IsNullOrEmpty([string]$Cfg.VL_BG_SUB_EFFORT)) { $Cfg.VL_BG_EFFORT } else { $Cfg.VL_BG_SUB_EFFORT }
                    Add-SubagentSegment $backgrounds $texts $background ((Get-Fg $Cfg.VL_FG_TEXT) + ' ' + $G.Psi + ' ' + $level + ' ')
                    break
                }
                'ctx' {
                    $token = 0L
                    if (-not (Try-SubagentUnsigned $fields.tokenCount ([ref]$token))) { break }
                    $tokenText = Format-Tok ($token.ToString($Invariant))
                    $window = 0L
                    $background = if ([string]::IsNullOrEmpty([string]$Cfg.VL_BG_SUB_CTX)) { $Cfg.VL_BG_CTX } else { $Cfg.VL_BG_SUB_CTX }
                    if ((Try-SubagentUnsigned $fields.contextWindowSize ([ref]$window)) -and $window -gt 0) {
                        $unused = 0L
                        $percentage = [Math]::DivRem(($token * 100L), $window, [ref]$unused)
                        if ($percentage -gt 100) { $percentage = 100 }
                        $bar = New-Bar ([int]$percentage) ([int]$Cfg.VL_BAR_WIDTH)
                        Add-SubagentSegment $backgrounds $texts $background ((Get-Fg (Get-PctFg ([int]$percentage))) + ' ' + $Cfg.VL_CTX_GLYPH + ' ' + $bar + ' ' + $percentage + '% ' + (Get-Fg $Cfg.VL_FG_DIM) + $tokenText + ' ')
                    } else {
                        Add-SubagentSegment $backgrounds $texts $background ((Get-Fg $Cfg.VL_FG_DIM) + ' ' + $Cfg.VL_CTX_GLYPH + ' ' + $tokenText + ' ')
                    }
                    break
                }
                'elapsed' {
                    if ([string]::IsNullOrEmpty($fields.startTime)) { break }
                    $epoch = Get-SubagentEpoch $fields.startTime
                    if ($null -eq $epoch -or $epoch -gt $now) { break }
                    $background = if ([string]::IsNullOrEmpty([string]$Cfg.VL_BG_SUB_ELAPSED)) { $Cfg.VL_BG_DURATION } else { $Cfg.VL_BG_SUB_ELAPSED }
                    Add-SubagentSegment $backgrounds $texts $background ((Get-Fg $Cfg.VL_FG_TEXT) + ' ' + [char]0x29D6 + ' ' + (Format-SubagentDuration ($now - [long]$epoch)) + ' ')
                    break
                }
            }
        }
        if ($backgrounds.Count -eq 0) { continue }
        $content = Render-SubagentSegments $backgrounds $texts
        try { if ($StrictUtf8.GetByteCount($content) -gt 65536) { continue } } catch { continue }
        $line = '{"id":' + (ConvertTo-StrictJsonString $id) + ',"content":' + (ConvertTo-StrictJsonString $content) + '}'
        try { if (($StrictUtf8.GetByteCount($line) + 1) -gt 524288) { continue } } catch { continue }
        [void]$lines.Add($line)
    }
    foreach ($line in $lines) { $OutputWriter.WriteLine($line) }
}

if ($SubagentMode) {
    try { Invoke-SubagentMode $rawInput } catch { }
    $OutputWriter.Flush()
    $OutputWriter.Dispose()
    exit 0
}

function ConvertTo-Epoch([string]$Raw) {
    if ([string]::IsNullOrEmpty($Raw)) { return $null }
    $numeric = 0.0
    if (Try-BoundedDouble $Raw 0 253402300799 ([ref]$numeric)) { return [long][math]::Floor($numeric) }
    $dto = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([DateTimeOffset]::TryParse($Raw, $Invariant, $styles, [ref]$dto)) { return $dto.ToUnixTimeSeconds() }
    return $null
}

$Now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

# Mutable burn TSV and compact limit state. Percentages are integer milli-percent
# and all midpoint decisions use exact Int64 quotient/remainder arithmetic.
function ConvertTo-StatePct([string]$Raw) {
    if ([string]::IsNullOrEmpty($Raw)) { return $null }
    $match = [regex]::Match($Raw, '\A(0|[1-9][0-9]?|100)(?:\.([0-9]{1,6}))?\z', [Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) { return $null }
    $whole = 0
    if (-not [int]::TryParse($match.Groups[1].Value, $IntegerStyle, $Invariant, [ref]$whole)) { return $null }
    $fraction = $match.Groups[2].Value
    if ($whole -eq 100 -and $fraction -match '[1-9]') { return $null }
    $six = ($fraction + '000000').Substring(0, 6)
    $keep = 0
    $rest = 0
    if (-not [int]::TryParse($six.Substring(0, 3), $IntegerStyle, $Invariant, [ref]$keep)) { return $null }
    if (-not [int]::TryParse($six.Substring(3, 3), $IntegerStyle, $Invariant, [ref]$rest)) { return $null }
    $milli = $whole * 1000 + $keep
    if ($rest -gt 500 -or ($rest -eq 500 -and ($milli % 2) -eq 1)) { $milli++ }
    if ($milli -lt 0 -or $milli -gt 100000) { return $null }
    $q = 0L
    $r = 0L
    $q = [Math]::DivRem([long]$milli, 1000L, [ref]$r)
    return [pscustomobject]@{
        Milli = [int]$milli
        Canonical = [string]::Format($Invariant, '{0:000}.{1:000}', $q, $r)
    }
}

function ConvertTo-StateEpoch([string]$Raw, [int]$Width) {
    if ([string]::IsNullOrEmpty($Raw) -or $Raw -notmatch '\A(?:0|[1-9][0-9]{0,11})\z') { return $null }
    $value = 0L
    if (-not [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$value)) { return $null }
    if ($value -lt 0 -or $value -gt 253402300799L) { return $null }
    if ($Width -eq 10 -and $value -gt 9999999999L) { return $null }
    $format = 'D' + [string]$Width
    return [pscustomobject]@{ Value = $value; Padded = $value.ToString($format, $Invariant) }
}

function ConvertTo-StatePayloadEpoch([string]$Raw, [int]$Width) {
    if ([string]::IsNullOrEmpty($Raw)) { return $null }
    if ($Raw.IndexOf('T') -ge 0) {
        $value = ConvertTo-Epoch $Raw
        if ($null -eq $value) { return $null }
        return ConvertTo-StateEpoch ([string]$value) $Width
    }
    return ConvertTo-StateEpoch $Raw $Width
}

function Get-RoundEvenInt64([long]$Numerator, [long]$Denominator) {
    if ($Numerator -lt 0 -or $Denominator -le 0) { return 0L }
    $remainder = 0L
    $quotient = [Math]::DivRem($Numerator, $Denominator, [ref]$remainder)
    $twice = $remainder * 2L
    if ($twice -gt $Denominator -or ($twice -eq $Denominator -and ($quotient % 2L) -eq 1L)) { $quotient++ }
    return $quotient
}

function Format-StateRate([long]$ScaledNumerator, [long]$Denominator) {
    if ($ScaledNumerator -lt 0 -or $Denominator -le 0) { return '0.0000000000' }
    $scaled = Get-RoundEvenInt64 $ScaledNumerator $Denominator
    $fraction = 0L
    $whole = [Math]::DivRem($scaled, 10000000000L, [ref]$fraction)
    return [string]::Format($Invariant, '{0}.{1:0000000000}', $whole, $fraction)
}

function Format-StatePct([int]$Milli) {
    $fraction = 0L
    $whole = [Math]::DivRem([long]$Milli, 1000L, [ref]$fraction)
    return [string]::Format($Invariant, '{0:000}.{1:000}', $whole, $fraction)
}

function Format-BurnPct([int]$Milli) {
    $fraction = 0L
    $whole = [Math]::DivRem([long]$Milli, 1000L, [ref]$fraction)
    return [string]::Format($Invariant, '{0}.{1:000}', $whole, $fraction)
}

function Get-StatePaths([string]$Base) {
    $full = ConvertTo-LocalFullPath $Base ([Environment]::CurrentDirectory)
    if ([string]::IsNullOrEmpty($full)) { return $null }
    $root = $full
    if ($root.EndsWith('.tsv', [StringComparison]::Ordinal)) { $root = $root.Substring(0, $root.Length - 4) }
    $root += '.d'
    return [pscustomobject]@{ Base = $full; Root = $root }
}

function Test-StateRoot([string]$Root) {
    if ([string]::IsNullOrEmpty($Root) -or -not (Test-NoReparseComponents $Root)) { return $false }
    try {
        $attrs = [IO.File]::GetAttributes($Root)
        if (($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        return ($attrs -band [IO.FileAttributes]::Directory) -ne 0
    } catch [IO.FileNotFoundException] { return $true }
    catch [IO.DirectoryNotFoundException] { return $true }
    catch { return $false }
}

function Test-StateRegularFile([string]$Path) {
    if ([string]::IsNullOrEmpty($Path) -or -not (Test-NoReparseComponents $Path)) { return $false }
    try {
        $attrs = [IO.File]::GetAttributes($Path)
        return (($attrs -band [IO.FileAttributes]::ReparsePoint) -eq 0 -and ($attrs -band [IO.FileAttributes]::Directory) -eq 0)
    } catch { return $false }
}

function Get-EmptyStateDirectoryStatus([string]$Path) {
    if ([string]::IsNullOrEmpty($Path) -or -not (Test-NoReparseComponents $Path)) { return [pscustomobject]@{ Success=$false; Empty=$false } }
    $enumerator = $null
    try {
        $attrs = [IO.File]::GetAttributes($Path)
        if (($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or ($attrs -band [IO.FileAttributes]::Directory) -eq 0) { return [pscustomobject]@{ Success=$true; Empty=$false } }
        $enumerator = [IO.Directory]::EnumerateFileSystemEntries($Path).GetEnumerator()
        return [pscustomobject]@{ Success=$true; Empty=(-not $enumerator.MoveNext()) }
    } catch { return [pscustomobject]@{ Success=$false; Empty=$false } }
    finally { if ($null -ne $enumerator) { $enumerator.Dispose() } }
}

function Test-EmptyStateDirectory([string]$Path) {
    $status = Get-EmptyStateDirectoryStatus $Path
    return $status.Success -and $status.Empty
}

function Test-StateObjectExists([string]$Path) {
    try { [void][IO.File]::GetAttributes($Path); return $true }
    catch [IO.FileNotFoundException] { return $false }
    catch [IO.DirectoryNotFoundException] { return $false }
    catch { return $true }
}

function ConvertFrom-CanonicalStatePct([string]$Raw) {
    if ($Raw -notmatch '\A(?:0[0-9]{2}|100)\.[0-9]{3}\z') { return $null }
    $whole = 0
    $fraction = 0
    if (-not [int]::TryParse($Raw.Substring(0, 3), $IntegerStyle, $Invariant, [ref]$whole)) { return $null }
    if (-not [int]::TryParse($Raw.Substring(4, 3), $IntegerStyle, $Invariant, [ref]$fraction)) { return $null }
    $milli = $whole * 1000 + $fraction
    if ($milli -gt 100000) { return $null }
    return $milli
}

function ConvertFrom-LimitName([string]$Name, [long]$NowValue, [long]$MaxAhead) {
    $match = [regex]::Match($Name, '\A([0-9]{10})_((?:0[0-9]{2}|100)\.[0-9]{3})\z', [Text.RegularExpressions.RegexOptions]::CultureInvariant)
    if (-not $match.Success) { return $null }
    $reset = 0L
    if (-not [long]::TryParse($match.Groups[1].Value, $IntegerStyle, $Invariant, [ref]$reset)) { return $null }
    $pct = ConvertFrom-CanonicalStatePct $match.Groups[2].Value
    if ($null -eq $pct) { return $null }
    $plausible = $reset -gt $NowValue -and $reset -le ($NowValue + $MaxAhead)
    return [pscustomobject]@{ Name=$Name; Reset=$reset; Pct=[int]$pct; Plausible=$plausible }
}

function Get-StateDirectorySnapshot([string]$Root, [int]$Cap, [long]$NowValue, [long]$MaxAhead) {
    $entries = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-StateRoot $Root)) { return [pscustomobject]@{ Complete=$false; Raw=0; Entries=@() } }
    if (-not [IO.Directory]::Exists($Root)) { return [pscustomobject]@{ Complete=$true; Raw=0; Entries=@() } }
    $raw = 0
    $enumerator = $null
    try {
        $enumerator = [IO.Directory]::EnumerateFileSystemEntries($Root).GetEnumerator()
        while ($enumerator.MoveNext()) {
            $path = [string]$enumerator.Current
            $raw++
            if ($raw -gt $Cap) { return [pscustomobject]@{ Complete=$false; Raw=$raw; Entries=@() } }
            $full = ConvertTo-LocalFullPath $path $Root
            if ([string]::IsNullOrEmpty($full) -or -not (Test-PathInside $full $Root)) { continue }
            if (-not [IO.Path]::GetDirectoryName($full).Equals($Root, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $name = [IO.Path]::GetFileName($full)
            try { $attrs = [IO.File]::GetAttributes($full) } catch { return [pscustomobject]@{ Complete=$false; Raw=$raw; Entries=@() } }
            if (($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $parsed = ConvertFrom-LimitName $name $NowValue $MaxAhead
            if ($null -eq $parsed -or ($attrs -band [IO.FileAttributes]::Directory) -eq 0) { continue }
            $emptyStatus = Get-EmptyStateDirectoryStatus $full
            if (-not $emptyStatus.Success) { return [pscustomobject]@{ Complete=$false; Raw=$raw; Entries=@() } }
            if (-not $emptyStatus.Empty) { continue }
            $parsed | Add-Member -NotePropertyName Path -NotePropertyValue $full
            [void]$entries.Add($parsed)
        }
    } catch { return [pscustomobject]@{ Complete=$false; Raw=$raw; Entries=@() } }
    finally { if ($null -ne $enumerator) { $enumerator.Dispose() } }
    return [pscustomobject]@{ Complete=$true; Raw=$raw; Entries=$entries.ToArray() }
}

# A killed render dies before its finally block, leaving the trim temporary (or the
# replace backup) behind, and nothing retired those. Sweep on the mutating path
# only, taking only what is unambiguously ours and unambiguously dead: the complete
# name Write-BurnState generates, a regular file, and last written before the store
# it was derived from, since a temporary a live render is still writing is newer
# than the base it is about to replace. Matching the whole shape rather than the
# prefix keeps an unrelated file in a shared directory out of it.
# The name deliberately carries no store identity. Two burn stores configured into
# one directory share this namespace, so "older than my store" alone would let one
# delete the other's live temporary and leave its File.Replace to fail. The age
# floor is what separates them: a render lives well under a second, so nothing a
# live render owns is an hour old, whatever store it belongs to. Encoding the store
# name instead would bound nothing, since a long but legal BURN_FILE basename pushes
# the component past the 255-character NTFS limit and every CreateNew then fails,
# silently stopping the store from ever trimming again.
# Enumeration is lazy and bounded on both counts, so neither the scan nor the
# deletions can stall a render; whatever is left goes on the next one. A directory
# holding thousands of NON-generated .burn.* names could keep the tail out of
# reach, which no store this sweep is meant for looks like.
function Remove-BurnTemporaries([string]$Parent, [string]$Path) {
    try {
        if (-not (Test-StateRegularFile $Path)) { return }
        $baseWrite = [IO.File]::GetLastWriteTimeUtc($Path)
        $ageFloor = [DateTime]::UtcNow.AddHours(-1)
        $swept = 0
        $seen = 0
        foreach ($name in [IO.Directory]::EnumerateFiles($Parent, '.burn.*')) {
            $seen++
            if ($swept -ge 128 -or $seen -gt 4096) { break }
            $leaf = [IO.Path]::GetFileName($name)
            if ($leaf -notmatch '^\.burn\.(tmp|bak)\.[0-9]{1,10}\.[0-9a-fA-F]{32}$') { continue }
            if (-not (Test-StateRegularFile $name)) { continue }
            $written = [IO.File]::GetLastWriteTimeUtc($name)
            if ($written -ge $baseWrite -or $written -ge $ageFloor) { continue }
            try { [IO.File]::Delete($name); $swept++ } catch { }
        }
    } catch { }
}

function Write-BurnState([string]$Path, [object[]]$Rows, [bool]$Mutate) {
    if (-not $Mutate -or [string]::IsNullOrEmpty($Path) -or -not (Test-NoReparseComponents $Path)) { return $false }
    $parent = $null
    try { $parent = [IO.Path]::GetDirectoryName($Path) } catch { return $false }
    if ([string]::IsNullOrEmpty($parent) -or -not (Test-NoReparseComponents $parent)) { return $false }
    try {
        if (-not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    } catch { return $false }
    if (-not (Test-NoReparseComponents $parent) -or -not [IO.Directory]::Exists($parent)) { return $false }
    if ((Test-StateObjectExists $Path) -and -not (Test-StateRegularFile $Path)) { return $false }

    # Rows are [long[]] (reset, sample, pct milli), as Read-BurnState builds them.
    $builder = [Text.StringBuilder]::new()
    $fraction = 0L
    foreach ($row in @($Rows)) {
        $whole = [Math]::DivRem($row[2], 1000L, [ref]$fraction)
        [void]$builder.AppendFormat($Invariant, "{0}`t{1}.{2:000}`t{3}`n", $row[1], $whole, $fraction, $row[0])
    }
    $temp = ''
    $backup = ''
    try {
        for ($attempt = 0; $attempt -lt 8; $attempt++) {
            $candidate = [IO.Path]::Combine($parent, '.burn.tmp.' + [string]$PID + '.' + [guid]::NewGuid().ToString('N'))
            if ($candidate.Length -gt 4096) { return $false }
            $stream = $null
            try {
                $stream = [IO.FileStream]::new($candidate, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::WriteThrough)
                $bytes = $Utf8NoBom.GetBytes($builder.ToString())
                if ($bytes.Length -gt 0) { $stream.Write($bytes, 0, $bytes.Length) }
                $stream.Flush($true)
                $stream.Dispose()
                $stream = $null
                $temp = $candidate
                break
            } catch [IO.IOException] {
                if ($null -ne $stream) { $stream.Dispose() }
            } catch {
                if ($null -ne $stream) { $stream.Dispose() }
                return $false
            }
        }
        if ([string]::IsNullOrEmpty($temp) -or -not (Test-NoReparseComponents $parent)) { return $false }
        if (Test-StateObjectExists $Path) {
            if (-not (Test-StateRegularFile $Path)) { return $false }
            for ($attempt = 0; $attempt -lt 8; $attempt++) {
                $backup = [IO.Path]::Combine($parent, '.burn.bak.' + [string]$PID + '.' + [guid]::NewGuid().ToString('N'))
                if ($backup.Length -gt 4096) { $backup = ''; return $false }
                if (-not (Test-StateObjectExists $backup)) { break }
                $backup = ''
            }
            if ([string]::IsNullOrEmpty($backup)) { return $false }
            [IO.File]::Replace($temp, $Path, $backup)
            if (Test-StateRegularFile $backup) { [IO.File]::Delete($backup); $backup = '' }
            elseif (-not (Test-StateObjectExists $backup)) { $backup = '' }
        } else {
            [IO.File]::Move($temp, $Path)
        }
        $temp = ''
        return $true
    } catch { return $false }
    finally {
        foreach ($leftover in @($temp, $backup)) {
            if (-not [string]::IsNullOrEmpty($leftover)) {
                try { if (Test-StateRegularFile $leftover) { [IO.File]::Delete($leftover) } } catch { }
            }
        }
    }
}

# One validated burn row, whole-line anchored. The sample and reset are canonical
# decimal epochs; the pct is either a payload-shaped value (up to six decimals,
# rounded half-even to milli-percent) or the zero-padded canonical form. The
# pattern only admits tab, dot and ASCII digits, so a row with any other byte is
# skipped, as the previous byte loop did. A CR-terminated row is skipped too, like
# awk on Linux and macOS; Git Bash's awk strips that CR and keeps the row (measured),
# a divergence neither writer can produce, since both emit LF only.
$BurnRowPattern = [regex]::new('^(0|[1-9][0-9]{0,11})\t(?:(0|[1-9][0-9]?|100)(?:\.([0-9]{1,6}))?|(0[0-9]{2}|100)\.([0-9]{3}))\t(0|[1-9][0-9]{0,11})$', ([Text.RegularExpressions.RegexOptions]::Multiline -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant))
# Anchored at line starts so each line is scanned once. Unanchored, every offset of
# a long line restarts the 4097-char run: on PS 5.1, IsMatch over 255 lines of 4096
# bytes took 3939 ms unanchored and 117 ms anchored, with identical results on the
# 4096/4097 boundaries.
$BurnLongRecordPattern = [regex]::new('^[^\n]{4097}', ([Text.RegularExpressions.RegexOptions]::Multiline -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant))
$Latin1 = [Text.Encoding]::GetEncoding(28591)

# Marks the rows no estimate can depend on, now or after later appends. The rules
# and their reasons are in statusline.sh (burn_eta_5h), and both runtimes must mark
# the same rows, since they can share a store.
function Get-BurnRedundantRows([object[]]$Rows, [long]$NowValue, [int]$Window) {
    $drop = [bool[]]::new($Rows.Length)
    $count = 0
    $settled = $NowValue - 10L
    $oldest = $NowValue - $Window - 60L
    $top = 0L
    $byReset = [System.Collections.Generic.Dictionary[long,System.Collections.Generic.List[int]]]::new()
    $list = $null
    for ($i = 0; $i -lt $Rows.Length; $i++) {
        $reset = $Rows[$i][0]
        if ($reset -gt $top) { $top = $reset }
        if (-not $byReset.TryGetValue($reset, [ref]$list)) {
            $list = [System.Collections.Generic.List[int]]::new()
            $byReset[$reset] = $list
        }
        $list.Add($i)
    }
    foreach ($reset in $byReset.Keys) {
        $ids = $byReset[$reset].ToArray()
        if ($reset -lt ($NowValue - 60L) -and $reset -lt $top) {
            foreach ($id in $ids) { $drop[$id] = $true }
            $count += $ids.Length
            continue
        }
        $n = $ids.Length
        $times = [long[]]::new($n)
        for ($j = 0; $j -lt $n; $j++) { $times[$j] = $Rows[$ids[$j]][1] }
        [Array]::Sort($times, $ids)
        # The whole percent, times 1000: comparing it needs no division.
        $whole = [long[]]::new($n)
        $old = -1; $rise = -1; $turns = 0
        for ($j = 0; $j -lt $n; $j++) {
            $pct = $Rows[$ids[$j]][2]
            $whole[$j] = $pct - ($pct % 1000L)
            if ($times[$j] -lt $oldest) {
                $old = $j
                if ($j -gt 0 -and $whole[$j] -ne $whole[$j - 1]) {
                    $turns++
                    if ($whole[$j] -gt $whole[$j - 1]) { $rise = $j }
                }
            }
        }
        for ($j = 0; $j -lt ($n - 1); $j++) {
            if ($j -eq $old) { continue }
            if ($j -lt $old -and $turns -gt 128) {
                if ($rise -ge 0 -and ($j -eq $rise -or $j -eq ($rise - 1))) { continue }
            } elseif ($j -eq 0 -or $times[$j] -ge $settled -or $whole[$j] -ne $whole[$j - 1]) { continue }
            $drop[$ids[$j]] = $true
            $count++
        }
    }
    return [pscustomobject]@{ Drop=$drop; Count=$count }
}

# The reader parses at most the newest 4096 physical rows, as the Bash reader does.
# A store holding more used to be refused outright and so was never trimmed again:
# a render cancelled after its append but before its trim leaves one row behind,
# and with a render slower than a 1 s refresh that happens on every tick. It is now
# read from its tail and, on a mutating render, rewritten to its newest BURN_TRIM
# rows, because physical then exceeds any BURN_TRIM + BURN_SLACK. The 1 MiB and
# 4096-byte record caps still refuse the whole file, unrewritten.
function Read-BurnState([string]$Path, [long]$NowValue, [int]$Trim, [int]$Slack, [int]$Window, [bool]$Mutate) {
    if (-not [IO.File]::Exists($Path)) {
        if (Test-StateObjectExists $Path) { return [pscustomobject]@{ Complete=$false; Exists=$false; Raw=0; Rows=@() } }
        if (Test-NoReparseComponents $Path) { return [pscustomobject]@{ Complete=$true; Exists=$false; Raw=0; Rows=@() } }
        return [pscustomobject]@{ Complete=$false; Exists=$false; Raw=0; Rows=@() }
    }
    if (-not (Test-StateRegularFile $Path)) { return [pscustomobject]@{ Complete=$false; Exists=$true; Raw=0; Rows=@() } }
    # Sweep here, not in Write-BurnState: a rewrite happens only once the store is
    # over BURN_TRIM, holds a batch of redundant rows or needs healing, and orphans have to be retired on every
    # mutating render, which is where the Bash runtime sweeps them.
    if ($Mutate) {
        $sweepParent = $null
        try { $sweepParent = [IO.Path]::GetDirectoryName($Path) } catch { $sweepParent = $null }
        if (-not [string]::IsNullOrEmpty($sweepParent)) { Remove-BurnTemporaries $sweepParent $Path }
    }
    $incomplete = [pscustomobject]@{ Complete=$false; Exists=$true; Raw=0; Rows=@() }
    $stream = $null
    $bytes = $null
    try {
        $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share, 4096, [IO.FileOptions]::SequentialScan)
        $length = [long]$stream.Length
        if ($length -gt 1048576L) { return $incomplete }
        $bytes = [byte[]]::new($length)
        $have = 0
        while ($have -lt $length) {
            $read = $stream.Read($bytes, $have, [int]($length - $have))
            if ($read -le 0) { return $incomplete }
            $have += $read
        }
    } catch { return $incomplete }
    finally { if ($null -ne $stream) { $stream.Dispose() } }
    if ($length -ge 1048576L -and $bytes[$length - 1] -ne 10) { return $incomplete }
    # Latin-1 maps every byte to exactly one char, so lengths stay byte counts and
    # no multi-byte sequence can decode into something the row pattern admits.
    $text = $Latin1.GetString($bytes)
    if ($BurnLongRecordPattern.IsMatch($text)) { return $incomplete }
    $lines = $text.Split([char]10)
    $physical = $lines.Length
    if ($lines[$physical - 1].Length -eq 0) { $physical-- }
    $first = [Math]::Max(0, $physical - 4096)
    $tail = [string]::Join("`n", $lines, $first, $physical - $first)

    $rows = [System.Collections.Generic.List[object]]::new()
    $byKey = [System.Collections.Generic.Dictionary[string,long[]]]::new([StringComparer]::Ordinal)
    $heal = $false
    $healAhead = $NowValue + 300L
    $resetAhead = $NowValue + 21600L
    # Rows are [long[]] (reset, sample, pct milli) rather than a pscustomobject each,
    # and the three-decimal branch is the shape both writers emit: the general branch
    # with no rounding digits, where pct > 100000 is exactly "whole = 100 with a
    # nonzero fraction". Together measured 53 -> 38 ms for 1500 rows on PS 5.1.
    foreach ($m in $BurnRowPattern.Matches($tail)) {
        $g = $m.Groups
        $sampleText = $g[1].Value
        $resetText = $g[6].Value
        $sample = [long]$sampleText
        $reset = [long]$resetText
        if ($sample -gt 253402300799L -or $reset -gt 253402300799L) { continue }
        $fraction = $g[3].Value
        if ($fraction.Length -eq 3) {
            $pct = [int]$g[2].Value * 1000 + [int]$fraction
            if ($pct -gt 100000) { continue }
        } elseif ($g[2].Success) {
            $whole = [int]$g[2].Value
            if ($whole -eq 100 -and $fraction.Trim('0').Length -ne 0) { continue }
            $six = ($fraction + '000000').Substring(0, 6)
            $pct = $whole * 1000 + [int]$six.Substring(0, 3)
            $rest = [int]$six.Substring(3, 3)
            if ($rest -gt 500 -or ($rest -eq 500 -and ($pct % 2) -eq 1)) { $pct++ }
        } else {
            $pct = [int]$g[4].Value * 1000 + [int]$g[5].Value
            if ($pct -gt 100000) { continue }
        }
        if ($sample -gt $healAhead -or $reset -lt $sample -or $reset -gt $resetAhead) { $heal = $true; continue }
        $key = $resetText + '_' + $sampleText
        $old = $null
        if ($byKey.TryGetValue($key, [ref]$old)) {
            if ($pct -gt $old[2]) { $old[2] = $pct }
        } else {
            $row = [long[]]@($reset, $sample, $pct)
            $byKey[$key] = $row
            [void]$rows.Add($row)
        }
    }

    $finalRows = $rows.ToArray()
    if ($Mutate) {
        $redundant = Get-BurnRedundantRows $finalRows $NowValue $Window
        $capped = $physical -gt ($Trim + $Slack) -or $heal
        if ($capped -or $redundant.Count -ge 128) {
            $kept = [System.Collections.Generic.List[object]]::new()
            for ($i = 0; $i -lt $finalRows.Length; $i++) { if (-not $redundant.Drop[$i]) { $kept.Add($finalRows[$i]) } }
            # The row cap only counts when it is what triggered the rewrite.
            if ($capped -and $kept.Count -gt $Trim) { $kept.RemoveRange(0, $kept.Count - $Trim) }
            [void](Write-BurnState $Path $kept.ToArray() $true)
        }
    }
    return [pscustomobject]@{ Complete=$true; Exists=$true; Raw=$physical; Rows=$finalRows }
}

function Append-BurnState([string]$Path, $Current, [bool]$Mutate) {
    if (-not $Mutate -or $null -eq $Current -or -not $Current.Valid -or [string]::IsNullOrEmpty($Path)) { return $false }
    $parent = $null
    try { $parent = [IO.Path]::GetDirectoryName($Path) } catch { return $false }
    if ([string]::IsNullOrEmpty($parent) -or -not (Test-NoReparseComponents $parent)) { return $false }
    try {
        if (-not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    } catch { return $false }
    if (-not (Test-NoReparseComponents $parent) -or -not [IO.Directory]::Exists($parent)) { return $false }
    if ((Test-StateObjectExists $Path) -and -not (Test-StateRegularFile $Path)) { return $false }
    if (-not (Test-NoReparseComponents $Path)) { return $false }
    $record = ([long]$Current.Sample).ToString($Invariant) + "`t" + (Format-BurnPct ([int]$Current.Pct)) + "`t" + ([long]$Current.Reset).ToString($Invariant) + "`n"
    # [IO.File]::AppendAllText opens exclusively for writing and gives up on the
    # first sharing violation, so a second session appending in the same instant
    # loses its sample: measured at 16 concurrent renderers, 5 of 320 rows lost
    # against 0 for the Bash runtime. Widening to FileShare.ReadWrite is worse,
    # not better -- .NET's FileMode.Append seeks to the end once at open rather
    # than per write, so simultaneous writers share an offset and overwrite each
    # other; that measured 62 of 320 lost. The exclusive open is what keeps whole
    # rows intact, and what was actually missing is the retry: a writer that finds
    # the handle held waits and takes its turn instead of dropping the row. The
    # loop only runs under contention.
    $bytes = $Utf8NoBom.GetBytes($record)
    for ($attempt = 0; $attempt -lt 64; $attempt++) {
        $stream = $null
        try {
            $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            $stream.Write($bytes, 0, $bytes.Length)
            # Flush to the OS, not to the disk: Bash's >> append does not fsync
            # either, and FlushFileBuffers measured ~4 ms per append on Windows,
            # spent holding the exclusive handle concurrent sessions queue on.
            $stream.Flush()
            return $true
        } catch [IO.IOException] {
            [Threading.Thread]::Sleep(1)
        } catch {
            return $false
        } finally {
            if ($null -ne $stream) { $stream.Dispose() }
        }
    }
    return $false
}

function Sort-StateEntries([object[]]$Entries) {
    $list = [System.Collections.Generic.List[object]]::new()
    $list.AddRange($Entries)
    $comparison = [System.Comparison[object]]{
        param($left, $right)
        return [string]::CompareOrdinal([string]$left.Name, [string]$right.Name)
    }
    $list.Sort($comparison)
    return ,($list.ToArray())
}

function Get-LimitRetention([object[]]$Entries) {
    $sorted = Sort-StateEntries $Entries
    $winner = $null
    foreach ($entry in $sorted) { if ($entry.Plausible) { $winner = $entry } }
    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $sorted) { if ($null -eq $winner -or -not [object]::ReferenceEquals($entry, $winner)) { [void]$candidates.Add($entry) } }
    return [pscustomobject]@{ Candidates=$candidates.ToArray(); Winner=$winner }
}

function Test-LimitDeleteCandidate([string]$Root, $Entry, [long]$MaxAhead) {
    if ($null -eq $Entry -or -not $Entry.Path.Equals([IO.Path]::Combine($Root, $Entry.Name), [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if (-not (Test-StateRoot $Root) -or -not [IO.Directory]::Exists($Root)) { return $false }
    if ($null -eq (ConvertFrom-LimitName $Entry.Name $Now $MaxAhead)) { return $false }
    return Test-EmptyStateDirectory $Entry.Path
}

function Remove-StateCandidates([string]$Root, [object[]]$Candidates, [long]$MaxAhead, [bool]$Mutate) {
    if (-not $Mutate) { return [pscustomobject]@{ Resolved=0; Clean=($Candidates.Count -eq 0) } }
    $limit = [Math]::Min(128, $Candidates.Count)
    $resolved = 0
    for ($i=0; $i -lt $limit; $i++) {
        $entry = $Candidates[$i]
        if (-not (Test-StateObjectExists $entry.Path)) { $resolved++; continue }
        if (-not (Test-LimitDeleteCandidate $Root $entry $MaxAhead)) { continue }
        try {
            [IO.Directory]::Delete($entry.Path, $false)
        } catch { }
        if (-not (Test-StateObjectExists $entry.Path)) { $resolved++ }
    }
    return [pscustomobject]@{ Resolved=$resolved; Clean=($resolved -eq $Candidates.Count) }
}

# Valid stays strict: it gates sampling, publication, and the burn binding. Elapsed
# describes the one other state a renderer may show, a window whose pct and reset
# both passed validation and whose reset has since passed. A missing or malformed
# reset produces neither, so no renderer can claim an elapsed window that was never
# observed, and a reset beyond the window ceiling stays rejected as in #32.
# Elapsed is for a window that JUST closed, so the same ceiling bounds it in the
# past: Claude Code keeps replaying the last snapshot an idle session received, and
# sessions were observed still reporting a window that had closed 27 and 75 hours
# earlier. Past the bound the renderer falls through to the store, which only ever
# holds windows that are still open.
function Get-CurrentLimit([string]$RawPct, [string]$RawReset, [long]$NowValue, [long]$MaxAhead) {
    $pct = ConvertTo-StatePct $RawPct
    $reset = ConvertTo-StatePayloadEpoch $RawReset 10
    $none = [pscustomobject]@{ Valid=$false; Pct=0; Reset=0L; Elapsed=$false; ElapsedPct=0; ElapsedReset=0L }
    if ($null -eq $pct -or $null -eq $reset) { return $none }
    $milli = [int]$pct.Milli
    $value = [long]$reset.Value
    if ($value -gt $NowValue -and $value -le ($NowValue + $MaxAhead)) {
        return [pscustomobject]@{ Valid=$true; Pct=$milli; Reset=$value; Elapsed=$false; ElapsedPct=0; ElapsedReset=0L }
    }
    if ($value -gt 0L -and $value -le $NowValue -and ($NowValue - $value) -le $MaxAhead) {
        return [pscustomobject]@{ Valid=$false; Pct=0; Reset=0L; Elapsed=$true; ElapsedPct=$milli; ElapsedReset=$value }
    }
    return $none
}

# This session's valid reading always wins; the store fills in only without one
# (statusline.sh rl_choose). Preferring the stored maximum for the same reset assumed
# usage inside a window only rises, which breaks whenever the percentage legitimately
# drops while resets_at stays put (upstream limit reset, plan upgrade, server-side
# adjustment). Letting a NEWER stored reset win assumed another session had rolled
# into the account's next window, but one account cannot do that while this
# session's own reset is still ahead, and a roll-over first makes the own reading
# invalid. A newer stored reset therefore came from another account writing the
# same config directory (a /login switch, a model-relay fallback account): measured
# 2026-11-10, a team-1 window at 5h 61% / 7d 10% rendered team-2's stored 0% / 0%.
# The store carries no account identity, so it cannot be trusted over the payload.
# Get-CorallineState hands the 5h call a retention with no winner when the account
# reports no 5h window at all ($noFive).
function Select-LimitResult($Snapshot, $Retention, $Current) {
    $valid = $false
    $reset = 0L
    $pct = 0
    if ($Current.Valid) {
        $valid=$true; $reset=[long]$Current.Reset; $pct=[int]$Current.Pct
    } elseif ($Snapshot.Complete -and $null -ne $Retention.Winner) {
        $valid=$true; $reset=[long]$Retention.Winner.Reset; $pct=[int]$Retention.Winner.Pct
    }
    return [pscustomobject]@{ Valid=$valid; Reset=$reset; Pct=$pct }
}

function Publish-LimitState([string]$Root, $Current, $Snapshot, $Gc, [long]$MaxAhead, [bool]$Mutate) {
    if (-not $Mutate -or -not $Snapshot.Complete -or -not $Gc.Clean -or -not $Current.Valid) { return $false }
    if (($Snapshot.Raw - $Gc.Resolved) -ge 384) { return $false }
    if (-not (Test-StateRoot $Root)) { return $false }
    $name = $Current.Reset.ToString('D10', $Invariant) + '_' + (Format-StatePct $Current.Pct)
    $path = [IO.Path]::Combine($Root, $name)
    if (-not (Test-NoReparseComponents $path)) { return $false }
    try { [void][IO.Directory]::CreateDirectory($path) } catch { return $false }
    return Test-LimitDeleteCandidate $Root ([pscustomobject]@{ Name=$name; Path=$path }) $MaxAhead
}

function Get-Burn5Estimate($Snapshot, $Current, [long]$NowValue, [int]$Window) {
    $warming = [pscustomobject]@{ State='warming'; Eta='inf'; Rate='0.0000000000'; Ttr=0L }
    if (-not $Snapshot.Complete) { return $warming }
    # Rows arrive deduplicated per (reset, sample) with their maximum pct, so only
    # the current reading can repeat a key, and a per-second maximum absorbs it.
    # Our own reading names the window, as in statusline.sh's burn_eta_5h: a later
    # reset in the shared history belongs to another account (a relay fallback
    # account or a /login switch in this config directory), since one account has
    # no later window while ours is still open. Without a reading the latest
    # stored window is used. The cost matches the gauges' since #112: after an
    # early upstream reset an idle session keeps projecting its old window.
    $maxReset = 0L
    if ($Current.Valid) { $maxReset = [long]$Current.Reset }
    else { foreach ($row in $Snapshot.Rows) { if ($row[0] -gt $maxReset) { $maxReset = $row[0] } } }
    if ($maxReset -le 0) { return $warming }
    $perSecond = [System.Collections.Generic.Dictionary[long,int]]::new()
    $best = 0
    foreach ($row in $Snapshot.Rows) {
        if ($row[0] -ne $maxReset) { continue }
        if (-not $perSecond.TryGetValue($row[1], [ref]$best) -or $row[2] -gt $best) { $perSecond[$row[1]] = [int]$row[2] }
    }
    if ($Current.Valid -and [long]$Current.Reset -eq $maxReset) {
        $sample = [long]$Current.Sample
        if (-not $perSecond.TryGetValue($sample, [ref]$best) -or [int]$Current.Pct -gt $best) { $perSecond[$sample] = [int]$Current.Pct }
    }
    if ($perSecond.Count -eq 0) { return $warming }
    $samples = [long[]]@($perSecond.Keys)
    [Array]::Sort($samples)
    $ttr = $maxReset - $NowValue
    if ($ttr -lt 0) { $ttr = 0 }
    $cutoff = $NowValue - $Window
    $unusedRemainder = 0L
    $minSpan = [Math]::DivRem([long]$Window, 10L, [ref]$unusedRemainder)
    $firstTime = 0L; $firstPct = -1; $lastTime = 0L; $lastPct = -1; $crossings = 0; $anyCrossing = $false
    for ($i=1; $i -lt $samples.Length; $i++) {
        $aRem = 0L; $bRem = 0L
        $a = [Math]::DivRem([long]$perSecond[$samples[$i-1]], 1000L, [ref]$aRem)
        $b = [Math]::DivRem([long]$perSecond[$samples[$i]], 1000L, [ref]$bRem)
        if ($b -le $a) { continue }
        $anyCrossing = $true
        $crossTime = $samples[$i]
        if ($crossTime -ge $cutoff -and $crossTime -le $NowValue) {
            if ($firstPct -lt 0) { $firstTime=$crossTime; $firstPct=[int]$b }
            $lastTime=$crossTime; $lastPct=[int]$b; $crossings++
        }
    }
    if ($crossings -ge 2 -and $lastTime -gt $firstTime -and $lastPct -gt $firstPct -and ($lastTime - $firstTime) -ge $minSpan) {
        $span = $lastTime - $firstTime
        $delta = [long]($lastPct - $firstPct)
        $latest = [long]$perSecond[$samples[$samples.Length - 1]]
        $eta = Get-RoundEvenInt64 ((100000L - $latest) * $span) ($delta * 1000L)
        $rate = Format-StateRate ($delta * 10000000000L) $span
        return [pscustomobject]@{ State='active'; Eta=$eta; Rate=$rate; Ttr=$ttr }
    }
    if ($anyCrossing -and $crossings -eq 0) { return [pscustomobject]@{ State='idle'; Eta='inf'; Rate='0.0000000000'; Ttr=$ttr } }
    return [pscustomobject]@{ State='warming'; Eta='inf'; Rate='0.0000000000'; Ttr=$ttr }
}

function Get-Burn7Estimate($Limit, [long]$NowValue) {
    if (-not $Limit.Valid) { return [pscustomobject]@{ Eta='inf'; Rate='0.0000000000'; Ttr=0L } }
    $ttr = [long]$Limit.Reset - $NowValue
    if ($ttr -lt 0) { $ttr = 0 }
    $elapsed = $NowValue - ([long]$Limit.Reset - 604800L)
    if ($Limit.Pct -le 0 -or $elapsed -lt 1 -or $elapsed -gt 691200L) { return [pscustomobject]@{ Eta='inf'; Rate='0.0000000000'; Ttr=$ttr } }
    $rate = Format-StateRate ([long]$Limit.Pct * 10000000L) $elapsed
    $eta = Get-RoundEvenInt64 ((100000L - [long]$Limit.Pct) * $elapsed) ([long]$Limit.Pct)
    return [pscustomobject]@{ Eta=$eta; Rate=$rate; Ttr=$ttr }
}

function Get-BurnBinding($Five, $Seven) {
    $fiveFinite = [string]$Five.Eta -ne 'inf'
    $sevenFinite = [string]$Seven.Eta -ne 'inf'
    if ($fiveFinite -and (-not $sevenFinite -or [long]$Five.Eta -le [long]$Seven.Eta)) {
        return [pscustomobject]@{ State='active'; Label='5h'; Eta=[long]$Five.Eta; Rate=$Five.Rate; Ttr=[long]$Five.Ttr }
    }
    if ($sevenFinite) { return [pscustomobject]@{ State='active'; Label='7d'; Eta=[long]$Seven.Eta; Rate=$Seven.Rate; Ttr=[long]$Seven.Ttr } }
    $state = 'warming'
    if ($Five.State -eq 'idle') { $state = 'idle' }
    return [pscustomobject]@{ State=$state; Label=''; Eta='inf'; Rate='0.0000000000'; Ttr=0L }
}

function Get-CorallineState([bool]$BurnGate, [bool]$Limit5Gate, [bool]$Limit7Gate) {
    $mutate = [string]$env:CORALLINE_NO_SAMPLE -ne '1'
    $window = Get-BoundedInt $Cfg.CORALLINE_BURN_WINDOW 600 60 86400 5
    $trim = Get-BoundedInt $Cfg.BURN_TRIM 1500 1 3000 4
    $slack = Get-BoundedInt $Cfg.BURN_SLACK 500 0 1000 4
    $current5 = Get-CurrentLimit $fhPct $fhRst $Now 21600L
    $current7 = Get-CurrentLimit $wdPct $wdRst $Now 691200L
    # A live 7d window with an empty five_hour reading: the account has no 5h window
    # (statusline.sh state_gate, _CUR5_NONE). Claude Code's builder emits five_hour
    # only for a live window. The gauge (Select-LimitResult) and the projection
    # (below) both read this one flag. A session idle past its own 5h reset arrives
    # the same way and shows no 5h gauge until its next response, rather than a
    # stored window it cannot attribute to its own account.
    # agy under VL_LIMIT_SYNC=1 is the exception (every agy account has a 5h window;
    # an unopened one says nothing about a live window another session recorded),
    # as in statusline.sh. With sync off the unopened window stays hidden, burn included.
    $noFive = [string]::IsNullOrEmpty([string]$fhPct) -and $current7.Valid -and (-not $agy -or $Cfg.VL_LIMIT_SYNC -ne '1')
    $currentBurn = [pscustomobject]@{ Valid=$false; Reset=0L; Sample=$Now; Pct=0 }
    if ($current5.Valid -and $current5.Reset -ge $Now) { $currentBurn = [pscustomobject]@{ Valid=$true; Reset=[long]$current5.Reset; Sample=$Now; Pct=[int]$current5.Pct } }

    $emptySnapshot = [pscustomobject]@{ Complete=$false; Exists=$false; Raw=0; Entries=@(); Rows=@() }
    $burnSnapshot=$emptySnapshot; $limit5Snapshot=$emptySnapshot; $limit7Snapshot=$emptySnapshot
    $burnPaths=$null; $limit5Paths=$null; $limit7Paths=$null
    if ($BurnGate) { $burnPaths = Get-StatePaths $Cfg.BURN_FILE }
    if ($Limit5Gate) { $limit5Paths = Get-StatePaths $Cfg.RL5H_FILE }
    if ($Limit7Gate) { $limit7Paths = Get-StatePaths $Cfg.RL7D_FILE }
    # Bash compares all six canonical paths pairwise in state_paths_validate, not
    # just the three roots, and it does so for every configured store regardless
    # of which segments are enabled. Both parts matter here.
    #
    # Roots alone miss a base that aliases another store's root: BURN_FILE=
    # ...\limit5.d together with RL5H_FILE=...\limit5.tsv gives burn.Base equal to
    # limit5.Root, because a root is a base with .tsv replaced by .d. That was
    # harmless while the burn store was a directory and its base was never
    # written; the burn base is now an appended file, so the append would create
    # limit5.d as a regular file and block the limit store permanently.
    #
    # Gate-filtered paths miss the same alias whenever the other store is dormant,
    # which is the default: with VL_LIMIT_SYNC=0 the limit paths are never derived,
    # so their roots never enter the namespace and the append lands anyway. The
    # damage outlives the setting -- enabling synchronisation later finds a
    # regular file where the store belongs. So the namespace is built from the
    # configuration, not from this render's gates.
    #
    # Measured on Windows for both shapes, sync enabled and sync disabled:
    # statusline.sh created nothing at all, statusline.ps1 created the file.
    $collision = $false
    $namespace = [System.Collections.Generic.List[string]]::new()
    foreach ($configured in @($Cfg.BURN_FILE, $Cfg.RL5H_FILE, $Cfg.RL7D_FILE)) {
        if ([string]::IsNullOrEmpty([string]$configured)) { continue }
        $candidate = Get-StatePaths $configured
        if ($null -ne $candidate) {
            [void]$namespace.Add([string]$candidate.Base)
            [void]$namespace.Add([string]$candidate.Root)
        }
    }
    for ($i=0; $i -lt $namespace.Count; $i++) {
        for ($j=$i+1; $j -lt $namespace.Count; $j++) {
            if ($namespace[$i].Equals($namespace[$j], [StringComparison]::OrdinalIgnoreCase)) { $collision = $true }
        }
    }
    # A state path must not alias a file the renderer reads or writes for another
    # purpose. The burn base is now appended to, so any such alias means a TSV
    # record lands in that file: the render still succeeds, and the damage shows
    # up on the next one, in a file the user has to repair by hand.
    #
    # This is the complete set for the main render path, enumerated rather than
    # discovered one report at a time. The renderer reads the config, every file
    # the config includes (themes arrive this way), and its own script; it writes
    # the float target. Test-FloatCollision already protects the float writer
    # against the state paths, so this is the same relation in the other
    # direction, and both must hold because the state append runs first.
    #
    # The transcript is deliberately absent: it is used only to derive a subagent
    # sidecar path under --subagent, and that mode performs no state mutation.
    #
    # Protected paths are compared against state paths only, never against each
    # other, so a repeated include cannot manufacture a collision.
    if (-not $collision) {
        $protected = [System.Collections.Generic.List[string]]::new()
        $runtimePath = ''
        try { $runtimePath = [IO.Path]::GetFullPath($ScriptPath) } catch { }
        $floatTarget = ''
        if (-not [string]::IsNullOrEmpty([string]$Cfg.VL_FLOAT_FILE) -and ([string]$Cfg.VL_FLOAT_FILE).Length -le 4096) {
            $floatTarget = ConvertTo-LocalFullPath ([string]$Cfg.VL_FLOAT_FILE) ([Environment]::CurrentDirectory)
        }
        foreach ($path in @($ConfigPath, $runtimePath, $floatTarget)) {
            if (-not [string]::IsNullOrEmpty([string]$path)) { [void]$protected.Add([string]$path) }
        }
        foreach ($path in $ConfigVisitedPaths) {
            if (-not [string]::IsNullOrEmpty([string]$path)) { [void]$protected.Add([string]$path) }
        }
        foreach ($statePath in $namespace) {
            foreach ($guard in $protected) {
                if ($statePath.Equals($guard, [StringComparison]::OrdinalIgnoreCase)) { $collision = $true }
            }
        }
    }
    if (-not $collision) {
        if ($BurnGate -and $null -ne $burnPaths) {
            [void](Append-BurnState $burnPaths.Base $currentBurn $mutate)
            $burnSnapshot = Read-BurnState $burnPaths.Base $Now $trim $slack $window $mutate
        }
        if ($Limit5Gate -and $null -ne $limit5Paths) { $limit5Snapshot = Get-StateDirectorySnapshot $limit5Paths.Root 512 $Now 21600L }
        if ($Limit7Gate -and $null -ne $limit7Paths) { $limit7Snapshot = Get-StateDirectorySnapshot $limit7Paths.Root 512 $Now 691200L }
    }

    $limit5Retention = [pscustomobject]@{ Candidates=@(); Winner=$null }
    $limit7Retention = [pscustomobject]@{ Candidates=@(); Winner=$null }
    if ($limit5Snapshot.Complete) { $limit5Retention = Get-LimitRetention $limit5Snapshot.Entries }
    if ($limit7Snapshot.Complete) { $limit7Retention = Get-LimitRetention $limit7Snapshot.Entries }

    $limit5Gc = [pscustomobject]@{ Resolved=0; Clean=$false }
    $limit7Gc = [pscustomobject]@{ Resolved=0; Clean=$false }
    if ($limit5Snapshot.Complete) { $limit5Gc = Remove-StateCandidates $limit5Paths.Root $limit5Retention.Candidates 21600L $mutate }
    if ($limit7Snapshot.Complete) { $limit7Gc = Remove-StateCandidates $limit7Paths.Root $limit7Retention.Candidates 691200L $mutate }

    # No 5h window: refuse the stored 5h entry. GC and Publish below still get the
    # real snapshot and retention, so store maintenance is unchanged.
    $limit5Pick = $limit5Retention
    if ($noFive) { $limit5Pick = [pscustomobject]@{ Candidates=@(); Winner=$null } }
    $limit5 = Select-LimitResult $limit5Snapshot $limit5Pick $current5
    $limit7 = Select-LimitResult $limit7Snapshot $limit7Retention $current7
    if ($Limit5Gate -and $limit5Snapshot.Complete) { [void](Publish-LimitState $limit5Paths.Root $current5 $limit5Snapshot $limit5Gc 21600L $mutate) }
    if ($Limit7Gate -and $limit7Snapshot.Complete) { [void](Publish-LimitState $limit7Paths.Root $current7 $limit7Snapshot $limit7Gc 691200L $mutate) }

    # No 5h window, no 5h projection, with sync on or off: the burn history is shared
    # by every session in the config directory, so another account's 5h samples would
    # otherwise project a window this account does not have. Idle rather than
    # warming, since no samples will ever arrive for it; burn then binds to 7d when
    # that one is active. The store is still read above, so its trim still runs.
    if ($noFive) {
        $five = [pscustomobject]@{ State='idle'; Eta='inf'; Rate='0.0000000000'; Ttr=0L }
    } else {
        $five = Get-Burn5Estimate $burnSnapshot $currentBurn $Now $window
        # The 5h projection needs the same rebinding the 7d one gets: whenever the
        # synced state is what the gauge draws, the ETA has to come from that same
        # window. With no reading of our own the history can still be on the window
        # that just closed, since an expired reset stays plausible to the reader and
        # its Ttr clamps to zero. That puts an active ETA for one window beside a
        # gauge for another. The estimate reports its window as Now + Ttr; warming
        # when it does not match is honest, no samples for that window have been
        # observed yet.
        if ($Cfg.VL_LIMIT_SYNC -eq '1' -and $limit5.Valid -and
            ($Now + [long]$five.Ttr) -ne [long]$limit5.Reset) {
            $five = [pscustomobject]@{ State='warming'; Eta='inf'; Rate='0.0000000000'; Ttr=0L }
        }
    }
    # The ownership rule covers the projection as well, and it has to be the SAME
    # rule: burn can bind to the 7d window, so any source Add-Limit7Segment is
    # willing to display must also be the source the ETA is projected from, or the
    # bar and the gauge report different windows in one render.
    if ($Cfg.VL_LIMIT_SYNC -eq '1' -and $limit7.Valid) { $seven = Get-Burn7Estimate $limit7 $Now }
    else { $seven = Get-Burn7Estimate $current7 $Now }
    $burn = Get-BurnBinding $five $seven
    # Same sources the gauges accept: once a synced store can render 5h/7d for a
    # session that has reported nothing itself, hiding only the projection would
    # leave a gap between two segments that are describing the same windows.
    $burn | Add-Member -NotePropertyName Reported -NotePropertyValue ($current5.Valid -or $current7.Valid -or $limit5.Valid -or $limit7.Valid)
    return [pscustomobject]@{
        Burn=$burn; Five=$five; Seven=$seven; Limit5=$limit5; Limit7=$limit7
        Current5=$current5; Current7=$current7; BurnSnapshotComplete=$burnSnapshot.Complete
        Limit5SnapshotComplete=$limit5Snapshot.Complete; Limit7SnapshotComplete=$limit7Snapshot.Complete
    }
}

function Format-Countdown([string]$ResetsAt) {
    $ep = ConvertTo-Epoch $ResetsAt
    if ($null -eq $ep) { return '' }
    $diff = [long]$ep - $Now
    if ($diff -le 0) { return 'now' }
    $d = [math]::Floor($diff / 86400)
    $h = [math]::Floor(($diff % 86400) / 3600)
    $m = [math]::Floor(($diff % 3600) / 60)
    if ($d -gt 0) { return ('{0}d{1:00}h' -f $d, $h) }
    if ($h -gt 0) { return ('{0}h{1:00}m' -f $h, $m) }
    return "${m}m"
}

function Format-Duration([double]$Ms, [bool]$IncludeSeconds) {
    $s = [long][math]::Floor($Ms / 1000)
    $h = [math]::Floor($s / 3600)
    $m = [math]::Floor(($s % 3600) / 60)
    $sec = $s % 60
    if ($IncludeSeconds) {
        if ($h -gt 0) { return ('{0}h{1:00}m{2:00}s' -f $h, $m, $sec) }
        if ($m -gt 0) { return ('{0}m{1:00}s' -f $m, $sec) }
        return "${s}s"
    }
    if ($h -gt 0) { return ('{0}h{1:00}m' -f $h, $m) }
    if ($m -gt 0) { return "${m}m" }
    return "${s}s"
}

function Get-ClockText {
    $now = Get-Date
    if ($Cfg.VL_CLOCK -ceq '24h') {
        if ($Cfg.VL_CLOCK_SECONDS -eq '1') { return $now.ToString('HH:mm:ss', $Invariant) }
        return $now.ToString('HH:mm', $Invariant)
    }
    $format = 'hh:mm tt'
    if ($Cfg.VL_CLOCK_SECONDS -eq '1') { $format = 'hh:mm:ss tt' }
    $text = $now.ToString($format, $Invariant)
    if ($text.EndsWith('AM', [System.StringComparison]::Ordinal)) { return $text.Substring(0, $text.Length - 2) + 'am' }
    if ($text.EndsWith('PM', [System.StringComparison]::Ordinal)) { return $text.Substring(0, $text.Length - 2) + 'pm' }
    return $text
}

function Get-JsonMember($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    try {
        $property = $Object.PSObject.Properties[$Name]
        if ($null -eq $property) { return $null }
        return ,$property.Value
    } catch { return $null }
}

function Get-JsonPath($Object, [string[]]$Names) {
    $value = $Object
    foreach ($name in $Names) {
        $value = Get-JsonMember $value $name
        if ($null -eq $value) { return $null }
    }
    return $value
}

function To-InvariantString($Value) {
    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) { return [string]$Value }
    if ($Value -is [bool]) {
        if ($Value) { return 'true' }
        return 'false'
    }
    if ($Value -is [System.IFormattable] -and -not ($Value -is [System.Array])) {
        return $Value.ToString($null, $Invariant)
    }
    return ''
}

$JsonParsed = $false
try {
    if ($rawInput -cnotmatch '\A[ \t\r\n]*\{') { throw 'non-object JSON root' }
    $J = $rawInput | ConvertFrom-Json -ErrorAction Stop
    $JsonParsed = ($J -is [pscustomobject] -or $J -is [System.Collections.IDictionary])
    if (-not $JsonParsed) { $J = $null }
} catch { $J = $null }

$cwd = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('workspace', 'current_dir')))
if ([string]::IsNullOrEmpty($cwd)) { $cwd = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('cwd'))) }
$model = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('model', 'display_name')))
$ctxParent = Get-JsonMember $J 'context_window'
$ctxNode = $null
$ctxEmpty = $false
if ($null -eq $ctxParent) {
    $ctxPct = ''
    $ctxEmpty = $true
} elseif ($ctxParent -is [pscustomobject] -or $ctxParent -is [System.Collections.IDictionary]) {
    $ctxNode = Get-JsonMember $ctxParent 'used_percentage'
    if ($null -eq $ctxNode) {
        $ctxPct = ''
        $ctxEmpty = $true
    } elseif ($ctxNode -is [string]) {
        $ctxRaw = [string]$ctxNode
        $ctxPct = Remove-ControlChars $ctxRaw
        $ctxEmpty = $ctxRaw.Length -eq 0
    } elseif ($ctxNode -is [bool] -or $ctxNode -is [System.Array] -or $ctxNode -is [System.Collections.IDictionary] -or $ctxNode -is [pscustomobject]) {
        $ctxPct = ''
    } else {
        $ctxPct = Remove-ControlChars (To-InvariantString $ctxNode)
    }
} else {
    $ctxPct = ''
}
$tokIn = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('context_window', 'total_input_tokens')))
$tokOut = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('context_window', 'total_output_tokens')))
$tokCr = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('context_window', 'current_usage', 'cache_read_input_tokens')))
$tokCw = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('context_window', 'current_usage', 'cache_creation_input_tokens')))
$fhPct = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('rate_limits', 'five_hour', 'used_percentage')))
$fhRst = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('rate_limits', 'five_hour', 'resets_at')))
$wdPct = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('rate_limits', 'seven_day', 'used_percentage')))
$wdRst = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('rate_limits', 'seven_day', 'resets_at')))
# prompt_cache is absent entirely until the session's first request, and either
# field can be null after that. Both are accepted only as JSON numbers, mirroring
# the Bash renderer's `type == "number"` guard, so a string or an object leaves the
# segment suppressed rather than rendering a bogus gauge. hit_ratio arrives as a
# 0..1 ratio and is scaled here, the way the Bash side scales it inside jq.
$cacheHit = ''
$cacheExp = ''
$cacheParent = Get-JsonMember $J 'prompt_cache'
if ($cacheParent -is [pscustomobject] -or $cacheParent -is [System.Collections.IDictionary]) {
    $hitNode = Get-JsonMember $cacheParent 'hit_ratio'
    if ($hitNode -is [double] -or $hitNode -is [decimal] -or $hitNode -is [long] -or $hitNode -is [int]) {
        $cacheHit = To-InvariantString ([double]$hitNode * 100)
    }
    $expNode = Get-JsonMember $cacheParent 'expires_at'
    if ($expNode -is [double] -or $expNode -is [decimal] -or $expNode -is [long] -or $expNode -is [int]) {
        $cacheExp = To-InvariantString $expNode
    }
}
$costParent = Get-JsonMember $J 'cost'
$costNode = $null
$costKind = 'missing'
$costRaw = ''
$cost = ''
if ($null -eq $costParent) {
    $costKind = 'missing'
} elseif ($costParent -is [pscustomobject] -or $costParent -is [System.Collections.IDictionary]) {
    $costNode = Get-JsonMember $costParent 'total_cost_usd'
    if ($null -eq $costNode) {
        $costKind = 'missing'
    } elseif ($costNode -is [string]) {
        $costRaw = [string]$costNode
        $cost = Remove-ControlChars $costRaw
        if ($costRaw.Length -gt 0) { $costKind = 'scalar' }
    } elseif ($costNode -is [bool] -or $costNode -is [System.Array] -or $costNode -is [System.Collections.IDictionary] -or $costNode -is [pscustomobject]) {
        $costKind = 'invalid'
    } elseif ($costNode -is [System.IFormattable]) {
        $costKind = 'scalar'
        $costRaw = To-InvariantString $costNode
        $cost = $costRaw
    } else {
        $costKind = 'invalid'
    }
} else {
    $costKind = 'invalid'
}
$linesAdd = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('cost', 'total_lines_added')))
$linesDel = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('cost', 'total_lines_removed')))
$outStyle = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('output_style', 'name')))
$durMs = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('cost', 'total_duration_ms')))
$effort = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('effort', 'level')))
$apiMs = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('cost', 'total_api_duration_ms')))
$sid = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('session_id')))
$toksTranscript = Remove-ControlChars (To-InvariantString (Get-JsonPath $J @('transcript_path')))

# Names match ordinally (exact code units), as jq does; Get-JsonMember ignores case
# and -ceq compares by culture, which skips characters such as a soft hyphen.
function Get-ExactMember($Object, [string]$Name) {
    foreach ($p in $Object.PSObject.Properties) { if ([string]::Equals($p.Name, $Name, [System.StringComparison]::Ordinal)) { return ,$p.Value } }
    return $null
}
# agy (Antigravity CLI), mirroring agy_bucket/agy_limits in statusline.sh: its
# Claude-Code-shaped payload carries "product":"antigravity" and a quota map in
# place of rate_limits: one 5h/weekly pair for Gemini models, optional per-model
# buckets (e.g. gemini-argon-wtu-weekly), and one ("3p") for third-party models.
# A bucket with no live window (fraction 1, 1970 reset) stays empty. agy gets its
# own store namespace per bucket, and its transcript is not Claude's format, so
# toks/ttft stay silent.
function Get-AgyWindowValue($Q) {  # -> @(frac [double], used pct [string], reset epoch [string]) or $null
    if (-not ($Q -is [pscustomobject] -or $Q -is [System.Collections.IDictionary])) { return $null }
    $f = Get-ExactMember $Q 'remaining_fraction'
    $s = Get-ExactMember $Q 'reset_in_seconds'
    $t = Get-ExactMember $Q 'reset_time'
    foreach ($n in @($f, $s)) {
        if (-not ($n -is [double] -or $n -is [decimal] -or $n -is [long] -or $n -is [int])) { return $null }
    }
    if ([double]$s -le 0) { return $null }
    # Same rule as the jq side: whole-second UTC ("Z" or "+00:00", any fraction
    # dropped); anything else drops the window.
    $dto = [DateTimeOffset]::MinValue
    if ($t -is [datetime]) {
        # PowerShell 7 already parsed the ISO string; no offset at all reads Unspecified.
        if ($t.Kind -eq [DateTimeKind]::Unspecified) { return $null }
        $u = $t.ToUniversalTime()
        $dto = [DateTimeOffset]::new($u.AddTicks(-($u.Ticks % [TimeSpan]::TicksPerSecond)))
    } elseif ($t -is [string]) {
        $m = [regex]::Match($t, '\A([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?(Z|\+00:00)\z')
        if (-not $m.Success) { return $null }
        $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
        if (-not [DateTimeOffset]::TryParseExact($m.Groups[1].Value + 'Z', "yyyy-MM-dd'T'HH:mm:ss'Z'", $Invariant, $styles, [ref]$dto)) { return $null }
    } else { return $null }
    $pct = [Math]::Round((1 - [double]$f) * 100, [MidpointRounding]::AwayFromZero)   # jq round
    return @([double]$f, (To-InvariantString $pct), (To-InvariantString $dto.ToUnixTimeSeconds()))
}
function Select-AgySpan($Entries, [string]$Span) {  # -> @(used pct, reset epoch) or $null
    $best = $null
    $bestKey = $null
    $bestFrac = [double]::PositiveInfinity
    $suffix = '-' + $Span
    foreach ($entry in $Entries) {
        $k = [string]$entry.Key
        if (-not $k.EndsWith($suffix, [System.StringComparison]::Ordinal)) { continue }
        $w = Get-AgyWindowValue $entry.Value
        if ($null -eq $w) { continue }
        $frac = [double]$w[0]
        if ($null -eq $best -or $frac -lt $bestFrac -or ($frac -eq $bestFrac -and [string]::CompareOrdinal($k, $bestKey) -lt 0)) {
            $best = @($w[1], $w[2])
            $bestKey = $k
            $bestFrac = $frac
        }
    }
    return $best
}
$agy = ''
if ((Get-ExactMember $J 'product') -is [string] -and [string]::Equals((Get-ExactMember $J 'product'), 'antigravity', [System.StringComparison]::Ordinal)) {
    $agyModelObj = Get-ExactMember $J 'model'
    $agyId = ''; $agyDn = ''
    if ($agyModelObj -is [pscustomobject]) {
        $vId = Get-ExactMember $agyModelObj 'id'
        if ($vId -is [string]) { $agyId = $vId }
        $vDn = Get-ExactMember $agyModelObj 'display_name'
        if ($vDn -is [string]) { $agyDn = $vDn }
    }
    $agyFamily = ''
    if ($agyId.Length -gt 0 -or $agyDn.Length -gt 0) {
        if ($agyId.ToLowerInvariant() -match '^(gemini|orchestrator)' -or $agyDn.ToLowerInvariant() -match '^(gemini|orchestrator)') {
            $agyFamily = 'gemini'
        } else {
            $agyFamily = '3p'
        }
    }
    $agySelected = [System.Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrEmpty($agyFamily)) {
        $agy = 'unknown'
    } else {
        $wordSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($tok in [regex]::Split(($agyId + ' ' + $agyDn).ToLowerInvariant(), '[^a-z0-9]+')) {
            if ($tok.Length -gt 0) { [void]$wordSet.Add($tok) }
        }
        $prefix = $agyFamily + '-'
        $ownEntries = [System.Collections.Generic.List[object]]::new()
        $ownWords = [System.Collections.Generic.List[string]]::new()
        $sharedEntries = [System.Collections.Generic.List[object]]::new()
        $quota = Get-ExactMember $J 'quota'
        if ($quota -is [pscustomobject]) {
            foreach ($p in $quota.PSObject.Properties) {
                $k = [string]$p.Name
                if (-not $k.StartsWith($prefix, [System.StringComparison]::Ordinal)) { continue }
                $qv = $p.Value
                if (-not ($qv -is [pscustomobject] -or $qv -is [System.Collections.IDictionary])) { continue }
                $rf = Get-ExactMember $qv 'remaining_fraction'
                if (-not ($rf -is [double] -or $rf -is [decimal] -or $rf -is [long] -or $rf -is [int])) { continue }
                $rest = $k.Substring($prefix.Length)
                $dashIdx = $rest.IndexOf('-')
                $word = if ($dashIdx -ge 0) { $rest.Substring(0, $dashIdx) } else { $rest }
                $item = [pscustomobject]@{ Key = $k; Value = $qv; Word = $word }
                $hasSpan = $k.EndsWith('-5h', [System.StringComparison]::Ordinal) -or $k.EndsWith('-weekly', [System.StringComparison]::Ordinal)
                if ($hasSpan -and
                    -not [string]::Equals($word, '5h', [System.StringComparison]::Ordinal) -and
                    -not [string]::Equals($word, 'weekly', [System.StringComparison]::Ordinal) -and
                    $word.Length -gt 0 -and $wordSet.Contains($word)) {
                    [void]$ownEntries.Add($item)
                    if (-not $ownWords.Contains($word)) { [void]$ownWords.Add($word) }
                } elseif ([string]::Equals($k, ($agyFamily + '-5h'), [System.StringComparison]::Ordinal) -or
                          [string]::Equals($k, ($agyFamily + '-weekly'), [System.StringComparison]::Ordinal)) {
                    [void]$sharedEntries.Add($item)
                }
            }
        }
        if ($ownEntries.Count -gt 0) {
            $ownWords.Sort([System.StringComparer]::Ordinal)
            $ownWord = $ownWords[0]
            $agy = $agyFamily + '-' + $ownWord
            $matchedOwn = [System.Collections.Generic.List[object]]::new()
            foreach ($oe in $ownEntries) {
                if ([string]::Equals($oe.Word, $ownWord, [System.StringComparison]::Ordinal)) { [void]$matchedOwn.Add($oe) }
            }
            $agySelected = $matchedOwn
        } else {
            $agy = $agyFamily
            $agySelected = $sharedEntries
        }
    }
    if ($null -eq (Get-ExactMember $J 'rate_limits')) {
        $fhPct = ''; $fhRst = ''; $wdPct = ''; $wdRst = ''
        $w = Select-AgySpan $agySelected '5h'
        if ($null -ne $w) { $fhPct = $w[0]; $fhRst = $w[1] }
        $w = Select-AgySpan $agySelected 'weekly'
        if ($null -ne $w) { $wdPct = $w[0]; $wdRst = $w[1] }
    }
    foreach ($key in @('BURN_FILE', 'RL5H_FILE', 'RL7D_FILE')) {
        $base = [string]$Cfg[$key]
        if ([string]::IsNullOrEmpty($base)) { continue }   # an empty path keeps its store off
        if ($base.EndsWith('.tsv', [System.StringComparison]::Ordinal)) { $base = $base.Substring(0, $base.Length - 4) }
        $Cfg[$key] = "$base-agy-$agy.tsv"
    }
    # agy reports spend as cost.total_usd (an estimate, absent until a cost is
    # reported); classified like total_cost_usd above, as the jq side copies it over.
    # Decided from exact names only, the jq condition: without an exact
    # cost.total_cost_usd the case-insensitive reading above is dropped, and
    # total_usd (exact) stands in for it.
    $agyCost = Get-ExactMember $J 'cost'
    $agyNoPrimary = -not ($agyCost -is [pscustomobject]) -or $null -eq (Get-ExactMember $agyCost 'total_cost_usd')
    if ($agyNoPrimary) { $costKind = 'missing'; $costRaw = ''; $cost = '' }
    if ($agyNoPrimary -and $agyCost -is [pscustomobject]) {
        $usd = Get-ExactMember $agyCost 'total_usd'
        if ($usd -is [string]) {
            $costRaw = $usd; $cost = Remove-ControlChars $usd
            if ($usd.Length -gt 0) { $costKind = 'scalar' }
        } elseif ($usd -is [bool] -or $usd -is [System.Array] -or $usd -is [System.Collections.IDictionary] -or $usd -is [pscustomobject]) {
            $costKind = 'invalid'
        } elseif ($usd -is [System.IFormattable]) {
            $costKind = 'scalar'; $costRaw = To-InvariantString $usd; $cost = $costRaw
        }
    }
    # No cost in an agy payload means unknown, not $0.00: VL_COST_ALWAYS_SHOW stays out.
    if ($costKind -eq 'missing') { $costKind = 'invalid' }
}
# agy lists the subagents of the conversation; finished ones stay listed until the
# turn ends, so only running and waiting ones are counted (statusline.sh: subrun/subwait).
$subRunning = 0
$subWaiting = 0
$subList = Get-ExactMember $J 'subagents'
if ($subList -is [System.Array]) {
    foreach ($s in $subList) {
        if ($s -isnot [pscustomobject]) { continue }
        $st = Get-ExactMember $s 'status'
        if ($st -is [string]) {
            if ([string]::Equals($st, 'running', [System.StringComparison]::Ordinal)) { $subRunning++ }
            elseif ([string]::Equals($st, 'waiting', [System.StringComparison]::Ordinal)) { $subWaiting++ }
        }
    }
}
$termWidth = ''
$twNode = Get-ExactMember $J 'terminal_width'
if ($twNode -is [int] -or $twNode -is [long] -or $twNode -is [double] -or $twNode -is [decimal]) {
    $d = [double]$twNode
    if (-not [double]::IsNaN($d) -and -not [double]::IsInfinity($d) -and [Math]::Floor($d) -eq $d -and $d -ge 1 -and $d -le 32767) {
        $termWidth = To-InvariantString ([int]$d)
    }
} elseif ($twNode -is [string]) {
    $termWidth = Remove-ControlChars $twNode
}
$vimMode = ''
$vimObj = Get-ExactMember $J 'vim'
if ($vimObj -is [pscustomobject]) {
    $vmNode = Get-ExactMember $vimObj 'mode'
    if ($vmNode -is [string] -and $vmNode -cmatch '\A[A-Za-z ]+\z') { $vimMode = $vmNode.ToUpperInvariant() }
}
$effortNode = Get-JsonPath $J @('effort', 'level')
if ($null -eq $effortNode -or ($effortNode -is [bool] -and -not $effortNode)) {   # jq //: agy puts effort on the model
    $effortNode = Get-JsonPath $J @('model', 'effort')
    $effort = ''
    if ($null -ne $effortNode -and -not ($effortNode -is [bool] -and -not $effortNode)) {
        $effort = Remove-ControlChars (To-InvariantString $effortNode)
    }
}

function ConvertTo-ProbePath([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    if ($Path.Length -gt 4096 -or $Path -match '[\u0000-\u001f\u007f-\u009f]') { return '' }
    $p = $Path.Replace('/', '\')
    if ($p.StartsWith('\\?\', [System.StringComparison]::Ordinal) -or $p.StartsWith('\\.\', [System.StringComparison]::Ordinal)) { return '' }
    if (-not $p.StartsWith('\\', [System.StringComparison]::Ordinal)) {
        $local = ConvertTo-LocalFullPath $Path ([Environment]::CurrentDirectory)
        if ($null -eq $local) { return '' }
        return $local
    }

    # Workspace probes are read-only and may follow a normal UNC path. Config,
    # include, float, burn, and rate-limit paths keep using the stricter local
    # validator above and therefore still reject every UNC form.
    $parts = $p.Substring(2).Split(@('\'), [System.StringSplitOptions]::None)
    if ($parts.Length -lt 2 -or [string]::IsNullOrEmpty($parts[0]) -or [string]::IsNullOrEmpty($parts[1])) { return '' }
    for ($i = 0; $i -lt $parts.Length; $i++) {
        $component = $parts[$i]
        if ([string]::IsNullOrEmpty($component)) { continue }
        if (($i -lt 2) -and ($component -eq '.' -or $component -eq '..')) { return '' }
        if ($component -eq '.' -or $component -eq '..') { continue }
        if ($component.EndsWith('.') -or $component.EndsWith(' ')) { return '' }
        if ($component -match '[<>"\|\?\*:]' -or (Test-DosDeviceComponent $component)) { return '' }
    }
    try { $full = [System.IO.Path]::GetFullPath($p) } catch { return '' }
    if ([string]::IsNullOrEmpty($full) -or $full.Length -gt 4096 -or -not $full.StartsWith('\\', [System.StringComparison]::Ordinal)) { return '' }
    return $full
}

$ProbeCwd = ConvertTo-ProbePath $cwd

function Get-DisplayPath([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    $short = $Path.Replace('\', '/')
    $dispHome = $Cfg.VL_DISPLAY_HOME
    if ([string]::IsNullOrEmpty($dispHome)) { $dispHome = $HomeDir }
    $homeFwd = $dispHome.Replace('\', '/').TrimEnd('/')
    if (-not [string]::IsNullOrEmpty($homeFwd)) {
        if ($short.Equals($homeFwd, [System.StringComparison]::OrdinalIgnoreCase)) { $short = '~' }
        elseif ($short.StartsWith($homeFwd + '/', [System.StringComparison]::OrdinalIgnoreCase)) { $short = '~' + $short.Substring($homeFwd.Length) }
    }
    if ($short -eq '/') { return '/' }
    if ($short -match '^[A-Za-z]:/?$') { return $short.Substring(0, 2) + '/' }

    $parts = [System.Collections.Generic.List[string]]::new()
    $prefix = ''
    if ($short.StartsWith('//', [System.StringComparison]::Ordinal)) {
        $raw = $short.Substring(2).Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
        if ($raw.Length -eq 0) { return '//' }
        if ($raw.Length -eq 1) { return '//' + $raw[0] }
        $prefix = '//' + $raw[0] + '/' + $raw[1]
        for ($i = 2; $i -lt $raw.Length; $i++) { [void]$parts.Add($raw[$i]) }
        $logicalCount = 2 + $parts.Count
    } elseif ($short -match '^([A-Za-z]:)(?:/(.*))?$') {
        $prefix = $Matches[1]
        $rest = $Matches[2]
        if (-not [string]::IsNullOrEmpty($rest)) {
            foreach ($part in $rest.Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)) { [void]$parts.Add($part) }
        }
        $logicalCount = 1 + $parts.Count
    } elseif ($short.StartsWith('/', [System.StringComparison]::Ordinal)) {
        $prefix = '/'
        foreach ($part in $short.Substring(1).Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)) { [void]$parts.Add($part) }
        $logicalCount = 1 + $parts.Count
    } elseif ($short -eq '~' -or $short.StartsWith('~/', [System.StringComparison]::Ordinal)) {
        $prefix = '~'
        if ($short.Length -gt 2) {
            foreach ($part in $short.Substring(2).Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)) { [void]$parts.Add($part) }
        }
        $logicalCount = 1 + $parts.Count
    } else {
        foreach ($part in $short.Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)) { [void]$parts.Add($part) }
        $logicalCount = $parts.Count
    }

    if ($logicalCount -le [int]$Cfg.VL_PATH_DEPTH) { return $short.TrimEnd('/') }
    $last = ''
    if ($parts.Count -gt 0) { $last = $parts[$parts.Count - 1] }
    if ($prefix.StartsWith('//', [System.StringComparison]::Ordinal)) { return $prefix + '/' + $G.Ellipsis + '/' + $last }
    if ($prefix -eq '/') {
        $first = ''
        if ($parts.Count -gt 0) { $first = $parts[0] }
        return '/' + $first + '/' + $G.Ellipsis + '/' + $last
    }
    if ($prefix -eq '~' -or $prefix -match '^[A-Za-z]:$') {
        $first = ''
        if ($parts.Count -gt 0) { $first = $parts[0] }
        return $prefix + '/' + $first + '/' + $G.Ellipsis + '/' + $last
    }
    if ($parts.Count -ge 2) { return $parts[0] + '/' + $parts[1] + '/' + $G.Ellipsis + '/' + $last }
    return $short
}

$AppCache = @{}
function Get-ApplicationPath([string]$Name) {
    if ($AppCache.ContainsKey($Name)) { return [string]$AppCache[$Name] }
    $path = ''
    try {
        $cmd = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd) { $path = [string]$cmd.Source }
    } catch { $path = '' }
    $AppCache[$Name] = $path
    return $path
}

$env:GIT_OPTIONAL_LOCKS = '0'

function Get-GitState([string]$Cwd) {
    $state = @{ Branch = ''; Marks = ''; Ab = ''; Dirty = $false }
    if ([string]::IsNullOrEmpty($Cwd)) { return $state }
    $git = Get-ApplicationPath 'git'
    if ([string]::IsNullOrEmpty($git)) { return $state }
    try {
        $LASTEXITCODE = 0
        $lines = @(& $git -C $Cwd status --porcelain=v2 --branch 2>$null)
        if ($LASTEXITCODE -ne 0 -or $lines.Count -eq 0) { return $state }
    } catch { return $state }
    $oid = ''
    $head = ''
    $ahead = 0
    $behind = 0
    $staged = $false
    $unstaged = $false
    $untracked = $false
    foreach ($item in $lines) {
        $line = [string]$item
        if ($line.StartsWith('# branch.oid ', [System.StringComparison]::Ordinal)) { $oid = $line.Substring(13) }
        elseif ($line.StartsWith('# branch.head ', [System.StringComparison]::Ordinal)) { $head = $line.Substring(14) }
        elseif ($line.StartsWith('# branch.ab ', [System.StringComparison]::Ordinal)) {
            if ($line -match '\+([0-9]+)[ \t]+-([0-9]+)') {
                [void][int]::TryParse($Matches[1], $IntegerStyle, $Invariant, [ref]$ahead)
                [void][int]::TryParse($Matches[2], $IntegerStyle, $Invariant, [ref]$behind)
            }
        } elseif ($line.StartsWith('? ', [System.StringComparison]::Ordinal)) { $untracked = $true }
        elseif ($line -match '^[12] ') {
            $xy = $line.Substring(2)
            if ($xy.Length -ge 1 -and $xy[0] -ne '.') { $staged = $true }
            if ($xy.Length -ge 2 -and $xy[1] -ne '.') { $unstaged = $true }
        } elseif ($line.StartsWith('u ', [System.StringComparison]::Ordinal)) { $unstaged = $true }
    }
    if ([string]::IsNullOrEmpty($oid)) { return $state }
    if ($head -eq '(detached)' -or [string]::IsNullOrEmpty($head)) { $state.Branch = $oid.Substring(0, [Math]::Min(7, $oid.Length)) }
    else { $state.Branch = Remove-ControlChars $head }
    if ($staged) { $state.Marks += '+' }
    if ($unstaged) { $state.Marks += '!' }
    if ($untracked) { $state.Marks += '?' }
    if ($ahead -gt 0) { $state.Ab += $G.Ahead + [string]$ahead }
    if ($behind -gt 0) { $state.Ab += $G.Behind + [string]$behind }
    if (-not [string]::IsNullOrEmpty($state.Marks)) { $state.Dirty = $true }
    return $state
}

function Get-GitRoot([string]$Cwd) {
    if ([string]::IsNullOrEmpty($Cwd)) { return '' }
    $git = Get-ApplicationPath 'git'
    if ([string]::IsNullOrEmpty($git)) { return '' }
    $root = ''
    try {
        $LASTEXITCODE = 0
        $result = @(& $git -C $Cwd rev-parse --path-format=absolute --git-common-dir 2>$null)
        if ($LASTEXITCODE -eq 0 -and $result.Count -gt 0) { $root = [string]$result[0] }
        if ([string]::IsNullOrEmpty($root)) {
            $LASTEXITCODE = 0
            $result = @(& $git -C $Cwd rev-parse --show-toplevel 2>$null)
            if ($LASTEXITCODE -ne 0 -or $result.Count -eq 0) { return '' }
            $root = [string]$result[0]
        }
    } catch { return '' }
    $root = (Remove-ControlChars $root).Replace('\', '/').TrimEnd('/')
    if ($root.EndsWith('/.git', [System.StringComparison]::OrdinalIgnoreCase)) { $root = $root.Substring(0, $root.Length - 5) }
    $parts = $root.Split(@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
    if ($parts.Length -eq 0) { return '' }
    return $parts[$parts.Length - 1]
}

function Get-StashCount([string]$Cwd) {
    if ([string]::IsNullOrEmpty($Cwd)) { return 0 }
    $git = Get-ApplicationPath 'git'
    if ([string]::IsNullOrEmpty($git)) { return 0 }
    try {
        $LASTEXITCODE = 0
        $result = @(& $git -C $Cwd rev-list --walk-reflogs --count refs/stash 2>$null)
        if ($LASTEXITCODE -ne 0 -or $result.Count -eq 0) { return 0 }
        return Get-BoundedInt ([string]$result[0]) 0 0 1000000 7
    } catch { return 0 }
}

function Read-PinFile([string]$Path) {
    try {
        $attrs = [System.IO.File]::GetAttributes($Path)
        if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) { return '' }
        $info = [System.IO.FileInfo]::new($Path)
        if ($info.Length -gt 65536) { return '' }
        $reader = [System.IO.StreamReader]::new($Path, $StrictUtf8, $true)
        try { $line = $reader.ReadLine() } finally { $reader.Dispose() }
        return (Remove-ControlChars ([string]$line)).Trim()
    } catch { return '' }
}

function Get-NodeVersion-Uncached([string]$Dir) {
    if ([string]::IsNullOrEmpty($Dir)) { return '' }
    try { $d = [System.IO.DirectoryInfo]::new($Dir) } catch { $d = $null }
    while ($null -ne $d) {
        foreach ($name in @('.nvmrc', '.node-version')) {
            $value = Read-PinFile ([System.IO.Path]::Combine($d.FullName, $name))
            if (-not [string]::IsNullOrEmpty($value)) { return $value.TrimStart('v') }
        }
        $d = $d.Parent
    }
    if ($Cfg.VL_RUNTIME_PROBE -eq '1') {
        $node = Get-ApplicationPath 'node'
        if (-not [string]::IsNullOrEmpty($node)) {
            try {
                $LASTEXITCODE = 0
                $result = @(& $node --version 2>$null)
                if ($LASTEXITCODE -eq 0 -and $result.Count -gt 0) { return (Remove-ControlChars ([string]$result[0])).Trim().TrimStart('v') }
            } catch { }
        }
    }
    return ''
}

function Get-PythonVersion-Uncached([string]$Dir) {
    $venv = Remove-ControlChars ([string]$env:VIRTUAL_ENV)
    if (-not [string]::IsNullOrEmpty($venv)) {
        try { return [System.IO.Path]::GetFileName($venv.TrimEnd('\', '/')) } catch { }
    }
    $conda = Remove-ControlChars ([string]$env:CONDA_DEFAULT_ENV)
    if (-not [string]::IsNullOrEmpty($conda) -and $conda -ne 'base') { return $conda }
    if (-not [string]::IsNullOrEmpty($Dir)) {
        try { $d = [System.IO.DirectoryInfo]::new($Dir) } catch { $d = $null }
        while ($null -ne $d) {
            $value = Read-PinFile ([System.IO.Path]::Combine($d.FullName, '.python-version'))
            if (-not [string]::IsNullOrEmpty($value)) { return $value }
            $d = $d.Parent
        }
    }
    if ($Cfg.VL_RUNTIME_PROBE -eq '1') {
        $python = Get-ApplicationPath 'python3'
        if (-not [string]::IsNullOrEmpty($python)) {
            try {
                $LASTEXITCODE = 0
                $result = @(& $python --version 2>&1)
                if ($LASTEXITCODE -eq 0 -and $result.Count -gt 0) { return ((Remove-ControlChars ([string]$result[0])) -replace '^Python ', '').Trim() }
            } catch { }
        }
    }
    return ''
}

$script:StashCacheSet = $false
$script:StashCache = 0
$script:NodeCacheSet = $false
$script:NodeCache = ''
$script:PythonCacheSet = $false
$script:PythonCache = ''

function Get-StashCount-Cached([string]$Cwd) {
    if (-not $script:StashCacheSet) {
        $script:StashCache = Get-StashCount $Cwd
        $script:StashCacheSet = $true
    }
    return [int]$script:StashCache
}

function Get-NodeVersion([string]$Dir) {
    if (-not $script:NodeCacheSet) {
        $script:NodeCache = [string](Get-NodeVersion-Uncached $Dir)
        $script:NodeCacheSet = $true
    }
    return [string]$script:NodeCache
}

function Get-PythonVersion([string]$Dir) {
    if (-not $script:PythonCacheSet) {
        $script:PythonCache = [string](Get-PythonVersion-Uncached $Dir)
        $script:PythonCacheSet = $true
    }
    return [string]$script:PythonCache
}

function Get-SegmentTokens([string]$List) {
    if ([string]::IsNullOrWhiteSpace($List)) { return @() }
    return @([regex]::Split($List.Trim(), '\s+') | Where-Object { -not [string]::IsNullOrEmpty($_) })
}

$MainSegmentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$MainSegmentLists = @([string]$Cfg.VL_SEGMENTS, [string]$Cfg.VL_SEGMENTS2, [string]$Cfg.VL_SEGMENTS3)
foreach ($list in $MainSegmentLists) {
    foreach ($name in (Get-SegmentTokens $list)) { [void]$MainSegmentNames.Add($name) }
}
$FloatSegmentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$FloatTokens = @(Get-SegmentTokens ([string]$Cfg.VL_FLOAT_SEGMENTS))
$FloatEnabled = $Cfg.VL_FLOAT -eq '1' -and ([string]$Cfg.VL_FLOAT_SEGMENTS).Length -le 4096 -and $FloatTokens.Count -le 64 -and ([string]$Cfg.VL_FLOAT_SEP).Length -le 256
if ($FloatEnabled) { foreach ($name in $FloatTokens) { [void]$FloatSegmentNames.Add($name) } }
$ProbeSegmentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($name in $MainSegmentNames) { [void]$ProbeSegmentNames.Add($name) }
foreach ($name in $FloatSegmentNames) { [void]$ProbeSegmentNames.Add($name) }

# Collision derivation is lexical only and runs even when all state gates are off.
$AllStatePaths = [System.Collections.Generic.List[object]]::new()
foreach ($base in @($Cfg.BURN_FILE, $Cfg.RL5H_FILE, $Cfg.RL7D_FILE)) {
    $statePath = Get-StatePaths $base
    if ($null -ne $statePath) { [void]$AllStatePaths.Add($statePath) }
}

$BurnStateGate = $ProbeSegmentNames.Contains('burn')
# burn takes both gates, not just 7d. It can bind to either window, its projection is
# rebound to the synced 5h state, and its own source gate accepts that state, so a
# layout with burn but no limit5h would otherwise leave Limit5 permanently invalid
# and hide the segment for a session with no payload reading but a usable window.
$Limit5StateGate = $Cfg.VL_LIMIT_SYNC -eq '1' -and ($ProbeSegmentNames.Contains('limit5h') -or $BurnStateGate)
$Limit7StateGate = $Cfg.VL_LIMIT_SYNC -eq '1' -and ($ProbeSegmentNames.Contains('limit7d') -or $BurnStateGate)
$State = $null
if ($BurnStateGate -or $Limit5StateGate -or $Limit7StateGate) {
    $State = Get-CorallineState $BurnStateGate $Limit5StateGate $Limit7StateGate
}

# Output speed and time to first token of the last response; mirrors toks_sample() and
# toks_transcript() in statusline.sh (read the comments there for the semantics). One
# sample per render, never from a segment builder. State line, 9 fields with '-' for
# empty: "sid api_ms key rate tkey t_api decode ttft tries\n", in a file per session
# (toks-<sid>); a shared slot ping-pongs between sessions that all render every second
# under refreshInterval. Returns Ok=$false for unusable input or a non-regular object at
# the state path. Rate/Dec/Ttft '' = none yet. Get-ToksSteady restates this function's
# no-op conditions and refusals so steady renders skip compiling it: a change to either
# the state machine or its refusals must be made in Get-ToksSteady too.
$ToksKeep = 32  # internal: max per-session files kept in the coralline dir
$ToksTail = 1048576  # internal: transcript bytes read to find a response
$ToksTries = 3  # internal: lookups per response before it is given up
$ToksScanBack = 50  # internal: lines before a response searched for its request stamp

# Runs only when a session creates its file, so the steady state never lists the
# directory. Removes at most the single least-recently-written toks file once
# $ToksKeep exist; evicting a live but idle session costs it one re-anchor.
function Remove-OldestToksFile([string]$Dir) {
    try {
        $files = @([IO.Directory]::GetFiles($Dir, 'toks-*') | Where-Object { Test-SafeRegularFile $_ })
        if ($files.Count -lt $ToksKeep) { return }
        $oldest = $files | Sort-Object { [IO.File]::GetLastWriteTimeUtc($_) } | Select-Object -First 1
        [IO.File]::Delete($oldest)
    } catch { }
}

# Digits-only count, or $null (also for a value past long). Mirrors bash's case '*[!0-9]*'.
function ConvertTo-ToksCount([string]$Raw) {
    $n = 0L
    if ([regex]::IsMatch($Raw, '\A[0-9]+\z') -and [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$n)) { return $n }
    return $null
}

function ConvertTo-ToksField([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return '-' }
    return $Value
}

# Bash: [ -w "$file" ] or (file absent and the directory writable). Opening an existing
# file for write truncates nothing; an absent file is probed with a delete-on-close temp
# file in the directory, which is only reached on the rare render that would read.
function Test-ToksWritable([string]$File) {
    try {
        if (Test-StateObjectExists $File) {
            $fs = [IO.FileStream]::new($File, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
            $fs.Dispose()
            return $true
        }
        $dir = [IO.Path]::GetDirectoryName($File)
        if (-not [IO.Directory]::Exists($dir) -or -not (Test-NoReparseComponents $dir)) { return $false }
        $probe = [IO.Path]::Combine($dir, '.toks-probe-' + [guid]::NewGuid().ToString('N'))
        $fs = [IO.FileStream]::new($probe, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
        $fs.Dispose()
        return $true
    } catch { return $false }
}

# jq-shaped accessors for the transcript program. A missing member or a non-object is
# null, as jq's `.a.b` yields on null; ,$null keeps arrays from being unrolled.
function Get-TrMember($Object, [string]$Name) {
    if ($Object -is [pscustomobject]) {
        $p = $Object.PSObject.Properties[$Name]
        if ($null -ne $p) { return ,$p.Value }
    }
    return ,$null
}

function Get-TrNumber($Value) {
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single] -or $Value -is [uint64] -or $Value -is [System.Numerics.BigInteger]) { return [double]$Value }
    return $null
}

function Test-TrEqual($A, $B) {
    if ($null -eq $A -or $null -eq $B) { return ($null -eq $A -and $null -eq $B) }
    if ($A -is [string] -and $B -is [string]) { return ($A -ceq $B) }
    if ($A -is [bool] -and $B -is [bool]) { return ($A -eq $B) }
    $na = Get-TrNumber $A
    $nb = Get-TrNumber $B
    if ($null -ne $na -and $null -ne $nb) { return ($na -eq $nb) }
    return $false
}

# jq: (.[0:19] + "Z" | fromdateiso8601) * 1000 + ((.[20:23] | tonumber?) // 0), UTC.
# An unparsable value throws, as jq's error does, and the caller reports pending.
# PowerShell 7's ConvertFrom-Json already turned ISO strings into DateTime.
function Convert-TrTimestampMs($Value) {
    if ($Value -is [datetime]) { return [double][DateTimeOffset]::new($Value.ToUniversalTime()).ToUnixTimeMilliseconds() }
    if ($Value -isnot [string]) { throw 'timestamp' }
    $head = $Value
    if ($head.Length -gt 19) { $head = $head.Substring(0, 19) }
    $m = [regex]::Match($head + 'Z', '\A([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z\z')
    if (-not $m.Success) { throw 'timestamp' }
    $g = @(1..6 | ForEach-Object { [int]::Parse($m.Groups[$_].Value, $Invariant) })
    $sec = [DateTimeOffset]::new($g[0], $g[1], $g[2], $g[3], $g[4], $g[5], [TimeSpan]::Zero).ToUnixTimeSeconds()
    $frac = 0
    if ($Value.Length -gt 20) {
        $slice = $Value.Substring(20, [Math]::Min(3, $Value.Length - 20))
        if ($slice -match '\A[0-9]+\z') { $frac = [int]::Parse($slice, $Invariant) }
    }
    return [double]($sec * 1000 + $frac)
}

# One transcript line as an object, or $null (blank, cut, or not a JSON object).
function ConvertFrom-ToksLine([string]$Line) {
    $t = $Line.Trim()
    if ($t.Length -eq 0 -or $t[0] -ne '{') { return $null }
    try { $o = $t | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    if ($o -is [pscustomobject]) { return $o }
    return $null
}

# Decode rate and TTFT of one response; the jq program in toks_transcript(), step for
# step. Returns 'decode ttft_ms' (ttft may be '-'), 'pending' or 'na'. Reads only the
# last $ToksTail bytes, so the first line may be cut and is skipped when it does not parse.
function Get-ToksTranscript([string]$Path, [double]$In, [double]$Out) {
    try {
        $buf = $null
        $got = 0
        $fs = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $len = $fs.Length
            $start = [Math]::Max(0L, $len - $ToksTail)
            [void]$fs.Seek($start, [IO.SeekOrigin]::Begin)
            $buf = New-Object byte[] ([int]($len - $start))
            while ($got -lt $buf.Length) {
                $n = $fs.Read($buf, $got, $buf.Length - $got)
                if ($n -le 0) { break }
                $got += $n
            }
        } finally { $fs.Dispose() }
        # Parse lazily: a ConvertFrom-Json per line of a 1 MiB tail is slow on Windows
        # PowerShell 5.1. Only lines carrying this response's output_tokens can be it (every
        # entry of one message repeats its usage), so only those are parsed for the match,
        # and only the $ToksScanBack lines before it for the request stamp. bash's jq scans
        # every earlier entry; the latest stamp at or before the first token sits right
        # before the response, so the window only matters for a pathological tail.
        $lines = $Utf8NoBom.GetString($buf, 0, $got).Split("`n")
        $outRe = [regex]::new('"output_tokens"\s*:\s*' + ([long]$Out).ToString($Invariant) + '(?![0-9.eE])')
        $cand = [System.Collections.Generic.List[object]]::new()
        for ($i = 0; $i -lt $lines.Length; $i++) {
            if (-not $outRe.IsMatch($lines[$i])) { continue }
            $o = ConvertFrom-ToksLine $lines[$i]
            if ($null -ne $o) { [void]$cand.Add(@($i, $o)) }
        }
        # The newest assistant entry whose usage matches the payload's in and out exactly.
        $hit = $null
        foreach ($c in $cand) {
            $x = $c[1]
            $ty = Get-TrMember $x 'type'
            if ($ty -isnot [string] -or $ty -cne 'assistant') { continue }
            $usage = Get-TrMember (Get-TrMember $x 'message') 'usage'
            $o = Get-TrNumber (Get-TrMember $usage 'output_tokens')
            if ($null -eq $o -or $o -ne $Out) { continue }
            $sum = 0.0
            foreach ($name in @('input_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens')) {
                $v = Get-TrMember $usage $name
                if ($null -eq $v -or ($v -is [bool] -and -not $v)) { continue }  # jq: // 0
                $nv = Get-TrNumber $v
                if ($null -eq $nv) { throw 'usage' }
                $sum += $nv
            }
            if ($sum -eq $In) { $hit = $x }
        }
        if ($null -eq $hit) { return 'pending' }
        $mid = Get-TrMember (Get-TrMember $hit 'message') 'id'
        # First and last entries of that message, found by its id across every line (as
        # jq does), not only among the output_tokens matches: an entry written with
        # interim usage must still count as the message's first.
        $firstIdx = -1
        $first = $null
        $last = $null
        $idRe = [regex]::new('"id"\s*:\s*"' + [regex]::Escape([string]$mid) + '"')
        for ($i = 0; $i -lt $lines.Length; $i++) {
            if (-not $idRe.IsMatch($lines[$i])) { continue }
            $o = ConvertFrom-ToksLine $lines[$i]
            if ($null -eq $o) { continue }
            $ty = Get-TrMember $o 'type'
            if ($ty -isnot [string] -or $ty -cne 'assistant') { continue }
            if (-not (Test-TrEqual (Get-TrMember (Get-TrMember $o 'message') 'id') $mid)) { continue }
            if ($firstIdx -lt 0) { $firstIdx = $i; $first = $o }
            $last = $o
        }
        if ($null -eq $first) { return 'pending' }
        $content = Get-TrMember (Get-TrMember $first 'message') 'content'
        $c0 = $null
        if ($content -is [System.Array] -and $content.Count -gt 0) { $c0 = $content[0] }
        $ct = Get-TrMember $c0 'type'
        if ($ct -isnot [string] -or $ct -cne 'thinking') { return 'na' }
        $dur = Get-TrMember $first 'thinkingDurationMs'
        if ($null -eq $dur -or $dur -is [bool]) { return 'na' }
        $d = Get-TrNumber $dur
        if ($null -eq $d) { throw 'duration' }
        if ($d -lt 2) { return 'na' }
        $tf = (Convert-TrTimestampMs (Get-TrMember $first 'timestamp')) - $d
        $te = Convert-TrTimestampMs (Get-TrMember $last 'timestamp')
        if ($te -le $tf) { return 'na' }
        # Request start: the latest stamp before the response that is not after the first
        # token. An unparsable stamp is skipped, as jq's `(ms? // empty)` skips it.
        $tr = $null
        for ($i = $firstIdx - 1; $i -ge [Math]::Max(0, $firstIdx - $ToksScanBack); $i--) {
            $o = ConvertFrom-ToksLine $lines[$i]
            if ($null -eq $o) { continue }
            $ts = Get-TrMember $o 'timestamp'
            if ($ts -isnot [string] -and $ts -isnot [datetime]) { continue }
            try { $ms = Convert-TrTimestampMs $ts } catch { continue }
            if ($ms -le $tf -and ($null -eq $tr -or $ms -gt $tr)) { $tr = $ms }
        }
        $decode = [long][Math]::Floor($Out * 1000.0 / ($te - $tf) + 0.5)
        $ttft = '-'
        if ($null -ne $tr) { $ttft = ([long][Math]::Floor($tf - $tr)).ToString($Invariant) }
        return ($decode.ToString($Invariant) + ' ' + $ttft)
    } catch { return 'pending' }
}

function Get-ToksSample {
    $none = [pscustomobject]@{ Ok=$false; Rate=''; Dec=''; Ttft=''; ApiMs=0L }
    $api = $apiMs
    if ([string]::IsNullOrEmpty($api)) { $api = '0' }
    if (-not [regex]::IsMatch($api, '\A[0-9]+\z')) { return $none }
    if (-not [regex]::IsMatch($sid, '\A[0-9a-f][0-9a-f-]*\z')) { return $none }
    $apiL = 0L
    if (-not [long]::TryParse($api, $IntegerStyle, $Invariant, [ref]$apiL)) { return $none }
    $file = $null
    try { $file = [IO.Path]::GetFullPath([IO.Path]::Combine($CoralineDir, 'toks-' + $sid)) } catch { return $none }
    # A link or a non-file under this name is not ours: never read, write or evict.
    if ((Test-StateObjectExists $file) -and -not (Test-SafeRegularFile $file)) { return $none }
    $result = [pscustomobject]@{ Ok=$true; Rate=''; Dec=''; Ttft=''; ApiMs=$apiL }

    $inRaw = $tokIn; if ([string]::IsNullOrEmpty($inRaw)) { $inRaw = '0' }
    $outRaw = $tokOut; if ([string]::IsNullOrEmpty($outRaw)) { $outRaw = '0' }
    $inL = ConvertTo-ToksCount $inRaw
    $outL = ConvertTo-ToksCount $outRaw
    $key = $(if ($null -ne $inL) { $inL.ToString($Invariant) } else { $inRaw }) + ':' + $(if ($null -ne $outL) { $outL.ToString($Invariant) } else { $outRaw })

    $f = @('', '', '', '', '', '', '', '', '')
    if (Test-SafeRegularFile $file) {
        $text = Read-StrictUtf8File $file
        if ($null -ne $text) {
            $nl = $text.IndexOf("`n")
            if ($nl -ge 0) { $text = $text.Substring(0, $nl) }
            $parts = [regex]::new('[ \t]+').Split($text.TrimStart(' ', "`t"), 9)
            for ($i = 0; $i -lt $parts.Length -and $i -lt 9; $i++) { $f[$i] = $parts[$i] }
            $f[8] = $f[8].TrimEnd(' ', "`t")
        }
    }
    $sSid = $f[0]
    $sKey = $f[2]
    $sMsL = ConvertTo-ToksCount $f[1]
    if ($null -eq $sMsL) { $sSid = ''; $sMsL = 0L }
    $tKey = $f[4]
    if ($tKey -ceq '-') { $tKey = '' }
    $tApi = ConvertTo-ToksCount $f[5]
    if ($null -eq $tApi) { $tKey = ''; $tApi = 0L }
    $pTry = ConvertTo-ToksCount $f[8]
    if ($null -eq $pTry) { $pTry = 0L }
    # rate/decode/ttft: digits only, normalized (no leading zeros), else empty
    $sRate = ''; $tDec = ''; $tTtft = ''
    $n = ConvertTo-ToksCount $f[3]; if ($null -ne $n) { $sRate = $n.ToString($Invariant) }
    $n = ConvertTo-ToksCount $f[6]; if ($null -ne $n) { $tDec = $n.ToString($Invariant) }
    $n = ConvertTo-ToksCount $f[7]; if ($null -ne $n) { $tTtft = $n.ToString($Invariant) }

    $dirty = $false
    if ($sSid -cne $sid -or $apiL -lt $sMsL) {
        $sMsL = $apiL; $sKey = $key; $sRate = ''
        $tKey = ''; $tApi = $apiL; $tDec = ''; $tTtft = ''; $pTry = 0L
        $dirty = $true
    } elseif ($apiL -gt $sMsL) {
        # ponytail: a token count above 9e15 would overflow the *1000; Bash wraps there, this keeps the stored rate.
        if ($key -cne $sKey -and $null -ne $outL -and $outL -le 9000000000000000L) {
            $delta = $apiL - $sMsL
            $rem = 0L
            $sRate = ([Math]::DivRem(($outL * 1000L + ($delta -shr 1)), $delta, [ref]$rem)).ToString($Invariant)
        }
        $sMsL = $apiL; $sKey = $key
        $dirty = $true
    }

    # Transcript step, apart from the anchor: it fires on a key it has not resolved once
    # API time has landed since its last resolution, in whichever order the payload
    # delivers the two. A state file that cannot be written never triggers it.
    $noSample = ([string]$env:CORALLINE_NO_SAMPLE -eq '1')
    if (-not $noSample -and $key -cne $tKey -and $apiL -gt $tApi -and $null -ne $inL -and $null -ne $outL -and
        -not [string]::IsNullOrEmpty($toksTranscript) -and -not $toksTranscript.StartsWith('\\') -and -not $toksTranscript.StartsWith('//')) {
        $trPath = ''
        try { $trPath = [IO.Path]::GetFullPath($toksTranscript) } catch { $trPath = '' }
        # The transcript is only read, so a plain regular-file test: Test-SafeRegularFile
        # would refuse a junctioned or symlinked ~/.claude (dotfiles, OneDrive) and
        # silently disable decode and ttft, where bash's [ -f ] follows the link.
        if ($trPath -ne '' -and [IO.File]::Exists($trPath) -and (Test-ToksWritable $file)) {
            # Tries reset only when a lookup resolves or gives up, never on a key change.
            $tt = Get-ToksTranscript $trPath ([double]$inL) ([double]$outL)
            if ($tt -ceq 'pending') {
                $pTry++
                if ($pTry -ge $ToksTries) { $tt = 'na' }
            }
            if ($tt -ceq 'na') {
                $tKey = $key; $tApi = $apiL; $tDec = ''; $tTtft = ''; $pTry = 0L
            } elseif ($tt -cne 'pending') {
                $pair = $tt.Split(' ')
                $tKey = $key; $tApi = $apiL; $tDec = $pair[0]; $tTtft = $pair[1]; $pTry = 0L
                if ($tTtft -ceq '-') { $tTtft = '' }
            }
            $dirty = $true
        }
    }
    $result.Rate = $sRate
    $result.Dec = $tDec
    $result.Ttft = $tTtft
    if (-not $dirty -or $noSample) { return $result }
    try {
        $parent = [IO.Path]::GetDirectoryName($file)
        if (-not (Test-NoReparseComponents $parent)) { return $result }
        if (-not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
        if (-not (Test-StateObjectExists $file)) { Remove-OldestToksFile $parent }
        $fields = @($sid, $sMsL.ToString($Invariant), $sKey, (ConvertTo-ToksField $sRate), (ConvertTo-ToksField $tKey),
            $tApi.ToString($Invariant), (ConvertTo-ToksField $tDec), (ConvertTo-ToksField $tTtft), $pTry.ToString($Invariant))
        [IO.File]::WriteAllBytes($file, $Utf8NoBom.GetBytes(($fields -join ' ') + "`n"))
    } catch { }
    return $result
}

# Steady-state fast path. Most renders change nothing: the API total equals the stored
# one and the transcript step cannot fire. Windows PowerShell compiles a function on its
# first call in every process, and that, not the I/O, is what Get-ToksSample costs: on
# .188 (2026-10-03) its first call took 22.8 ms against 2.25 ms for a second call in the
# same process. This function does an attribute read per path component, one file read
# and a regex, and answers only when it can prove the full machine would neither write
# nor read the transcript and would return the same values; anything else returns $null
# and Get-ToksSample decides. Measured end to end on .188 (N=50 interleaved, median):
# toks+ttft steady renders cost 21.2 ms over the default instead of 34.1 ms; the render
# that closes a response pays this function on top of Get-ToksSample (+6 ms).
function Get-ToksSteady {
    $n = '(?:0|[1-9][0-9]{0,17})'  # a canonical count, 1-18 digits, as Get-ToksSample writes it
    $digits = '\A' + $n + '\z'
    $in = $tokIn; if ([string]::IsNullOrEmpty($in)) { $in = '0' }
    $out = $tokOut; if ([string]::IsNullOrEmpty($out)) { $out = '0' }
    if ($sid -cnotmatch '\A[0-9a-f][0-9a-f-]*\z' -or $apiMs -cnotmatch $digits -or $in -cnotmatch $digits -or $out -cnotmatch $digits) { return $null }
    try {
        # GetFullPath as the full machine does: it turns '/' into '\' and resolves a
        # relative dir, so the walk below sees every component it would see.
        $file = [IO.Path]::GetFullPath([IO.Path]::Combine($CoralineDir, 'toks-' + $sid))
        # The full machine's refusals, inline so no helper gets compiled: no component
        # of the path may be a reparse point (Test-SafeRegularFile walks every ancestor,
        # so a junctioned config dir hides the pills there and must here too), the leaf
        # must be a file, and the bytes must pass Read-StrictUtf8File's strict UTF-8
        # decode and 1 MiB cap, or the full machine would re-anchor instead.
        $root = [IO.Path]::GetPathRoot($file)
        $cur = $root
        $a = [IO.FileAttributes]::Directory
        foreach ($part in $file.Substring($root.Length).Split('\')) {
            if ($part.Length -eq 0) { continue }
            $cur = [IO.Path]::Combine($cur, $part)
            $a = [IO.File]::GetAttributes($cur)
            if (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $null }
        }
        if (($a -band [IO.FileAttributes]::Directory) -ne 0) { return $null }  # $a is the leaf's
        if ([IO.FileInfo]::new($file).Length -gt 1048576) { return $null }
        $text = $StrictUtf8.GetString([IO.File]::ReadAllBytes($file))
    } catch { return $null }
    # Only the exact line the full machine writes: one LF-terminated line, single
    # spaces, canonical digits or '-'. Any other shape (tabs, double spaces, more lines,
    # a BOM) splits differently under its '[ \t]+' reader, so it gets to decide.
    $line = '\A([0-9a-f][0-9a-f-]*) (' + $n + ') ([0-9]+:[0-9]+) (-|' + $n + ') (-|[0-9]+:[0-9]+) (' + $n + ') (-|' + $n + ') (-|' + $n + ') (' + $n + ')\n\z'
    if ($text -cnotmatch $line) { return $null }
    $f = @($Matches[1], $Matches[2], $Matches[3], $Matches[4], $Matches[5], $Matches[6], $Matches[7], $Matches[8], $Matches[9])
    if ($f[0] -cne $sid -or $f[1] -cne $apiMs) { return $null }
    # The transcript step fires on a key it has not resolved once API time has landed
    # since its last resolution; only when it cannot is this render a pure read. Its
    # cheap preconditions are restated too (no-sample, a usable transcript path that
    # exists): without them it never fires, and a session with no transcript would
    # otherwise pay the full compile on every render. Writability is not restated, so
    # an unwritable state still goes the long way; that is only slower, never wrong.
    if ($f[4] -cne ($in + ':' + $out) -and [long]$apiMs -gt [long]$f[5] -and [string]$env:CORALLINE_NO_SAMPLE -ne '1' -and
        -not [string]::IsNullOrEmpty($toksTranscript) -and -not $toksTranscript.StartsWith('\\') -and -not $toksTranscript.StartsWith('//')) {
        $tp = ''
        try { $tp = [IO.Path]::GetFullPath($toksTranscript) } catch { $tp = '' }
        if ($tp -ne '' -and [IO.File]::Exists($tp)) { return $null }
    }
    $r = [pscustomobject]@{ Ok=$true; Rate=''; Dec=''; Ttft=''; ApiMs=[long]$apiMs }
    if ($f[3] -cne '-') { $r.Rate = $f[3] }
    if ($f[6] -cne '-') { $r.Dec = $f[6] }
    if ($f[7] -cne '-') { $r.Ttft = $f[7] }
    return $r
}

$Toks = [pscustomobject]@{ Ok=$false; Rate=''; Dec=''; Ttft=''; ApiMs=0L }
if (-not $agy -and ($ProbeSegmentNames.Contains('toks') -or $ProbeSegmentNames.Contains('ttft'))) {
    $Toks = Get-ToksSteady
    if ($null -eq $Toks) { $Toks = Get-ToksSample }
}

$GitState = @{ Branch = ''; Marks = ''; Ab = ''; Dirty = $false }
$GitRoot = ''
if ($ProbeSegmentNames.Contains('git') -or $ProbeSegmentNames.Contains('stash') -or $ProbeSegmentNames.Contains('project')) {
    $GitState = Get-GitState $ProbeCwd
}
if ($ProbeSegmentNames.Contains('project') -and -not [string]::IsNullOrEmpty($GitState.Branch)) { $GitRoot = Get-GitRoot $ProbeCwd }

$SegBgs = [System.Collections.Generic.List[string]]::new()
$SegTxt = [System.Collections.Generic.List[string]]::new()
$SegLen = [System.Collections.Generic.List[int]]::new()

function Remove-Sgr([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    return [regex]::Replace($Value, ([string][char]27 + '\[[0-9;]*m'), '')
}

function Get-DisplayWidth([string]$Value) {
    $plain = Remove-Sgr $Value
    $width = 0
    $i = 0
    while ($i -lt $plain.Length) {
        $advance = 1
        try {
            $cp = [char]::ConvertToUtf32($plain, $i)
            if ([char]::IsHighSurrogate($plain[$i])) { $advance = 2 }
        } catch {
            $cp = 0xFFFD
        }
        if ($cp -ge 0x300 -and $cp -le 0x36F -or $cp -ge 0x200B -and $cp -le 0x200F -or $cp -ge 0xFE00 -and $cp -le 0xFE0F) {
            $i += $advance
            continue
        }
        if ($cp -ge 0x1100 -and $cp -le 0x115F -or $cp -ge 0x2E80 -and $cp -le 0xA4CF -or $cp -ge 0xAC00 -and $cp -le 0xD7A3 -or $cp -ge 0xF900 -and $cp -le 0xFAFF -or $cp -ge 0xFE10 -and $cp -le 0xFE19 -or $cp -ge 0xFE30 -and $cp -le 0xFE6F -or $cp -ge 0xFF00 -and $cp -le 0xFF60 -or $cp -ge 0xFFE0 -and $cp -le 0xFFE6 -or $cp -ge 0x1F300 -and $cp -le 0x1FAFF -or $cp -ge 0x20000 -and $cp -le 0x3FFFF) {
            $width += 2
        } else {
            $width++
        }
        $i += $advance
    }
    return $width
}

function Push-Segment([string]$Bg, [string]$Text) {
    [void]$SegBgs.Add($Bg)
    [void]$SegTxt.Add($Text)
    if ($Cfg.VL_LAYOUT -eq 'auto') { [void]$SegLen.Add((Get-DisplayWidth $Text)) }
    else { [void]$SegLen.Add(0) }
}

function Add-DirSegment {
    if ([string]::IsNullOrEmpty($cwd)) { return }
    $short = Get-DisplayPath $cwd
    if ([string]::IsNullOrEmpty($short)) { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_DIR "${Bold}${fg} $short ${Norm}"
}

function Add-ProjectSegment {
    if ([string]::IsNullOrEmpty($GitRoot)) {
        if (-not $MainSegmentNames.Contains('dir')) { Add-DirSegment }
        return
    }
    $tr = Get-Trunc $GitRoot ([int]$Cfg.VL_NAME_MAX)
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    $bg = $Cfg.VL_BG_PROJECT
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_DIR }
    Push-Segment $bg "${Bold}${fg} $($Cfg.VL_PROJECT_GLYPH) $tr ${Norm}"
}

function Add-GitSegment {
    if ([string]::IsNullOrEmpty($GitState.Branch)) { return }
    $bg = $Cfg.VL_BG_GIT_OK
    if ($GitState.Dirty) { $bg = $Cfg.VL_BG_GIT_DIRTY }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    $tr = Get-Trunc $GitState.Branch ([int]$Cfg.VL_NAME_MAX)
    Push-Segment $bg "${Bold}${fg} $($G.Branch) ${tr}$($GitState.Marks)$($GitState.Ab) ${Norm}"
}

function Add-StashSegment {
    if ([string]::IsNullOrEmpty($GitState.Branch)) { return }
    $count = Get-StashCount-Cached $ProbeCwd
    if ($count -le 0) { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    $bg = $Cfg.VL_BG_STASH
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_GIT_OK }
    Push-Segment $bg "${fg} $($G.Flag) $count "
}

function Add-ModelSegment {
    if ([string]::IsNullOrEmpty($model)) { return }
    $shown = $model -replace '^Claude ', ''
    if ($Cfg.VL_MODEL_STRIP_EFFORT -eq '1') {
        $shown = $shown -replace ' \((?i:low|medium|high|xhigh|max)\)$', ''
    }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_MODEL "${Bold}${fg} $($G.Diamond) $shown ${Norm}"
}

function Add-SubagentsSegment {
    if ($subRunning -le 0 -and $subWaiting -le 0) { return }
    $bg = $Cfg.VL_BG_SUBAGENTS
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_DURATION }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    if ($subWaiting -gt 0 -and $subRunning -gt 0) {
        Push-Segment $bg "${fg} $($G.Sub) $subRunning ($subWaiting!) "
    } elseif ($subWaiting -gt 0) {
        Push-Segment $bg "${fg} $($G.Sub) $subWaiting! "
    } else {
        Push-Segment $bg "${fg} $($G.Sub) $subRunning "
    }
}

function Add-EffortSegment {
    if ([string]::IsNullOrEmpty($effort)) { return }
    $label = $effort
    if ($effort -eq 'medium') { $label = 'med' }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_EFFORT "${fg} $($G.Psi) $label "
}

function Add-VimSegment {
    if ([string]::IsNullOrEmpty($vimMode)) { return }
    $bg = ''; $label = ''
    $isFull = [string]::Equals($Cfg.VL_VIM_STYLE, 'full', [System.StringComparison]::Ordinal)
    if ([string]::Equals($vimMode, 'NORMAL', [System.StringComparison]::Ordinal)) {
        $bg = $Cfg.VL_BG_VIM_NORMAL
        if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_DIR }
        if ($isFull) { $label = 'NORMAL' } else { $label = 'N' }
    } elseif ([string]::Equals($vimMode, 'INSERT', [System.StringComparison]::Ordinal)) {
        $bg = $Cfg.VL_BG_VIM_INSERT
        if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_GIT_OK }
        if ($isFull) { $label = 'INSERT' } else { $label = 'I' }
    } elseif ([string]::Equals($vimMode, 'VISUAL', [System.StringComparison]::Ordinal) -or
              [string]::Equals($vimMode, 'VISUAL LINE', [System.StringComparison]::Ordinal) -or
              [string]::Equals($vimMode, 'VISUAL BLOCK', [System.StringComparison]::Ordinal)) {
        $bg = $Cfg.VL_BG_VIM_VISUAL
        if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_COST }
        if ($isFull) { $label = 'VISUAL' } else { $label = 'V' }
    } else {
        return
    }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $bg "${fg} $label "
}

function Add-CtxSegment {
    $pct = 0
    $known = Get-PctValue $ctxPct ([ref]$pct)
    if (-not $known -and ($Cfg.VL_CTX_ALWAYS_SHOW -ne '1' -or -not $JsonParsed -or -not $ctxEmpty)) { return }
    $bar = New-Bar $pct ([int]$Cfg.VL_BAR_WIDTH)
    $pfg = Get-Fg (Get-PctFg $pct)
    $dfg = Get-Fg $Cfg.VL_FG_DIM
    $ti = Format-Tok $tokIn
    $to = Format-Tok $tokOut
    if ($Cfg.VL_CTX_CACHE_TOKENS -eq '0') {
        Push-Segment $Cfg.VL_BG_CTX "${pfg} $($Cfg.VL_CTX_GLYPH) ${bar} ${pct}% ${dfg}$($G.Up)${ti} $($G.Down)${to} "
    } else {
        $tcr = Format-Tok $tokCr
        $tcw = Format-Tok $tokCw
        Push-Segment $Cfg.VL_BG_CTX "${pfg} $($Cfg.VL_CTX_GLYPH) ${bar} ${pct}% ${dfg}$($G.Up)${ti} $($G.Down)${to} cr:${tcr} cw:${tcw} "
    }
}

function Add-CacheSegment {
    $pct = 0
    if (-not (Get-PctValue $cacheHit ([ref]$pct))) { return }
    # Inverted thresholds: cache hits are the good outcome, so 98% must read green
    # where the same number on a usage gauge reads red.
    $pfg = Get-Fg (Get-PctFg (100 - $pct))
    # The percentage is the session's cumulative hit ratio, so it stays true after the
    # cache goes cold and is never zeroed. What changes is whether anything about it is
    # still live, and that has to be visible: without a marker a cold pill and a warm
    # one differ only by an absence, which reads as 98% of a cache that is gone.
    # expires_at keeps its last value once the cache goes cold and is absent entirely
    # when the cache never went warm; both are the same thing to read, so both take the
    # marker. Under an hour the countdown carries seconds, because the short TTL is 5
    # minutes and a minute-only countdown would sit on 4m for most of it; from an hour
    # up they are dropped. Format-Countdown is not reused here: it reports an elapsed
    # reset as "now", which is right for a limit window and wrong for a cold cache.
    $dfg = Get-Fg $Cfg.VL_FG_DIM
    $left = "${dfg}cold"
    $ep = ConvertTo-Epoch $cacheExp
    if ($null -ne $ep) {
        $diff = [long]$ep - $Now
        if ($diff -gt 0) {
            $left = "${dfg}$($G.Reset)$(Format-Duration ([double]$diff * 1000) ($diff -lt 3600))"
        }
    }
    $bg = $Cfg.VL_BG_CACHE
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_CTX }
    Push-Segment $bg "${pfg} $($Cfg.VL_CACHE_GLYPH) ${pct}% ${left} "
}

function Add-LimitSegment([string]$Label, [string]$RawPct, [string]$ResetsAt, [string]$Bg, [int]$PctMilli = -1) {
    $pct = 0
    if ($PctMilli -ge 0) { $pct = [int](Get-RoundEvenInt64 ([long]$PctMilli) 1000L) }
    elseif (-not (Get-PctValue $RawPct ([ref]$pct))) { return }
    $bar = New-Bar $pct ([int]$Cfg.VL_BAR_WIDTH)
    $pfg = Get-Fg (Get-PctFg $pct)
    $countdown = Format-Countdown $ResetsAt
    $reset = ''
    if (-not [string]::IsNullOrEmpty($countdown)) {
        $dfg = Get-Fg $Cfg.VL_FG_DIM
        $reset = "${dfg}$($G.Reset)${countdown}"
    }
    Push-Segment $Bg "${pfg} $Label ${bar} ${pct}% ${reset} "
}

# Synced state overrides the payload but must not gate the segment: a window is
# only Valid while its reset is still ahead, and that holds for the payload
# snapshot and every store entry alike. Claude Code re-renders an idle session
# from its last-seen snapshot, so once a window elapses with no interaction both
# sources fall invalid in the same render and returning here blanked the segment
# until the next keystroke. Fall back to Current*.Elapsed*, which requires both
# the pct and the reset to have passed validation and the reset to have actually
# passed, so neither an unvalidated pct nor an unobserved window reaches the bar.
# Format-Countdown reports an elapsed reset as "now".
# Ownership is decided once, in Select-LimitResult: this session's own valid reading
# always wins and the store fills in only when there is none. Requiring
# Current*.Valid again here added no protection and removed the store's last job,
# being the sole source when this session has no reading at all. The payload carries
# rate_limits only after the session has received an API response, so a freshly
# started, resumed, or idle session blanked both gauges even though the account-level
# window was known. Borrowing is safe now in a way it was not before: an entry is
# admitted only while its reset is still ahead of Now and every entry it outranks is
# garbage-collected, so no fossil is inherited. What is borrowed is the highest
# percentage any session recorded for the CURRENT window, an over-estimate when
# sessions disagree, which is the accepted cost of showing the account's window
# instead of nothing. Same rule for both windows. One limit stands: the store has
# no account identity, so with several accounts in one config directory a session
# without a reading can briefly show another account's window until its first
# response; and an account with no 5h window ($noFive) never borrows a 5h entry.
function Add-Limit5Segment {
    if ($Cfg.VL_LIMIT_SYNC -eq '1') {
        if ($null -eq $State) { return }
        if ($State.Limit5.Valid) {
            Add-LimitSegment '5h' (Format-StatePct $State.Limit5.Pct) ([string]$State.Limit5.Reset) $Cfg.VL_BG_5H $State.Limit5.Pct
        } elseif ($State.Current5.Elapsed) {
            Add-LimitSegment '5h' (Format-StatePct $State.Current5.ElapsedPct) ([string]$State.Current5.ElapsedReset) $Cfg.VL_BG_5H $State.Current5.ElapsedPct
        }
        return
    }
    Add-LimitSegment '5h' $fhPct $fhRst $Cfg.VL_BG_5H
}

function Add-Limit7Segment {
    if ($Cfg.VL_LIMIT_SYNC -eq '1') {
        if ($null -eq $State) { return }
        if ($State.Limit7.Valid) {
            Add-LimitSegment '7d' (Format-StatePct $State.Limit7.Pct) ([string]$State.Limit7.Reset) $Cfg.VL_BG_7D $State.Limit7.Pct
        } elseif ($State.Current7.Elapsed) {
            Add-LimitSegment '7d' (Format-StatePct $State.Current7.ElapsedPct) ([string]$State.Current7.ElapsedReset) $Cfg.VL_BG_7D $State.Current7.ElapsedPct
        }
        return
    }
    Add-LimitSegment '7d' $wdPct $wdRst $Cfg.VL_BG_7D
}

function Format-Eta([long]$Seconds) {
    $remainder = 0L
    $days = [Math]::DivRem($Seconds, 86400L, [ref]$remainder)
    $minutesRemainder = 0L
    $hours = [Math]::DivRem($remainder, 3600L, [ref]$minutesRemainder)
    $unused = 0L
    $minutes = [Math]::DivRem($minutesRemainder, 60L, [ref]$unused)
    if ($days -gt 0) { return [string]::Format($Invariant, '{0}d{1:00}h', $days, $hours) }
    if ($hours -gt 0) { return [string]::Format($Invariant, '{0}h{1:00}m', $hours, $minutes) }
    return [string]::Format($Invariant, '{0}m', $minutes)
}

function Add-BurnSegment {
    if ($null -eq $State -or -not $State.Burn.Reported) { return }
    $bg = $Cfg.VL_BG_BURN
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_5H }
    if ($State.Burn.State -ne 'active') {
        $fg = Get-Fg $Cfg.VL_FG_DIM
        if ($State.Burn.State -eq 'warming') { Push-Segment $bg "${fg} $($Cfg.VL_BURN_GLYPH) $($G.Ellipsis) " }
        else { Push-Segment $bg "${fg} $($Cfg.VL_BURN_GLYPH) $($G.Check) " }
        return
    }
    $window = 604800L
    if ($State.Burn.Label -eq '5h') { $window = 18000L }
    $eta = [long]$State.Burn.Eta
    $ttr = [long]$State.Burn.Ttr
    if ($eta -gt $window) {
        $fg = Get-Fg $Cfg.VL_FG_OK
        Push-Segment $bg "${fg} $($Cfg.VL_BURN_GLYPH) $($G.Check) "
        return
    }
    if ($eta -le $ttr) { $color = $Cfg.VL_FG_HOT }
    elseif ((10L * $ttr) -ge (8L * $eta)) { $color = $Cfg.VL_FG_WARN }
    else { $color = $Cfg.VL_FG_OK }
    $fg = Get-Fg $color
    Push-Segment $bg "${fg} $($Cfg.VL_BURN_GLYPH) $($State.Burn.Label) $($G.BurnTo) $(Format-Eta $eta) "
}

function Add-CostSegment {
    $value = 0.0
    if ($costKind -eq 'missing') {
        if (-not $JsonParsed -or $Cfg.VL_COST_ALWAYS_SHOW -ne '1') { return }
    } elseif ($costKind -eq 'scalar') {
        $raw = [string]$costRaw
        if ($raw.Length -gt 128 -or $raw -cnotmatch '\A *[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)? *\z') { return }
        $trimmed = $raw.Trim(' ')
        $eIndex = $trimmed.IndexOf('e')
        $upperIndex = $trimmed.IndexOf('E')
        if ($eIndex -lt 0 -or ($upperIndex -ge 0 -and $upperIndex -lt $eIndex)) { $eIndex = $upperIndex }
        $significand = $trimmed
        if ($eIndex -ge 0) { $significand = $trimmed.Substring(0, $eIndex) }
        $lexicalNonZero = $significand -match '[1-9]'
        if ($trimmed[0] -eq '-' -and $lexicalNonZero) { return }
        $explicitExponent = 0
        if ($eIndex -ge 0) {
            $expText = $trimmed.Substring($eIndex + 1)
            $expNegative = $expText[0] -eq '-'
            if ($expText[0] -eq '+' -or $expNegative) { $expText = $expText.Substring(1) }
            $expText = $expText.TrimStart('0')
            if ([string]::IsNullOrEmpty($expText)) { $expText = '0' }
            if ($expText.Length -gt 3) { return }
            $expMagnitude = [int]$expText
            if ($expMagnitude -gt 308) { return }
            $explicitExponent = $expMagnitude
            if ($expNegative) { $explicitExponent = -$explicitExponent }
        }
        if ($lexicalNonZero) {
            $unsignedSignificand = $significand
            if ($unsignedSignificand[0] -eq '+' -or $unsignedSignificand[0] -eq '-') { $unsignedSignificand = $unsignedSignificand.Substring(1) }
            $dotIndex = $unsignedSignificand.IndexOf('.')
            $integerDigits = $unsignedSignificand.Length
            if ($dotIndex -ge 0) { $integerDigits = $dotIndex }
            $digits = $unsignedSignificand.Replace('.', '')
            $firstNonZero = $digits.IndexOfAny([char[]]'123456789')
            $adjustedExponent = $explicitExponent + $integerDigits - $firstNonZero - 1
            if ($adjustedExponent -lt -323 -or $adjustedExponent -gt 9) { return }
            if ($adjustedExponent -eq 9 -and $digits.Substring($firstNonZero) -cnotmatch '\A10*\z') { return }
        }
        if (-not (Try-BoundedDouble $raw 0 1000000000 ([ref]$value))) { return }
        if ($value -eq 0.0) {
            if ($lexicalNonZero) { return }
            $value = 0.0
            if ($Cfg.VL_COST_ALWAYS_SHOW -ne '1') { return }
        }
    } else { return }
    $format = '$' + $value.ToString('F' + $Cfg.VL_COST_DECIMALS, $Invariant)
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_COST "${fg} $format "
}

function Add-ClockSegment {
    if ($Cfg.VL_CLOCK -ceq 'off') { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_CLOCK "${fg} $($G.Dot) $(Get-ClockText) "
}

function Get-NonNegativeLong([string]$Raw) {
    $value = 0L
    if (-not [long]::TryParse($Raw, $IntegerStyle, $Invariant, [ref]$value) -or $value -lt 0 -or $value -gt 1000000000000000) { return 0L }
    return $value
}

function Add-LinesSegment {
    $add = Get-NonNegativeLong $linesAdd
    $del = Get-NonNegativeLong $linesDel
    if ($add -le 0 -and $del -le 0) { return }
    $ok = Get-Fg $Cfg.VL_FG_OK
    $hot = Get-Fg $Cfg.VL_FG_HOT
    Push-Segment $Cfg.VL_BG_LINES " ${ok}+${add} ${hot}-${del} "
}

function Add-StyleSegment {
    if ([string]::IsNullOrEmpty($outStyle) -or $outStyle -eq 'default') { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_STYLE "${fg} $($G.Pencil) $outStyle "
}

function Add-DurationSegment {
    $value = 0.0
    if (-not (Try-BoundedDouble $durMs 0 1000000000000000 ([ref]$value)) -or $value -le 0) { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    Push-Segment $Cfg.VL_BG_DURATION "${fg} $($G.Hourglass) $(Format-Duration $value $false) "
}

function Add-NodeSegment {
    $version = Get-NodeVersion $ProbeCwd
    if ([string]::IsNullOrEmpty($version)) { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    $bg = $Cfg.VL_BG_NODE
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_MODEL }
    Push-Segment $bg "${fg} $($Cfg.VL_NODE_GLYPH) $version "
}

function Add-PythonSegment {
    if ([string]::IsNullOrEmpty($ProbeCwd)) { return }
    $version = Get-PythonVersion $ProbeCwd
    if ([string]::IsNullOrEmpty($version)) { return }
    $fg = Get-Fg $Cfg.VL_FG_TEXT
    $bg = $Cfg.VL_BG_PYTHON
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_MODEL }
    Push-Segment $bg "${fg} $($Cfg.VL_PY_GLYPH) $version "
}

function Add-ToksSegment {
    if (-not $Toks.Ok -or $Toks.ApiMs -le 0) { return }
    # The ground is the dark data segment (ctx), so the inks are the gauge ones every
    # theme tunes for it, as ctx and cache use: the value in OK, the unit in DIM.
    # VL_FG_TEXT is the pastel-pill ink and reads dark on dark in seven of the ten themes.
    # The value is the last resolved decode rate; when the last response could not be
    # resolved, the prefill-inclusive rate stands in with a leading U+2265, since it can
    # only understate the decode rate.
    $bg = $Cfg.VL_BG_TOKS
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_CTX }
    $g = ''
    if (-not [string]::IsNullOrEmpty($Cfg.VL_TOKS_GLYPH)) { $g = $Cfg.VL_TOKS_GLYPH + ' ' }
    $dfg = Get-Fg $Cfg.VL_FG_DIM
    $pre = ''
    if (-not [string]::IsNullOrEmpty($Toks.Dec)) { $v = $Toks.Dec }
    elseif (-not [string]::IsNullOrEmpty($Toks.Rate)) { $v = $Toks.Rate; $pre = [string][char]0x2265 }
    else {
        Push-Segment $bg "${dfg} ${g}$([char]0x2026) tok/s "
        return
    }
    $fg = Get-Fg $Cfg.VL_FG_OK
    Push-Segment $bg "${fg} ${g}${pre}$(Format-Tok $v) ${dfg}tok/s "
}

function Add-TtftSegment {
    # Operators rather than [Math]::DivRem and helper calls: each distinct .NET call site
    # and each first-called function is compiled per process (see Get-ToksSteady).
    # Up to 18 digits, so ms + 500 stays inside a long; a transcript cannot produce more.
    if (-not $Toks.Ok -or $Toks.Ttft -cnotmatch '\A[0-9]{1,18}\z') { return }
    $ms = [long]$Toks.Ttft
    $bg = $Cfg.VL_BG_TTFT
    if ([string]::IsNullOrEmpty($bg)) { $bg = $Cfg.VL_BG_CTX }
    $g = ''
    if (-not [string]::IsNullOrEmpty($Cfg.VL_TTFT_GLYPH)) { $g = $Cfg.VL_TTFT_GLYPH + ' ' }
    $dfg = Get-Fg $Cfg.VL_FG_DIM
    $unit = 's'
    $t = ($ms + 50 - ($ms + 50) % 100) / 100  # tenths of a second (exact, so integral)
    if ($t -lt 100) {
        $v = [string](($t - $t % 10) / 10) + '.' + [string]($t % 10)
    } else {
        # Whole seconds, rounded like the tenths above: Format-Duration truncates, which
        # would show 9950-9999 ms as "9s", below the "9.9s" of 9900-9949 ms.
        $v = Format-Duration ([double]($ms + 500 - ($ms + 500) % 1000)) $true
        $unit = ''
    }
    $fg = Get-Fg $Cfg.VL_FG_OK
    Push-Segment $bg "${fg} ${g}${v}${dfg}${unit} "
}

$SegmentBuilders = [ordered]@{
    burn = { Add-BurnSegment }
    cache = { Add-CacheSegment }
    clock = { Add-ClockSegment }
    cost = { Add-CostSegment }
    ctx = { Add-CtxSegment }
    dir = { Add-DirSegment }
    duration = { Add-DurationSegment }
    effort = { Add-EffortSegment }
    subagents = { Add-SubagentsSegment }
    git = { Add-GitSegment }
    limit5h = { Add-Limit5Segment }
    limit7d = { Add-Limit7Segment }
    lines = { Add-LinesSegment }
    model = { Add-ModelSegment }
    node = { Add-NodeSegment }
    project = { Add-ProjectSegment }
    python = { Add-PythonSegment }
    stash = { Add-StashSegment }
    style = { Add-StyleSegment }
    toks = { Add-ToksSegment }
    ttft = { Add-TtftSegment }
    vim = { Add-VimSegment }
}
$SupportedSegmentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($name in $SegmentBuilders.Keys) { [void]$SupportedSegmentNames.Add([string]$name) }

function Build-Segments([string]$List) {
    $SegBgs.Clear()
    $SegTxt.Clear()
    $SegLen.Clear()
    foreach ($name in (Get-SegmentTokens $List)) {
        if ($SupportedSegmentNames.Contains($name)) { & $SegmentBuilders[$name] }
    }
}

function Render-Range([int]$Start, [int]$End) {
    if ($SegBgs.Count -eq 0 -or $Start -lt 0 -or $End -lt $Start -or $End -ge $SegBgs.Count) { return '' }
    if ($Cfg.VL_STYLE -eq 'lean') {
        $lbg = ''
        if (-not [string]::IsNullOrEmpty($Cfg.VL_LEAN_BG)) { $lbg = Get-Bg $Cfg.VL_LEAN_BG }
        $out = ''
        if (-not [string]::IsNullOrEmpty($lbg) -and -not [string]::IsNullOrEmpty($Cfg.VL_LEAN_CAP_L)) {
            $out = $Rst + (Get-Fg $Cfg.VL_LEAN_BG) + $Cfg.VL_LEAN_CAP_L
        }
        for ($i = $Start; $i -le $End; $i++) {
            $out += $Rst + $lbg + (Get-Fg $SegBgs[$i]) + $SegTxt[$i]
            if ($i -lt $End) { $out += $Rst + $lbg + $Cfg.VL_LEAN_SEP }
        }
        if (-not [string]::IsNullOrEmpty($lbg) -and -not [string]::IsNullOrEmpty($Cfg.VL_LEAN_CAP_R)) {
            $out += $Rst + (Get-Fg $Cfg.VL_LEAN_BG) + $Cfg.VL_LEAN_CAP_R
        }
        return $out + $Rst
    }
    $out = $Rst + (Get-Fg $SegBgs[$Start]) + $Cfg.VL_CAP_L
    for ($i = $Start; $i -le $End; $i++) {
        $out += (Get-Bg $SegBgs[$i]) + $SegTxt[$i]
        if ($i -lt $End) {
            $out += (Get-Bg $SegBgs[$i + 1]) + (Get-Fg $SegBgs[$i]) + $Cfg.VL_SEP
        }
    }
    $out += $Rst + (Get-Fg $SegBgs[$End]) + $Cfg.VL_CAP_R + $Rst
    return $out
}

function Get-ScalarCount([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return 0 }
    $count = 0
    $i = 0
    while ($i -lt $Value.Length) {
        if ([char]::IsHighSurrogate($Value[$i]) -and $i + 1 -lt $Value.Length -and [char]::IsLowSurrogate($Value[$i + 1])) { $i++ }
        $count++
        $i++
    }
    return $count
}

function Test-FloatCollision([string]$Target) {
    $runtime = ''
    try { $runtime = [IO.Path]::GetFullPath($ScriptPath) } catch { }
    $collisionPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($path in @($ConfigPath, $runtime)) { if (-not [string]::IsNullOrEmpty($path)) { [void]$collisionPaths.Add($path) } }
    foreach ($path in $ConfigVisitedPaths) { if (-not [string]::IsNullOrEmpty([string]$path)) { [void]$collisionPaths.Add([string]$path) } }
    foreach ($statePath in $AllStatePaths) {
        if ($null -eq $statePath) { continue }
        foreach ($path in @($statePath.Base, $statePath.Root)) { if (-not [string]::IsNullOrEmpty($path)) { [void]$collisionPaths.Add($path) } }
    }
    foreach ($path in $collisionPaths) {
        if ($Target.Equals([string]$path, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-FloatTarget {
    if (-not $FloatEnabled) { return $null }
    if ($FloatFileRootAuthorized -and [string]::IsNullOrEmpty([string]$Cfg.VL_FLOAT_FILE)) { return $null }
    if (([string]$Cfg.VL_FLOAT_FILE).Length -gt 4096) { return $null }
    $target = ConvertTo-LocalFullPath ([string]$Cfg.VL_FLOAT_FILE) ([Environment]::CurrentDirectory)
    if ([string]::IsNullOrEmpty($target) -or (Test-FloatCollision $target)) { return $null }
    return $target
}

function Write-FloatAtomic([string]$Target, [byte[]]$Bytes) {
    $parent = $null
    try { $parent = [IO.Path]::GetDirectoryName($Target) } catch { return $false }
    if ([string]::IsNullOrEmpty($parent) -or -not (Test-NoReparseComponents $parent)) { return $false }
    try {
        # WIN03_TEST_BEFORE_PARENT_CREATE
        if (-not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    } catch { return $false }
    # WIN03_TEST_AFTER_PARENT_CREATE
    if (-not (Test-NoReparseComponents $parent) -or -not [IO.Directory]::Exists($parent)) { return $false }
    if ((Test-StateObjectExists $Target) -and -not (Test-SafeRegularFile $Target)) { return $false }

    $temp = ''
    $backup = ''
    try {
        for ($attempt = 0; $attempt -lt 8; $attempt++) {
            $candidate = [IO.Path]::Combine($parent, '.float.tmp.' + [string]$PID + '.' + [guid]::NewGuid().ToString('N'))
            if ($candidate.Length -gt 4096) { return $false }
            $stream = $null
            try {
                $stream = [IO.FileStream]::new($candidate, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::WriteThrough)
                if ($Bytes.Length -gt 0) { $stream.Write($Bytes, 0, $Bytes.Length) }
                $stream.Flush($true)
                $stream.Dispose()
                $stream = $null
                # WIN03_TEST_AFTER_TEMP_CLOSE
                $temp = $candidate
                break
            } catch [IO.IOException] {
                if ($null -ne $stream) { $stream.Dispose() }
            } catch {
                if ($null -ne $stream) { $stream.Dispose() }
                return $false
            }
        }
        if ([string]::IsNullOrEmpty($temp)) { return $false }
        if (-not (Test-NoReparseComponents $parent)) { return $false }
        if (Test-StateObjectExists $Target) {
            if (-not (Test-SafeRegularFile $Target)) { return $false }
            for ($attempt = 0; $attempt -lt 8; $attempt++) {
                $backup = [IO.Path]::Combine($parent, '.float.bak.' + [string]$PID + '.' + [guid]::NewGuid().ToString('N'))
                if ($backup.Length -gt 4096) { $backup = ''; return $false }
                if (-not (Test-StateObjectExists $backup)) { break }
                $backup = ''
            }
            if ([string]::IsNullOrEmpty($backup)) { return $false }
            [IO.File]::Replace($temp, $Target, $backup)
            if (Test-SafeRegularFile $backup) { [IO.File]::Delete($backup); $backup = '' }
            elseif (-not (Test-StateObjectExists $backup)) { $backup = '' }
        } else {
            [IO.File]::Move($temp, $Target)
        }
        $temp = ''
        return $true
    } catch { return $false }
    finally {
        foreach ($path in @($temp, $backup)) {
            if (-not [string]::IsNullOrEmpty($path)) {
                try {
                    if (Test-SafeRegularFile $path) { [IO.File]::Delete($path) }
                } catch { }
            }
        }
    }
}

function Test-FloatText([string]$Value) {
    if ($null -eq $Value) { return $false }
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int][char]$ch
        if ($code -lt 0x20 -or $code -eq 0x7F -or $code -ge 0x80 -and $code -le 0x9F -or $code -eq 0x1B) { return $true }
    }
    return $false
}

function Invoke-Float {
    if (-not $FloatEnabled) { return }
    $target = Get-FloatTarget
    if ([string]::IsNullOrEmpty($target)) { return }
    $oldNoColor = $NoColor
    $oldBold = $Bold
    $oldNorm = $Norm
    $oldRst = $Rst
    $oldLayout = $Cfg.VL_LAYOUT
    try {
        $NoColor = $true
        $Bold = ''
        $Norm = ''
        $Rst = ''
        $Cfg.VL_LAYOUT = 'fixed'
        Build-Segments ([string]$Cfg.VL_FLOAT_SEGMENTS)
        $parts = [System.Collections.Generic.List[string]]::new()
        for ($i = 0; $i -lt $SegTxt.Count; $i++) {
            $plain = (Remove-Sgr ([string]$SegTxt[$i])).Trim()
            if ([string]::IsNullOrEmpty($plain)) { continue }
            if (Test-FloatText $plain) { return }
            [void]$parts.Add($plain)
        }
        $line = [string]::Join([string]$Cfg.VL_FLOAT_SEP, $parts.ToArray())
        if (Test-FloatText $line) { return }
        $payload = $line + "`n"
        $bytes = $StrictUtf8.GetBytes($payload)
        if ($bytes.Length -gt 65536) { return }
        [void](Write-FloatAtomic $target $bytes)
    } catch { }
    finally {
        $NoColor = $oldNoColor
        $Bold = $oldBold
        $Norm = $oldNorm
        $Rst = $oldRst
        $Cfg.VL_LAYOUT = $oldLayout
    }
}

function Get-TerminalColumns {
    $raw = [string]$env:COLUMNS
    if (-not [string]::IsNullOrEmpty($raw)) {
        if ($raw -notmatch '^([0-9]+)$') { return 0 }
        $value = 0
        if (-not [int]::TryParse($raw, $IntegerStyle, $Invariant, [ref]$value) -or $value -lt 1 -or $value -gt 32767) { return 0 }
        return $value
    }
    if (-not [string]::IsNullOrEmpty($termWidth) -and $termWidth -cmatch '\A[0-9]{1,5}\z') {
        $value = 0
        if ([int]::TryParse($termWidth, $IntegerStyle, $Invariant, [ref]$value) -and $value -ge 1 -and $value -le 32767) {
            return $value
        }
    }
    if ($Host.Name -ne 'ConsoleHost') { return 0 }
    try {
        $value = [int]$Host.UI.RawUI.WindowSize.Width
        if ($value -ge 1 -and $value -le 32767) { return $value }
    } catch { }
    return 0
}

try {
    Invoke-Float
    if ($Cfg.VL_LAYOUT -eq 'auto') {
        Build-Segments ([string]$Cfg.VL_SEGMENTS)
        $total = $SegBgs.Count
        if ($total -gt 0) {
            $width = Get-TerminalColumns
            $maxLines = [int]$Cfg.VL_MAX_LINES
            if ($width -le 0 -or $maxLines -le 1) {
                $OutputWriter.WriteLine((Render-Range 0 ($total - 1)))
            } else {
                $width -= [int]$Cfg.VL_WRAP_MARGIN
                if ($width -lt 1) { $width = 1 }
                if ($Cfg.VL_STYLE -eq 'lean') {
                    $capWidth = (Get-ScalarCount $Cfg.VL_LEAN_CAP_L) + (Get-ScalarCount $Cfg.VL_LEAN_CAP_R)
                    $sepWidth = Get-ScalarCount $Cfg.VL_LEAN_SEP
                } else {
                    $capWidth = 2
                    $sepWidth = 1
                }
                $start = 0
                $line = 1
                $current = $capWidth + [int]$SegLen[0]
                for ($i = 1; $i -lt $total; $i++) {
                    $need = $current + $sepWidth + [int]$SegLen[$i]
                    if ($need -gt $width -and $line -lt $maxLines) {
                        $OutputWriter.WriteLine((Render-Range $start ($i - 1)))
                        $start = $i
                        $line++
                        $current = $capWidth + [int]$SegLen[$i]
                    } else { $current = $need }
                }
                $OutputWriter.WriteLine((Render-Range $start ($total - 1)))
            }
        }
    } else {
        foreach ($list in $MainSegmentLists) {
            if ([string]::IsNullOrWhiteSpace($list)) { continue }
            Build-Segments $list
            if ($SegBgs.Count -gt 0) { $OutputWriter.WriteLine((Render-Range 0 ($SegBgs.Count - 1))) }
        }
    }
} finally {
    $OutputWriter.Flush()
    $OutputWriter.Dispose()
}

exit 0
