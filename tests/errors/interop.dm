extern "C" union Bad {
    text: String; //! union fields must be plain values or pointers
    code: u32;
}

extern "C" union Value {
    a: u32;
    b: f32;
}

extern "C" {
    function printf(format: *const u8, ...): c_int;
}

function main(): void {
    const value = Value { a: 1 };
    println(value.b); //! using a field of a union requires an 'unsafe' block
    const _two = Value { a: 1, b: 2.0 }; //! a union value sets exactly one field
    unsafe {
        printf(c"%s", "text"); //! C functions cannot take str here, pass a C string
        printf(); //! 'printf' expects 1 argument, found 0
    }
}
