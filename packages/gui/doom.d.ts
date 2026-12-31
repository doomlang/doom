// Types of the object `doom` for pages that are written in TypeScript. Copy this
// file next to your sources. `gui new` does that for you.
export {};

interface DoomWindow {
    close(): void;
    minimize(): void;
    maximize(): void;
    restore(): void;
    toggleMaximize(): void;
    fullscreen(isFull?: boolean): void;
    show(): void;
    hide(): void;
    print(): void;
    setTitle(title: string): void;
    setSize(width: number, height: number): void;
    /** Move the window with the mouse. The attribute `data-drag` does the same. */
    drag(): void;
}

interface DoomFileOptions {
    title?: string;
    /** Endings by their names, such as `{ Pictures: ['png', 'jpg'] }`. */
    filters?: Record<string, string | string[]>;
}

interface DoomUpdate {
    version: string;
    notes: string;
    /** Bytes to download. */
    size: number;
}

interface Doom {
    /** Call a function of the program. An error of the program rejects the promise. */
    call<Result = unknown>(name: string, value?: unknown): Promise<Result>;
    /** Listen for `emit` of the program. Returns a function that stops listening. */
    on<Value = unknown>(name: string, listener: (value: Value) => void): () => void;
    once<Value = unknown>(name: string, listener: (value: Value) => void): () => void;
    readonly window: DoomWindow;

    // The rest works after `app.offer` in the program.

    /** Show a message of the system. False when it has none. `Feature.Notifications` */
    notify(title: string, text?: string): Promise<boolean>;
    /** Open a web or mail address in the browser. `Feature.Links` */
    openLink(address: string): Promise<boolean>;
    /** `Feature.Clipboard` */
    readonly clipboard: {
        read(): Promise<string | null>;
        write(text: string): Promise<void>;
    };
    /** Dialogs give the paths of files, or null after "Cancel". `Feature.Dialogs` */
    readonly dialog: {
        chooseFile(options?: DoomFileOptions): Promise<string | null>;
        chooseFiles(options?: DoomFileOptions): Promise<string[]>;
        chooseDirectory(options?: { title?: string }): Promise<string | null>;
        chooseNewFile(options?: DoomFileOptions & { name?: string }): Promise<string | null>;
        message(title: string, text?: string): Promise<void>;
        confirm(title: string, text?: string): Promise<boolean>;
    };
    /** Values that stay when the program ends. `Feature.Settings` */
    readonly settings: {
        get<Value = unknown>(name: string, usual?: Value): Promise<Value>;
        set(name: string, value: unknown): Promise<void>;
    };
    /** New versions of the program. `Feature.Updates` */
    readonly updates: {
        check(): Promise<DoomUpdate | null>;
        /** Install what `check` found, and start the program again. */
        install(listen?: (percent: number) => void): Promise<void>;
    };
}

declare global {
    const doom: Doom;
    interface Window {
        readonly doom: Doom;
    }
}
