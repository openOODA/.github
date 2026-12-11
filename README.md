# `openOODA/.github` · [CLI]

Organization profile, brand icon gallery, GitHub Linguist grammar, and `oogithub` metadata verifier for `@openOODA`.

## Scope & Boundary
- **OWNS**: Org [`profile/README.md`](profile/README.md), [`brand/`](brand/) icons, `linguist/` grammar, and `oogithub` verifier
- **DELEGATES**: `ooda-standard`
- **BOUNDARY**: `standalone-binary` (`oogithub` verifies org profile, brand assets, and Linguist rules fail-closed)

## Quickstart
```sh
./bin/oogithub check .
./bin/oogithub status .
./bin/oogithub about
```

## Verify, Targets & Security
```sh
make verify && make build && make test
```
- **Targets**: `none` (`pure .oo` host verifier; `linguist/` checked via `make linguist`)
- **Caps (`CapReg64`)**: `FsRead,Env`
- **Purity**: `pure .oo` (`x86_64-openooda`)
- **Manifest**: [`ooda.pkg`](ooda.pkg) · **Docs**: [`AGENTS.md`](AGENTS.md)
- **Links**: [openooda.org](https://openooda.org) · [Issues](https://github.com/openOODA/openOODA/issues) · [LICENSE](LICENSE)
