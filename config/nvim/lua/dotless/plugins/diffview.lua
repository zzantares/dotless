-- Colemak-dh, as in mini.files: h/k are up/down and j/l are out/in. Appended
-- to diffview's own list rather than merged into it: setup() merges user
-- keymaps by list index, and the panel sets them in order, so a default `h`
-- further down the list would otherwise win.
local function colemak(defaults, actions)
	local maps = vim.deepcopy(defaults)

	vim.list_extend(maps, {
		{ "n", "h", actions.prev_entry, { desc = "Previous file entry" } },
		{ "n", "k", actions.next_entry, { desc = "Next file entry" } },
		{ "n", "j", actions.close_fold, { desc = "Collapse fold" } },
		{ "n", "l", actions.select_entry, { desc = "Open the diff for the entry" } },
	})

	return maps
end

return {
	{
		-- The review UI for a forge octo cannot talk to - Gitea, Forgejo,
		-- Codeberg: a file panel over the PR's three-dot range, on the real
		-- files of the worktree. `pr-review` (pkgs.pr-tools) opens it.
		"sindrets/diffview.nvim",
		cmd = { "DiffviewOpen", "DiffviewFileHistory", "DiffviewClose" },
		dependencies = { "nvim-lua/plenary.nvim" },
		opts = function()
			local actions = require("diffview.actions")
			local defaults = require("diffview.config").defaults.keymaps

			return {
				keymaps = {
					file_panel = colemak(defaults.file_panel, actions),
					file_history_panel = colemak(defaults.file_history_panel, actions),
				},
			}
		end,
	},
}
