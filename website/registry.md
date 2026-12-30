---
title: Packages and the registry
description: Add, publish, and host DOOM packages.
path: /packages
order: 9
---

# Packages

```sh
doom init app && cd app
doom add json
doom run
```

Packages come from a registry, a Git repository, or a directory. `doom.lock`
pins the exact version and a checksum of all files, so everyone builds the same
program, and a changed archive is an error.

## Publish

Create an account at [doompkg.org](https://doompkg.org), then:

```sh
doom login
doom publish --check
doom publish
```

`doom login` opens a page where you allow your computer to publish. Builds on
GitHub and GitLab can publish without a stored secret, see
[the guide](https://doompkg.org/publish#builds).

A published version never changes. `doom yank` keeps new packages from
choosing it, and those that already use it keep working. Invite others to a
package as maintainers or owners on its page.

## Run your own registry

The [registry server](https://github.com/doomlang/registry-server) is one
small program, written in DOOM, with a PostgreSQL database. Its
[website](https://github.com/doomlang/registry-ui) is open source, too.
`doom login URL` chooses it. For a few packages, `DOOM_REGISTRY` can also be a
directory.
