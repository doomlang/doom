// Fields that a literal takes from another value.
struct Named { name: String; count: i32; }

function main(): void {
    const first = Named { name: "a".toString(), count: 1 };
    const second = Named { ...first, count: 2 };
    println(first.count + second.count);
    println(first.name); //! 'first.name' was moved
}
