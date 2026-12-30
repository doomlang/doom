class H {} //! unknown word 'class', use 'struct', and 'interface' for common methods
function a(): void { var x = 1; } //! unknown word 'var', use 'let' or 'const'
function b(): void { let mut x = 1; } //! 'let' variables can always change, remove 'mut'
function c(): void { println(1 === 1); } //! use '==', which compares values
function d(): void { for (const x in [1]) {} } //! use 'of' to visit the elements
function e(): void { switch (1) { } } //! unknown word 'switch', use 'match'
function f(): void { throw new Error("x"); } //! unknown word 'throw', return an error with 'return Err(...);'
function g(): void { println(new Set()); } //! unknown word 'new', call a function of the type, such as 'Map.new()'
function h(value: [4]u8): void {} //! write the length after the type, as in '[u8; 4]'
