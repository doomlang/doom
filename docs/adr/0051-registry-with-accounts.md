# 0051 A registry with accounts at doompkg.org

Replaces 0042, a server that kept its data in files.

## Decision

The registry lives in a repository of its own, `doomlang/registry-server`, and
its website in `doomlang/registry-ui`. The server is still written in DOOM. It
keeps its data in PostgreSQL, through a client that is written in DOOM, too,
and archives as files.

People create accounts themselves and confirm their address. Packages have
owners and maintainers, who agree before they join. Tokens can be limited to a
package and to a time.

`doom` uses `https://api.doompkg.org` when neither `DOOM_REGISTRY` nor a login
chooses another registry. It asks for `packages/NAME/versions`, which has only
what is needed to choose a version.

Some rules of 0042 stay. The first person who publishes a name owns it. A
published version never changes and can only be taken back, which keeps new
packages from choosing it. The server computes the checksum of every archive
itself, and `doom` compares it with what it downloads.

## Reasons

One JSON file for each package cannot answer searches quickly or be shared by
several servers. A database that is backed up like others is easier to trust
than files of our own.

The website is a separate program, because it changes for other reasons and
keeps secrets that browsers must not see. The language does not depend on
either of them, and so they do not share a repository with it.
