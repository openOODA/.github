# <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/avatar.png" width="36" align="top"> openOODA

Capability-secured computing stack built in native `.oo` with zero ambient authority and single-cycle 64-bit hardware/software capabilities (`CapReg64`).

- **Website**: [https://openooda.org](https://openooda.org)
- **Security Challenge**: [openooda.org/challenge](https://openooda.org/challenge) ([`openOODA/challenge`](https://github.com/openOODA/challenge) · [`openOODA/judge`](https://github.com/openOODA/judge) · [`openOODA/fixer`](https://github.com/openOODA/fixer))
- **Binary & ISO Release Hub**: [`openOODA/install@hub`](https://github.com/openOODA/install/releases/tag/hub)
- **Package Registry**: [`openOODA/catalog`](https://github.com/openOODA/catalog)
- **Brand & Icon Gallery**: [`openOODA/.github/brand`](https://github.com/openOODA/.github/tree/master/brand)

## Quick Install

```sh
curl -fsSL https://openooda.org/install.sh | bash
```

Manage layers and packages with `ooda-package`:

```sh
ooda-package install ooda-standard  # standard library + solver
ooda-package install ooda-compiler  # native .oo compiler
ooda-package install ooda-verify    # 8-hat verifier (quorum_mask=255)
```

## Root Repositories (`@openOODA`)

| Repository | Role |
| :--- | :--- |
| [`openOODA`](https://github.com/openOODA/openOODA) | Governance charter (`AGENTS.md`), roadmap, public issues hub, and the 8 Quick Cards (`cards/`) |
| [`install`](https://github.com/openOODA/install) | Universal bootstrap installer, bootable Live ISO (`ooda-os-x86_64.iso`), Buildbox, and binary release hub |
| [`catalog`](https://github.com/openOODA/catalog) | Signed 5-org package registry queried by `ooda-package` |
| [`website`](https://github.com/openOODA/website) | Static source for [https://openooda.org](https://openooda.org) (`docs/`) |
| [`challenge`](https://github.com/openOODA/challenge) | Rules, tracks, schemas, fixtures, and challenger instructions for the openOODA capability security challenge |
| [`judge`](https://github.com/openOODA/judge) | Public deterministic judge that replays challenge findings in a throwaway KVM guest and posts verdicts |
| [`fixer`](https://github.com/openOODA/fixer) | Public instructions and automation for agents fixing judge-verified challenge findings |
| [`.github`](https://github.com/openOODA/.github) | Organization profile, brand icon gallery (`brand/`), and GitHub Linguist grammar (`linguist/`) |

## 5-Organization Ecosystem

| Icon | Organization&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | Repos | Packages | Scope |
| :---: | :--- | :---: | :---: | :--- |
| <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/option-b/openOODA.png" width="28"> | [`@openOODA`](https://github.com/openOODA) | `8` | `7` | Governance charter, website, installer, release hub, signed catalog, and security challenge |
| <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/option-b/openOODA-core.png" width="28"> | [`@openOODA-core`](https://github.com/openOODA-core) | `12` | `11` | Language, compiler, runtime, standard library, toolchain, VCS, and UI SDK |
| <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/option-b/openOODA-system.png" width="28"> | [`@openOODA-system`](https://github.com/openOODA-system) | `30` | `29` | Bootloader, microkernel, drivers, system daemons, desktop shell, and CLI suites |
| <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/option-b/openOODA-apps.png" width="28"> | [`@openOODA-apps`](https://github.com/openOODA-apps) | `20` | `19` | Portal-sandboxed desktop, web, office, media, and studio apps |
| <img src="https://raw.githubusercontent.com/openOODA/.github/master/brand/option-b/openOODA-games.png" width="28"> | [`@openOODA-games`](https://github.com/openOODA-games) | `10` | `9` | Deterministic 2D/3D game engine (`ooda-engine`) and native games & emulation |

## License, Security & Public Hub

- **Public Issues**: [github.com/openOODA/openOODA/issues](https://github.com/openOODA/openOODA/issues)
- **Public Discussions**: [github.com/openOODA/openOODA/discussions](https://github.com/openOODA/openOODA/discussions)
- **Private Security Advisories**: [github.com/openOODA/openOODA/security/advisories/new](https://github.com/openOODA/openOODA/security/advisories/new)
