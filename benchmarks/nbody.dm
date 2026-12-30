// Planetary orbits with 5 million steps.
struct Body {
    x: f64;
    y: f64;
    z: f64;
    vx: f64;
    vy: f64;
    vz: f64;
    mass: f64;
}

const SOLAR_MASS = 39.47841760435743;
const DAYS = 365.24;

function planet(x: f64, y: f64, z: f64, vx: f64, vy: f64, vz: f64, mass: f64): Body {
    return Body { x: x, y: y, z: z, vx: vx * DAYS, vy: vy * DAYS, vz: vz * DAYS, mass: mass * SOLAR_MASS };
}

function advance(bodies: []mut Body, step: f64): void {
    for (const i of 0..bodies.length) {
        for (const j of i + 1..bodies.length) {
            const dx = bodies[i].x - bodies[j].x;
            const dy = bodies[i].y - bodies[j].y;
            const dz = bodies[i].z - bodies[j].z;
            const square = dx * dx + dy * dy + dz * dz;
            const force = step / (square * square.sqrt());
            const (left, right) = (bodies[i].mass * force, bodies[j].mass * force);
            bodies[i].vx -= dx * right;
            bodies[i].vy -= dy * right;
            bodies[i].vz -= dz * right;
            bodies[j].vx += dx * left;
            bodies[j].vy += dy * left;
            bodies[j].vz += dz * left;
        }
    }
    for (const body of bodies) {
        body.x += step * body.vx;
        body.y += step * body.vy;
        body.z += step * body.vz;
    }
}

function energy(bodies: []Body): f64 {
    let total = 0.0;
    for (const i of 0..bodies.length) {
        const a = &bodies[i];
        total += 0.5 * a.mass * (a.vx * a.vx + a.vy * a.vy + a.vz * a.vz);
        for (const j of i + 1..bodies.length) {
            const b = &bodies[j];
            const (dx, dy, dz) = (a.x - b.x, a.y - b.y, a.z - b.z);
            total -= a.mass * b.mass / (dx * dx + dy * dy + dz * dz).sqrt();
        }
    }
    return total;
}

function main(): void {
    let bodies = [
        planet(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0),
        planet(4.84143144246472090, -1.16032004402742839, -0.103622044471123109, 0.00166007664274403694, 0.00769901118419740425, -0.0000690460016972063023, 0.000954791938424326609),
        planet(8.34336671824457987, 4.12479856412430479, -0.403523417114321381, -0.00276742510726411831, 0.00499852801234917238, 0.0000230417297573763929, 0.000285885980666130812),
        planet(12.8943695621391310, -15.1111514016986312, -0.223307578892655734, 0.00296460137564761618, 0.00237847173959480950, -0.0000296589568540237556, 0.0000436624404335156298),
        planet(15.3796971148509165, -25.9193146099879641, 0.179258772950371181, 0.00268067772490389322, 0.00162824170038242295, -0.0000951592254519715870, 0.0000515138902046611451),
    ];
    let (px, py, pz) = (0.0, 0.0, 0.0);
    for (const body of &bodies) {
        px += body.vx * body.mass;
        py += body.vy * body.mass;
        pz += body.vz * body.mass;
    }
    bodies[0].vx = -px / SOLAR_MASS;
    bodies[0].vy = -py / SOLAR_MASS;
    bodies[0].vz = -pz / SOLAR_MASS;
    println(energy(&bodies).toFixed(9));
    for (const _ of 0..5000000) { advance(&mut bodies, 0.01); }
    println(energy(&bodies).toFixed(9));
}
