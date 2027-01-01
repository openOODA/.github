# .github (openOODA) — Organization Profile & Governance Metadata

Canonical organization-profile host of the openOODA capability-secured computing stack
(zero ambient authority, single-cycle 64-bit `CapReg64` hardware/software
capabilities). This repository is the public face of [`@openOODA`](https://github.com/openOODA):
it holds the org profile page (`profile/README.md`), the 5-organization brand icon
gallery (`brand/`), the GitHub Linguist package (`linguist/`), and a native `.oo`
self-verification surface (`bin/oogithub`) that proves every metadata invariant without stubs.

## Repo Root (12 Entries)

`AGENTS.md` `README.md` `LICENSE` `Makefile` `ooda.pkg` `anchor.oo` `cli/` `core/` `tests/`
= the canonical 8-entry product blueprint **plus** `profile/` (org profile page),
`brand/` (icon gallery), `linguist/` (grammar + samples + `validate.oo` gate).

## Metadata Surfaces

- `profile/README.md` — public org profile: Root repos and 5-org table with exact
  repo and package counts.
- `brand/` — org avatar (`avatar.png`/`avatar.svg`) + `option-{a,b,c}/` icon sets:
  all 5 canonical organizations (`@openOODA` Umbrella + `@openOODA-core` + `@openOODA-system` + `@openOODA-apps` + `@openOODA-games`) in `1024×1024` PNG and SVG.
- `linguist/` — `languages.yml` OODA entry, `heuristics.yml` disambiguation rules,
  `grammars/oo.tmLanguage.json` TextMate grammar, `.gitattributes` mapping, and 9
  compilable samples (`samples/OODA/`); `make -C linguist check` runs `validate.oo`.
  `verify_contracts.oo` carries the check-time `verify`/`assert_eq!` surface — a
  check-only leaf never linked into binaries.
- `tests/` — lean 2-file suite over the linguist samples AND the metadata checkers.

## The Exact Consolidated 5-Organization Ecosystem (70 Repos)

| Organization | Repos | Members |
| :--- | :---: | :--- |
| **`@openOODA`** | `5` | `openOODA`, `catalog`, `install`, `website`, `.github` |
| **`@openOODA-core`** | `17` | `ooda`, `ooda-bridge`, `ooda-compiler`, `ooda-database`, `ooda-engine`, `ooda-inference`, `ooda-knowledge`, `ooda-language`, `ooda-ore`, `ooda-package`, `ooda-runtime`, `ooda-sign`, `ooda-standard`, `ooda-torch`, `ooda-verify`, `ooda-version`, `.github` |
*(Capped to <=36 lines; see repo docs and git history for full details.)*
Git: Commit & push to the configured `origin` remote (public mirror on GitHub; private primary configured locally).

- **Local Agent Build & Audit Cap (Mistral Vibe)**: Use **3 concurrent Mistral M5 Flash (`mistral-5-0-flash`) agents** to build/implement across disjoint repos (hard cap: max 3 builders concurrently to protect workstation CPU/RAM) and **1 Mistral M5 Nano (`mistral-5-0-nano`) agent** (read-only) to independently test, audit everything, and provide concrete feedback for improvements.
