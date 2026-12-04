-- JetBrains' IntelliJ-based Kotlin server, not the community
-- `kotlin_language_server' nvim-lspconfig ships. Defined in full here because
-- lspconfig has no entry for it.
--
-- `kotlin-lsp' comes from `toolchains.kotlin'; a bare name on purpose, so the
-- profile's version wins over a pinned store path.
return {
	cmd = { "kotlin-lsp" },
	filetypes = { "kotlin" },
	root_markers = {
		"settings.gradle.kts",
		"settings.gradle",
		"build.gradle.kts",
		"build.gradle",
		"pom.xml",
		".git",
	},
}
