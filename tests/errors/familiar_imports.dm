// Imports of functions that have other names in other languages.
import { readFile } from "std/fs"; //! does not export 'readFile', use 'readText' of std/fs
import { args, arguments } from "std/process"; //! does not export 'arguments', use 'args' of std/process
import { shrink } from "std/base64"; //! does not export 'shrink', it has 'decode', 'encode', 'encodeUrl'

function main(): void {}
