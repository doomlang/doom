# Maintaining DOOM

For people with write access to the repository: how to review, release, and
publish the standard library.

- [Reviewing](#reviewing)
- [Releasing the compiler](#releasing-the-compiler)
- [Releasing the standard library](#releasing-the-standard-library)
- [Security reports](#security-reports)
- [Repository settings](#repository-settings)

## Reviewing

- CI has to pass. It runs on Linux, macOS, Windows, and WebAssembly.
- Workflows of people who contribute for the first time wait until you approve
  them. Look at changes in `.github` and `tools` before you do.
- `bootstrap/doom.c` cannot be reviewed by reading. If a pull request changes it,
  create it yourself from the reviewed sources: take the `bootstrap` directory from
  `main`, run `sh tools/bootstrap.sh` and `sh tools/update-seed.sh`, and compare the
  result with the one in the pull request.
- Pull requests are squashed. The title becomes the commit, so correct it if it
  does not have the form `fix: describe the change`.
- Changes to the language need a change of the [specification](spec.md).

Dependabot opens pull requests for new versions of the GitHub Actions and of the
npm packages of the VS Code extension. For the actions, a passing CI is enough. CI
does not build the extension, so package it and open a `.dm` file in VS Code before
you merge those.

## Releasing the compiler

The version number of the compiler is in three places, and `std` follows it.

1. Make sure that CI passes on `main`.
2. Set the new version in `compiler/options.dm` and
   `editors/vscode/package.json`. For a new minor version such as 0.4.0, also set
   the version in the first lines of `docs/spec.md` and `docs/status.md`, and
   `version = "0.4.0"` and `doom = ">=0.4.0 <0.5"` in `packages/std/doom.toml`.
3. In `CHANGELOG.md`, rename "Unreleased" to the version with the date, and start
   a new empty "Unreleased".
4. Update the bootstrap copy, because it contains the version:

   ```sh
   sh tools/bootstrap.sh
   sh tools/update-seed.sh
   ```

5. Merge that, and tag the commit on `main`:

   ```sh
   git switch main && git pull
   git tag v0.4.0
   git push origin v0.4.0
   ```

6. The workflow `release` builds and tests archives for all systems, and attaches
   them to a draft. It stops if the tag and the version do not match.
7. Open the draft under [Releases](https://github.com/doomlang/doom/releases),
   replace the text with the part of the changelog, and publish it. From then on
   the installers use it.
8. For a new minor version, release `std` as well.

To try the archives without a release, start the workflow by hand under *Actions >
release > Run workflow*, or build one for your own system with
`sh tools/package.sh`.

If a release is broken, do not replace its files. Publish a new patch version.

## Releasing the standard library

Every compiler contains a copy of `std`. The same files are also the package
[`std`](https://doompkg.org/packages/std) on doompkg.org, so people can get a fix
without waiting for the next compiler. See
[decision 0057](adr/0057-standard-library-as-a-package.md) for the reasons.

### Version numbers

- Major and minor are those of the compiler: `std` 0.3.x belongs to `doom` 0.3.x.
- The last number goes up with every release of the library. It does not have to
  match the compiler.
- `doom = ">=0.3.0 <0.4"` in `packages/std/doom.toml` names the oldest compiler that
  can read this version, and excludes the next minor version. Raise the first one
  when `std` starts to use something newer, for example a new feature of the
  language or a new function in `cgen`.
- Within one minor version, only add things and fix bugs. Removing or changing an
  exported function has to wait for the next minor version.

### Publishing a version

1. Raise `version` in `packages/std/doom.toml` and describe the change in
   `CHANGELOG.md`.
2. Try it:

   ```sh
   sh tools/std.sh
   ```

   This puts the package together in `build/std`, runs all tests of the library
   with it, and builds a new project that depends on it.
3. Merge that, and tag the commit on `main`:

   ```sh
   git switch main && git pull
   git tag std-v0.3.1
   git push origin std-v0.3.1
   ```

4. The workflow `std` compares the tag with the version, repeats the tests with the
   oldest compiler that the package allows, and waits for approval in the
   environment `registry`. Approve it, and it publishes the package.

A published version cannot be replaced. If it is broken, take it back with
`doom yank std@0.3.1` and publish the next one.

### Setting it up once

The workflow needs no password. The registry trusts it because GitHub confirms
which repository and workflow it is. A registry can only trust a workflow for a
package that exists, so a person publishes the first version:

1. Sign in on doompkg.org with the account that should own `std`, and run

   ```sh
   doom login
   sh tools/std.sh publish
   ```

2. Open the settings of the package on doompkg.org and add a trusted publisher:
   repository `doomlang/doom`, workflow `std.yml`, environment `registry`.
3. In the settings of the GitHub repository, create the environment `registry`.
   Add yourself as a required reviewer, and allow only tags that match `std-v*`.

## Releasing other packages

The workflow `packages` tests what is in `packages/` for every change. On Windows it
also keeps pictures of the examples, which are worth a look before a release.

1. Raise `version` in `packages/gui/doom.toml`. `doom = "^0.4.1"` there names the
   oldest compiler that works, and that one has to be released first.
2. Merge that, tag the commit with `gui-v` and the version, and push the tag.
3. Approve the publication, as for `std`.

As with `std`, a person publishes the first version with `doom publish` in
`packages/gui`, and then adds the trusted publisher: repository `doomlang/doom`,
workflow `packages.yml`, environment `registry`. The environment also has to allow
tags that match `gui-v*`.

## Security reports

Reports arrive under *Security > Advisories*.

1. Answer within three days, even if you only say that you are looking at it.
2. Try to repeat the problem, and agree with the reporter on how serious it is.
3. Fix it in the private fork that GitHub offers in the advisory. CI does not run
   there, so run the tests yourself.
4. Release the fix, publish the advisory, and thank the reporter by name if they
   want that.

If the problem is in the standard library, release `std` too, and add an advisory
to the package on doompkg.org. `doom` then warns everyone who uses the version.

## Repository settings

These settings are not part of the repository, so they are written down here.

| Where | What |
|---|---|
| General | squash merging only, with the title of the pull request as the message. Delete branches after merging. Discussions on, wiki off |
| Rules > `main` | changes only through pull requests, with CI passing. No force pushes and no deletion. Admins may skip this |
| Rules > tags `v*` and `std-v*` | only admins can create, move, or delete them |
| Actions | read-only token by default. Approval for first-time contributors |
| Environments > `registry` | a required reviewer, and only tags `std-v*` |
| Security | private reports, Dependabot alerts, secret scanning, and push protection on |
