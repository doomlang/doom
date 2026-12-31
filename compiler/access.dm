// Who may change something in a registry: tokens that `doom login` stores,
// tokens from the environment, and builds that prove what they are.
import { placeFrom } from "./paths.dm";
import { ask, isRemote, textAt } from "./requests.dm";
import { System, system } from "std/os";
import { clear, isInteractive, show, styleOf } from "./terminal.dm";
import { createDirectories, exists, readText, setMode, writeText } from "std/fs";
import { printError } from "std/io";
import { Json } from "std/json";
import { directory } from "std/path";
import { Command, environment, Stream } from "std/process";
import { Duration, Instant, sleep } from "std/time";
import { encodeComponent } from "std/uri";

type Step<T> = Result<T, String>;

const PUBLIC: str = "https://api.doompkg.org";

// Where people create accounts and tokens for the public registry.
const WEBSITE: str = "https://doompkg.org";

// Where packages come from: DOOM_REGISTRY, the server of the last login, or
// the public registry.
export function address(): String {
    const given = environment("DOOM_REGISTRY") ?? textAt(&credentials(), "default");
    return given.isEmpty() ? String.from(PUBLIC) : (given.stripSuffix("/") ?? given.asStr()).toString();
}

// Where a token for a registry comes from, for people who need one.
export function tokenPage(place: str): String | null {
    return place == PUBLIC ? Some(`${WEBSITE}/account/tokens`) : null;
}

function credentialsFile(): String | null {
    const own = placeFrom("DOOM_CREDENTIALS");
    if (own != null) { return own; }
    return (placeFrom("HOME") ?? placeFrom("APPDATA")).map((home) => `${home}/.config/doom/credentials.json`);
}

function credentials(): Json {
    const file = credentialsFile();
    if (file == null) { return Json.object(); }
    return Json.parse(&(readText(&file!).ok() ?? String.new())).ok() ?? Json.object();
}

// Remember the token of a registry for later commands.
export function login(url: str, secret: str): Step<String> {
    const place = (url.stripSuffix("/") ?? url).toString();
    if (!isRemote(&place)) { return Err(`'${url}' is not the URL of a registry`); }
    if (secret.isEmpty() || !secret.bytes().every((byte) => *byte > 32 && *byte < 127)) { return Err(String.from("the token is not valid")); }
    const reply = ask("GET", `${place}/api/v1/user`, secret, [])?;
    if (reply.status != 200) { return Err(`the registry answers: ${reply.problem()}`); }
    const file = credentialsFile().okOr(String.from("set DOOM_CREDENTIALS to a file for tokens"))?;
    let known = credentials();
    let tokens = (known.get("tokens") ?? &Json.object()).clone();
    tokens.set(&place, Json.from(secret));
    known.set("tokens", tokens);
    known.set("default", Json.from(&place));
    createDirectories(directory(&file)).mapErr((error) => `cannot create '${file}': ${error}`)?;
    // Nobody else may read the file, not even before it is complete.
    if (!exists(&file)) { writeText(&file, "{}").mapErr((error) => `cannot write '${file}': ${error}`)?; }
    const _ = setMode(&file, 0o600);
    writeText(&file, `${known}`).mapErr((error) => `cannot write '${file}': ${error}`)?;
    return Ok(`logged in to ${place} as ${textAt(&reply.json()?, "name")}`);
}

// A variable that has a value.
function setting(name: str): String | null {
    const value = environment(name);
    return value != null && !value!.isEmpty() ? value : null;
}

// What allows to change a package: DOOM_TOKEN, the identity of a build, or the
// token of the last login.
export function token(place: str, package: str): Step<String> {
    const own = setting("DOOM_TOKEN");
    if (own != null) { return Ok(own!); }
    const proof = identity(place)?;
    if (proof != null) { return exchange(place, package, &proof!); }
    const known = credentials();
    const found = (known.get("tokens") ?? &Json.Null).get(place).map((item) => item.asText() ?? "") ?? "";
    if (!found.isEmpty()) { return Ok(found.toString()); }
    if (environment("GITHUB_ACTIONS") == Some(String.from("true"))) {
        return Err(String.from("this build cannot prove what it is: give the job the permission 'id-token: write', or set DOOM_TOKEN"));
    }
    return Err(`use 'doom login${place == PUBLIC ? String.new() : ` ${place}`}' first, or set DOOM_TOKEN`);
}

// Trusted publishing

// What a service for builds signed about this build, or null when nothing
// did. See https://doompkg.org/publish#builds.
function identity(place: str): Step<String | null> {
    const given = setting("DOOM_ID_TOKEN");
    if (given != null) { return Ok(given); }
    const (url, secret) = (setting("ACTIONS_ID_TOKEN_REQUEST_URL"), setting("ACTIONS_ID_TOKEN_REQUEST_TOKEN"));
    if (url == null || secret == null) { return Ok(null); }
    const rules = ask("GET", `${place}/api/v1/trust`, "", [])?;
    // Registries without trusted publishing need a token.
    if (rules.status == 404) { return Ok(null); }
    const audience = textAt(&rules.json()?, "audience");
    const reply = ask("GET", `${url!}&audience=${encodeComponent(&audience)}`, &secret!, [])?;
    const proof = reply.status == 200 ? textAt(&reply.json()?, "value") : String.new();
    if (proof.isEmpty()) { return Err(`GitHub does not say what this build is: status ${reply.status}`); }
    return Ok(Some(proof));
}

