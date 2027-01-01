// Views that `??` and branches give end before the text that they refer to.
struct User { name: String | null; }

function load(isThere: bool): String | null { return isThere ? `abc` : null; }

function escaped(): str {
    return load(true) ?? "none"; //! does not live long enough
}

function parameter(user: User): str {
    return user.name ?? "none"; //! 'user' does not live long enough
}

function borrowed(user: &User): str { return user.name ?? "none"; }

function changed(): void {
    let user = User { name: `Ada` };
    const name = user.name ?? "none";
    user.name = null; //! 'user.name' cannot be changed
    println(name);
}

function branches(isLong: bool, count: i32): str {
    let text = "";
    { const long = `${count} items`; text = isLong ? long : "items"; } //! 'long' does not live long enough
    println(text);
    return match (count) { 0 => "none", 1 => `${count}`, _ => "many" }; //! does not live long enough
}

function main(): void {}
