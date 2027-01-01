#!/bin/bash
# Builds a program with the command gui, installs it, and lets it replace itself with
# its next version. Needs a screen, Python, and the variable DOOM with the compiler.
#
#     DOOM=../../build/doom bash tests/bundle.sh [TEMPLATE]
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
export DOOM=$(cd "$(dirname "$DOOM")" && pwd)/$(basename "$DOOM")
work=$(mktemp -d)
system=$(uname -s)
python=$(command -v python3 || command -v python)
exe=
case $system in MINGW* | MSYS*) exe=.exe system=Windows here=$(cygpath -m "$here") DOOM=$(cygpath -m "$DOOM") work=$(cygpath -m "$work") ;; esac
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

(cd "$here" && "$DOOM" build --release -o "$work/gui$exe")
gui=$work/gui$exe
cd "$work"
"$gui" key > key.txt
# Git for Windows takes a key that starts with a slash for a path.
export MSYS2_ENV_CONV_EXCL=DOOM_GUI_KEY
export DOOM_GUI_KEY=$(tail -n 1 key.txt | tr -d '\r')

# The page and the program tell in a file which version runs.
"$gui" new sample --template "${1:-plain}" --local "$here"
cd sample
mkdir -p extra
echo "a resource" > extra/note.txt
port=$((20000 + RANDOM % 20000))
"$python" - "$port" <<'PYTHON'
import re, sys
key = re.search('^key = "(.*)"', open('../key.txt').read(), re.M).group(1)
text = open('doom.toml').read()
text = text.replace('icon = "icon.png"\n', f'''icon = "icon.png"
publisher = "DOOM <tests@example.com>"
resources = ["extra"]
schemes = ["doom-sample"]

[[gui.files]]
name = "Sample"
extensions = ["doomsample"]

[gui.updates]
address = "http://127.0.0.1:{sys.argv[1]}/latest.json"
key = "{key}"
''', 1)
open('doom.toml', 'w').write(text)
PYTHON
pages=web
[ ! -f web/package.json ] || pages=web/dist
cat > src/main.dm <<DOOM
import { App, Assets, Feature, WindowEvent } from "pkg/gui";
import { embedDirectory, embedText } from "std/embed";
import { exists, readText, writeText } from "std/fs";
import { Json } from "std/json";
import { environment } from "std/process";

