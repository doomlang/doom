// What kernels cannot do.
struct Named {
    name: str;
}

kernel noIndex(out: []mut f32): void { //! the first parameter of a kernel is its index, a 'usize'
    out[0] = 1.0;
}

kernel returns(index: usize): usize { //! a kernel cannot return anything
    return index;
}

kernel text(index: usize, names: []Named): void { //! kernels take numbers, structs of numbers, and slices of them, not []Named
    const _ = names[index].name;
}

kernel fine(index: usize, out: []mut f32, by: f32): void {
    out[index] = index as f32 * by;
}

function arguments(): void {
    let out: [f32; 4] = [0.0; 4];
    fine.dispatch(4, &mut out); //! 'fine' expects 3 arguments, found 2
    fine.dispatch(4, &out, 1.0); //! expected []mut f32
}
