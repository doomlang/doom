// Bounds and methods of other languages.
struct Cache<K extends Hashable + Clone> { //! several interfaces are joined with '&'
    values: Vector<K>;

    get length(): usize { return self.values.length; } //! there are no 'get' methods that look like fields, write 'function length(self: &Self)'
}

function main(): void {}
