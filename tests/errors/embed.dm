import { embedDirectory, embedText } from "std/embed";

function main(): void {
    const path = "text.dm".toString();
    const _ = embedText(&path); //! the path for 'embedText' must be a literal
    const _ = embedText("/etc/hosts"); //! the path for 'embedText' starts at the directory of this file
    const _ = embedText("missing.txt"); //! cannot read 'tests/errors/missing.txt': not found
    const _ = embedDirectory("missing"); //! cannot read 'tests/errors/missing'
    const _ = embedText("../files/pages/images/dot.bin"); //! is not valid text, use 'embedBytes'
}
