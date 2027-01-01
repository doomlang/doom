// Multiplies matrices. Three loops around an index that is computed.
function multiply(a: []f64, b: []f64, n: usize): Vector<f64> {
    let out = Vector.filled(0.0, n * n);
    for (const i of 0..n) {
        for (const k of 0..n) {
            const factor = a[i * n + k];
            for (const j of 0..n) { out[i * n + j] += factor * b[k * n + j]; }
        }
    }
    return out;
}

function main(): void {
    const n: usize = 500;
    let a = Vector<f64>.new();
    let b = Vector<f64>.new();
    for (const i of 0..n * n) { a.push((i % 7) as f64); b.push((i % 5) as f64 + 0.5); }
    let c = multiply(&a, &b, n);
    for (const _ of 0..3) { c = multiply(&c, &b, n); for (const value of c.iterateMut()) { *value *= 0.0001; } }
    println(c[n * 3 + 7]);
}
