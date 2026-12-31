// Pictures in the PNG format, for icons in every size that systems want.
import { ByteReader, ByteWriter } from "std/binary";
import { unzlib, zlib } from "std/compress";
import { crc32 } from "std/hash";

// Red, green, blue, and opacity of each dot, from the top left corner.
export struct Picture {
    width: usize;
    height: usize;
    dots: Vector<u8>;

    function empty(width: usize, height: usize): Picture {
        return Picture { width: width, height: height, dots: zeros(width * height * 4) };
    }

    // The smaller one gets the average of the dots that it covers.
    function resized(self: &Picture, size: usize): Picture {
        let out = Picture.empty(size, size);
        // Pictures that are not square keep their shape in the middle.
        const longer = self.width.max(self.height);
        const (left, top) = ((longer - self.width) / 2, (longer - self.height) / 2);
        const step = longer as f64 / size as f64;
        for (const y of 0..size) {
            for (const x of 0..size) {
                const color = self.average(x as f64 * step - left as f64, y as f64 * step - top as f64, step);
                for (const i of 0 as usize..4) { out.dots[(y * size + x) * 4 + i] = color[i]; }
            }
        }
        return out;
    }

    // The color of a square whose edges can be between dots.
    private function average(self: &Picture, x: f64, y: f64, size: f64): [u8; 4] {
        let sum = [0.0 as f64; 4];
        let all: f64 = 0.0;
        const (right, bottom) = (x + size, y + size);
        let row = y.floor();
        while (row < bottom) {
            const height = bottom.min(row + 1.0) - y.max(row);
            let column = x.floor();
            while (column < right) {
                const part = height * (right.min(column + 1.0) - x.max(column));
                all += part;
                if (row >= 0.0 && column >= 0.0 && row < self.height as f64 && column < self.width as f64) {
                    const at = (row as usize * self.width + column as usize) * 4;
                    // What is not visible gives no color.
                    const opacity = part * self.dots[at + 3] as f64;
                    for (const i of 0 as usize..3) { sum[i] += self.dots[at + i] as f64 * opacity; }
                    sum[3] += opacity;
                }
                column += 1.0;
            }
            row += 1.0;
        }
        const opacity = sum[3];
        const byte = (value: f64): u8 => value.round().clamp(0.0, 255.0) as u8;
        if (opacity <= 0.0) { return [0, 0, 0, 0]; }
        return [byte(sum[0] / opacity), byte(sum[1] / opacity), byte(sum[2] / opacity), byte(opacity / all)];
    }

    function encode(self: &Picture): Vector<u8> {
        let rows = Vector<u8>.new();
        for (const y of 0..self.height) {
            rows.push(0);
            rows.append(self.dots[y * self.width * 4..(y + 1) * self.width * 4]);
        }
        let out = Vector.from(SIGNATURE);
        let head = ByteWriter.new();
        head.bigEndian(self.width as u32);
        head.bigEndian(self.height as u32);
        // Eight bits for each of the four values.
        head.append(&[8, 6, 0, 0, 0]);
        addPart(&mut out, "IHDR", &head.bytes);
        addPart(&mut out, "IDAT", &zlib(&rows));
        addPart(&mut out, "IEND", &[]);
        return out;
    }
}

const SIGNATURE: []u8 = &[0x89, 'P', 'N', 'G', 13, 10, 26, 10];

function zeros(count: usize): Vector<u8> {
    let bytes = Vector<u8>.new();
    bytes.resize(count, 0);
    return bytes;
}

function addPart(out: &mut Vector<u8>, name: str, content: []u8): void {
    let part = ByteWriter.new();
    part.bigEndian(content.length as u32);
    part.append(name.bytes());
    part.append(content);
    part.bigEndian(crc32(part.bytes[4..]));
    out.append(&part.bytes);
}

// Icons are not larger than this, and other files should not fill the memory.
const LIMIT: usize = 8192;

