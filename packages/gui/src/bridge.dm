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

    // 'data-drag' makes a part of the page move the window, like a title bar.
    window.addEventListener('mousedown', (event) => {
        if (event.button !== 0 || !(event.target instanceof Element) || !event.target.closest('[data-drag]')) return;
        if (event.target.closest('button, a, input, select, textarea, [data-no-drag]')) return;
        event.preventDefault();
        if (event.detail === 2) doom.window.toggleMaximize(); else doom.window.drag();
    });
})`;
