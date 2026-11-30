"""Throwaway converter, design.md unit M1: the v1 catalog (windows/winstate/data) becomes env/. Delete it at M7.

Rerunnable: it rewrites env/catalog/<v1 group>.toml, env/scripts/<v1 script>/ and env/scripts/debloat-appx/patterns.txt
from v1 and the two migrate tables, then prints every v1 entry as mapped, merged or dropped. Hand-kept files it does not
touch: env/ireru.toml, env/presets.toml, env/catalog/dotfiles.toml, env/scripts/debloat-appx/{test,run}.ps1.

Run from anywhere: `uv run --no-project python tools/ireru/migrate/from-winstate.py`.
"""

from __future__ import annotations

import sys
import tomllib
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[3]
V1 = ROOT / "windows" / "winstate" / "data"
ENV = ROOT / "env"
TABLES = [ROOT / "tools" / "ireru" / "design" / f"winget-migrate-{s}.md" for s in ("dev", "apps")]
sys.path.insert(0, str(ROOT / "tools" / "ireru" / "src"))

from ireru.tomlw import TomlValue, dumps  # noqa: E402

# Winget ids whose last dotted segment is not a good item id, or collides with a v1 script of the same name.
IDS = {
    "Google.Chrome.Canary": "chrome-canary",
    "Mozilla.Firefox.DeveloperEdition": "firefox-dev",
    "Mozilla.Firefox.ESR": "firefox-esr",
    "Amazon.AWSCLI": "aws-cli",
    "Amazon.SessionManagerPlugin": "session-manager-plugin",
    "Google.CloudSDK": "gcloud",
    "Docker.DockerDesktop": "docker-desktop",
    "Celsys.ClipStudioPaint": "clip-studio-paint",
    "OBSProject.OBSStudio": "obs",
    "lin-ycv.EverythingPowerToys": "everything-powertoys",
    "Microsoft.365Copilot": "m365-copilot",
    "Microsoft.Sysinternals.ProcessExplorer": "process-explorer",
    "Splashtop.SplashtopBusiness": "splashtop",
    "Anthropic.ClaudeCode": "claude-code",
    "Microsoft.DotNet.SDK.8": "dotnet-sdk",
    "Microsoft.DotNet.SDK.9": "dotnet-sdk",
    "Microsoft.VisualStudio.2022.BuildTools": "vs-buildtools",
    "Microsoft.WindowsSDK.10.0.28000": "windows-sdk",
    "MSYS2.MSYS2": "msys2-base",  # the v1 script `msys2` keeps its id
    "Oracle.JDK.24": "java",
    "PostgreSQL.PostgreSQL.17": "postgresql",
    "Rustlang.Rustup": "rust",
    "WiXToolset.WiXToolset": "wix",
    "Yaak.app": "yaak",
    "Microsoft.VisualStudioCode": "vscode",
    "ElectronicArts.EADesktop": "ea-app",
    "EpicGames.EpicOnlineServices": "epic-online-services",
    "RiotGames.LeagueOfLegends.PBE": "league-pbe",
    "Ubisoft.Connect": "ubisoft-connect",
    "Logitech.OptionsPlus": "logi-options-plus",
    "TourBox.TourBoxConsole": "tourbox",
    "JanDeDobbeleer.OhMyPosh": "oh-my-posh",
    "Microsoft.WindowsTerminal": "windows-terminal",
    "Microsoft.WSL": "wsl-platform",  # the v1 script `wsl` keeps its id
    "npm:@yaakapp/cli": "yaak-cli",
}


def gh(repo: str, pattern: str, **opts: TomlValue) -> TomlValue:
    return {"use": f"mise:github:{repo}", "asset_pattern": pattern, **opts}


def http(name: str, version: str, url: str, **opts: TomlValue) -> TomlValue:
    return {"use": f"mise:http:{name}", "version": version, "url": url, **opts}


