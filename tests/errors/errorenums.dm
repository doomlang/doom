// Errors that `?` cannot put into an enum on its own.
import { readText } from "std/fs";
import { IoError } from "std/os";

enum Both { Read(error: IoError), Write(error: IoError) }
enum Named { Missing(name: String), Count(value: i32) }

function both(): Result<void, Both> {
    readText("a")?; //! 'Read' and 'Write' of Both both hold IoError, choose one with 'mapErr'
}

function text(): Result<i32, String> { return Err(`no`); }
function named(): Result<void, Named> {
    text()?; //! expected Named, found String
    readText("a")?; //! expected Named, found IoError
}

function main(): void {}
