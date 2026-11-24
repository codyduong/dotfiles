#requires -Version 7.4
# Shared by the engine and the official providers (providers/ProviderHost.ps1): the one JSON serializer
# (canonical JSON and its sha256) and the one atomic file write. Nothing here knows a winstate type, so a
# provider can load it alone.

Set-StrictMode -Version Latest

function ConvertTo-SortedTree {
    param($Value)
    if ($Value -is [System.Collections.IDictionary]) {
        $keys = [string[]]@($Value.Keys)
        [Array]::Sort($keys, [StringComparer]::Ordinal)
        $out = [System.Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($k in $keys) { $out[$k] = ConvertTo-SortedTree $Value[$k] }
        return $out
    }
    if ($Value -is [System.Collections.IList]) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($v in $Value) { $list.Add((ConvertTo-SortedTree $v)) }
        return , $list.ToArray()
    }
    $Value
}

# Keys sorted ordinally at every level, depth 32 (the ConvertTo-Json default of 2 truncates `resolved`),
# LF line endings. Same input, same bytes.
function ConvertTo-CanonicalJson {
    param([Parameter(Mandatory)] $Value, [switch] $Compress)
    $json = ConvertTo-Json -InputObject (ConvertTo-SortedTree $Value) -Depth 32 -Compress:$Compress
    $json -replace "`r`n", "`n"
}

function Get-Sha256Text {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

# UTF-8 without a BOM, written to a temp file and renamed over the target, so no reader sees half a file.
function Write-TextFile {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][AllowEmptyString()][string] $Text)
    $dir = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $tmp = Join-Path $dir ".$(Split-Path -Leaf $Path).$PID.tmp"
    [IO.File]::WriteAllText($tmp, $Text, [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
