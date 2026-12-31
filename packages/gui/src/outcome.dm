// What functions that pages call can return.
import { Json, ToJson } from "std/json";

// A value for the page, or a `Result` whose error rejects the promise.
export interface Outcome {
    function outcome(self: &Self): Result<Json, String>;
}

// Functions without a value answer with null.
extend void implements Outcome {
    function outcome(self: &void): Result<Json, String> { return Ok(Json.Null); }
}

extend<T extends ToJson> T implements Outcome {
    function outcome(self: &T): Result<Json, String> { return Ok(self.toJson()); }
}

extend<T extends Outcome, E extends Display> Result<T, E> implements Outcome {
    function outcome(self: &Result<T, E>): Result<Json, String> {
        return match (self) {
            Ok(value) => value.outcome(),
            Err(error) => Err(`${error}`),
        };
    }
}
