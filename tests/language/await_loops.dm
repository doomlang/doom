// Loops over items that take a while to arrive.
import { yieldNow } from "std/async";

struct Count { left: i32; }

extend Count {
    async function nextAsync(self: &mut Count): i32 | null {
        await yieldNow();
        if (self.left == 0) { return null; }
        self.left -= 1;
        return self.left;
    }
}

struct Words { left: i32; }

extend Words {
    async function nextAsync(self: &mut Words): (String, i32) | null {
        await yieldNow();
        self.left -= 1;
        return self.left < 0 ? null : (`w${self.left}`, self.left);
    }
}

async function firstWord(): String | null {
    for await (const (word, number) of Words { left: 3 }) { if (number == 1) { return word; } }
    return null;
}

test "a loop waits for its items" {
    let seen = Vector.new();
    for await (const item of Count { left: 3 }) { seen.push(item); }
    assert(seen == [2, 1, 0]);
}

test "labels, break, and continue" {
    let count = Count { left: 6 };
    let sum = 0;
    outer: for await (const item of &mut count) {
        for (const i of 0..3) {
            if (item == 4 && i == 1) { continue outer; }
            if (item == 1) { break outer; }
            await yieldNow();
            sum += item;
        }
    }
    assert(sum == 5 * 3 + 4 + 3 * 3 + 2 * 3);
    assert(count.left == 1);
}

test "items with parts that can change" {
    let text = ``;
    for await (let (word, number) of Words { left: 2 }) {
        word.push("!");
        await yieldNow();
        text.push(`${word}${number} `);
    }
    assert(text == "w1!1 w0!0 ");
    assert(await firstWord() == "w1");
}

test "an async block ends with its value" {
    assert(await async { await yieldNow(); 5 } == 5);
    const text = `a`;
    assert(await async move { text } == "a");
    await (await async { yieldNow() });
}

struct Rest { text: str; }

extend Rest {
    async function word(self: &mut Rest): str | null {
        await yieldNow();
        if (self.text.isEmpty()) { return null; }
        const length = self.text.indexOf(" ") ?? self.text.length;
        const found = self.text[..length];
        self.text = self.text[(length + 1).min(self.text.length)..];
        return found;
    }
}

test "async methods replace the views of their value" {
    let rest = Rest { text: "a bc def g" };
    assert(await rest.word() == "a");
    assert(await rest.word() == "bc");
    let count = 0;
    while (await rest.word() is Some(_)) { count += 1; }
    assert(count == 2 && rest.text.isEmpty());
}
