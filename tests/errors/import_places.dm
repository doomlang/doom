// Imports from the wrong module name the right one.
import { Mutex } from "std/box"; //! import it from "std/sync"
import { sha256 } from "std/hash"; //! use 'Sha256.digest' of std/hash
import { pritn } from "std/io"; //! did you mean 'print'
import { nothingLikeThis } from "std/io"; //! does not export 'nothingLikeThis'
