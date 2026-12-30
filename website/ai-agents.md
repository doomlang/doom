---
title: DOOM for AI agents
description: Agents can run, check, and test DOOM code in milliseconds and read documentation that matches the installed compiler.
path: /agents
order: 6
---

# Agents that check their own work

A language model has seen little DOOM code. The toolchain makes up for that:
an agent can look things up and try them out faster than it can guess.

## Try a piece of code

```sh
doom eval 'const v = Vector.from([3, 1, 2]); v.iterate().map((x) => *x * 2).collect()'
```

No project, no `main`, and no imports from the standard library are needed.
Pieces that only compute run inside the compiler, which takes milliseconds.
Everything else is compiled first.

## Get answers a program can read

`check`, `run`, `eval`, and `test` print one JSON object with `--json`:

```json
{
  "ok": false,
  "diagnostics": [
    { "severity": "error", "message": "...", "line": 1, "column": 7, "fix": { } }
  ]
}
```

Many errors come with a fix, and `doom fix` applies them. Programs that never
end are stopped by `--timeout`.

## Read the right documentation

```sh
doom docs agents         # the language on one page
doom docs Vector.push    # one declaration
doom docs "read a file"  # search
```

Everything is installed with the compiler. The library reference is made from
the installed sources, so it cannot be out of date.

## Connect an agent

`doom mcp` speaks the Model Context Protocol:

```json
{ "mcpServers": { "doom": { "command": "doom", "args": ["mcp"] } } }
```

It offers `doom_check`, `doom_run`, `doom_test`, `doom_format`, and
`doom_docs`. An agent without the protocol can use the commands above. Add
this line to its instructions:

> This project uses DOOM. Run `doom docs agents` before writing code, and check
> pieces of code with `doom eval --json`.

## Why the language helps, too

- One way to do most things, and one format for all code
- No hidden conversions, exceptions, or default arguments
- Ownership, races, and missing cases are errors with a place and a reason,
  not failures at some later time

The [full page for agents](../docs/agents.md) is written for them, not for
people.
