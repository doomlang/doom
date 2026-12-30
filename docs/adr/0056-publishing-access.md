# 0056 The browser and builds prove who publishes

`doom login` asked people to copy a token, and automated builds needed a stored
secret. Both get lost.

## Decision

- `doom login` asks the registry for a code, opens its page, and waits until
  somebody who is signed in there allows the computer (like RFC 8628). It
  always prints the address and the code too, so it works over SSH and for AI
  agents. It opens nothing when no person reads the terminal.
- `--token`, or a line on standard input, keeps the way with a token.
- `doom publish` looks for `DOOM_TOKEN`, then for the proof of a build, then for
  the stored token. A proof is an OpenID Connect token: the variable
  `DOOM_ID_TOKEN`, or the one that GitHub Actions gives to jobs with
  `id-token: write`. The registry exchanges it for a token that works for one
  package and some minutes. The audience comes from the registry.
- A proof that the registry refuses is an error. Falling back to another token
  would hide a wrong setting.
- Warnings about deprecated versions and advisories appear when a version is
  chosen or downloaded. Builds with a full cache stay quiet and offline.

## Consequences

The first version of a package still needs a login, because a registry cannot
know which repository owns a name that nobody has.
