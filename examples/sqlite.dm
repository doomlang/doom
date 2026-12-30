// Calls a C library through its header. Build it with
//     doom run --link -lsqlite3 examples/sqlite.dm
// or set `links = ["-lsqlite3"]` in the doom.toml of a package.
import c "sqlite3.h";
import { CString, fromC } from "std/c";

struct Database implements Drop {
    private handle: *mut c.sqlite3;

    function open(path: str): Result<Database, String> {
        const name = CString.from(path).okOr(String.from("the path contains a zero byte"))?;
        let handle = 0 as *mut c.sqlite3;
        const status = unsafe { c.sqlite3_open(name.pointer(), &mut handle) };
        const database = Database { handle: handle };
        return status == c.SQLITE_OK ? Ok(database) : Err(database.problem());
    }

    private function problem(self: &Database): String {
        return unsafe { fromC(c.sqlite3_errmsg(self.handle)) } ?? String.new();
    }

    // Run a statement and return its rows as text.
    function query(self: &Database, sql: str): Result<Vector<Vector<String>>, String> {
        let statement = 0 as *mut c.sqlite3_stmt;
        let rows = Vector<Vector<String>>.new();
        unsafe {
            const status = c.sqlite3_prepare_v2(self.handle, sql.pointer, sql.length as i32, &mut statement, 0 as *mut *const u8);
            if (status != c.SQLITE_OK) { return Err(self.problem()); }
            defer { const _ = c.sqlite3_finalize(statement); }
            while (c.sqlite3_step(statement) == c.SQLITE_ROW) {
                let row = Vector<String>.new();
                for (const i of 0..c.sqlite3_column_count(statement)) {
                    row.push(fromC(c.sqlite3_column_text(statement, i)) ?? String.new());
                }
                rows.push(row);
            }
        }
        return Ok(rows);
    }

    function drop(self: &mut Database): void {
        const _ = unsafe { c.sqlite3_close(self.handle) };
    }
}

function main(): Result<void, String> {
    const database = Database.open(":memory:")?;
    database.query("create table languages (name text, year integer)")?;
    database.query("insert into languages values ('C', 1972), ('DOOM', 2026)")?;
    for (const row of &database.query("select name, year from languages order by year desc")?) {
        println(row.join(" "));
    }
    return Ok();
}
