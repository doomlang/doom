// Numbers of two types in one operation.
function main(): void {
    const price: f64 = 1.5;
    const count: usize = 3;
    const small: u8 = 1;
    let total: i32 = 2;
    println(price * count); //! found f64 and usize, write 'count as f64'
    println(total + small); //! found i32 and u8, write 'small as i32'
    total += count; //! found i32 and usize, write 'count as i32'
    if (count > total) {} //! cannot compare usize with i32, write 'total as usize'
    if ((total + 1) as i64 == count - 1) {} //! cannot compare i64 with usize, write '(count - 1) as i64'
    const list = [1.5, 2.0].toVector();
    println(list.iterate().sum() / list.length); //! found f64 and usize, write 'list.length as f64'
}
