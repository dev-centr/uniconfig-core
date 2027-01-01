# uniconfig-core — agent notes

- Library only: config tree, codecs, JSON Schema subset, catalog index API, profile resolver, file registry, key lifecycle overlay.
- Vocabulary catalogs ship with **apps**; register via `registerCatalogSource`. User index: `catalog-index.sdl` beside `registry.sdl`.
- A profile's `schema` is current vocabulary. Its `lifecycle` file catalogs hidden, deprecated, and expired keys with stage and support window (`since` / `until`). Do not drop expired rows.
- Bundled profiles (fallback pack) ship with ConfigUI, not this package.
- Do not commit secrets. User registry lives under `%LOCALAPPDATA%\UniConfig\` (or `$XDG_CONFIG_HOME/uniconfig/`).
