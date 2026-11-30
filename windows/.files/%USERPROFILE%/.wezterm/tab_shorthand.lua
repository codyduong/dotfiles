-- Display-only shorthand for tab titles, loaded by ~/.wezterm.lua with require("tab_shorthand").
--
-- No standard list of "shortenings native readers know" exists, so this one is curated. An entry earns its place
-- when a reader knows it without thinking, it reads one way only, and it saves at least two cells. An unfamiliar
-- abbreviation costs more than the cells it saves.
return {
	-- Replaced anywhere, longest first, so "<=>" becomes ⇔ rather than "<" and ⇒. Each result is one glyph MesloLGS
	-- draws in one cell. The long arrows (⟺ ⟹ ⟸) are not in Meslo or JetBrains Mono: wezterm falls back to Segoe UI
	-- Symbol, 1.3 cells wide in a 1-cell slot, so long forms map to the short glyphs. Ligatures would save nothing:
	-- Meslo has none, and a monospace ligature keeps one cell per character.
	symbols = {
		{ "<==>", "⇔" },
		{ "<-->", "↔" },
		{ "<=>", "⇔" },
		{ "<->", "↔" },
		{ "==>", "⇒" },
		{ "-->", "→" },
		{ "<--", "←" },
		{ "...", "…" },
		{ "->", "→" },
		{ "=>", "⇒" },
		{ "<-", "←" },
		{ "<=", "≤" },
		{ ">=", "≥" },
		{ "!=", "≠" },
	},

	-- Whole words only (after a space or "(", before a space or punctuation), so paths and identifiers keep their
	-- spelling. Lowercase here; a capitalised first letter matches too. Plurals are their own entries.
	words = {
		-- everyday English
		{ "and", "&" },
		{ "with", "w/" },
		{ "without", "w/o" },
		{ "because", "b/c" },
		{ "then", "→" },
		{ "versus", "vs" },
		{ "approximately", "~" },
		{ "information", "info" },
		{ "maximum", "max" },
		{ "minimum", "min" },
		{ "average", "avg" },
		{ "message", "msg" },
		{ "messages", "msgs" },
		{ "previous", "prev" },
		{ "reference", "ref" },
		{ "references", "refs" },
		{ "temporary", "temp" },

		-- software
		{ "pull request", "PR" },
		{ "pull requests", "PRs" },
		{ "continuous integration", "CI" },
		{ "repository", "repo" },
		{ "repositories", "repos" },
		{ "configuration", "config" },
		{ "configurations", "configs" },
		{ "directory", "dir" },
		{ "directories", "dirs" },
		{ "documentation", "docs" },
		{ "dependency", "dep" },
		{ "dependencies", "deps" },
		{ "environment", "env" },
		{ "environments", "envs" },
		{ "implementation", "impl" },
		{ "application", "app" },
		{ "applications", "apps" },
		{ "authentication", "auth" },
		{ "administrator", "admin" },
		{ "development", "dev" },
		{ "production", "prod" },
		{ "specification", "spec" },
		{ "performance", "perf" },
		{ "database", "DB" },
		{ "package", "pkg" },
		{ "packages", "pkgs" },
		{ "library", "lib" },
		{ "libraries", "libs" },
		{ "argument", "arg" },
		{ "arguments", "args" },
		{ "parameter", "param" },
		{ "parameters", "params" },
		{ "initialization", "init" },
		{ "synchronization", "sync" },
		{ "asynchronous", "async" },
		{ "regular expression", "regex" },
		{ "internationalization", "i18n" },
		{ "localization", "l10n" },
		{ "accessibility", "a11y" },
		{ "kubernetes", "k8s" },
	},
}
