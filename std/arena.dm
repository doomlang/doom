// Region allocation: values that all live until their arena is destroyed.
import { alignOf, dropInPlace, needsDrop, panic, pointerAdd, pointerWrite, sizeOf, sliceFrom, strFrom } from "./core/intrinsics.dm";
import { allocate, moveElements, release } from "./memory.dm";

const FIRST_BLOCK: usize = 4096;

struct Block {
    data: *mut u8;
    size: usize;
}

struct State {
    blocks: Vector<Block>;
    // Bytes used in the last block.
    used: usize;
    total: usize;
}

// Allocation is a pointer increment, and it needs only a shared reference,
// so earlier results stay usable. Values with destructors are rejected
// because the arena does not run them.
export struct Arena {
    private state: *mut State;

    function new(): Arena {
        const state = allocate<State>(1);
        unsafe { pointerWrite(state, State { blocks: Vector.new(), used: 0, total: 0 }); }
        return Arena { state: state };
    }

    private function raw(self: &Arena, size: usize, align: usize): *mut u8 {
        const state = unsafe { &mut *self.state };
        if (state.blocks.length > 0) {
            const block = state.blocks[state.blocks.length - 1];
            const address = block.data as usize + state.used;
            const start = state.used + (align - address % align) % align;
            if (start <= block.size && size <= block.size - start) {
                state.used = start + size;
                return unsafe { pointerAdd(block.data, start) };
            }
        }
        let capacity = FIRST_BLOCK;
        if (state.blocks.length > 0) { capacity = state.blocks[state.blocks.length - 1].size * 2; }
        capacity = capacity.max(size + align);
        const data = allocate<u8>(capacity);
        state.blocks.push(Block { data: data, size: capacity });
        state.total += capacity;
        const start = (align - data as usize % align) % align;
        state.used = start + size;
        return unsafe { pointerAdd(data, start) };
    }

    // Move a value into the arena.
    function create<T>(self: &Arena, value: T): &mut T {
        if (needsDrop<T>()) { panic("an arena cannot hold values with destructors"); }
        const place = self.raw(sizeOf<T>(), alignOf<T>()) as *mut T;
        unsafe {
            pointerWrite(place, value);
            return &mut *place;
        }
    }

    // Copy text into the arena.
    function text(self: &Arena, value: str): str {
        const place = self.raw(value.length, 1);
        unsafe {
            moveElements(place, value.pointer, value.length);
            return strFrom(place, value.length);
        }
    }

    // Copy the elements of a slice into the arena.
    function copy<T extends Copy>(self: &Arena, items: []T): []T {
        if (items.length == 0) { return []; }
        const place = self.raw(sizeOf<T>() * items.length, alignOf<T>()) as *mut T;
        unsafe {
            // The compiler sees here that references in the items are kept.
            pointerWrite(place, items[0]);
            moveElements(place, items.pointer, items.length);
            return sliceFrom(place, items.length);
        }
    }

    // Bytes reserved from the system.
    function capacity(self: &Arena): usize {
        return unsafe { (*self.state).total };
    }

    // Forget every value and keep the largest block for reuse.
    function reset(self: &mut Arena): void {
        const state = unsafe { &mut *self.state };
        while (state.blocks.length > 1) {
            const block = state.blocks.removeAt(0);
            unsafe { release(block.data, block.size); }
            state.total -= block.size;
        }
        state.used = 0;
    }

    function drop(self: &mut Arena): void {
        unsafe {
            for (const block of &(*self.state).blocks) { release(block.data, block.size); }
            dropInPlace(self.state);
            release(self.state, 1);
        }
    }
}
