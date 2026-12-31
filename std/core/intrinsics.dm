// Operations the compiler implements directly. Safe wrappers live elsewhere.
export extern "intrinsic" {
    function sizeOf<T>(): usize;
    function alignOf<T>(): usize;
    // Whether something happens when a value of this type is destroyed.
    function needsDrop<T>(): bool;
    function typeName<T>(): str;
    function minValue<T>(): T;
    function maxValue<T>(): T;
    function panic(message: str): never;
    // Stop the program unless a condition holds.
    function assert(condition: bool, message: str): void;

    // A copy of a copyable value, or the result of its `clone` method.
    function copyOf<T>(value: &T): T;

    // Reject values that borrow from something the program could destroy.
    function requireStatic<T>(value: &T): void;
    // Reject calls whose function, given by this parameter, returns references
    // to its arguments, because others can change them afterwards.
    function requireApart<F>(visitor: F): void;

    // Keep a value from being destroyed, for example after a copy of its bytes
    // took over.
    function forget<T>(value: T): void;
    // Destroy the value at a place, which is uninitialized afterwards.
    unsafe function dropInPlace<T>(place: *mut T): void;

    // Move the value out of a place, which is uninitialized afterwards.
    unsafe function pointerRead<T>(place: *const T): T;
    // Move a value to a place without destroying what is there.
    unsafe function pointerWrite<T>(place: *mut T, value: T): void;
    // The place that comes a number of elements later.
    unsafe function pointerAdd<T>(place: *mut T, count: usize): *mut T;
    // Accesses that the compiler neither removes nor moves, for the registers of
    // devices.
    unsafe function volatileRead<T>(place: *const T): T;
    unsafe function volatileWrite<T>(place: *mut T, value: T): void;
    // View elements in memory as a slice. They must live as long as it is used.
    unsafe function sliceFrom<T>(place: *const T, length: usize): []T;
    unsafe function mutSliceFrom<T>(place: *mut T, length: usize): []mut T;
    // View bytes in memory as text. They must be valid UTF-8.
    unsafe function strFrom(place: *const u8, length: usize): str;
    // The bytes of a value as another type of the same size.
    unsafe function bitCast<T, U>(value: T): U;

    // Integer operations that do not trap
    function truncate<U, T>(value: T): U;
    function wrappingAdd<T>(left: T, right: T): T;
    function wrappingSub<T>(left: T, right: T): T;
    function wrappingMul<T>(left: T, right: T): T;
    // The upper 64 bits of a product of 128 bits.
    function multiplyHigh(left: u64, right: u64): u64;
    function addOverflow<T>(left: T, right: T, out: *mut T): bool;
    function subOverflow<T>(left: T, right: T, out: *mut T): bool;
    function mulOverflow<T>(left: T, right: T, out: *mut T): bool;
    function countOnes<T>(value: T): u32;
    function leadingZeros<T>(value: T): u32;
    function trailingZeros<T>(value: T): u32;

    // Vectors. A mask has all bits of a lane set or cleared.
    function simdSplat<V, T>(value: T): V;
    function simdEqual<V>(left: V, right: V): V;
    function simdLess<V>(left: V, right: V): V;
    function simdAtMost<V>(left: V, right: V): V;
    function simdAnd<V>(left: V, right: V): V;
    function simdOr<V>(left: V, right: V): V;
    function simdNot<V>(mask: V): V;
    function simdSelect<V>(mask: V, left: V, right: V): V;
    function simdShiftLeft<V>(value: V, count: u32): V;
    function simdShiftRight<V>(value: V, count: u32): V;

    // Sequentially consistent atomics
    unsafe function atomicLoad<T>(place: *const T): T;
    unsafe function atomicStore<T>(place: *mut T, value: T): void;
    unsafe function atomicSwap<T>(place: *mut T, value: T): T;
    unsafe function atomicAdd<T>(place: *mut T, value: T): T;
    unsafe function atomicSub<T>(place: *mut T, value: T): T;
    unsafe function atomicAnd<T>(place: *mut T, value: T): T;
    unsafe function atomicOr<T>(place: *mut T, value: T): T;
    unsafe function atomicCompareSwap<T>(place: *mut T, expected: T, value: T): T;
    function atomicFence(): void;
}
