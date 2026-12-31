const text = document.querySelector('#text');
const fileName = document.querySelector('#name');
const count = document.querySelector('#count');
const status = document.querySelector('#status');

let isChanged = false;

function update(changed) {
    const words = text.value.split(/\s+/).filter(Boolean).length;
    count.textContent = `${words} ${words === 1 ? 'word' : 'words'}`;
    if (changed === isChanged) return;
    isChanged = changed;
    // The program asks before it closes a window with changes.
    doom.call('changed', changed);
}

const actions = {
    async new() {
        await doom.call('new');
        text.value = '';
        fileName.textContent = 'Untitled';
        update(false);
    },
    async open() {
        const file = await doom.call('open');
        if (!file) return;
        text.value = file.text;
        fileName.textContent = file.name;
        update(false);
    },
    async save() { await store('save'); },
    async saveAs() { await store('saveAs'); },
};

async function store(name) {
    const saved = await doom.call(name, text.value);
    if (!saved) return;
    fileName.textContent = saved;
    status.textContent = 'Saved';
    setTimeout(() => { status.textContent = ''; }, 2000);
    update(false);
}

async function run(name) {
    // An error of the program arrives here as an exception with its message.
    try { await actions[name](); } catch (error) { status.textContent = error.message; }
    text.focus();
}

for (const button of document.querySelectorAll('[data-do]')) button.onclick = () => run(button.dataset.do);
text.oninput = () => update(true);
doom.on('menu', run);
update(false);
