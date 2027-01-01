// Typed allocation and moves through raw pointers.
import { alignOf, panic, pointerRead, pointerWrite, sizeOf } from "./core/intrinsics.dm";

// The operations for memory that you manage yourself.
export { dropInPlace, forget, needsDrop, pointerAdd, pointerRead, pointerWrite } from "./core/intrinsics.dm";
export { mutSliceFrom, sliceFrom, strFrom, volatileRead, volatileWrite } from "./core/intrinsics.dm";

extern "C" {
    function doom_rt_allocate(size: usize, align: usize): *mut void;
    function doom_rt_reallocate(place: *mut void, oldSize: usize, size: usize, align: usize): *mut void;
    function doom_rt_release(place: *mut void, size: usize, align: usize): void;
    function memmove(to: *mut u8, from: *const u8, count: usize): *mut u8;
}

// Allocate uninitialized storage or return null when memory runs out.
// Zero-sized requests return a well-aligned pointer that must not be read.
export function tryAllocate<T>(count: usize): (*mut T) | null {
    const size = sizeOf<T>();
    if (size != 0 && count > 9223372036854775807 / size) { return null; }
    const place = unsafe { doom_rt_allocate(count.wrappingMul(size), alignOf<T>()) };
    if (place as usize == 0) { return null; }
    return place as *mut T;
}

export function allocate<T>(count: usize): *mut T {
    return tryAllocate<T>(count) ?? panic("out of memory");
}

// Resize storage from `allocate` and move its elements.
export unsafe function reallocate<T>(place: *mut T, oldCount: usize, count: usize): *mut T {
    const size = sizeOf<T>();
    if (size != 0 && count > 9223372036854775807 / size) { panic("allocation size overflow"); }
    // Both sizes fit, as the check above shows.
    const grown = doom_rt_reallocate(place as *mut void, oldCount.wrappingMul(size), count.wrappingMul(size), alignOf<T>());
    if (grown as usize == 0) { panic("out of memory"); }
    return grown as *mut T;
}

// Make room for a growing list, at least twice as much as before, so that
// adding many elements one by one stays fast. Returns the storage and how many
// elements fit. It knows nothing about the list, which can stay in registers.
export unsafe function grow<T>(place: *mut T, capacity: usize, needed: usize): (*mut T, usize) {
    let count = capacity * 2;
    if (count < needed) { count = needed; }
    if (count < 4) { count = 4; }
    return (reallocate(place, capacity, count), count);
}

// The count must match the allocation. Elements are not destroyed.
export unsafe function release<T>(place: *mut T, count: usize): void {
    // The size did not overflow when the storage was allocated.
    doom_rt_release(place as *mut void, count.wrappingMul(sizeOf<T>()), alignOf<T>());
}

// Move possibly overlapping elements without destroying the destination.
export unsafe function moveElements<T>(to: *mut T, from: *const T, count: usize): void {
    if (count != 0) { memmove(to as *mut u8, from as *const u8, count * sizeOf<T>()); }
}

// Store a new value and return the old one.
export function replace<T>(place: &mut T, value: T): T {
    unsafe {
        const target = place as *mut T;
        const old = pointerRead(target);
        pointerWrite(target, value);
        return old;
    }
}

export function swap<T>(left: &mut T, right: &mut T): void {
    unsafe {
        const first = left as *mut T;
        const second = right as *mut T;
        const value = pointerRead(first);
        pointerWrite(first, pointerRead(second));
        pointerWrite(second, value);
    }
}

// Destroy a value before the end of its scope.
export function drop<T>(value: T): void {
    const _ = value;
}