# The 31 winget entries the migrate tables move to mise, minus R and AWS CLI (conda, unverified: kept on winget).
# Value: (tag, source, note). An item id that already exists merges into it and replaces its source at that tag.
MISE: dict[str, tuple[str, TomlValue, str]] = {
    # winget-migrate-dev.md
    "Fastfetch-cli.Fastfetch": ("windows", "mise:fastfetch", ""),
    "ImageMagick.ImageMagick": ("windows", "mise:aqua:ImageMagick/ImageMagick", "portable Q16-HDRI build, not winget's dll installer"),
    "Anthropic.ClaudeCode": ("windows", "mise:claude", "disable Claude's built-in updater: mise owns the version"),
    "Microsoft.DotNet.SDK.8": ("windows", {"use": "mise:dotnet", "version": ["8", "9"]}, "weak lock: version only; set DOTNET_ROOT via mise"),
    "Microsoft.DotNet.SDK.9": ("windows", {"use": "mise:dotnet", "version": ["8", "9"]}, ""),
    "Oracle.JDK.24": ("any", {"use": "mise:java", "version": ["temurin-17", "oracle-24"]}, "oracle-24 replaces winget Oracle.JDK.24"),
    "Rustlang.Rustup": ("windows", "mise:rust", "weak lock: version only, rustup downloads are not checksum-locked"),
    "JanDeDobbeleer.OhMyPosh": ("windows", "mise:oh-my-posh", "raw exe has no themes dir: POSH_THEMES_PATH in bootstrap.ps1 must change"),
    "Google.CloudSDK": ("windows", "mise:gcloud", "weak lock: vfox plugin records URLs only; disable `gcloud components update`"),
    "gerardog.gsudo": ("windows", "mise:gsudo", ""),
    "Neovim.Neovim": ("windows", "mise:aqua:neovim/neovim", "explicit aqua: the registry short name tries vfox first"),
    "Gyan.FFmpeg": ("windows", gh("GyanD/codexffmpeg", "ffmpeg-*-full_build.zip", version="9.1"), "the repo mixes dated git builds with tags: keep a version"),
    "jftuga.less": ("windows", "mise:github:jftuga/less-Windows", ""),
    "MSYS2.MSYS2": ("windows", gh("msys2/msys2-installer", "msys2-base-x86_64-*.tar.xz"), "seed only; the msys2 script expects C:\\msys64"),
    "WiXToolset.WiXToolset": ("windows", gh("wixtoolset/wix3", "wix*-binaries.zip"), "loses the WIX env var and MSBuild targets"),
    "wez.wezterm": ("windows", gh("wezterm/wezterm", "WezTerm-windows-*.zip"), ""),
    "vim.vim": ("windows", gh("vim/vim-win32-installer", "gvim_*_x64.zip"), "loses the Edit with Vim menu entry"),
    "Amazon.SessionManagerPlugin": (
        "windows",
        http(
            "session-manager-plugin",
            "1.2.896.0",
            "https://s3.amazonaws.com/session-manager-downloads/plugin/{{ version }}/windows/SessionManagerPlugin.zip",
        ),
        "the zip nests package.zip holding bin/session-manager-plugin.exe: needs a postinstall unzip",
    ),
    # winget-migrate-apps.md
    "LGUG2Z.komorebi": ("windows", "mise:aqua:LGUG2Z/komorebi", ""),
    "AutoHotkey.AutoHotkey": ("windows", gh("AutoHotkey/AutoHotkey", "AutoHotkey_*.zip"), "binaries are AutoHotkey64.exe; loses the .ahk association"),
    "Audacity.Audacity": ("windows", gh("audacity/audacity", "audacity-win-*-x86_64.7z"), "4.x .7z contents not inspected"),
    "HandBrake.HandBrake": ("windows", gh("HandBrake/HandBrake", "HandBrake-*-x86_64-Win_GUI.zip"), "needs the .NET Desktop Runtime 10 host package"),
    "OBSProject.OBSStudio": ("windows", gh("obsproject/obs-studio", "OBS-Studio-*-Windows-x64.zip"), "loses the virtual camera: re-register per version"),
    "PrismLauncher.PrismLauncher": (
        "windows",
        gh("PrismLauncher/PrismLauncher", "PrismLauncher-Windows-MSVC-*.zip"),
        "shortest match is the plain zip (data in %APPDATA%); disable the in-app updater",
    ),
    "Vial.Vial": ("windows", gh("vial-kb/vial-gui", "Vial-*-portable.zip", bin_path="Vial"), ""),
    "SoftFever.OrcaSlicer": ("windows", gh("OrcaSlicer/OrcaSlicer", "OrcaSlicer_Windows_V*_x64_portable.zip"), "WebView2 and VC++ redist stay host-side"),
    "SumatraPDF.SumatraPDF": (
        "windows",
        http("sumatrapdf", "3.6.1", "https://www.sumatrapdfreader.org/dl/rel/{{ version }}/SumatraPDF-{{ version }}-64.zip"),
        "",
    ),
    "CrystalDewWorld.CrystalDiskInfo": (
        "windows",
        http(
            "crystaldiskinfo",
            "9.9.5",
            "https://sourceforge.net/projects/crystaldiskinfo/files/{{ version }}/CrystalDiskInfo{{ version | replace(from='.', to='_') }}.zip/download",
            format="zip",
        ),
        "",
    ),
    "KDE.Krita": ("windows", http("krita", "5.3.4.1", "https://download.kde.org/stable/krita/{{ version }}/krita-x64-{{ version }}.zip"), ""),
}

