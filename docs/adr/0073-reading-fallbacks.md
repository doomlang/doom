# 0073 Read references in `??` and branches

## Context

`get`, `first`, and `last` return references, because lists can hold large values. A
reference to a number already worked everywhere a number does, except next to another
value: `counts.get(key) ?? 0` had to be `counts.get(key) ?? &0`, and
`isLong ? list[0] : 0` depended on which side came first.

## Decision

If one side is a `&T` and the other one is no reference, the result is no reference either:

- a copy, if `T` is `Copy`,
- a `str`, if `T` is text such as `String`,
- a slice, if `T` is a list.

The same view comes out if one side owns its text or items and the other one owns nothing,
as in `user.name ?? "nobody"` with a `String | null`. Where a `String` is expected, the
literal stays an error, because making one costs an allocation.

Two references still give a reference, so `points.get(3) ?? &origin` copies nothing. Other
values stay an error, because reading them would mean an expensive copy. The message asks
for a `&` or a `clone()`.

## Consequences

- Nothing that compiled before means something else now.
- The compiler lowers the other side once more when one side is a reference.
