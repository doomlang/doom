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
    Untrusted = 19,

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
            Untrusted => "the certificate of the server is not trusted",
        };
    }

    function format(self: &IoError, out: &mut String): void {
        out.push(self.message());
    }
}

const ERRORS: [IoError; 19] = [
    IoError.Other, IoError.NotFound, IoError.PermissionDenied, IoError.AlreadyExists,
    IoError.InvalidInput, IoError.IsDirectory, IoError.NotDirectory, IoError.DirectoryNotEmpty,
    IoError.NoSpace, IoError.Interrupted, IoError.BrokenPipe, IoError.ConnectionRefused,
    IoError.ConnectionReset, IoError.TimedOut, IoError.Unsupported, IoError.AddressUnavailable,
    IoError.WouldBlock, IoError.InvalidData, IoError.Untrusted,
];

// Turn a runtime result into its nonnegative value or an error.
export function checkStatus(status: i64): Result<i64, IoError> {
    if (status >= 0) { return Ok(status); }
    const index = -(status + 1);
    if (index >= 19) { return Err(IoError.Other); }
    return Err(ERRORS[index as usize]);
}

extern "C" {
    function doom_rt_platform(): i32;
}

export enum System { Other, Linux, MacOs, Windows, Wasi }

export enum Processor { Other, X86_64, Arm64, Wasm32, RiscV64 }

// The system this program was built for.
export function system(): System {
    return match (unsafe { doom_rt_platform() } / 256) {
        1 => System.Linux,
        2 => System.MacOs,
        3 => System.Windows,
        4 => System.Wasi,
        _ => System.Other,
    };
}

export function processor(): Processor {
    return match (unsafe { doom_rt_platform() } % 256) {
        1 => Processor.X86_64,
        2 => Processor.Arm64,
        3 => Processor.Wasm32,
        4 => Processor.RiscV64,
        _ => Processor.Other,
    };
}
