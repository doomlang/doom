// Imports C headers and calls the functions they declare.
import { supported, Workspace } from "./workspace.dm";

const HEADER = `#include <stddef.h>
#define LIMIT (1 << 4)
#define MASK 0xFFFF0000u
#define NAME "shapes"
#define RATIO 0.5
#define SQUARE(x) ((x) * (x))
typedef struct node { int value; struct node *next; union { int whole; float part; } data; struct { char tag[4]; }; } node;
typedef struct { double x, y; } point;
struct packed { unsigned small : 3; };
struct hidden;
typedef struct hidden hidden_t;
enum color { RED, GREEN = 5, BLUE };
typedef enum { LOW = -1, HIGH } level;
typedef int (*compare)(const void *, const void *);
typedef size_t (*reader)(void *to, size_t size, void *(*allocate)(size_t));
hidden_t *hidden_new(int type);
int hidden_type(const hidden_t *, enum color match, level);
int packed_get(struct packed *value);
struct packed packed_make(void);
point point_add(point left, const point *right);
int sum(node *first, compare with);
int count(const char *format, ...);
long double wide(void);
void (*choose(int which))(int);
extern int fills[2][3];
extern int level_count;
extern const char *const title;
extern const int unsized[];
int total(int rows[2][3], char **names);
static inline int hidden_inline(int a) { return a; }
`;

const SOURCE = `#include "shapes.h"
#include <stdarg.h>
#include <string.h>
struct hidden { int type; };
hidden_t *hidden_new(int type) { static hidden_t only; only.type = type; return &only; }
int hidden_type(const hidden_t *value, enum color color, level level) { return value->type * 100 + color * 10 + level; }
int packed_get(struct packed *value) { return value->small; }
struct packed packed_make(void) { struct packed p = {5}; return p; }
point point_add(point left, const point *right) { left.x += right->x; left.y += right->y; return left; }
int sum(node *first, compare with) {
    int total = 0;
    for (; first; first = first->next) total += first->value + first->data.whole + first->tag[3] + with(first, first);
    return total;
}
int fills[2][3];
int level_count = 7;
const char *const title = "Shapes";
int count(const char *format, ...) { va_list list; va_start(list, format); int value = va_arg(list, int); va_end(list); return value + (int)strlen(format); }
long double wide(void) { return 1; }
void (*choose(int which))(int) { (void)which; return 0; }
int total(int rows[2][3], char **names) { return rows[1][2] + names[0][0]; }
`;

const PROGRAM = `import c "./shapes.h";
import c "string.h";

extern "C" function one(_left: *const void, _right: *const void): i32 {
    return 1;
}

function main(): void {
    println(\`\${c.LIMIT} \${c.MASK} \${c.RATIO} \${c.GREEN} \${c.BLUE} \${c.LOW}\`);
    unsafe {
        println(c.strlen(c.NAME));
        const item: *mut c.hidden_t = c.hidden_new(7);
        println(c.hidden_type(item, c.BLUE, c.HIGH));
        const end = c.point_add(c.point { x: 1.0, y: 2.0 }, &c.point { x: 0.5, y: 0.5 });
        println(\`\${end.x} \${end.y}\`);
        let last = c.node {
            value: 1, next: 0 as *mut c.node, data: c.node_1 { whole: 10 }, unnamed1: c.node_2 { tag: [0, 0, 0, 100] },
        };
        println(c.sum(&mut last, one));
        println(c.count(c"%d", 40));
        let rows: [[i32; 3]; 2] = [[1, 2, 3], [4, 5, 6]];
        let names = [c"A" as *mut u8];
        println(c.total(&mut rows[0], &mut names[0]));
        c.level_count += 1;
        c.fills[1][2] = c.level_count;
        println(\`\${c.level_count} \${c.fills[1][2]} \${c.strlen(c.title)}\`);
    }
}
`;

test "programs use the declarations of C headers" {
    if (!supported()) { return; }
    const space = Workspace.new("headers");
    space.write("shapes.h", HEADER);
    space.write("shapes.c", SOURCE);
    space.write("main.dm", PROGRAM);
    const output = space.doom(".", ["run", "--link", "shapes.c", "main.dm"]);
    assert(output == "16 4294901760 0.5 5 6 -1\n6\n760\n1.5 2.5\n112\n42\n71\n8 8 6\n");
}

test "missing headers and declarations are errors" {
    if (!supported()) { return; }
    const space = Workspace.new("no-headers");
    space.write("a.dm", "import c \"missing.h\";\nfunction main(): void { unsafe { c.run(); } }\n");
    assert(space.errors("a.dm").contains("a.dm:1:10: error: 'missing.h' file not found"));
    space.write("shapes.h", HEADER);
    space.write("b.dm", "import c \"./shapes.h\";\nfunction main(): void { unsafe { c.packed_make(); } }\n");
    assert(space.errors("b.dm").contains("error: module 'c' does not export a value named 'packed_make'"));
}
