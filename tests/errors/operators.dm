// Operators of own types.
struct Plain { x: i32; }
struct Half { x: i32; function add(self: &Half, o: &Half): Half { return Half { x: 1 }; } }
struct V implements Scale<f32> { x: f32; function scale(self: &V, f: f32): V { return V { x: f }; } }
function sum<T extends Add>(a: T, b: T): T { return a + b; }
function operators(): void {
    const p = Plain { x: 1 };
    const _a = p + p; //! operator '+' needs Plain to implement Add
    const _b = p % 3; //! operator '%' needs Plain to implement Remainder
    const _c = -p; //! operator '-' needs Plain to implement Negate
    const _d = Half { x: 1 } + Half { x: 2 }; //! operator '+' needs Half to implement Add
    const v = V { x: 1.0 };
    const f: f64 = 2.0;
    const _e = v * f; //! V can be scaled by f32, found f64
    const _f = v + v; //! operator '+' needs V to implement Add
    const _g = v / 2.0; //! operator '/' needs V to implement Divide
    const _h = p & p; //! operator '&' does not accept Plain
    const _i = sum(p, p); //! Plain does not implement Add
    const _j = sum("a", "b"); //! str does not implement Add
}
function bits(flags: u32): bool { return flags & 4 != 0; } //! found u32 and bool, comparisons come first, use parentheses
