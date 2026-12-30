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
    let counted: i32;
    const LIMIT: i32;
}

function main(): void {
    counted = 1; //! using a variable of C requires an 'unsafe' block
    unsafe { LIMIT = 2; } //! cannot change constant 'LIMIT'
    const value = Value { a: 1 };
    println(value.b); //! using a field of a union requires an 'unsafe' block
    const _two = Value { a: 1, b: 2.0 }; //! a union value sets exactly one field
    unsafe {
        printf(c"%s", "text"); //! C functions cannot take str here, pass a C string
        printf(); //! 'printf' expects 1 argument, found 0
    }
}
