// Portable operating system status codes shared by the I/O modules.
import { Display } from "./core/interfaces.dm";
import { String } from "./string.dm";

// Values match the status table in runtime/doom_rt.c.
export enum IoError implements Display {
    Other = 1,
    NotFound = 2,
    PermissionDenied = 3,
    AlreadyExists = 4,
    InvalidInput = 5,
    IsDirectory = 6,
    NotDirectory = 7,
    DirectoryNotEmpty = 8,
    NoSpace = 9,
    Interrupted = 10,
    BrokenPipe = 11,
    ConnectionRefused = 12,
    ConnectionReset = 13,
    TimedOut = 14,
    Unsupported = 15,
    AddressUnavailable = 16,
    WouldBlock = 17,
    InvalidData = 18,

    function message(self: IoError): str {
        return match (self) {
            Other => "input or output error",
            NotFound => "not found",
            PermissionDenied => "permission denied",
            AlreadyExists => "already exists",
            InvalidInput => "invalid input",
            IsDirectory => "is a directory",
            NotDirectory => "not a directory",
            DirectoryNotEmpty => "directory not empty",
            NoSpace => "no space left on device",
            Interrupted => "interrupted",
            BrokenPipe => "broken pipe",
            ConnectionRefused => "connection refused",
            ConnectionReset => "connection reset",
            TimedOut => "timed out",
            Unsupported => "not supported on this platform",
            AddressUnavailable => "address unavailable",
            WouldBlock => "operation would block",
            InvalidData => "invalid data",
        };
    }

    function format(self: &IoError, out: &mut String): void {
        out.push(self.message());
    }
}

const ERRORS: [IoError; 18] = [
    IoError.Other, IoError.NotFound, IoError.PermissionDenied, IoError.AlreadyExists,
    IoError.InvalidInput, IoError.IsDirectory, IoError.NotDirectory, IoError.DirectoryNotEmpty,
    IoError.NoSpace, IoError.Interrupted, IoError.BrokenPipe, IoError.ConnectionRefused,
    IoError.ConnectionReset, IoError.TimedOut, IoError.Unsupported, IoError.AddressUnavailable,
    IoError.WouldBlock, IoError.InvalidData,
];

// Turn a runtime result into its nonnegative value or an error.
export function checkStatus(status: i64): Result<i64, IoError> {
    if (status >= 0) { return Ok(status); }
    const index = -(status + 1);
    if (index >= 18) { return Err(IoError.Other); }
    return Err(ERRORS[index as usize]);
}
