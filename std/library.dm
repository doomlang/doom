// Shared libraries that a program opens while it runs, such as plugins, or
// libraries of the system that may be missing.
//
//     const library = Library.open("libm.so.6")?;
//     const cosine = unsafe { library.symbol<extern "C" (f64) => f64>("cos") };
//     if (cosine is Some(call)) { println(unsafe { call(0.0) }); }
//
// `doom build --emit shared` creates such libraries. WebAssembly has none, and
// programs for Linux that are linked statically cannot open any.
import { CString } from "./c.dm";
import { bitCast } from "./core/intrinsics.dm";
import { IoError, checkStatus } from "./os.dm";

extern "C" {
    function doom_rt_library_open(path: *const u8, length: usize, out: *mut *mut void): i64;
    function doom_rt_library_symbol(library: *mut void, name: *const u8): *mut void;
    function doom_rt_library_close(library: *mut void): void;
}

// A library that closes on destruction.
export struct Library {
    private handle: *mut void;

    // Open the library at a path. A name without a directory is looked up where
    // the system keeps its libraries.
    function open(path: str): Result<Library, IoError> {
        let handle: *mut void = null;
        checkStatus(unsafe { doom_rt_library_open(path.pointer, path.length, &mut handle) })?;
        return Ok(Library { handle: handle });
    }

    // A function or variable with its C name, or null when the library has none.
    // `T` is a C function pointer such as `extern "C" (i32) => i32`, or a raw
    // pointer. Nothing checks that it is the right one, and it must not be used
    // after the library was closed.
    unsafe function symbol<T>(self: &Library, name: str): T | null {
        const text = CString.from(name);
        if (text == null) { return null; }
        const place = doom_rt_library_symbol(self.handle, text!.pointer());
        if (place == null) { return null; }
        return bitCast<*mut void, T>(place);
    }

    function drop(self: &mut Library): void {
        unsafe { doom_rt_library_close(self.handle); }
    }
}
