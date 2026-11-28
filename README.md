# bakers-coder

[![test](https://github.com/bakers-build/bakers-coder/actions/workflows/test.yml/badge.svg?branch=next)](https://github.com/bakers-build/bakers-coder/actions/workflows/test.yml)
[![image](https://github.com/bakers-build/bakers-coder/actions/workflows/image.yml/badge.svg?branch=next)](https://github.com/bakers-build/bakers-coder/actions/workflows/image.yml)

Ready-made [Coder](https://coder.com) workspaces for [bakers.build](https://bakers.build): start a
workspace and get a machine that runs bakers conductors, with the agents, git and your projects
already signed in and set up.

## Workspaces

| Workspace | What you get |
| --- | --- |
| [bakers-coder-ddev](bakers-coder-ddev/README.md) | bakers conductors, Claude Code, Codex, `gh`, `glab` and DDEV with its own Docker daemon, for PHP and Drupal projects |

Each workspace is one folder with a Coder template (`template/`) and its image (`image/`).

## Quick start

You need a Coder deployment whose Docker host is amd64 and has the
[Sysbox](https://github.com/nestybox/sysbox) runtime.

```sh
git clone --branch main https://github.com/bakers-build/bakers-coder.git
coder templates push bakers-coder-ddev --directory bakers-coder/bakers-coder-ddev/template
```

Then create a workspace from the template. The image is public and the template pins it by
digest, so there is nothing to build and no registry login.

## Secrets

A workspace takes its tokens one of two ways:

- **From Vault.** You pass a Vault Agent template as a workspace parameter. The box logs in to
  Vault as its owner, renders the template into `~/.bakers/.bakers.env` and keeps it current.
  The template holds paths, never secrets, and the workspace knows no Vault path of its own.
- **From parameters**, when you have no Vault: paste the tokens when you create the workspace.

Details: [bakers-coder-ddev › Secrets](bakers-coder-ddev/README.md#secrets).

## Branches and image tags

| Branch | Role | Image tags |
| --- | --- | --- |
| `next` | where changes land; the default branch | `:next` |
| `main` | stable | `:main`, `:latest` |

A pull request goes into `next`. `main` only takes a pull request from `next`. A tag `v<version>`
pushes the image as `:v<version>`.

## Tests

```sh
bash bakers-coder-ddev/template/tests/run.sh
```

Needs bash, git, node, jq, python3 and terraform (or Docker).
