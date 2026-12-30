// Planetary orbits with 5 million steps.
#include <math.h>
#include <stdio.h>

typedef struct { double x, y, z, vx, vy, vz, mass; } Body;
#define SOLAR_MASS 39.47841760435743
#define DAYS 365.24
#define PLANET(x, y, z, vx, vy, vz, mass) {x, y, z, vx * DAYS, vy * DAYS, vz * DAYS, mass * SOLAR_MASS}

static void advance(Body *bodies, int count, double step) {
    for (int i = 0; i < count; i++) {
        for (int j = i + 1; j < count; j++) {
            double dx = bodies[i].x - bodies[j].x, dy = bodies[i].y - bodies[j].y, dz = bodies[i].z - bodies[j].z;
            double square = dx * dx + dy * dy + dz * dz;
            double force = step / (square * sqrt(square));
            double left = bodies[i].mass * force, right = bodies[j].mass * force;
            bodies[i].vx -= dx * right;
            bodies[i].vy -= dy * right;
            bodies[i].vz -= dz * right;
            bodies[j].vx += dx * left;
            bodies[j].vy += dy * left;
            bodies[j].vz += dz * left;
        }
    }
    for (int i = 0; i < count; i++) {
        bodies[i].x += step * bodies[i].vx;
        bodies[i].y += step * bodies[i].vy;
        bodies[i].z += step * bodies[i].vz;
    }
}

static double energy(const Body *bodies, int count) {
    double total = 0;
    for (int i = 0; i < count; i++) {
        const Body *a = &bodies[i];
        total += 0.5 * a->mass * (a->vx * a->vx + a->vy * a->vy + a->vz * a->vz);
        for (int j = i + 1; j < count; j++) {
            const Body *b = &bodies[j];
            double dx = a->x - b->x, dy = a->y - b->y, dz = a->z - b->z;
            total -= a->mass * b->mass / sqrt(dx * dx + dy * dy + dz * dz);
        }
    }
    return total;
}

int main(void) {
    Body bodies[5] = {
        PLANET(0, 0, 0, 0, 0, 0, 1),
        PLANET(4.84143144246472090, -1.16032004402742839, -0.103622044471123109, 0.00166007664274403694, 0.00769901118419740425, -0.0000690460016972063023, 0.000954791938424326609),
        PLANET(8.34336671824457987, 4.12479856412430479, -0.403523417114321381, -0.00276742510726411831, 0.00499852801234917238, 0.0000230417297573763929, 0.000285885980666130812),
        PLANET(12.8943695621391310, -15.1111514016986312, -0.223307578892655734, 0.00296460137564761618, 0.00237847173959480950, -0.0000296589568540237556, 0.0000436624404335156298),
        PLANET(15.3796971148509165, -25.9193146099879641, 0.179258772950371181, 0.00268067772490389322, 0.00162824170038242295, -0.0000951592254519715870, 0.0000515138902046611451),
    };
    double px = 0, py = 0, pz = 0;
    for (int i = 0; i < 5; i++) {
        px += bodies[i].vx * bodies[i].mass;
        py += bodies[i].vy * bodies[i].mass;
        pz += bodies[i].vz * bodies[i].mass;
    }
    bodies[0].vx = -px / SOLAR_MASS;
    bodies[0].vy = -py / SOLAR_MASS;
    bodies[0].vz = -pz / SOLAR_MASS;
    printf("%.9f\n", energy(bodies, 5));
    for (int i = 0; i < 5000000; i++) advance(bodies, 5, 0.01);
    printf("%.9f\n", energy(bodies, 5));
}
