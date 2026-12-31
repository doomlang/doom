// A type parameter that stands for a type with an error.
interface Named {
    function make(): i32;
}

function first<T extends Named>(): i32 { return T.make(); }

struct Holder {
    items: Vector<missing> = Vector.new(); //! unknown type 'missing'
}

function main(): void {
    const _ = first<absent>(); //! unknown type 'absent'
}
