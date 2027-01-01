// Functions that have other names in other languages.
function main(): void {
    const home = getenv("HOME"); //! unknown name 'getenv', use 'environment' of std/process
    let groups = Map<String, i32>.new();
    groups.entry("a"); //! has no method 'entry', 'getOrSet(key, value)' adds what is missing
}
