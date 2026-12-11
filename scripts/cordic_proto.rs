/*
Cordic prototype:
    Compile with $ rustc scripts/cordic_proto.rs -o target/cordic_proto
    Run with $ ./target/cordic_proto
*/

use std::f32::consts::PI;

fn cordic(angle: f32, n: u32) -> (f32, f32) {
    // m == 1: circular, m == 0: linear, m == -1: hyperbolic

    // Table, gain, scale are all constants for a value of n
    // table of i, tan a1, a1 where tan a1 = 2** (-i)
    let table: Vec<(u32, f32, f32)> = (0..n).map(|i| {
        let p = 2_f32.powf(-(i as f32)); // 2 ** (-i)
        (i, p, p.atan())
    }).collect();

    println!("{table:?}");
    // these are both constants (you take limit as goes to infinity)
    let gain: f32 = table.iter().map(|item| (1.0 + (item.1).powf(2.0)).sqrt()).product();
    let scale = 1.0 / gain;

    // Algorithm
    let mut x: f32 = 1.0;
    let mut y: f32 = 0.0;
    let mut z: f32 = angle;

    for row in &table {
        let d = if z > 0.0 { 1.0 } else { - 1.0};
        let x_old = x;
        x = x - d * row.1 * y; // row.1 = 2^-i so row.1 * y = y >> i
        y = y + d * row.1 * x_old; // x >> i
        z = z - d * row.2;
    }
    // scale * x = cos(angle)
    // scale * y = cos(angle)
    // on hardware, approximate multiplication with bitshifting
    (scale * x, scale * y)
}

fn main() {
    let (x, y) = cordic(PI/2.0, 12);
    println!("{x} {y}");
    /*let (x, y) = cordic(PI, 12);
    println!("{x} {y}");
    let (x, y) = cordic(2.0 * PI, 12);
    println!("{x} {y}");*/
}

