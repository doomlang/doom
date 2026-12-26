// Each invocation classifies four source bytes. Bits mark ASCII whitespace,
// LF, and '*' followed by '/', including pairs crossing a packed word.
@group(0) @binding(0) var<storage, read> source: array<u32>;
@group(0) @binding(1) var<storage, read_write> flags: array<u32>;

@compute @workgroup_size(64)
fn classify(@builtin(global_invocation_id) id: vec3<u32>) {
    let index = id.x;
    if index >= arrayLength(&flags) { return; }
    let word = source[index];
    let following = source[index + 1u];
    var result = 0u;
    for (var lane = 0u; lane < 4u; lane++) {
        let shift = lane * 8u;
        let byte = (word >> shift) & 255u;
        let next = select((word >> ((shift + 8u) & 31u)) & 255u, following & 255u, lane == 3u);
        var tag = 0u;
        if byte == 32u || byte == 9u || byte == 13u || byte == 10u { tag |= 1u; }
        if byte == 10u { tag |= 2u; }
        if byte == 42u && next == 47u { tag |= 4u; }
        result |= tag << shift;
    }
    flags[index] = result;
}
