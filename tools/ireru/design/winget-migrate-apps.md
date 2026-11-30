# winget migration check: GUI-app catalog slice (53 entries)

Slice: `[winget]` tables of desktop, creative, gaming, browsers, comms, hardware, 3d-printing, windows-features
(`C:\Users\duong\dotfiles-winstate\windows\winstate\data\catalog\`). Parsed with `tomllib`: 14+10+11+5+5+4+3+1 = 53.
No entry has `state = "absent"` (the word only appears in each file's header comment). All 53 ids resolve in `winget show --id <id> -e`
(none returned "No package found"); id problems are listed under "Wrong / stale ids".

## Method and sources

- mise registry, local: `mise registry` (mise 2026.4.0, 960 names). Newer: `scratchpad\v2\mise-src\repo` at HEAD `eccbfe3`. `registry/` is in the git tree but not checked out
  (sparse checkout), so I extracted it with `git archive HEAD registry` into `scratchpad\reg-new\registry` (1026 `*.toml`). **None of the 53 apps has a short name in either registry**
  (checked names plus a content grep for the upstream repo names; the only hits were unrelated: `crystal`, `chromedriver`, `steampipe`, `sccache`).
- aqua registry: `gh api repos/aquaproj/aqua-registry/git/trees/main?recursive=1` (2396 `pkgs/**/registry.yaml`, not truncated). Only `pkgs/LGUG2Z/komorebi` matches any of the 53 apps.
- Upstream releases: `gh release view -R owner/repo --json assets`. Installer facts: `winget show --id <id> -e` (raw dumps in `scratchpad\wg\*.txt`; installed versions from `winget list` in `scratchpad\wg\list.txt`).
- mise source facts (in-tree docs/source): `.msi/.msix/.deb/...` assets are never auto-picked by the `github:` backend (`src/backend/asset_matcher.rs`, `is_non_executable_asset`), but a bare `.exe`
  IS preferred on Windows (same file, ~line 565), so for any app that ships both an installer .exe and a portable zip, **set `asset_pattern`** or mise may pick the installer exe.
  7z is an accepted `format` for static backends (`crates/mise-config/src/tools/decl.rs`; `sevenz-rust2` in `crates/mise-util/Cargo.toml`). The `http:` backend (`docs/dev-tools/backends/http.md`) takes
  `url` with `{{ version }}` templating and records checksum + size in `mise.lock`.
- Cost common to ANY mise-managed GUI app: no Start Menu entry, no file associations / URL handlers / shell extensions, no uninstall entry, the install dir changes every version
  (anything that registers an absolute path, such as startup entries, virtual-camera DLLs, Run keys, breaks on upgrade), and winget-declared runtime dependencies (WebView2, VC++ redist, .NET) are no longer installed for you.

## Buckets

Two buckets added beyond the ones you listed, because the evidence did not fit them:
`MISE-HTTP` (mise `http:` backend, versioned stable vendor URL, not GitHub) and `NO-IMMUTABLE-SOURCE` (portable, but the only URL is rolling).

| Bucket | Count |
|---|---|
| MISE-REGISTRY | 0 |
| MISE-AQUA | 1 |
| MISE-GITHUB | 7 |
| MISE-HTTP | 3 |
| MISE-NPM / PIPX / CARGO / GO | 0 |
| STAY-SYSTEM | 10 |
| SELF-UPDATING | 27 |
| UNSURE | 4 |
| NO-IMMUTABLE-SOURCE | 1 |
| **Total** | **53** |

Reading the numbers: 11 apps can move to a locked mise source today (1 aqua + 7 github + 3 http); 4 more are plausible if you decide a point (UNSURE).
The other 38 stay on a host package manager, but 27 of those are self-updating apps where a version lock is moot (and where winget's version is routinely stale or even older than what is installed, see below).
So the set that truly needs an installer AND would want an immutable pin is 10 STAY-SYSTEM + 1 NO-IMMUTABLE-SOURCE.

## Table

`cur` = installed version per `winget list`; `wg` = latest in winget. Evidence shorthand: `GH(repo)` = `gh release view -R repo --json assets`; `WS(id)` = `winget show --id id -e`.

### MISE-AQUA (1)

| id | group | bucket | mise spec / reason | evidence |
|---|---|---|---|---|
| LGUG2Z.komorebi | desktop | MISE-AQUA | `aqua:LGUG2Z/komorebi` (cur 0.1.41 = wg 0.1.41). Asset `komorebi-0.1.41-x86_64-pc-windows-msvc.zip` with `checksums.txt` sha256 (aqua `supported_envs: windows`). aqua `files:` exposes only `komorebi.exe` and `komorebic.exe`; the zip also holds `komorebi-bar`, `komorebi-gui`, `komorebi-shortcuts`, `komorebic-no-console` (use `github:LGUG2Z/komorebi` instead if you want those; your `komorebi.json` does not enable the bar and your scripts call `komorebic.exe` from PATH). Loses vs the MSI: only the PATH entry (mise shims replace it); it is a CLI daemon with no shell integration. Dotfiles dependency chain: `komorebi.ahk` needs AutoHotkey. | `gh api repos/aquaproj/aqua-registry/contents/pkgs/LGUG2Z/komorebi/registry.yaml`; GH(LGUG2Z/komorebi) -> zip + msi + checksums.txt; WS = wix msi |

### MISE-GITHUB (7)

| id | group | bucket | mise spec / reason | evidence |
|---|---|---|---|---|
| AutoHotkey.AutoHotkey | desktop | MISE-GITHUB | `github:AutoHotkey/AutoHotkey` with `asset_pattern = "AutoHotkey_*.zip"` (not `*_setup.exe`). cur 2.0.18, wg 2.0.32; the old tag still has its zip (`v2.0.18` -> `AutoHotkey_2.0.18.zip`). Zip holds `AutoHotkey32.exe`, `AutoHotkey64.exe`, `UX\`, `Install.cmd`. Loses: `.ahk` file association and the "Run Script"/"New > AutoHotkey Script" shell entries, Start Menu, and the `AutoHotkey.exe` launcher (the zip's opt-in `Install.cmd` would register paths into the mise version dir and break on upgrade). Binaries are `AutoHotkey64.exe`, not `autohotkey`: expect `rename_exe`. | GH(AutoHotkey/AutoHotkey); `unzip -l` of the v2.0.32 zip (37 entries); WS = exe setup |
| Audacity.Audacity | creative | MISE-GITHUB | `github:audacity/audacity` with `asset_pattern = "audacity-win-*-x86_64.7z"` for 4.x. **Contents of the 4.x .7z not inspected** (assumed portable tree). Your installed 3.7.1 shipped `audacity-win-3.7.1-64bit.zip`, so the pattern differs across majors. Latest 4.0.2 ships only `.7z` + `.msi` (+ `CHECKSUMS.txt`). Loses: Start Menu, `.aup3` association, anything the MSI registers. | GH(audacity/audacity) -> `audacity-win-4.0.2-x86_64.7z`, `.msi`; GH tag `Audacity-3.7.1` -> `*-64bit.zip`; WS = wix msi |
| HandBrake.HandBrake | creative | MISE-GITHUB | `github:HandBrake/HandBrake` with `asset_pattern = "HandBrake-*-x86_64-Win_GUI.zip"`. cur 1.8.2, wg 1.11.2; the old tag has the same zip name. Releases also carry `.sig` files (mise checks the GitHub digest). **winget declares dependency `Microsoft.DotNet.DesktopRuntime.10`**; the GUI needs that runtime on the host and mise cannot install it, so one host runtime package stays. Loses Start Menu only. | GH(HandBrake/HandBrake); WS lists the .NET 10 dependency |
| OBSProject.OBSStudio | creative | MISE-GITHUB | `github:obsproject/obs-studio` with an `asset_pattern` for the Windows x64 zip. Names differ by version (`OBS-Studio-31.0.4-Windows.zip` vs `OBS-Studio-33.0.3-Windows-x64.zip`) and PDB/arm64 zips and the Installer exe share the prefix, so the pattern needs care or per-version pins. cur 31.0.4, wg 33.0.1, upstream 33.0.3. Config stays in `%APPDATA%\obs-studio` (no `portable_mode` file) so it survives version bumps. Loses: Virtual Camera (DirectShow DLL registration points at the install dir; must be re-registered as admin every version change), Start Menu, uninstaller. | GH(obsproject/obs-studio); GH tag 31.0.4 |
| PrismLauncher.PrismLauncher | gaming | MISE-GITHUB | `github:PrismLauncher/PrismLauncher` with `asset_pattern = "PrismLauncher-Windows-MSVC-<ver>.zip"` (the plain zip, NOT `-Portable-`: Portable keeps instances/accounts inside the install dir, which mise replaces each version; the plain zip uses `%APPDATA%\PrismLauncher` like the Setup build, so existing data is kept; I did not open the zip to confirm that). cur 9.1, wg 11.1.1; the 9.1 tag still has all zips. **Catalog marks it self-updating**: Prism's in-app updater would fight a mise lock, so decide between pinning (and disabling the updater) or leaving it SELF-UPDATING. Loses Start Menu and any URL handler. | GH(PrismLauncher/PrismLauncher) (MSVC / MinGW x Portable / Setup / plain x x64 / arm64); GH tag 9.1 |
| Vial.Vial | hardware | MISE-GITHUB | `github:vial-kb/vial-gui` with `asset_pattern = "Vial-*-portable.zip"`; zip root is `Vial/Vial.exe` (129 files, PyInstaller layout), so `bin_path = "Vial"`. cur unknown (`winget list` shows Unknown), wg/upstream 0.7.5 (2025-08-02). Loses Start Menu and uninstaller only (no driver is involved, it talks HID). | GH(vial-kb/vial-gui) -> `Vial-v0.7.5-portable.zip` + `-setup.exe`; `unzip -l` |
| SoftFever.OrcaSlicer | 3d-printing | MISE-GITHUB | `github:OrcaSlicer/OrcaSlicer` (the repo moved from SoftFever; the winget manifest URL already uses `OrcaSlicer/OrcaSlicer`) with `asset_pattern = "OrcaSlicer_Windows_V*_x64_portable.zip"` (the Installer .exe in the same release would otherwise be preferred). cur 2.4.2, wg 2.5.2; the old tag keeps its portable zip. Loses: the `orcaslicer://` URL handler (Open-in-Orca buttons on model sites), `.3mf`/`.stl` associations, Start Menu. winget deps WebView2 and VCRedist stay host-side. | GH(OrcaSlicer/OrcaSlicer); WS shows nullsoft + 2 dependencies |

### MISE-HTTP (3): versioned stable vendor URLs, not on GitHub

| id | group | bucket | mise spec / reason | evidence |
|---|---|---|---|---|
| SumatraPDF.SumatraPDF | desktop | MISE-HTTP | `http:sumatrapdf` with `url = "https://www.sumatrapdfreader.org/dl/rel/{{ version }}/SumatraPDF-{{ version }}-64.zip"`, `version = "3.6.1"` (cur = wg = 3.6.1). The GitHub release `3.6.1rel` has **zero assets** (artifacts are on the project CDN), so `github:` does not work. Zip URL returns 200, 10.0 MB, last-modified 2026-04-06. Loses: PDF file association and the installer-only shell bits (Start Menu, preview handler/search filter); register the association yourself if you open PDFs from Explorer. | `curl -sI` the zip URL; `gh release view 3.6.1rel -R sumatrapdfreader/sumatrapdf` -> no assets; WS = exe `...-64-install.exe` |
| CrystalDewWorld.CrystalDiskInfo | desktop | MISE-HTTP | `http:crystaldiskinfo` with `url = "https://sourceforge.net/projects/crystaldiskinfo/files/{{ version }}/CrystalDiskInfo{{ version | replace(from='.', to='_') }}.zip/download"` and `format = "zip"` (cur = wg = 9.9.5). The zip URL returns 200 (8.55 MB). SourceForge redirects to mirrors, so the lockfile checksum is what protects you. The GitHub repo `hiyohiyo/CrystalDiskInfo` exists but has no releases. Loses Start Menu / startup registration; needs admin to read SMART either way. | `curl -sIL` the zip URL; `gh release view -R hiyohiyo/CrystalDiskInfo` -> not found; WS = inno from the same SourceForge dir |
| KDE.Krita | creative | MISE-HTTP | `http:krita` with `url = "https://download.kde.org/stable/krita/{{ version }}/krita-x64-{{ version }}.zip"` (cur 5.2.6.0, wg 5.3.4.1). Both `5.3.4.1/krita-x64-5.3.4.1.zip` (227.8 MB, 200) and `5.2.6/krita-x64-5.2.6.zip` are listed today (the dir is `5.2.6`, winget says `5.2.6.0`). KDE eventually moves old releases out of `stable/`, so keep the lockfile checksum. Loses the `.kra` association, Start Menu and installer-registered shell components. | `curl -sI` both zips; directory listings of download.kde.org/stable/krita; WS = nullsoft `krita-x64-5.3.4.1-setup.exe` |

### UNSURE (4)

| id | group | bucket | mise spec / reason | evidence |
|---|---|---|---|---|
| voidtools.Everything | desktop | UNSURE | A portable zip exists at a versioned stable URL (`https://www.voidtools.com/Everything-1.4.1.1032.x64.zip`, 200, 1.9 MB), so `http:everything` is mechanically possible (cur 1.4.1.1026, wg 1.4.1.1032). Missing: whether you rely on the **Everything service** (non-elevated NTFS indexing) and the installer's startup entry; the zip can run `-install-service` once as admin, but that registers the mise version dir path and breaks on upgrade. EverythingPowerToys also needs Everything running. | `curl -sI` the zip URL; WS = wix msi |
| lin-ycv.EverythingPowerToys | desktop | UNSURE | `github:lin-ycv/EverythingPowerToys` with `asset_pattern = "EverythingPT-*-x64.zip"` fetches the plugin zip (your `windows/scripts/install.ps1` line ~187 already pulls that same zip). Missing: the plugin must end up in `%LOCALAPPDATA%\Microsoft\PowerToys\PowerToys Run\Plugins\Everything` (exists on this machine), not in a mise dir, so it needs a post-install copy/junction, which mise does not do for a non-tool. Also **stale**: last upstream release v0.91.1 on 2025-05-20 while PowerToys is at 0.102 (installed 0.98.1). Installed as ARP user entry `EverythingPowerToys` 0.91.1 that `winget list` shows without a source. `requires` PowerToys + Everything. | GH(lin-ycv/EverythingPowerToys); `winget list` row `ARP\User\X64\EverythingPowerToys 0.91.1` |
| RoyShilkrot.obs-backgroundremoval | creative | UNSURE | Upstream is now `occ-ai/obs-backgroundremoval` 1.4.1 (2026-07-26) with `obs-backgroundremoval-1.4.1-windows-x64.zip`, layout `obs-backgroundremoval/bin/64bit/*.dll` + `data/` (the per-user OBS plugin layout, `%APPDATA%\obs-studio\plugins\<name>\...`). `github:occ-ai/obs-backgroundremoval` could fetch it, but it must be copied/junctioned into the OBS plugin dir (same non-tool problem as above). **winget id is stale**: frozen at 1.1.13 (cur = wg 1.1.13) vs 1.4.1 upstream, so winget never offers the update. | GH(occ-ai/obs-backgroundremoval); `unzip -l` of the zip; WS(RoyShilkrot.obs-backgroundremoval) 1.1.13 |
| KDE.Kdenlive | creative | UNSURE | Upstream has a stable-URL standalone build: `https://download.kde.org/stable/kdenlive/26.08/windows/kdenlive-26.08.3_standalone.exe` (134.7 MB). It is a **7-Zip self-extracting exe** (7z signature at byte 215040 of the first 2 MB) rather than a plain archive, and I did not verify that mise's `sevenz-rust2` extracts an SFX stub (`format = "7z"` on an .exe). cur 24.12.2, wg 26.08.3; older patch releases remain in the dir. If SFX extraction fails there is no other portable form (the winget one is an NSIS installer). | `curl -r 0-2000000` on the standalone exe + signature scan; directory listing; WS = nullsoft `kdenlive-26.08.3.exe` |

### STAY-SYSTEM (10)

| id | group | bucket | reason | evidence |
|---|---|---|---|---|
| Microsoft.PowerToys | desktop | STAY-SYSTEM | Installer-only (burn bundle `PowerToysUserSetup-*-x64.exe`, machine-wide `PowerToysSetup-*`; no zip on GitHub). Shell extensions (context menu, PowerRename, Image Resizer, preview handlers), keyboard hooks, startup. cur 0.98.1, wg 0.102.3101. | GH(microsoft/PowerToys): assets are `*Setup*.exe`, GPO zip, symbols only |
| TheDocumentFoundation.LibreOffice | desktop | STAY-SYSTEM | MSI only (`LibreOffice_26.8.3_Win_x86-64.msi`), not on GitHub; registers file associations, shell and Start Menu. cur 25.2.1.2, wg 26.8.3.1. Dep VCRedist. | WS = msi |
| valinet.ExplorerPatcher | desktop | STAY-SYSTEM | `ep_setup.exe` only (GitHub assets: `ep_setup.exe`, `ep_setup_arm64.exe`). It patches the shell with replacement DLLs and Explorer hooks, so it cannot be a portable tool. cur 26100.8457.70.3, wg 26100.9711.71.3. | GH(valinet/ExplorerPatcher); WS = exe |
| Microsoft.WSL | windows-features | STAY-SYSTEM | Windows optional features, kernel + service, `.msixbundle`/`.msi`; may need a reboot. cur 2.3.26.0, wg 3.0.5. Cannot be a mise tool. | GH(microsoft/WSL) -> `Microsoft.WSL_3.0.5.0_x64_ARM64.msixbundle`, `wsl.3.0.5.0.x64.msi`; WS = msix |
| Zoom.Zoom | comms | STAY-SYSTEM | MSI-only from `zoom.us/client/<ver>/ZoomInstallerFull.msi`; no GitHub, no portable build. Catalog has no `policy`; cur 6.1.43767 vs wg 7.2.51704 shows it is not keeping itself current on this machine. | WS = msi |
| mulaRahul.Keyviz | creative | STAY-SYSTEM (installer-only) | Latest GitHub release `v2.1.1` ships only `keyviz_2.1.1_windows.msi` (+ macOS dmg). mise cannot run an MSI. cur 1.0.6, wg 2.1.1. Dep VCRedist. | GH(mulaRahul/keyviz); WS = wix |
| darktable.darktable | creative | STAY-SYSTEM (installer-only) | Only `darktable-5.6.2-win64.exe` (Inno installer) and `woa64.exe` on GitHub; no zip/7z. cur 4.8.1, wg 5.6.2. | GH(darktable-org/darktable); WS = inno |
| Creality.CrealityPrint | 3d-printing | STAY-SYSTEM (installer-only) | GitHub has only the NSIS exe (`CrealityPrint_7.3.1.6378_Release.exe`) and `.nupkg` files; winget points to Creality's CDN at 7.3.2 (newer than GitHub's 7.3.1). cur 7.2.1. No portable build. | GH(CrealityOfficial/CrealityPrint); WS = nullsoft on `file-cdn.creality.com` |
| Ultimaker.Cura | 3d-printing | STAY-SYSTEM (installer-only) | Windows assets are only `.exe` and `.msi` installers (X64 + ARM64). cur 5.8.0, wg 5.14.0. | GH(Ultimaker/Cura); WS = wix msi |
| Olivia.VIA | hardware | STAY-SYSTEM (installer-only) | `the-via/releases` ships `via-3.0.0-win.exe` and `.msi` only (latest release 2023-03-10), no portable. cur 1.3.1. VIA also runs as a WebHID web app (usevia.app) that needs no install, if you are willing to use it that way. | GH(the-via/releases); WS = msi |

