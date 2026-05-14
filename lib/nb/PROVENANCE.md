# nb (Nota Bene) — vendored copy

Vendored from the dreamsequence clone of the upstream `nb` library:

- **Upstream:** https://github.com/sixolet/nb
- **Author:** Emilie Eisner (sixolet) and contributors
- **License:** MIT (per upstream repository)
- **Path of vendored origin:** `library/clones/dreamsequence/lib/nb/`
  (which itself is a git submodule of the upstream nb repo)
- **Files vendored verbatim:**
  - `lib/nb.lua`
  - `lib/player.lua`
  - `README.md`

We vendor (rather than submodule) so that the crocus repo remains fully
self-contained and portable per the project's strict in-repo rule.

If the upstream nb library is updated and we want to re-sync, copy the latest
`lib/nb/lib/*.lua` from a fresh dreamsequence clone (or the upstream nb repo
directly) into this directory. No path adjustments are needed: `nb.lua` uses
`debug.getinfo + _path.code` to compute its own directory at runtime, so it
works wherever it lives under norns's `code/` tree.

See SOURCES.md (repo root) entries for nb and dreamsequence for full
attribution.