// Read a file of any kind of PNG, except for interlaced ones.
export function decode(bytes: []u8): Result<Picture, String> {
    const damaged = "the picture is damaged";
    if (!bytes.startsWith(SIGNATURE)) { return Err("the picture is not a PNG file".toString()); }
    let reader = ByteReader.new(bytes[8..]);
    let head: []u8 = &[];
    let (palette, clear): ([]u8, []u8) = (&[], &[]);
    let packed = Vector<u8>.new();
    while (reader.remaining() > 0) {
        const size = reader.bigEndian<u32>() ?? return Err(damaged.toString());
        const name = reader.take(4) ?? return Err(damaged.toString());
        const content = reader.take(size as usize) ?? return Err(damaged.toString());
        const _ = reader.take(4);
        match (String.fromUtf8Lossy(name).asStr()) {
            "IHDR" => { head = content; },
            "PLTE" => { palette = content; },
            "tRNS" => { clear = content; },
            "IDAT" => packed.append(content),
            "IEND" => { break; },
            _ => {},
        }
    }
    if (head.length != 13) { return Err(damaged.toString()); }
    let numbers = ByteReader.new(head);
    const (width, height) = (numbers.bigEndian<u32>()! as usize, numbers.bigEndian<u32>()! as usize);
    const (depth, kind) = (head[8] as usize, head[9]);
    if (width == 0 || height == 0 || width > LIMIT || height > LIMIT) { return Err(`the picture has ${width} x ${height} dots, use one with up to ${LIMIT}`); }
    if (head[12] != 0) { return Err("the picture is interlaced, save it without that".toString()); }
    // Gray, red green blue, a number in the palette, and the first two with opacity
    const values: usize = match (kind) { 0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4, _ => 0 };
    const isDepth = depth == 8 || depth == 16 && kind != 3 || depth < 8 && depth.isPowerOfTwo() && (kind == 0 || kind == 3);
    if (values == 0 || !isDepth) { return Err(damaged.toString()); }
    const line = (width * values * depth + 7) / 8;
    const rows = unzlib(&packed, (line + 1) * height).ok() ?? return Err(damaged.toString());
    if (rows.length != (line + 1) * height) { return Err(damaged.toString()); }

    let picture = Picture.empty(width, height);
    const near = (values * depth / 8).max(1);
    let before = zeros(line);
    for (const y of 0..height) {
        const start = y * (line + 1);
        let row = Vector.from(rows[start + 1..start + 1 + line]);
        if (!unfilter(rows[start], near, &mut row, &before)) { return Err(damaged.toString()); }
        for (const x of 0..width) {
            const at = (y * width + x) * 4;
            const value = (index: usize): usize => {
                const place = (x * values + index) * depth;
                if (depth == 16) { return row[place / 8] as usize << 8 | row[place / 8 + 1] as usize; }
                return row[place / 8] as usize >> 8 - depth - place % 8 & (1 << depth) - 1;
            };
            const most: usize = (1 << depth) - 1;
            const color: [u8; 4] = if (kind == 3) {
                const index = value(0);
                if (index * 3 + 3 > palette.length) { return Err(damaged.toString()); }
                [palette[index * 3], palette[index * 3 + 1], palette[index * 3 + 2], index < clear.length ? clear[index] : 255]
            } else {
                const isGray = kind == 0 || kind == 4;
                const (red, green, blue) = (value(0), value(isGray ? 0 : 1), value(isGray ? 0 : 2));
                // One color can stand for no color.
                const named = (index: usize): usize => clear[index * 2] as usize << 8 | clear[index * 2 + 1] as usize;
                const isClear = kind == 0 && clear.length == 2 && named(0) == red
                    || kind == 2 && clear.length == 6 && named(0) == red && named(1) == green && named(2) == blue;
                const opacity = isClear ? 0 : kind >= 4 ? value(values - 1) : most;
                [(red * 255 / most) as u8, (green * 255 / most) as u8, (blue * 255 / most) as u8, (opacity * 255 / most) as u8]
            };
            for (const i of 0 as usize..4) { picture.dots[at + i] = color[i]; }
        }
        before = row;
    }
    return Ok(picture);
}

// Rows are stored as differences to the dots before and above.
function unfilter(kind: u8, near: usize, row: &mut Vector<u8>, before: &Vector<u8>): bool {
    if (kind > 4) { return false; }
    for (const i of 0..row.length) {
        const left = i >= near ? row[i - near] as i32 : 0;
        const above = before[i] as i32;
        const corner = i >= near ? before[i - near] as i32 : 0;
        const guess = match (kind) {
            0 => 0,
            1 => left,
            2 => above,
            3 => (left + above) / 2,
            _ => {
                const (a, b, c) = ((above - corner).abs(), (left - corner).abs(), (left + above - corner * 2).abs());
                a <= b && a <= c ? left : b <= c ? above : corner
            },
        };
        row[i] = (row[i] as i32 + guess & 255) as u8;
    }
    return true;
}

test "pictures" {
    let picture = Picture.empty(4, 2);
    for (const i of 0..picture.dots.length) { picture.dots[i] = (i * 7 % 256) as u8; }
    const same = decode(&picture.encode()).expect("picture");
    assert(same.width == 4 && same.height == 2 && same.dots == picture.dots);
    let plain = Picture.empty(8, 8);
    const color: [u8; 4] = [200, 100, 50, 255];
    for (const i of 0..plain.dots.length) { plain.dots[i] = color[i % 4]; }
    assert(plain.resized(3).dots[..4] == color[..] && plain.resized(16).dots[..4] == color[..]);
    // Above and below is nothing.
    assert(picture.resized(4).dots[..16] == [0 as u8; 16][..]);
    assert(decode("no picture".bytes()).isErr() && decode(SIGNATURE).isErr() && decode(plain.encode()[..40]).isErr());
}
