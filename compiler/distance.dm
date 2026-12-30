// How much two names differ, to find what a typo meant.
// Number of single-byte edits between two names. Exchanged neighbors count
// as one edit.
export function editDistance(left: str, right: str): usize {
    let before = Vector<usize>.new();
    let row = Vector<usize>.new();
    for (const i of 0..=right.length) { row.push(i); }
    for (const i of 0..left.length) {
        let next = Vector<usize>.withCapacity(row.length);
        next.push(i + 1);
        for (const j of 0..right.length) {
            let best = (row[j] + (left[i] == right[j] ? 0 : 1)).min(row[j + 1] + 1).min(next[j] + 1);
            if (i > 0 && j > 0 && left[i] == right[j - 1] && left[i - 1] == right[j]) { best = best.min(before[j - 1] + 1); }
            next.push(best);
        }
        before = row;
        row = next;
    }
    return row[right.length];
}
