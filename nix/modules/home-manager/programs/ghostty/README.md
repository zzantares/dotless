# ghostty

Leader is `C-t`, the same as WezTerm. Sequences never time out. A nested tmux
keeps `C-b`.

| key | action | tmux / WezTerm |
|-----|--------|----------------|
| `C-t C-t` | literal `C-t` to the program | `send-prefix` |
| `C-t v` / `C-t %` | split right | same |
| `C-t s` / `C-t "` | split down | same |
| `C-t h/j/k/l` | focus split up/left/down/right | same (Colemak-DH) |
| `C-t o` | next split | same |
| `C-t z` | zoom split | same |
| `C-t x` | close split | same |
| `C-t =` | equalize splits | - |
| `C-t r` | resize mode, then `hjkl` | same |
| `C-t c` | new tab | `new-window` |
| `C-t n` / `C-t p` | next / previous tab | same |
| `C-t 1`…`9` | tab by number | same |
| `C-t t` / `C-t b` | rightmost tab | last-window (no MRU in ghostty) |
| `C-t T` / `C-t B` | tab overview | the `t` picker |
| `C-t ,` | rename tab | same |
| `C-t &` | close tab | same |
| `C-t N` | new window | - |
| `C-t (` / `C-t )` | previous / next window | previous / next workspace |
| `C-t [` | scrollback to a file, opened | copy mode |
| `C-t ]` | paste | same |
| `C-t /` | search | `/` in copy mode |

Resize mode has no indicator, so any key outside it exits.

Ghostty has no sessions: closing the last window kills every shell in it. For
work that must outlive the window, run tmux (`t`) or WezTerm inside it.