const SCRIPT = \`(async () => {
    try {
        const update = await doom.updates.check();
        await doom.call('log', 'page ' + (update ? update.version : 'none'));
        if (update) await doom.updates.install(); else await doom.call('end');
    } catch (error) { await doom.call('log', 'error ' + error.message); await doom.call('end'); }
})()\`;

function log(text: str): void {
    const path = environment("SAMPLE_LOG").expect("SAMPLE_LOG");
    const before = exists(&path) ? readText(&path).expect("read") : String.new();
    writeText(&path, &\`\${before}\${text}\n\`).expect("write");
}

function main(): void {
    const app = App.fromPackage(embedText("../doom.toml")).expect("start");
    log(&\`start \${app.version()} \${readText(&\`\${app.resources()}/extra/note.txt\`).ok() ?? "no resource".toString()}\`.trim());
    if (!app.useDevelopment()) { app.setAssets(Assets.files(&embedDirectory("../$pages"))); }
    app.offer([Feature.Updates]);
    app.handle("log", (text: String) => log(&text));
    const own = app.remote();
    app.handle("end", move (_: Json) => own.stop());
    const window = app.open().expect("open");
    const other = window.share();
    window.onEvent(move (event) => { if (event is WindowEvent.Loaded) { other.runScript(SCRIPT); } });
    app.run();
}
DOOM

# During development, there is no server with updates, so the program ends at once.
SAMPLE_LOG=$work/dev.txt "$gui" dev
cat ../dev.txt
grep -q "start 0.1.0 a resource" ../dev.txt
grep -q "error cannot look for updates" ../dev.txt
if (echo > /dev/tcp/127.0.0.1/5173) 2>/dev/null || (echo > /dev/tcp/::1/5173) 2>/dev/null; then
    echo "the server for the pages still runs"
    exit 1
fi

"$gui" build
mv target/bundle ../one
sed -i.old 's/^version = "0.1.0"/version = "0.2.0"/' doom.toml
"$gui" build
mv target/bundle ../two
cd ..
"$gui" updates two/update-*.json --output two/latest.json --notes "Better"
ls -l one two
"$python" -m http.server "$port" --bind 127.0.0.1 --directory two > server.txt 2>&1 &
# A slow machine needs a while until the server answers.
for _ in $(seq 30); do (echo > "/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 1; done

[ -z "${CI:-}" ] || set -x
export SAMPLE_LOG=$work/log.txt
wait_for() {
    for _ in $(seq 40); do
        if grep -q "$1" log.txt 2>/dev/null; then return 0; fi
        if grep -q "^error" log.txt 2>/dev/null; then break; fi
        sleep 1
    done
    echo "the program did not write '$1'"
    cat log.txt server.txt output.txt
    exit 1
}
# In the background, so that a program that stays open cannot stop this test.
run() { "$@" > output.txt 2>&1 & }
case $system in
Darwin)
    hdiutil verify -quiet one/sample-0.1.0-*.dmg
    codesign --verify --deep --strict one/Sample.app
    mkdir apps
    cp -R one/Sample.app apps/
    run apps/Sample.app/Contents/MacOS/sample
    wait_for "page none"
    codesign --verify --deep --strict apps/Sample.app
    grep -q '<string>0.2.0</string>' apps/Sample.app/Contents/Info.plist
    ;;
Linux)
    tar -xzf one/sample-0.1.0-*.tar.gz
    run sample-0.1.0/sample
    wait_for "page none"
    if [ -n "${CI:-}" ]; then
        mv log.txt archive.txt
        sudo dpkg -i two/sample-0.2.0-*.deb
        dpkg -s sample | grep '^Status: install ok installed'
        run sample
        wait_for "page none"
        grep -q 'x-scheme-handler/doom-sample' /usr/share/applications/com.example.sample.desktop
        [ -z "$(command -v desktop-file-validate)" ] || desktop-file-validate /usr/share/applications/com.example.sample.desktop
        sudo dpkg -r sample
        [ ! -e /usr/bin/sample ]
        cat archive.txt log.txt > both.txt
        mv both.txt log.txt
    fi
    ;;
Windows)
    place=$(cygpath -u "$LOCALAPPDATA")/Programs/sample
    MSYS_NO_PATHCONV=1 ./one/sample-0.1.0-*-setup.exe /S
    ls -l "$place"
    menu=$(cygpath -u "$APPDATA")/Microsoft/Windows/Start\ Menu/Programs/Sample.lnk
    [ -f "$menu" ]
    MSYS_NO_PATHCONV=1 reg query 'HKCU\Software\Classes\doom-sample\shell\open\command' /ve
    run "$place/sample.exe"
    wait_for "page none"
    MSYS_NO_PATHCONV=1 reg query 'HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\com.example.sample' /v DisplayVersion | grep 0.2.0
    MSYS_NO_PATHCONV=1 "$place/uninstall.exe" /S
    for _ in $(seq 40); do [ -d "$place" ] || [ -f "$menu" ] || break; sleep 1; done
    sleep 1
    [ ! -d "$place" ] && [ ! -f "$menu" ]
    ! MSYS_NO_PATHCONV=1 reg query 'HKCU\Software\Classes\doom-sample' 2>/dev/null
    if [ -n "${CI:-}" ]; then
        # With its windows, for the pictures
        mv log.txt before.txt
        pwsh -File "$here/tests/setup.ps1" -Setup "$(ls "$work"/two/sample-0.2.0-*-setup.exe)" -Program "$(cygpath -w "$place/sample.exe")" -Pictures "$here/pictures"
        wait_for "page none"
        MSYS_NO_PATHCONV=1 "$place/uninstall.exe" /S
        cat before.txt log.txt > both.txt
        mv both.txt log.txt
    fi
    ;;
esac
cat log.txt
grep -q "start 0.1.0 a resource" log.txt
grep -q "page 0.2.0" log.txt
grep -q "start 0.2.0 a resource" log.txt
echo "the program replaced itself"
