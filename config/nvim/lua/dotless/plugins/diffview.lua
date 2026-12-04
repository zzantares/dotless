-- The keys the other review tools use. h/k/j/l are colemak-dh, as in
-- mini.files; `s`, `q` and `r` are what diffnav and nitpick's pane answer to,
-- and `s` also keeps a review off `toggle_stage_entry` - staging is `-`.
-- Appended to diffview's own list rather than merged into it: setup() merges
-- user keymaps by list index, and the panel binds them in order, so a default
-- `h` further down the list would otherwise win.
local function review_keys(defaults, actions)
	local maps = vim.deepcopy(defaults)

	vim.list_extend(maps, {
		{ "n", "h", actions.prev_entry, { desc = "Previous file entry" } },
		{ "n", "k", actions.next_entry, { desc = "Next file entry" } },
		{ "n", "j", actions.close_fold, { desc = "Collapse fold" } },
		{ "n", "l", actions.select_entry, { desc = "Open the diff for the entry" } },
		{ "n", "s", actions.cycle_layout, { desc = "Side by side, or not" } },
		{ "n", "r", actions.refresh_files, { desc = "Re-read the files" } },
		-- `actions.close' from a panel closes the panel alone, leaving diff
		-- windows nothing quits: `q` ends the review, as it does in diffnav.
		{ "n", "q", "<Cmd>DiffviewClose<CR>", { desc = "Close the review" } },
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
					file_panel = review_keys(defaults.file_panel, actions),
					file_history_panel = review_keys(defaults.file_history_panel, actions),
				},
			}
		end,
	},
}