# The "unified core" (design.md, repo-how A4) plus one-word lines from linux/bootstrap.sh and termux/bootstrap.sh.
# An `any` here replaces the `windows` line it equals. New items name their group.
CROSS_OS: dict[str, dict[str, TomlValue]] = {
    "git": {"debian": "apt:git", "termux": "pkg:git"},
    "ripgrep": {"termux": "pkg:ripgrep"},
    "fd": {"termux": "pkg:fd"},
    "fzf": {"termux": "pkg:fzf"},
    "bat": {"termux": "pkg:bat"},
    "jq": {"termux": "pkg:jq"},
    "zoxide": {"termux": "pkg:zoxide"},
    "delta": {"termux": "pkg:git-delta"},
    "gh": {"termux": "pkg:gh"},
    "less": {"debian": "apt:less", "termux": "pkg:less"},
    "neovim": {"any": "mise:aqua:neovim/neovim", "termux": "pkg:neovim"},
    "rust": {"any": "mise:rust"},
    "go": {"termux": "pkg:golang"},
    "node": {"termux": "pkg:nodejs-lts"},
    "uv": {"termux": "pkg:uv"},
    "claude-code": {"any": "mise:claude"},
    "gnupg": {"debian": "apt:gpg"},
    "zsh": {"group": "shell", "debian": "apt:zsh", "termux": "pkg:zsh"},
    "tmux": {"group": "shell", "debian": "apt:tmux", "termux": "pkg:tmux"},
}


@dataclass
class Item:
    group: str
    where: dict[str, TomlValue]
    notes: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class Outcome:
    entry: str  # "winget:Git.Git"
    verdict: str  # mapped | merged | dropped
    target: str  # item id, or what absorbed it
    rule: str


def item_id(native: str) -> str:
    if native in IDS:
        return IDS[native]
    return native.split(":", 1)[-1].rsplit("/", 1)[-1].rsplit(".", 1)[-1].lower()


def buckets(winget: set[str]) -> tuple[dict[str, str], list[str]]:
    """Each v1 winget id's bucket from the migrate tables, and the table rows v1 no longer has."""
    found: dict[str, list[str]] = {}
    for table in TABLES:
        for line in table.read_text(encoding="utf-8").splitlines():
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) >= 4 and "." in cells[0] and " " not in cells[0] and cells[2][:1].isupper():
                found.setdefault(cells[0], []).append(cells[2].split()[0])
    missing = sorted(winget - set(found))
    doubled = sorted(k for k, v in found.items() if len(v) > 1)
    if missing or doubled:
        raise SystemExit(f"migrate tables: no bucket for {missing}, two buckets for {doubled}")
    return {k: v[0] for k, v in found.items()}, sorted(set(found) - winget)


