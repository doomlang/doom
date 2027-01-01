// Names of other languages in imports and around them.
import { parse } from "std/json"; //! 'std/json' does not export 'parse', did you mean 'parseJson'?
import { stringify } from "std/json"; //! 'std/json' does not export 'stringify', call 'toJson()' on a value that implements ToJson

function main(): void {}