// The registry gives a token for one package and some minutes.
function exchange(place: str, package: str, proof: str): Step<String> {
    let body = Json.object();
    body.set("token", Json.from(proof));
    body.set("package", Json.from(package));
    const reply = ask("POST", `${place}/api/v1/trust`, "", `${body}`.bytes())?;
    if (reply.status == 404) { return Err(`the registry has no package '${package}' yet, publish its first version with 'doom login'`); }
    if (reply.status != 200 && reply.status != 201) { return Err(reply.problem()); }
    return Ok(textAt(&reply.content()?, "token"));
}

// Logging in with the browser

// What the owner calls this computer.
function computerName(): String {
    const given = setting("COMPUTERNAME");
    if (given != null) { return given!; }
    if (system() == System.MacOs) {
        const name = printed("scutil", "--get ComputerName");
        if (!name.isEmpty()) { return name; }
    }
    return (printed("hostname", "").split(".").next() ?? "").toString();
}

function printed(program: str, arguments: str): String {
    let command = Command.new(program);
    for (const argument of arguments.split(" ")) { if (!argument.isEmpty()) { command.arg(argument); } }
    return match (command.capture(Some([]), Duration.fromSeconds(5))) {
        Ok(result) => String.fromUtf8Lossy(&result.stdout).trim().toString(),
        Err(_) => String.new(),
    };
}

// Try to show a page. Whoever has no browser here can open it elsewhere.
function open(url: str): bool {
    if (!isInteractive(2) || !isRemote(url) || environment("SSH_CONNECTION") != null) { return false; }
    if (!url.bytes().every((byte) => *byte > 32 && *byte < 127 && *byte != '"' && *byte != '\'')) { return false; }
    let command = Command.new(match (system()) {
        MacOs => "open",
        Windows => "rundll32",
        _ => "xdg-open",
    });
    // Without a screen this would start a browser in the terminal.
    if (system() == System.Linux && environment("DISPLAY") == null && environment("WAYLAND_DISPLAY") == null) { return false; }
    if (system() == System.Windows) { command.arg("url.dll,FileProtocolHandler"); }
    command.arg(url);
    command.stdin(Stream.Discard);
    command.stdout(Stream.Discard);
    command.stderr(Stream.Discard);
    let child = match (command.spawn()) { Ok(child) => child, Err(_) => { return false; } };
    // Some of these run as long as the browser.
    return match (child.waitFor(Duration.fromSeconds(2))) { Ok(status) => (status ?? 0) == 0, Err(_) => false };
}

// Let somebody allow this computer on the website. Null means that the
// registry only knows tokens.
export function askWebsite(url: str): Step<String | null> {
    const place = (url.stripSuffix("/") ?? url).toString();
    if (!isRemote(&place)) { return Err(`'${url}' is not the URL of a registry`); }
    let about = Json.object();
    about.set("name", Json.from(computerName()));
    const reply = ask("POST", `${place}/api/v1/device`, "", `${about}`.bytes())?;
    if (reply.status == 404) { return Ok(null); }
    if (reply.status != 201) { return Err(`the registry answers: ${reply.problem()}`); }
    const answer = reply.content()?;
    const (page, code) = (textAt(&answer, "url"), textAt(&answer, "code"));
    // The registry decides within reason.
    const number = (key: str, low: i64, high: i64): i64 => {
        const value = (answer.get(key) ?? &Json.Null).asInt() ?? high;
        return value < low ? low : value > high ? high : value;
    };
    const pause = Duration.fromSeconds(number("interval", 1, 10));
    const end = number("expires", 10, 1800);
    const style = styleOf(2);
    printError(`${open(&page) ? "Your browser shows this page" : "Open this page in a browser"}, where you can allow this computer:\n\n  ${style.cyan(&page)}\n\nIts code has to be ${style.bold(&code)}.`);
    show("waiting for your answer");
    let question = Json.object();
    question.set("device", Json.from(textAt(&answer, "device")));
    const body = `${question}`;
    const start = Instant.now();
    while (start.elapsed().seconds() < end as f64) {
        sleep(pause);
        // A connection that breaks for a moment is not the end.
        const reply = ask("POST", `${place}/api/v1/device/token`, "", body.bytes()).ok();
        if (reply == null || reply!.status >= 500 || reply!.status == 429) { continue; }
        if (reply!.status != 200) { return Err(reply!.problem()); }
        const answer = reply!.json()?;
        match (textAt(&answer, "state").asStr()) {
            "allowed" => {
                clear();
                return Ok(Some(textAt(&answer, "token")));
            },
            "refused" => { return Err(String.from("this computer was not allowed on the website")); },
            _ => {},
        }
    }
    return Err(String.from("this took too long, run 'doom login' again"));
}