def ps_literal(v: Any) -> str:
    if isinstance(v, list):
        return "@(" + ", ".join(ps_literal(x) for x in v) + ")"
    return "'" + str(v).replace("'", "''") + "'"


def port_script(name: str, inputs: dict[str, Any]) -> None:
    """v1 scripts read $env:WINSTATE_INPUTS; ireru passes nothing, so the inputs become a literal in the script."""
    src, dst = V1 / "scripts" / name, ENV / "scripts" / name
    dst.mkdir(parents=True, exist_ok=True)
    literal = "[pscustomobject]@{ " + "; ".join(f"{k} = {ps_literal(v)}" for k, v in inputs.items()) + " }"
    for f in ("test.ps1", "run.ps1"):
        text = (src / f).read_text(encoding="utf-8")
        if inputs:
            text = text.replace("$env:WINSTATE_INPUTS | ConvertFrom-Json", literal)
        if "WINSTATE_INPUTS" in text:
            raise SystemExit(f"{src / f}: WINSTATE_INPUTS left after the port")
        (dst / f).write_text(text, encoding="utf-8", newline="\n")


def convert() -> tuple[dict[str, str], dict[str, Item], list[Outcome], list[str]]:
    files = {f.stem: tomllib.loads(f.read_text(encoding="utf-8")) for f in sorted((V1 / "catalog").glob("*.toml"))}
    groups = {g: doc["group"][g]["description"] for g, doc in files.items()}
    winget = {n: (g, e) for g, doc in files.items() for n, e in doc.get("winget", {}).items()}
    bucket, stale_rows = buckets(set(winget))
    items: dict[str, Item] = {}
    out: list[Outcome] = []

    def add(iid: str, group: str, tag: str, source: TomlValue, note: str, entry: str, rule: str) -> None:
        if iid in items:
            raise SystemExit(f"{entry}: item id {iid} is taken")
        items[iid] = Item(group, {tag: source}, [note] if note else [])
        out.append(Outcome(entry, "mapped", iid, rule))

    for g, doc in files.items():
        for name, e in doc.get("mise", {}).items():
            version = e.get("version")
            add(item_id(name), g, "any", {"use": f"mise:{name}", "version": version} if version else f"mise:{name}",
                e.get("note", ""), f"mise:{name}", "mise")
        for name, e in doc.get("psgallery", {}).items():
            src: dict[str, TomlValue] = {"use": f"psgallery:{name}"}
            if "version" in e:
                src["version"] = e["version"]
            if e.get("prerelease"):
                src["prerelease"] = True
            review = "review: stale" if name in ("Terminal-Icons", "PSReadLine") else ""
            note = "; ".join(n for n in (e.get("note", ""), review) if n)
            add(name.lower(), g, "windows", src if len(src) > 1 else src["use"], note, f"psgallery:{name}", "psgallery")
        for name, e in doc.get("script", {}).items():
            port_script(name, e.get("inputs", {}))
            note = "likely redundant now (design.md)" if name == "mise-shims-path" else e.get("note", "")
            add(name, g, "windows", f"script:{name}", note, f"script:{name}", "script")
        appx = list(doc.get("appx", {}))
        if appx:
            (ENV / "scripts" / "debloat-appx").mkdir(parents=True, exist_ok=True)
            (ENV / "scripts" / "debloat-appx" / "patterns.txt").write_text("\n".join(appx) + "\n", encoding="utf-8", newline="\n")
            add("debloat-appx", g, "windows", "script:debloat-appx",
                f"{len(appx)} AppX patterns in scripts/debloat-appx/patterns.txt; needs an elevated shell; not undoable",
                f"appx:{appx[0]}", "appx")
            out.extend(Outcome(f"appx:{p}", "merged", "debloat-appx", "appx") for p in appx[1:])

    for name, (g, e) in winget.items():
        b, entry, iid, note = bucket[name], f"winget:{name}", item_id(name), e.get("note", "")
        if e.get("state") == "absent":
            twin = next(r.removeprefix("mise:") for r in e["requires"] if r.startswith("mise:"))
            out.append(Outcome(entry, "merged", item_id(twin), "twin (removal at M4)"))
        elif name == "jdx.mise":
            out.append(Outcome(entry, "merged", "stage0 (env/ireru.toml [bootstrap] mise)", "stage0"))
        elif b == "DROP":
            out.append(Outcome(entry, "dropped", "Git for Windows ships it", "drop"))
        elif name in MISE:
            tag, source, mnote = MISE[name]
            if iid in items:
                items[iid].where[tag] = source
                if mnote:
                    items[iid].notes.append(mnote)
                out.append(Outcome(entry, "merged", iid, "winget->mise"))
            else:
                add(iid, g, tag, source, "; ".join(n for n in (note, mnote) if n), entry, "winget->mise")
        elif b == "SELF-UPDATING":
            add(iid, g, "windows", {"use": entry, "lock": "ignore"}, note, entry, "self-updating")
        elif b == "MISE-CONDA":
            add(iid, g, "windows", entry, "; ".join(n for n in (note, "conda candidate, unverified at runtime") if n), entry, "conda->winget")
        elif b in ("STAY-SYSTEM", "NO-IMMUTABLE-SOURCE"):
            add(iid, g, "windows", entry, note, entry, "stay-host")
        elif b == "UNSURE":
            add(iid, g, "windows", entry, "; ".join(n for n in (note, "unsure: stays on winget until decided") if n), entry, "unsure")
        else:
            raise SystemExit(f"{entry}: bucket {b} has no rule")

    for iid, keys in CROSS_OS.items():
        if iid not in items and "group" not in keys:
            raise SystemExit(f"CROSS_OS: {iid} is not an item; a new one needs a group")
        item = items.setdefault(iid, Item(str(keys.get("group", "")), {}))
        for tag, source in keys.items():
            if tag == "group":
                continue
            if tag == "any" and item.where.get("windows") == source:
                del item.where["windows"]
            item.where[tag] = source
    return groups, items, out, stale_rows


