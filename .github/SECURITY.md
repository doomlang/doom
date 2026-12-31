# Security

## Reporting a problem

Please do not open a public issue for a security problem. Use
[this private form](https://github.com/doomlang/doom/security/advisories/new)
instead. If you have no GitHub account, write to
[contact@doom-lang.org](mailto:contact@doom-lang.org).

Tell us what an attacker could do, which version you use, and how to repeat it. A
small program helps most.

You will hear from us within three days. We will keep you informed while we work on
a fix, agree with you on when to publish it, and name you in the advisory if you
like.

## What counts

- Safe code, without `unsafe`, that reads or writes memory it should not
- Data races in safe code
- Mistakes in `std/crypto`, `std/tls`, `std/http`, and other modules that handle
  data from strangers
- Ways for a package to run code on your computer while you only check or download
  it
- Problems in the installers

A panic is usually an ordinary bug, since it stops the program on purpose. If
somebody can use it to stop a server from outside, report it here.

Problems with the package registry belong to the
[registry server](https://github.com/doomlang/registry-server/security).

## Supported versions

Only the newest release gets fixes, until DOOM reaches 1.0.

## What to expect today

Nobody outside the project has reviewed the borrow checker or the cryptography yet.
Please do not use DOOM for something where a mistake would be dangerous.
