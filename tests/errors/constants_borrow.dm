// A constant keeps the values in its literals, but not what a call only used.
const KEPT: []Vector<i32> = &[Vector.from([1, 2])];
const LOST = view(&Vector<i32>.from([1, 2])); //! a temporary value cannot be changed, moved, or mutably borrowed while it is borrowed

function view(items: &Vector<i32>): []i32 { return items; }

function main(): void { println(KEPT[0][0] + LOST[0]); }
