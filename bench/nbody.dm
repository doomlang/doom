// Moves the planets around the sun. Floats, and fields of structs in an array.
struct Planet { x: f64; y: f64; z: f64; vx: f64; vy: f64; vz: f64; mass: f64; }

const PI: f64 = 3.141592653589793;
const YEAR: f64 = 365.24;

function planets(): [Planet; 5] {
    const sun = 4.0 * PI * PI;
    return [
        Planet { x: 0.0, y: 0.0, z: 0.0, vx: 0.0, vy: 0.0, vz: 0.0, mass: sun },
        Planet {
            x: 4.84143144246472090, y: -1.16032004402742839, z: -0.103622044471123109, vx: 0.00166007664274403694 * YEAR,
            vy: 0.00769901118419740425 * YEAR, vz: -0.0000690460016972063023 * YEAR, mass: 0.000954791938424326609 * sun,
        },
        Planet {
            x: 8.34336671824457987, y: 4.12479856412430479, z: -0.403523417114321381, vx: -0.00276742510726411022 * YEAR,
            vy: 0.00499852801234917238 * YEAR, vz: 0.0000230417297573763929 * YEAR, mass: 0.000285885980666130812 * sun,
        },
        Planet {
            x: 12.8943695621391310, y: -15.1111514016986312, z: -0.223307578892655734, vx: 0.00296460137564761618 * YEAR,
            vy: 0.00237847173959480950 * YEAR, vz: -0.0000296589568540237556 * YEAR, mass: 0.0000436624404335156298 * sun,
        },
        Planet {
            x: 15.3796971148509165, y: -25.9193146099879641, z: 0.179258772950371181, vx: 0.00268067772490389322 * YEAR,
            vy: 0.00162824170038242295 * YEAR, vz: -0.0000951592254519715870 * YEAR, mass: 0.0000515138902046611451 * sun,
        },
    ];
}

function advance(planets: &mut [Planet; 5], time: f64): void {
    for (const i of 0..5 as usize) {
        for (const j of i + 1..5) {
            const (x, y, z) = (planets[i].x - planets[j].x, planets[i].y - planets[j].y, planets[i].z - planets[j].z);
            const distance = x * x + y * y + z * z;
            const force = time / (distance * distance.sqrt());
            const (left, right) = (planets[i].mass * force, planets[j].mass * force);
            planets[i].vx -= x * right;
            planets[i].vy -= y * right;
            planets[i].vz -= z * right;
            planets[j].vx += x * left;
            planets[j].vy += y * left;
            planets[j].vz += z * left;
        }
    }
    for (const planet of planets.iterateMut()) {
        planet.x += time * planet.vx;
        planet.y += time * planet.vy;
        planet.z += time * planet.vz;
    }
}

function energy(planets: &[Planet; 5]): f64 {
    let total = 0.0;
    for (const i of 0..5 as usize) {
        const a = &planets[i];
        total += 0.5 * a.mass * (a.vx * a.vx + a.vy * a.vy + a.vz * a.vz);
        for (const j of i + 1..5) {
            const b = &planets[j];
            const (x, y, z) = (a.x - b.x, a.y - b.y, a.z - b.z);
            total -= a.mass * b.mass / (x * x + y * y + z * z).sqrt();
        }
    }
    return total;
}

function main(): void {
    let all = planets();
    for (const _ of 0..3000000) { advance(&mut all, 0.01); }
    println(energy(&all));
}
