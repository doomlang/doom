// Draws the Mandelbrot set. One hot loop with floats.
function steps(x: f64, y: f64): i32 {
    let (a, b) = (0.0, 0.0);
    for (const n of 0..200) {
        const (aa, bb) = (a * a, b * b);
        if (aa + bb > 4.0) { return n; }
        b = 2.0 * a * b + y;
        a = aa - bb + x;
    }
    return 200;
}

function main(): void {
    let total: i64 = 0;
    for (const row of 0..1000) {
        for (const column of 0..1000) { total += steps(column as f64 / 400.0 - 2.0, row as f64 / 400.0 - 1.25) as i64; }
    }
    println(total);
}
