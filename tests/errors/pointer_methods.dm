// Pointers count places with an index, and have no methods for it.
function main(): void {
    const values: [i32; 2] = [1, 2];
    const first = &values[0] as *const i32;
    unsafe {
        println(first.add(1)); //! *const i32 has no method 'add', the value 'n' places behind it is 'pointer[n]'
        println(first.read()); //! *const i32 has no method 'read', its value is '*pointer'
        first[1] = 3; //! cannot change data behind *const i32
    }
}
