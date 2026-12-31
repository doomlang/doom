const input = document.querySelector('input');
const answer = document.querySelector('p');

document.querySelector('form').addEventListener('submit', async (event) => {
    event.preventDefault();
    // The function "greet" is in src/main.dm.
    answer.textContent = await doom.call('greet', input.value);
});
