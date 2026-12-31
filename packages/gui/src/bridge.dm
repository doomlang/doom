// The object `doom` of every page, in JavaScript.
//
// Only pages of the program get it, and only the main frame knows the token that
// starts every message, so that a foreign page in a frame can call nothing.
export const BRIDGE = `(function (token, origins) {
    'use strict';
    const origin = location.origin === 'null' ? location.protocol + '//' + location.host : location.origin;
    if (window.top !== window || !origins.includes(origin) || window.doom) return;
    const handlers = window.webkit && window.webkit.messageHandlers;
    const port = handlers && handlers.doom ? handlers.doom : window.chrome.webview;
    const post = port.postMessage.bind(port);
    const write = JSON.stringify;
    const waiting = new Map();
    const listeners = new Map();
    let last = 0;

    const send = (id, name, value) => post(token + write([id, name, value === undefined ? null : value]));
    const call = (name, value) => new Promise((resolve, reject) => {
        last += 1;
        waiting.set(last, { resolve, reject });
        try { send(last, String(name), value); } catch (error) { waiting.delete(last); reject(error); }
    });
    const on = (name, listener) => {
        if (!listeners.has(name)) listeners.set(name, new Set());
        listeners.get(name).add(listener);
        return () => { listeners.get(name).delete(listener); };
    };
    const filled = (options = {}) => ({ title: options.title || '', name: options.name || '', filters: Object.entries(options.filters || {}).map(([name, endings]) => [name, [].concat(endings).join()]) });
    const order = (name) => (value) => { send(0, 'window.' + name, value); };
    const doom = {
        call,
        on,
        once(name, listener) {
            const stop = on(name, (value) => { stop(); listener(value); });
            return stop;
        },
        window: Object.freeze({
            close: order('close'), minimize: order('minimize'), maximize: order('maximize'), restore: order('restore'),
            toggleMaximize: order('toggleMaximize'), fullscreen: order('fullscreen'), setTitle: order('setTitle'), drag: order('drag'),
            show: order('show'), hide: order('hide'), print: order('print'),
            setSize: (width, height) => { send(0, 'window.setSize', [Math.round(width), Math.round(height)]); },
        }),
        // These work when the program has called 'app.offer' for them.
        notify: (title, text = '') => call('gui.notify', [title, text]),
        openLink: (address) => call('gui.openLink', address),
        clipboard: Object.freeze({ read: () => call('gui.readClipboard'), write: (text) => call('gui.writeClipboard', text) }),
        dialog: Object.freeze({
            chooseFile: (options) => call('gui.chooseFile', filled(options)),
            chooseFiles: (options) => call('gui.chooseFiles', filled(options)),
            chooseDirectory: (options) => call('gui.chooseDirectory', filled(options)),
            chooseNewFile: (options) => call('gui.chooseNewFile', filled(options)),
            message: (title, text = '') => call('gui.message', [title, text]),
            confirm: (title, text = '') => call('gui.confirm', [title, text]),
        }),
        settings: Object.freeze({
            get: (name, usual = null) => call('gui.getSetting', name).then((value) => value === null ? usual : value),
            set: (name, value) => call('gui.setSetting', [name, value]),
        }),
        updates: Object.freeze({
            check: () => call('gui.checkForUpdate'),
            install: (listen) => {
                const stop = listen ? on('gui.update', listen) : () => {};
                return call('gui.installUpdate').finally(stop);
            },
        }),
    };
    Object.defineProperty(doom, '$answer', { value(id, isFine, value) {
        const call = waiting.get(id);
        waiting.delete(id);
        if (call) { if (isFine) call.resolve(value); else call.reject(new Error(value)); }
    } });
    Object.defineProperty(doom, '$event', { value(name, value) {
        for (const listener of [...(listeners.get(name) || [])]) {
            try { listener(value); } catch (error) { console.error(error); }
        }
    } });
    Object.defineProperty(window, 'doom', { value: Object.freeze(doom) });

    // The web view of macOS has no dialog for this function.
    if (navigator.platform.startsWith('Mac')) window.print = () => { doom.window.print(); };

    // Only the program can read the paths of files. The other systems tell it
    // without help from the page.
    if (window.chrome && port.postMessageWithAdditionalObjects) {
        const pass = port.postMessageWithAdditionalObjects.bind(port);
        window.addEventListener('drop', (event) => {
            const files = [...(event.dataTransfer ? event.dataTransfer.files : [])];
            if (files.length) pass(token + 'drop ' + Math.round(event.clientX) + ' ' + Math.round(event.clientY), files);
        }, true);
    }
    // A file that is dropped next to the place for it must not replace the page.
    for (const name of ['dragover', 'drop']) {
        window.addEventListener(name, (event) => { if (!event.defaultPrevented) event.preventDefault(); });
    }

    // 'data-drag' makes a part of the page move the window, like a title bar.
    window.addEventListener('mousedown', (event) => {
        if (event.button !== 0 || !(event.target instanceof Element) || !event.target.closest('[data-drag]')) return;
        if (event.target.closest('button, a, input, select, textarea, [data-no-drag]')) return;
        event.preventDefault();
        if (event.detail === 2) doom.window.toggleMaximize(); else doom.window.drag();
    });
})`;
