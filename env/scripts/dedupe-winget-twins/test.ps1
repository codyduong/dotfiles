# Read-only. Passes when no winget twin of a mise tool is installed.
$twins = @('sharkdp.bat', 'dandavison.delta', 'sharkdp.fd', 'junegunn.fzf', 'GitHub.cli', 'jqlang.jq', 'BurntSushi.ripgrep.MSVC',
    'sxyazi.yazi', 'ajeetdsouza.zoxide', 'GoLang.Go', 'OpenJS.NodeJS.20')
foreach ($id in $twins) {
    $null = winget list --id $id --exact --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -eq 0) { exit 1 }
}
exit 0
