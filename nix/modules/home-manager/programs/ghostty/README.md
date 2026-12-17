# ghostty

Leader is `C-g`, the same as WezTerm. Sequences never time out. `C-t` is left
alone for tmux and herdr, which answer to it in every terminal.

| key | action | tmux / WezTerm |
|-----|--------|----------------|
| `C-g C-g` | literal `C-g` to the program | `send-prefix` |
| `C-g v` / `C-g %` | split right | same |
| `C-g s` / `C-g "` | split down | same |
| `C-g h/j/k/l` | focus split up/left/down/right | same (Colemak-DH) |
| `C-g o` | next split | same |
| `C-g z` | zoom split | same |
| `C-g x` | close split | same |
| `C-g =` | equalize splits | - |
| `C-g r` | resize mode, then `hjkl` | same |
| `C-g c` | new tab | `new-window` |
| `C-g n` / `C-g p` | next / previous tab | same |
| `C-g 1`…`9` | tab by number | same |
| `C-g t` / `C-g b` | rightmost tab | last-window (no MRU in ghostty) |
| `C-g T` / `C-g B` | tab overview | the `t` picker |
| `C-g ,` | rename tab | same |
| `C-g &` | close tab | same |
| `C-g N` | new window | - |
| `C-g (` / `C-g )` | previous / next window | previous / next workspace |
| `C-g [` | scrollback to a file, opened | copy mode |
| `C-g ]` | paste | same |
| `C-g /` | search | `/` in copy mode |

Resize mode has no indicator, so any key outside it exits.

Ghostty has no sessions: closing the last window kills every shell in it. For
work that must outlive the window, run herdr or tmux inside it - both keep
`C-t`, so the two layers never answer the same key.
