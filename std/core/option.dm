import { Clone, Display, Equal, Hashable, Ordered } from "./interfaces.dm";
import { copyOf, panic } from "./intrinsics.dm";

// `T | null` is another spelling of `Option<T>`, and `null` of `None`.
export enum Option<T> implements Clone {
    None,
    Some(value: T),

    function isSome(self: &Option<T>): bool {
        return *self != null;
    }

    function isNone(self: &Option<T>): bool {
        return *self == null;
    }

    // Return the value or stop the program with a message.
    @caller
    function expect(self: Option<T>, message: str): T {
        return match (self) {
            Some(value) => value,
            None => panic(message),
        };
    }

    function okOr<E>(self: Option<T>, error: E): Result<T, E> {
        return match (self) {
            Some(value) => Ok(value),
            None => Err(error),
        };
    }

    function map<U>(self: Option<T>, change: once (T) => U): U | null {
        return match (self) {
            Some(value) => Some(change(value)),
            None => null,
        };
    }

    // Continue with another operation that can have no result.
    function andThen<U>(self: Option<T>, change: once (T) => U | null): U | null {
        return match (self) {
            Some(value) => change(value),
            None => null,
        };
    }

    // The value when it passes a test.
    function filter(self: Option<T>, test: once (&T) => bool): T | null {
        const keeps = match (&self) { Some(value) => test(value), None => false };
        return keeps ? self : null;
    }

    // A reference to the value inside, as in `node.next.asRef().map((next) => next.value)`.
    function asRef(self: &Option<T>): (&T) | null {
        return match (self) {
            Some(value) => Some(value),
            None => null,
        };
    }

    // A reference that can change the value inside.
    function asMut(self: &mut Option<T>): (&mut T) | null {
        return match (self) {
            Some(value) => Some(value),
            None => null,
        };
    }

    // Move the value out and leave null behind.
    function take(self: &mut Option<T>): T | null {
        return replace(self, null);
    }
}

extend<T extends Clone, E> Result<&T, E> {
    // The same for a value or an error, as in `prices.get("tea").okOr(Missing).cloned()`.
    function cloned(self: Result<&T, E>): Result<T, E> {
        return match (self) {
            Ok(value) => Ok(copyOf(value)),
            Err(error) => Err(error),
        };
    }
}

extend<T extends Clone> Option<&T> {
    // A copy of the value that a reference points to, as in
    // `names.first().cloned()`.
    function cloned(self: Option<&T>): T | null {
        return match (self) {
            Some(value) => Some(copyOf(value)),
            None => null,
        };
    }
}

extend<T extends Equal> Option<T> implements Equal {
    function equals(self: &Option<T>, other: &Option<T>): bool {
        return match ((self, other)) {
            (Some(left), Some(right)) => *left == *right,
            (None, None) => true,
            _ => false,
        };
    }
}

export enum Result<T, E> implements Clone, Equal {
    Ok(value: T),
    Err(error: E),

    function isOk(self: &Result<T, E>): bool {
        return match (self) { Ok(_) => true, Err(_) => false };
    }

    function isErr(self: &Result<T, E>): bool {
        return !self.isOk();
    }

    function ok(self: Result<T, E>): T | null {
        return match (self) {
            Ok(value) => Some(value),
            Err(_) => null,
        };
    }

    function err(self: Result<T, E>): E | null {
        return match (self) {
            Ok(_) => null,
            Err(error) => Some(error),
        };
    }

    // Continue with another operation that can fail.
    function andThen<U>(self: Result<T, E>, change: once (T) => Result<U, E>): Result<U, E> {
        return match (self) {
            Ok(value) => change(value),
            Err(error) => Err(error),
        };
    }

    @caller
    function expect(self: Result<T, E>, message: str): T {
        return match (self) {
            Ok(value) => value,
            Err(_) => panic(message),
        };
    }

    function map<U>(self: Result<T, E>, change: once (T) => U): Result<U, E> {
        return match (self) {
            Ok(value) => Ok(change(value)),
            Err(error) => Err(error),
        };
    }

    function mapErr<F>(self: Result<T, E>, change: once (E) => F): Result<T, F> {
        return match (self) {
            Ok(value) => Ok(value),
            Err(error) => Err(change(error)),
        };
    }
}

extend<T, E extends Display> Result<T, E> {
    // The message of the panic that `!` causes.
    function fail(self: &Result<T, E>): String {
        return match (self) {
            Ok(_) => String.new(),
            Err(error) => `unexpected error: ${error}`,
        };
    }
}

// Report the error of a `main` function that returns a Result.
export function finishMain<T, E extends Display>(result: Result<T, E>): i32 {
    match (result) {
        Ok(_) => { return 0; },
        Err(error) => {
            printError(`error: ${error}`);
            return 1;
        },
    }
}

import { printError } from "../io.dm";
import { replace } from "../memory.dm";

// An optional value prints like the value, or as `null`.
extend<T extends Display> Option<T> implements Display {
    function format(self: &Option<T>, out: &mut String): void {
        match (self) { Some(value) => value.format(out), None => out.push("null") }
    }
}

// A result prints like the code that creates it, such as `Ok(5)`.
extend<T extends Display, E extends Display> Result<T, E> implements Display {
    function format(self: &Result<T, E>, out: &mut String): void {
        match (self) {
            Ok(value) => out.push(`Ok(${value})`),
            Err(error) => out.push(`Err(${error})`),
        }
    }
}

extend<T extends Hashable> Option<T> implements Hashable {
    function hash(self: &Option<T>, seed: u64): u64 {
        return match (self) { Some(value) => value.hash(true.hash(seed)), None => false.hash(seed) };
    }
}

// Nothing comes before any value.
extend<T extends Ordered> Option<T> implements Ordered {
    function compare(self: &Option<T>, other: &Option<T>): i32 {
        return match ((self, other)) {
            (Some(left), Some(right)) => left.compare(right),
            (Some(_), None) => 1,
            (None, Some(_)) => -1,
            (None, None) => 0,
        };
    }
}
