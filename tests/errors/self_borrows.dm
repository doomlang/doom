// A value that borrows from itself through a closure or an async function.
import { yieldNow } from "std/async";

struct Page { text: String; title: str; }

extend Page {
    async function cut(self: &mut Page): void { //! a captured value cannot be changed, moved, or mutably borrowed while it is mutably borrowed
        await yieldNow();
        self.title = self.text[1..];
    }

    async function keep(self: &mut Page): void {
        await yieldNow();
        self.title = self.title[1..];
    }

    async function take(self: &mut Page, other: str): void {
        await yieldNow();
        self.title = other;
    }
}

function page(): Page { return Page { text: `abc`, title: "title" }; }

async function main(): void {
    let first = page();
    await first.cut();
    first.text.push("x"); //! 'first.text' cannot be changed, moved, or mutably borrowed while it is mutably borrowed
    println(first.title); //! 'first.title' cannot be used while it is mutably borrowed

    let second = page();
    await second.keep();
    await second.keep();
    second.text.push("x");
    println(second.title);

    let third = page();
    let other = `other`;
    await third.take(&other);
    other.push("x"); //! 'other' cannot be changed, moved, or mutably borrowed while it is borrowed
    println(third.title);
}

function closures(): void {
    let first = page();
    const view = &mut first;
    const cut = () => { view.title = view.text[1..]; };
    cut();
    first.text.push("x"); //! cannot be changed, moved, or mutably borrowed while it is
    println(first.title); //! 'first.title' cannot be used while it is mutably borrowed

    let second = page();
    {
        const view = &mut second;
        const cut = move () => { view.title = view.text[1..]; };
        cut();
    }
    second.text.push("x"); //! cannot be changed, moved, or mutably borrowed while it is
    println(second.title); //! 'second.title' cannot be used while it is mutably borrowed

    let third = page();
    {
        const view = &mut third;
        const keep = move () => { view.title = view.title[1..]; };
        keep();
    }
    third.text.push("x");
    println(third.title);

    // Through a variable of the closure.
    let fourth = page();
    {
        const view = &mut fourth;
        const cut = move () => {
            const own = &mut *view; //! a captured value cannot be changed, moved, or mutably borrowed while it is mutably borrowed
            own.title = own.text[1..];
        };
        cut();
    }
    fourth.text.push("x"); //! cannot be changed, moved, or mutably borrowed while it is
    println(fourth.title); //! 'fourth.title' cannot be used while it is mutably borrowed
}

struct Chain { value: String; next: (&String) | null; }

async function link(left: &mut Chain, right: &Chain): void {
    await yieldNow();
    left.next = &right.value;
}

async function links(): void {
    let a = Chain { value: `a`, next: null };
    let b = Chain { value: `b`, next: null };
    await link(&mut a, &b);
    b.value.push("x"); //! cannot be changed, moved, or mutably borrowed while it is borrowed
    println(*a.next!);
}
