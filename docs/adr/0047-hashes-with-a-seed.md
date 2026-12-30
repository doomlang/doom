# 0047 Give every map a seed for its hashes

## Context

A map gets slow when many keys land in the same place. Hashes that always give
the same result let others prepare such keys, for example as fields of a JSON
document, and keep a server busy with a small request.

Maps in constants are computed by the compiler and stored in the program, so
one secret for all maps of a process does not work: the hashes in the program
would not fit.

## Decision

`Hashable.hash` takes a seed, and every map keeps its own. The runtime picks a
random seed when a program starts. Compile-time code gets a fixed one, so that
builds give the same result twice. The hash of one part of a value is the seed
of the next.

Hashes multiply two words to 128 bits and combine both halves. Before, only
the lower half was used, and keys could collide for every seed.

## Consequences

- Maps keep the order of insertion, so programs still print the same.
- Types that write `hash` by hand need the second parameter.
- Counting words takes about 2 percent longer, and the compiler checks itself
  about 5 percent slower.
- The hash is not a cryptographic one. Nobody has reviewed how well it
  resists.
- Freestanding programs use a fixed seed until they set `doom_rt_secret`.
