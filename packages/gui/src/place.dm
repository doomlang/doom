// Windows that appear where they were the last time.
import { FromJson, ToJson } from "std/json";
import { doom_gui_screens, take } from "./native.dm";
import { Directory, directoryOf, Settings } from "./directory.dm";

// Without the frame of the window.
export struct Place implements FromJson, ToJson {
    x: i32;
    y: i32;
    width: i32;
    height: i32;
    isMaximized: bool = false;
}

function fileOf(identifier: str): Settings | null {
    return directoryOf(Directory.Config, identifier).ok().map((path) => Settings.load(&`${path}/windows.json`));
}

export function storePlace(identifier: str, name: str, place: &Place): void {
    if (fileOf(identifier) is Some(file)) { const _ = file.set(name, place); }
}

// Null for a place that is on no screen anymore.
export function storedPlace(identifier: str, name: str): Place | null {
    const place = fileOf(identifier)?.get<Place>(name)?;
    const isSeen = screens().some((screen) => {
        const area = &screen.free;
        return place.x + 80 < area.x + area.width && place.x + place.width > area.x + 80 && place.y >= area.y - 10 && place.y + 40 < area.y + area.height;
    });
    return isSeen && place.width > 0 && place.height > 0 ? Some(place) : null;
}

// Counted from the top left corner of the main screen.
export struct Area implements ToJson {
    x: i32;
    y: i32;
    width: i32;
    height: i32;
}

export struct Screen implements ToJson {
    area: Area;
    // Without the menu bar, the dock, and the task bar.
    free: Area;
    // 2 when a point of the page has two dots in each direction.
    scale: f64;
    isMain: bool;
}

export function screens(): Vector<Screen> {
    let screens = Vector<Screen>.new();
    const text = unsafe { take(doom_gui_screens()) } ?? return screens;
    for (const line of text.split("\n")) {
        const n = line.split(" ").filterMap((part) => part.parseI32()).collect();
        if (n.length != 10) { continue; }
        screens.push(Screen {
            area: Area { x: n[0], y: n[1], width: n[2], height: n[3] }, free: Area { x: n[4], y: n[5], width: n[6], height: n[7] },
            scale: n[8] as f64 / 100.0, isMain: n[9] == 1,
        });
    }
    return screens;
}
