import { embedBytes, embedDirectory, embedText } from "std/embed";
import { assertEqual } from "std/testing";

const PAGE = embedText("../files/pages/index.html");

test "files are part of the program" {
    assertEqual(PAGE, "<h1>Grüße</h1>\n");
    assert(embedBytes("../files/pages/images/dot.bin") == [0xff, 0, 1, '"', '?', '\n']);
    assertEqual(embedBytes("../files/pages/none.txt").length, 0);
}

test "files of a directory" {
    const files = embedDirectory("../files/pages");
    assert(files.map((file) => file.0).join(" ") == "images/dot.bin index.html none.txt");
    assertEqual(files.map((file) => file.1.length as i32).toVector(), Vector.of([6, 17, 0]));
    assert(files[1].1 == PAGE.bytes());
}

test "files at compile time" {
    const lines = comptime { embedText("../files/pages/index.html").lines().count() };
    assertEqual(lines, 1);
}