def write_catalog(groups: dict[str, str], items: dict[str, Item]) -> None:
    (ENV / "catalog").mkdir(parents=True, exist_ok=True)
    for g, description in groups.items():
        doc: dict[tuple[str, ...], dict[str, TomlValue]] = {(): {"description": description}}
        for iid, item in items.items():
            if item.group == g:
                doc[(iid,)] = {**item.where, **({"note": "; ".join(item.notes)} if item.notes else {})}
        header = (
            f"Converted from windows/winstate/data/catalog/{g}.toml by tools/ireru/migrate/from-winstate.py (design.md M1).\n"
            "Hand-maintained from here: edit this file, not v1."
        )
        (ENV / "catalog" / f"{g}.toml").write_text(dumps(doc, header=header), encoding="utf-8", newline="\n")


def main() -> None:
    groups, items, outcomes, stale_rows = convert()
    write_catalog(groups, items)
    for o in sorted(outcomes, key=lambda o: (o.verdict, o.rule, o.entry.casefold())):
        print(f"{o.verdict:8} {o.rule:22} {o.entry:52} -> {o.target}")
    print()
    print(f"v1 entries: {len(outcomes)}  ({dict(Counter(o.entry.split(':', 1)[0] for o in outcomes))})")
    print(f"by rule: {dict(Counter((o.rule, o.verdict) for o in outcomes))}")
    print(f"items out: {len(items)} in {len(groups)} group files (+ env/catalog/dotfiles.toml, hand-kept)")
    print(f"migrate-table rows v1 no longer has: {stale_rows}")


if __name__ == "__main__":
    if not V1.is_dir():
        raise SystemExit(f"{V1} not found")
    main()