### NO-IMMUTABLE-SOURCE (1)

| id | group | bucket | reason | evidence |
|---|---|---|---|---|
| Microsoft.Sysinternals.ProcessExplorer | desktop | NO-IMMUTABLE-SOURCE | Portable zip, but the only URL is the rolling `https://download.sysinternals.com/files/ProcessExplorer.zip` (last-modified 2026-11-05, replaced in place; no versioned URL, no GitHub). `http:` plus a lockfile checksum works until Microsoft republishes, then fails verification and the old build cannot be fetched: the same failure mode as winget (a pinned manifest hash breaks when the zip changes). cur 17.06, wg 17.21. | `curl -sI` the URL; WS = portable (zip) |

### SELF-UPDATING (27)

A version lock is moot for these; mise could not install most anyway (installer-only, MSIX, or bootstrapper). Where winget's version disagrees with the installed one the row says so.

| id | group | bucket | updater / note | evidence |
|---|---|---|---|---|
| Microsoft.365Copilot | desktop | SELF-UPDATING | Microsoft-managed (`M365CopilotDesktopInstaller.exe` bootstrapper). The installed row is named `Copilot` with version `158.0.4370.33` (identical to Edge's version), so winget may be correlating a different Copilot package than wg 19.2609. | WS; `winget list` |
| Microsoft.OneDrive | desktop | SELF-UPDATING | OneDrive updater; bundled with Windows. cur 26.212.1029.0006 is newer than wg 26.195. | WS |
| PrivateInternetAccess.PrivateInternetAccess | desktop | SELF-UPDATING | PIA's in-app updater; also a VPN client with drivers and a service, so host-only regardless. cur = wg 3.6.1. | WS = exe |
| Splashtop.SplashtopBusiness | desktop | SELF-UPDATING | Vendor updater (service-based client). cur 3.7.1.0 vs wg 3.8.601.0, so the updater lags. | WS = exe |
| Autodesk.Fusion | creative | SELF-UPDATING | Autodesk streaming client (`Fusion Client Downloader.exe` is a bootstrapper). cur 2705.1.30, wg 2706.1.17. | WS |
| Celsys.ClipStudioPaint | creative | SELF-UPDATING | CLIP STUDIO in-app updater. cur 3.0.4 vs wg 5.1.5 (large gap). Dep WebView2. | WS; `winget list` |
| ElectronicArts.EADesktop | gaming | SELF-UPDATING | EA app self-updates (burn bundle). cur 13.515 vs wg 13.832. | WS = burn |
| EpicGames.EpicOnlineServices | gaming | SELF-UPDATING | **Probably the wrong package, see "Wrong / stale ids".** This is the Epic Online Services SDK/runtime download (`onlineservices.epicgames.com/api/cosmos/sdk/download?archive_id=870`), not the Epic Games Launcher (`EpicGames.EpicGamesLauncher` 1.3.210.0 exists and is NOT installed per `winget list`). cur 2.0.38.0 vs wg 4.3.1 will not reconcile. | WS; `winget search "Epic Games"` |
| Overwolf.CurseForge | gaming | SELF-UPDATING | Overwolf-hosted client updates itself; installer URL is the rolling `curseforge-latest-win64.exe`. | WS = nullsoft |
| ppy.osu | gaming | SELF-UPDATING | Velopack-style updater (GitHub release holds only `install.exe`, `RELEASES`, `releases.win.json` and `.nupkg` feeds, no zip). `winget list` shows version `latest`. | GH(ppy/osu); WS = exe |
| RiotGames.LeagueOfLegends.PBE | gaming | SELF-UPDATING | Riot Client patcher; installer URL is rolling `.../current/pbe.pbe.exe`. cur reported as Unknown. | WS = exe |
| Roblox.Roblox | gaming | SELF-UPDATING | The "portable" manifest is a version-specific bootstrapper exe; Roblox updates per-user itself. cur Unknown. | WS = portable |
| Ubisoft.Connect | gaming | SELF-UPDATING | Ubisoft Connect updates itself (NSIS). `winget list` shows `< 175.2.0.13423`. | WS = nullsoft |
| Valve.Steam | gaming | SELF-UPDATING | Steam client updates itself (rolling `SteamSetup.exe`). | WS = nullsoft |
| Valve.SteamCMD | gaming | SELF-UPDATING | `steamcmd.zip` is an unchanged bootstrap (Last-Modified 2013-12-06); SteamCMD downloads and updates the real binaries on first run, so a pin on the zip locks nothing real. Catalog has no `policy`; `self-updating` is the accurate value. | `curl -sI https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip` |
| Zwift.Zwift | gaming | SELF-UPDATING | Zwift launcher self-updates (Inno; winget deps: .NET 3.5 Windows feature + VCRedist). cur 1.1.14, wg 1.2.0. | WS |
| Google.Chrome | browsers | SELF-UPDATING | Google Update. cur 157.0.8103.79 vs wg 158.0.8127.37. | WS = wix |
| Google.Chrome.Canary | browsers | SELF-UPDATING | Google Update; the winget installer URL embeds the exact build and Canary rolls daily, so old builds disappear fast. cur 160.0.8176.2 (wg 160.0.8176.0). | WS |
| Microsoft.Edge | browsers | SELF-UPDATING | Edge update service; bundled with Windows. cur 158.0.4370.33 is newer than wg 156.0.4314.58. | WS = msi |
| Mozilla.Firefox.DeveloperEdition | browsers | SELF-UPDATING | Mozilla updater. cur 150.0 vs wg 160.0 (winget says `160.0` but the installer is `160.0b3`). | WS |
| Mozilla.Firefox.ESR | browsers | SELF-UPDATING | Mozilla updater (updates within ESR). **Catalog has no `policy` for this entry**; it should be `self-updating` like the other browsers. cur = wg 153.7.0. | WS = nullsoft |
| Discord.Discord | comms | SELF-UPDATING | Discord's own updater; winget points at the rolling stable `DiscordSetup.exe`. cur = wg 1.0.9269. | WS |
| Microsoft.Outlook | comms | SELF-UPDATING | New Outlook MSIX from Microsoft's CDN. **cur 1.2024.1216.300 vs wg 1.2026.812.100**: here it is not actually keeping itself current (sideloaded msix), so winget is doing real work for this one. | WS = msix; `winget list` |
| Microsoft.Teams | comms | SELF-UPDATING | New Teams MSIX, Microsoft-managed. cur 26304.1207.5384.858 is newer than wg 26288.2004.5269.3420. | WS = msix |
| SlackTechnologies.Slack | comms | SELF-UPDATING | Slack auto-updater. cur 4.39.95 vs wg 4.53.292 (large gap). | WS |
| Logitech.OptionsPlus | hardware | SELF-UPDATING | Logi Options+ updater plus agent service and drivers (host-only anyway). Dep VCRedist. cur 2.9.1013853 is newer than wg 2.9.994631. | WS |
| TourBox.TourBoxConsole | hardware | SELF-UPDATING | TourBox console updater; the winget package is a zip wrapping an NSIS setup. cur 5.6.8.0 vs wg 5.12.1. | WS = nullsoft (zip) |

## Wrong / stale winget ids

All 53 ids resolve, but:

1. `EpicGames.EpicOnlineServices` (gaming): that is the Epic Online Services SDK/runtime, a game-side dependency, not the Epic Games Launcher. `winget search "Epic Games"` returns `EpicGames.EpicGamesLauncher` 1.3.210.0, which is not installed on this machine. Installed 2.0.38.0 vs winget 4.3.1 will not reconcile. Decide whether you meant the launcher, or drop the entry.
2. `RoyShilkrot.obs-backgroundremoval` (creative): upstream moved to `occ-ai/obs-backgroundremoval`, now 1.4.1 (2026-07-26); winget is frozen at 1.1.13.
3. `Olivia.VIA` (hardware): winget 3.0.0 is the last upstream release (2023-03-10); installed is 1.3.1.
4. `lin-ycv.EverythingPowerToys` (desktop): winget 0.91.1 = last upstream release (2025-05-20) while PowerToys went 0.91 -> 0.102; the installed ARP entry is not correlated to the winget id by `winget list`.
5. `Microsoft.365Copilot` (desktop): the installed row named `Copilot` has version `158.0.4370.33` (Edge's version) while winget says 19.2609.33020.0: likely a mis-correlated entry.
6. Version fields that are not a real pin: `Mozilla.Firefox.DeveloperEdition` (winget `160.0`, installer `160.0b3`), `Valve.SteamCMD` (`2.2.95.35` cannot be derived from the unversioned `steamcmd.zip`).
7. Missing `policy = "self-updating"` in the catalog although the app updates itself: `Mozilla.Firefox.ESR`, `Valve.SteamCMD`; `Zoom.Zoom` also has no policy (and does not appear to update, see its row).
8. `valinet.ExplorerPatcher`: upstream tags are `26100.x.y.z`; this machine is Windows 11 build 22631. Check the pinned release supports 22631 before locking any version.

## Findings that matter for the plan

- Registry short names: 0 of 53. aqua: 1 of 53 (komorebi). Everything else is `github:` (7), `http:` (3), or stays.
- Installer-only upstream (no zip/7z on GitHub): darktable, Keyviz, Creality Print, Cura, VIA, PowerToys, ExplorerPatcher, LibreOffice, Zoom. These cannot move to mise at all; they stay on winget or need another host source.
- `github:` auto-selection prefers a bare `.exe` on Windows: Orca, AutoHotkey, HandBrake, OBS, Prism, Vial all publish an installer .exe next to the portable zip, so each needs an explicit `asset_pattern`. OBS and Audacity change asset naming between versions, so patterns need per-major handling.
- Portable installs lose the runtime dependencies winget installs: HandBrake needs .NET Desktop Runtime 10, Orca needs WebView2 + VC++ redist, Keyviz/Logi need VC++ redist. Those runtimes stay host packages.
- winget is not a trustworthy pin for the self-updating group: Teams, Edge, OneDrive and Logitech are installed newer than winget's manifest, while Outlook, Slack, Zoom, Clip Studio and Splashtop are far behind it.
