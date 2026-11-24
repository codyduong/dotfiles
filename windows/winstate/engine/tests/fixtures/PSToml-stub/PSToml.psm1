# Test stand-in for the PSToml module (0.5.0, not installed during this build). It keeps PSToml's cmdlet names
# and parameters but reads and writes JSON, so the end-to-end tests exercise everything after the TOML
# boundary. The real TOML parse is unverified until PSToml is installed.
function ConvertFrom-Toml {
    param([Parameter(Mandatory, Position = 0, ValueFromPipeline)][string[]] $InputObject)
    ($InputObject -join "`n") | ConvertFrom-Json -AsHashtable -DateKind String
}

function ConvertTo-Toml {
    param([Parameter(Mandatory, Position = 0, ValueFromPipeline)][object[]] $InputObject, [int] $Depth = 2)
    ConvertTo-Json -InputObject $InputObject[0] -Depth $Depth
}

Export-ModuleMember -Function ConvertFrom-Toml, ConvertTo-Toml
