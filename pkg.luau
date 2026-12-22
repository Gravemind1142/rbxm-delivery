-- This repository's own tooling, not a package (pull/pkg.luau is the one projects depend on).
-- Lute's batteries, for rbxm-publish and the .lute/ tasks. Keep `rev` on the Lute pinned in
-- foreman.toml, and the @batteries path in .luaurc on the same version.
return {
	package = {
		dev_dependencies = {
			batteries = {
				sourceKind = "github",
				source = "https://github.com/luau-lang/lute",
				rev = "v1.0.1-nightly.20261120",
				target = "batteries",
			},
		},
	},
}
