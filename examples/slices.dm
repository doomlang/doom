function main(): i32 {
    const data = [11, 12, 19];
    const view: []i32 = data;
    let position = 0;
    let sum = 0;
    while (position < view.length) {
        sum = sum + view[position];
        position = position + 1;
    }
    return sum;
}
