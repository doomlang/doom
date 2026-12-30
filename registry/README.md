# Package registry

A small server for DOOM packages, written in DOOM. It keeps everything in one
directory, needs no database, and has pages for people as well as an API for
the `doom` command.

## Run it

```sh
doom build registry/src/main.dm --release -o doom-registry
./doom-registry add-user ada --data /srv/packages     # prints a token
./doom-registry serve --data /srv/packages --port 7878
```

The server speaks HTTP and listens on `127.0.0.1` only. Put a proxy with a
certificate in front of it, such as Caddy:

```
packages.example.com {
    reverse_proxy 127.0.0.1:7878
}
```

The `doom` command refuses to send tokens without HTTPS to other machines. It
uses the encryption of the system for HTTPS, and `curl` on Windows. Limits on
the number of requests belong into the proxy.

## Use it

```sh
doom login https://packages.example.com    # asks for the token
doom publish --check                       # test without publishing
doom publish
doom search json
doom add json                              # the newest version and compatible ones
doom add json@~1.2
doom yank json@1.2.3                       # keep new packages from choosing it
```

`DOOM_REGISTRY` and `DOOM_TOKEN` replace the login in automated builds. A
directory in `DOOM_REGISTRY` works without a server.

## Rules

- The first user who publishes a name owns it. Owners can add others.
- A published version never changes. Taking it back only keeps new packages
  from choosing it.
- Names that differ only in `-` and `_` are the same.
- Archives have at most 16 MiB, or 128 MiB unpacked. They contain files only,
  and no file can leave the directory of its package.
- `doom.lock` pins a checksum of all files. A changed archive is an error, even
  when the server itself was changed.

## API

Answers are JSON, errors have the form `{"error": "why"}`. Changes need the
header `Authorization: Bearer TOKEN`.

| Request | |
|---|---|
| `GET /api/v1/search?q=WORDS` | up to 50 packages |
| `GET /api/v1/packages/NAME` | description, owners, and all versions with checksums |
| `GET /api/v1/packages/NAME/VERSION/archive` | the files as `.tar.gz` |
| `PUT /api/v1/packages/NAME/VERSION` | publish the `.tar.gz` in the body |
| `POST /api/v1/packages/NAME/VERSION/yank` | take a version back, `restore` undoes it |
| `PUT /api/v1/packages/NAME/owners/USER` | add an owner, `DELETE` removes one |
| `GET /api/v1/user` | the user of the token |

`GET /health` answers `ok` for monitoring.

To make a backup, copy the directory. `users.json` holds only digests of the
tokens.
