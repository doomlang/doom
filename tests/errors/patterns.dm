const PING: u8 = 9;
const LARGE = 300;
const NAMES: [str; 1] = ["a"];
const YES = true;

function uncovered(kind: u8): i32 {
    return match (kind) { PING => 1 }; //! this match does not cover every value
}
function half(answer: bool): i32 {
    return match (answer) { YES => 1, false => 2 }; //! this match does not cover 'true'
}
function unreachable(kind: u8): i32 {
    return match (kind) { other => 1, PING => 2 }; //! this pattern is never reached
}
function wrong(kind: u8): i32 {
    return match (kind) { LARGE => 1, _ => 2 }; //! expected u8, found i32
}
function parts(names: [str; 1]): i32 {
    return match (names) { NAMES => 1, _ => 2 }; //! cannot be matched with the constant 'NAMES'
}
function names(kind: u8 | null): i32 {
    return match (kind) { Some(PING) => 1, None => 2 }; //! this match does not cover 'Some'
}
