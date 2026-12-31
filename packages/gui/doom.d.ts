// Types of the object `doom` for pages that are written in TypeScript. Copy this
// file next to your sources.
export {};

interface DoomWindow {
    close(): void;
    minimize(): void;
    maximize(): void;
    restore(): void;
    toggleMaximize(): void;
    fullscreen(isFull?: boolean): void;
    setTitle(title: string): void;
    /** Move the window with the mouse. The attribute `data-drag` does the same. */
    drag(): void;
}

interface Doom {
    /** Call a function of the program. An error of the program rejects the promise. */
    call<Result = unknown>(name: string, value?: unknown): Promise<Result>;
    /** Listen for `emit` of the program. Returns a function that stops listening. */
    on<Value = unknown>(name: string, listener: (value: Value) => void): () => void;
    once<Value = unknown>(name: string, listener: (value: Value) => void): () => void;
    readonly window: DoomWindow;
}

declare global {
    const doom: Doom;
    interface Window {
        readonly doom: Doom;
    }
}
