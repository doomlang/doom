// Read and write 500,000 JSON objects three times.
import { Json } from "std/json";
function main(): void {
    let text = String.from("[");
    for (const i of 0..500000) { text.push(`${i == 0 ? "" : ","}{"id":${i},"name":"user ${i}","score":${i}.5,"tags":["a","b"],"ok":true}`); }
    text.push("]");
    let total = 0.0;
    for (const _ of 0..3) {
        const all = Json.parse(&text).expect("json");
        for (const item of all.asArray()) { total += item.get("score")!.asNumber() ?? 0.0; }
        total += all.toString().length as f64;
    }
    println(total as i64);
}
