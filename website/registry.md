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

```sh
doom login https://packages.example.com
doom publish --check
doom publish
```

A published version never changes. `doom yank` keeps new packages from
choosing it, and those that already use it keep working.

## Run a registry

The registry is a single program without a database, and it is written in
DOOM. It keeps everything in one directory and has pages for people as well as
an API. [How to run it](../registry/README.md)

There is no public registry yet.
