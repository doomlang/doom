// Operations the compiler implements directly. Safe wrappers live elsewhere.
export extern "intrinsic" {
    function sizeOf<T>(): usize;
    function alignOf<T>(): usize;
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

    // Destruction
    function forget<T>(value: T): void;
    unsafe function dropInPlace<T>(place: *mut T): void;

    // Raw memory
    unsafe function pointerRead<T>(place: *const T): T;
    unsafe function pointerWrite<T>(place: *mut T, value: T): void;
    unsafe function pointerAdd<T>(place: *mut T, count: usize): *mut T;
    unsafe function volatileRead<T>(place: *const T): T;
    unsafe function volatileWrite<T>(place: *mut T, value: T): void;
    unsafe function sliceFrom<T>(place: *const T, length: usize): []T;
    unsafe function mutSliceFrom<T>(place: *mut T, length: usize): []mut T;
    unsafe function strFrom(place: *const u8, length: usize): str;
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
