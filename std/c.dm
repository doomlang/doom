// Strings for C libraries, which end with a zero byte.
import { sliceFrom } from "./core/intrinsics.dm";

extern "C" {
    function doom_rt_c_length(text: *const u8): usize;
}

// Owned text that C functions can read.
export struct CString {
    private text: String;

    // Returns null for text that contains a zero byte.
    function from(text: str): CString | null {
        return text.contains("\0") ? null : Some(CString { text: `${text}\0` });
    }

    // Valid as long as this value.
    function pointer(self: &CString): *const u8 {
        return self.text.asStr().pointer;
    }

    // The text without the final zero.
    function asStr(self: &CString): str {
        return self.text.asStr()[..self.text.length - 1];
    }
}

// The bytes before the final zero. They must outlive the result.
export unsafe function cBytes(text: *const u8): []u8 {
    return sliceFrom(text, doom_rt_c_length(text));
}

// A copy of text that ends with a zero byte. Returns null for a null pointer
// and for bytes that are not UTF-8.
export unsafe function fromC(text: *const u8): String | null {
    return text as usize == 0 ? null : String.fromUtf8(cBytes(text));
}
