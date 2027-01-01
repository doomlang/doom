// Messages about the number of arguments show what belongs there.
import { TcpListener } from "std/net";

function area(width: f64, height: f64 = 1.0): f64 { return width * height; }

function main(): void {
    const _ = TcpListener.bind("127.0.0.1:0"); //! 'bind' expects 2 arguments, found 1, it takes (host: str, port: u16)
    println(area()); //! 'area' expects 1 to 2 arguments, found 0, it takes (width: f64, height: f64)
    println("a,b".split()); //! 'split' expects 1 argument, found 0, it takes (separator: str)
    let sizes = [3, 1];
    sizes.sortBy((size) => size); //! this function takes 1 parameter, expected 2, use 'sortByKey' to order by one value of each item
    println(u8.LARGEST); //! u8 has no constant 'LARGEST', it has 'MAX' and 'MIN'
}
