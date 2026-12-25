//! Finds the sky, grass, snow, or the thing in a box, by its colors and edges: GrabCut
//! (Rother, Kolmogorov and Blake, 2004) with the maximum flow of Boykov and
//! Kolmogorov (2004). No trained model and nothing to download; the same
//! photo and box always give the same answer.

use std::collections::VecDeque;

use lightcraft_color::perceptual::oklab_from_2020;
use lightcraft_raster::Rgb32f;

/// The long side the photo is looked at in. The edge follows the photo's own
/// pixels again when the selection is drawn.
const LONG: usize = 384;
/// Colors each side is described with.
const K: usize = 5;

type V3 = [f32; 3];

/// Left, top, right, bottom: 0..1 of the photo.
pub type Bounds = [f64; 4];

#[derive(Clone, Copy, PartialEq)]
pub enum What {
    Sky,
    Inside(Bounds),
    Grass,
    Snow,
}

/// How sure each cell of a `side` x `side` grid over the whole photo is
/// (above 0: selected); None: nothing was found.
pub fn select(src: &Rgb32f, what: What, side: usize) -> Option<Vec<f32>> {
    let (w, h, px) = small(src)?;
    Some(grid(&cells(&px, w, h, what)?, w, h, side))
}

fn cells(px: &[V3], w: usize, h: usize, what: What) -> Option<Vec<bool>> {
    let n = w * h;
    let label = |f: &dyn Fn(usize, usize) -> bool| (0..n).map(|i| f(i % w, i / w)).collect::<Vec<bool>>();
    let (mut fg, may) = match what {
        What::Inside([l, t, r, b]) => {
            let (l, r) = (l.min(r) * w as f64, l.max(r) * w as f64);
            let (t, b) = (t.min(b) * h as f64, t.max(b) * h as f64);
            let inside = label(&|x, y| {
                let (x, y) = (x as f64 + 0.5, y as f64 + 0.5);
                x >= l && x <= r && y >= t && y <= b
            });
            let count = inside.iter().filter(|v| **v).count();
            // A box around nothing, or around everything, says nothing.
            if count < 16 || count + 16 > n {
                return None;
            }
            (inside.clone(), inside)
        }
        What::Sky => {
            let sky = sky_seed(px, w, h)?;
            // The lowest strip is never sky: something has to be the ground.
            (sky, label(&|_, y| y < h - (h / 25).max(1)))
        }
        What::Grass | What::Snow => return ground(px, w, h, what),
    };
    let sky = what == What::Sky;
    let edges = Edges::new(px, w, h);
    for round in 0..5 {
        let (front, back) = (Mix::fit(px, &fg)?, Mix::fit(px, &fg.iter().map(|v| !v).collect::<Vec<_>>())?);
        let mut next = edges.cut(|i| {
            if !may[i] {
                return (0.0, 1e6);
            }
            let (f, b) = (front.cost(px[i]), back.cost(px[i]));
            // (what it costs to call it background, and to call it selected)
            (b, if sky { f + low(i / w, h) } else { f })
        });
        if sky {
            keep_from_top(&mut next, w, h);
            close_clouds(px, &mut next, w, h);
        }
        if next.iter().filter(|v| **v).count() < n / 400 {
            return None;
        }
        let same = next == fg;
        fg = next;
        if same || round == 4 {
            break;
        }
    }
    if sky {
        leave_peaks(px, &mut fg, w, h);
    }
    tidy(&mut fg, w, h);
    Some(fg)
}

/// Grass or snow: what has its color, below the sky.
fn ground(px: &[V3], w: usize, h: usize, what: What) -> Option<Vec<bool>> {
    let n = w * h;
    let sky = cells(px, w, h, What::Sky).unwrap_or_else(|| vec![false; n]);
    let grass = what == What::Grass;
    let rough = if grass { roughness(px, w, h) } else { Vec::new() };
    // Above 0: it can be; the more, the surer.
    let like = |i: usize| -> f32 {
        if sky[i] {
            return -1e3;
        }
        if grass { grass_like(px[i]) - high(i / w, h) * (0.4 + rough[i]) } else { snow_like(px[i]) }
    };
    let like: Vec<f32> = (0..n).map(like).collect();
    let mut fg = Edges::new(px, w, h).cut(|i| {
        let l = (like[i] * 12.0).clamp(-60.0, 60.0);
        (l.max(0.0), (-l).max(0.0))
    });
    let (of, size, _) = pieces(&fg, w, h);
    for (v, p) in fg.iter_mut().zip(&of) {
        *v &= size[*p] >= n / 1500;
    }
    // A few green or white things are no meadow and no snow.
    if fg.iter().filter(|v| **v).count() < if grass { n / 100 } else { n / 40 } {
        return None;
    }
    tidy(&mut fg, w, h);
    Some(fg)
}

/// Green to yellow green, also in the shade: -2 to 2.
fn grass_like(c: V3) -> f32 {
    let chroma = c[1].hypot(c[2]);
    let hue = c[2].atan2(c[1]).to_degrees();
    let green = (30.0 - (hue - 125.0).abs()) / 10.0;
    let strong = (chroma / c[0].max(8.0) - 0.14) / 0.06;
    green.min(strong).clamp(-2.0, 2.0)
}

/// Bright and without a color, or a little blue in the shade: -2 to 2.
fn snow_like(c: V3) -> f32 {
    let light = (c[0] - 62.0) / 8.0;
    let plain = (11.0 - c[1].hypot(if c[2] < 0.0 { c[2] * 0.6 } else { c[2] })) / 4.0;
    light.min(plain).clamp(-2.0, 2.0)
}

/// 0 to 1 from the lower third up to the middle: green there is a tree more
/// often than a meadow.
fn high(y: usize, h: usize) -> f32 {
    ((0.7 - y as f32 / h as f32) / 0.25).clamp(0.0, 1.0)
}

/// How much light and dark change around each cell: little on a meadow (0),
/// much in a tree (to 4).
fn roughness(px: &[V3], w: usize, h: usize) -> Vec<f32> {
    const R: usize = 4;
    (0..w * h)
        .map(|i| {
            let (x, y) = (i % w, i / w);
            let (mut s, mut q, mut n) = (0f32, 0f32, 0f32);
            for yy in y.saturating_sub(R)..(y + R + 1).min(h) {
                for c in &px[yy * w + x.saturating_sub(R)..yy * w + (x + R + 1).min(w)] {
                    s += c[0];
                    q += c[0] * c[0];
                    n += 1.0;
                }
            }
            (((q / n - (s / n).powi(2)).max(0.0).sqrt() - 3.0) / 1.5).clamp(0.0, 4.0)
        })
        .collect()
}

/// White mountains in front of a blue sky look like its clouds, but they
/// stand on the ground: they are taken out of `sky`.
fn leave_peaks(px: &[V3], sky: &mut [bool], w: usize, h: usize) {
    let blue = |c: V3| c[2] < -5.0;
    let (all, blues) = px.iter().zip(sky.iter()).filter(|(_, s)| **s).fold((0, 0), |(a, b), (c, _)| (a + 1, b + usize::from(blue(*c))));
    if blues * 5 < all * 2 {
        return;
    }
    let white: Vec<bool> = px.iter().zip(sky.iter()).map(|(c, s)| *s && !blue(*c) && snow_like(*c) > 0.0).collect();
    let (of, size, _) = pieces(&white, w, h);
    // How many of its columns end on the ground, of all it has.
    let (mut ends, mut stands) = (vec![0usize; size.len()], vec![0usize; size.len()]);
    for i in 0..w * (h - 1) {
        if white[i] && !white[i + w] {
            ends[of[i]] += 1;
            stands[of[i]] += usize::from(!sky[i + w]);
        }
    }
    for (i, p) in of.iter().enumerate() {
        if white[i] && stands[*p] * 6 > ends[*p] {
            sky[i] = false;
        }
    }
}

/// Sky gets less likely toward the bottom of the photo.
fn low(y: usize, h: usize) -> f32 {
    3.0 * ((y as f32 / h as f32 - 0.45) / 0.55).max(0.0)
}

/// The photo at most LONG long, in a space where distances look alike.
fn small(src: &Rgb32f) -> Option<(usize, usize, Vec<V3>)> {
    let (sw, sh) = (src.width, src.height);
    if sw < 8 || sh < 8 {
        return None;
    }
    let k = (LONG as f64 / sw.max(sh) as f64).min(1.0);
    let (w, h) = (((sw as f64 * k) as usize).max(8), ((sh as f64 * k) as usize).max(8));
    let mut out = Vec::with_capacity(w * h);
    for y in 0..h {
        let rows = y * sh / h..((y + 1) * sh / h).max(y * sh / h + 1);
        for x in 0..w {
            let cols = x * sw / w..((x + 1) * sw / w).max(x * sw / w + 1);
            let (mut s, mut n) = ([0f32; 3], 0f32);
            for yy in rows.clone() {
                for c in &src.data[yy * sw + cols.start..yy * sw + cols.end] {
                    for (s, c) in s.iter_mut().zip(c) {
                        *s += c.clamp(0.0, 1.0);
                    }
                    n += 1.0;
                }
            }
            let [l, a, b] = oklab_from_2020(s.map(|v| v / n));
            // Color counts for more than light: shadows cross everything.
            out.push([l * 100.0, a * 200.0, b * 200.0]);
        }
    }
    Some((w, h, out))
}

/// Bright, blue or glowing: what a sky can look like.
fn sky_like(c: V3) -> bool {
    let blue = c[2] < -4.0 && c[1] < 6.0;
    let pale = c[0] > 62.0 && c[2] < 9.0 && c[1].abs() < 12.0;
    let glow = c[0] > 60.0 && c[2] >= 9.0 && c[1] > -4.0;
    // (a dark blue evening sky, but not a black ceiling)
    (blue && c[0] > 22.0) || pale || glow
}

fn dist2(a: V3, b: V3) -> f32 {
    (a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2) + (a[2] - b[2]).powi(2)
}

/// Where the sky surely is: smooth, bright or blue, and reached from the top
/// edge without a jump.
fn sky_seed(px: &[V3], w: usize, h: usize) -> Option<Vec<bool>> {
    let rough = |x: usize, y: usize| {
        let c = px[y * w + x];
        let r = if x + 1 < w { dist2(c, px[y * w + x + 1]) } else { 0.0 };
        let d = if y + 1 < h { dist2(c, px[(y + 1) * w + x]) } else { 0.0 };
        r.max(d)
    };
    let mut seen = vec![false; w * h];
    let mut queue: VecDeque<usize> = VecDeque::new();
    for x in 0..w {
        if sky_like(px[x]) && rough(x, 0) < 30.0 {
            seen[x] = true;
            queue.push_back(x);
        }
    }
    // A sky that is only in one corner is still one.
    if queue.len() < w / 12 {
        return None;
    }
    let bottom = h * 3 / 4;
    while let Some(i) = queue.pop_front() {
        let (x, y) = (i % w, i / w);
        for (nx, ny) in [(x.wrapping_sub(1), y), (x + 1, y), (x, y + 1), (x, y.wrapping_sub(1))] {
            if nx >= w || ny >= bottom {
                continue;
            }
            let j = ny * w + nx;
            if !seen[j] && sky_like(px[j]) && dist2(px[i], px[j]) < 90.0 {
                seen[j] = true;
                queue.push_back(j);
            }
        }
    }
    (seen.iter().filter(|v| **v).count() >= w * h / 100).then_some(seen)
}

/// Only what hangs together with the top edge is sky; small holes between
/// branches belong to it.
fn keep_from_top(fg: &mut [bool], w: usize, h: usize) {
    let (of, size, top) = pieces(fg, w, h);
    let hole = w * h / 1000;
    for (v, p) in fg.iter_mut().zip(&of) {
        if *v && !top[*p] && size[*p] > hole {
            *v = false;
        }
    }
}

/// A cloud the sky goes around, or cut off by the photo's side, is sky too.
fn close_clouds(px: &[V3], fg: &mut [bool], w: usize, h: usize) {
    let (of, size, _) = pieces(fg, w, h);
    let mut like = vec![0usize; size.len()];
    let mut ground = vec![false; size.len()];
    for (i, p) in of.iter().enumerate() {
        like[*p] += usize::from(sky_like(px[i]));
        ground[*p] |= i / w > h * 3 / 4;
    }
    for (v, p) in fg.iter_mut().zip(&of) {
        *v |= !ground[*p] && like[*p] * 10 > size[*p] * 9;
    }
}

/// Every connected piece of one kind: which one a cell is in, how large it
/// is, and whether it touches the top edge.
fn pieces(fg: &[bool], w: usize, h: usize) -> (Vec<usize>, Vec<usize>, Vec<bool>) {
    let mut of = vec![usize::MAX; w * h];
    let (mut size, mut top) = (Vec::new(), Vec::new());
    let mut stack = Vec::new();
    for start in 0..w * h {
        if of[start] != usize::MAX {
            continue;
        }
        let id = size.len();
        size.push(0);
        top.push(false);
        of[start] = id;
        stack.push(start);
        while let Some(i) = stack.pop() {
            size[id] += 1;
            let (x, y) = (i % w, i / w);
            top[id] |= y == 0;
            for (nx, ny) in [(x.wrapping_sub(1), y), (x + 1, y), (x, y + 1), (x, y.wrapping_sub(1))] {
                if nx < w && ny < h && of[ny * w + nx] == usize::MAX && fg[ny * w + nx] == fg[i] {
                    of[ny * w + nx] = id;
                    stack.push(ny * w + nx);
                }
            }
        }
    }
    (of, size, top)
}

/// Specks and pinholes go to what is around them.
fn tidy(fg: &mut [bool], w: usize, h: usize) {
    let (of, size, _) = pieces(fg, w, h);
    let speck = w * h / 4000;
    for (v, p) in fg.iter_mut().zip(&of) {
        if size[*p] <= speck {
            *v = !*v;
        }
    }
}

fn grid(fg: &[bool], w: usize, h: usize, side: usize) -> Vec<f32> {
    let at = |x: isize, y: isize| {
        let (x, y) = (x.clamp(0, w as isize - 1) as usize, y.clamp(0, h as isize - 1) as usize);
        if fg[y * w + x] { 1.0f32 } else { -1.0 }
    };
    // A soft step two cells wide.
    let soft = |x: isize, y: isize| {
        let mut s = 0.0;
        for dy in -1..=1isize {
            for dx in -1..=1isize {
                s += at(x + dx, y + dy) * [2.0, 1.0][dx.unsigned_abs()] * [2.0, 1.0][dy.unsigned_abs()];
            }
        }
        s / 16.0
    };
    let mut out = Vec::with_capacity(side * side);
    for y in 0..side {
        let fy = (y as f32 + 0.5) * h as f32 / side as f32 - 0.5;
        for x in 0..side {
            let fx = (x as f32 + 0.5) * w as f32 / side as f32 - 0.5;
            let (x0, y0) = (fx.floor(), fy.floor());
            let (tx, ty) = (fx - x0, fy - y0);
            let (x0, y0) = (x0 as isize, y0 as isize);
            let a = soft(x0, y0) * (1.0 - tx) + soft(x0 + 1, y0) * tx;
            let b = soft(x0, y0 + 1) * (1.0 - tx) + soft(x0 + 1, y0 + 1) * tx;
            out.push((a * (1.0 - ty) + b * ty) * 12.0);
        }
    }
    out
}

/// K normal distributions: which colors one side has.
struct Mix {
    parts: Vec<Part>,
}

struct Part {
    mean: V3,
    /// The inverse of the covariance.
    inv: [V3; 3],
    /// -ln(weight) + ln(det) / 2.
    base: f32,
}

impl Mix {
    fn fit(px: &[V3], of: &[bool]) -> Option<Mix> {
        let mine: Vec<V3> = px.iter().zip(of).filter(|(_, v)| **v).map(|(c, _)| *c).collect();
        if mine.is_empty() {
            return None;
        }
        // K-means from the colors farthest apart: no chance involved.
        let mean = mine.iter().fold([0.0; 3], |s, c| [s[0] + c[0], s[1] + c[1], s[2] + c[2]]).map(|v| v / mine.len() as f32);
        let mut mid = vec![mean];
        let mut far: Vec<f32> = mine.iter().map(|c| dist2(*c, mean)).collect();
        while mid.len() < K {
            let i = (0..mine.len()).max_by(|a, b| far[*a].total_cmp(&far[*b]))?;
            if far[i] < 1.0 {
                break;
            }
            mid.push(mine[i]);
            for (f, c) in far.iter_mut().zip(&mine) {
                *f = f.min(dist2(*c, mine[i]));
            }
        }
        let mut near = vec![0usize; mine.len()];
        for _ in 0..8 {
            let mut sum = vec![([0f32; 3], 0f32); mid.len()];
            for (n, c) in near.iter_mut().zip(&mine) {
                *n = (0..mid.len()).min_by(|a, b| dist2(*c, mid[*a]).total_cmp(&dist2(*c, mid[*b])))?;
                let s = &mut sum[*n];
                for (s, c) in s.0.iter_mut().zip(c) {
                    *s += c;
                }
                s.1 += 1.0;
            }
            for (m, (s, n)) in mid.iter_mut().zip(&sum) {
                if *n > 0.0 {
                    *m = s.map(|v| v / n);
                }
            }
        }
        let mut parts = Vec::new();
        for (k, m) in mid.iter().enumerate() {
            let (mut c, mut n) = ([[0f64; 3]; 3], 0f64);
            for (p, _) in mine.iter().zip(&near).filter(|(_, x)| **x == k) {
                let d = [0, 1, 2].map(|i| f64::from(p[i] - m[i]));
                for (i, row) in c.iter_mut().enumerate() {
                    for (j, v) in row.iter_mut().enumerate() {
                        *v += d[i] * d[j];
                    }
                }
                n += 1.0;
            }
            if n < 1.0 {
                continue;
            }
            for (i, row) in c.iter_mut().enumerate() {
                for v in row.iter_mut() {
                    *v /= n;
                }
                // (an even color still has some room around it)
                row[i] += 2.0;
            }
            let (inv, det) = inverse(c);
            parts.push(Part { mean: *m, inv, base: (-(n / mine.len() as f64).ln() + 0.5 * det.ln()) as f32 });
        }
        Some(Mix { parts })
    }

    /// How badly `c` goes with these colors.
    fn cost(&self, c: V3) -> f32 {
        let one = |p: &Part| {
            let d = [c[0] - p.mean[0], c[1] - p.mean[1], c[2] - p.mean[2]];
            let mut q = 0.0;
            for (row, a) in p.inv.iter().zip(d) {
                q += a * (row[0] * d[0] + row[1] * d[1] + row[2] * d[2]);
            }
            p.base + 0.5 * q
        };
        self.parts.iter().map(one).fold(f32::MAX, f32::min).clamp(-20.0, 60.0) + 20.0
    }
}

fn inverse(m: [[f64; 3]; 3]) -> ([V3; 3], f64) {
    let c = |a: usize, b: usize, i: usize, j: usize| m[a][i] * m[b][j] - m[a][j] * m[b][i];
    let det = (m[0][0] * c(1, 2, 1, 2) - m[0][1] * c(1, 2, 0, 2) + m[0][2] * c(1, 2, 0, 1)).max(1e-9);
    let k = |v: f64| (v / det) as f32;
    (
        [
            [k(c(1, 2, 1, 2)), k(-c(0, 2, 1, 2)), k(c(0, 1, 1, 2))],
            [k(-c(1, 2, 0, 2)), k(c(0, 2, 0, 2)), k(-c(0, 1, 0, 2))],
            [k(c(1, 2, 0, 1)), k(-c(0, 2, 0, 1)), k(c(0, 1, 0, 1))],
        ],
        det,
    )
}

/// The eight neighbors; the one opposite `d` is `7 - d`.
const AROUND: [(isize, isize); 8] = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)];

/// What it costs to cut between neighbors: little where the photo has an edge.
struct Edges {
    w: usize,
    h: usize,
    cap: Vec<[f32; 8]>,
}

impl Edges {
    fn new(px: &[V3], w: usize, h: usize) -> Edges {
        let mut e = Edges { w, h, cap: vec![[0.0; 8]; w * h] };
        let (mut sum, mut n) = (0f64, 0f64);
        for i in 0..w * h {
            for d in 4..8 {
                if let Some(j) = e.next(i, d) {
                    sum += f64::from(dist2(px[i], px[j]));
                    n += 1.0;
                }
            }
        }
        let beta = 1.0 / (2.0 * sum / n.max(1.0)).max(1e-3) as f32;
        for i in 0..w * h {
            for d in 0..8 {
                if let Some(j) = e.next(i, d) {
                    let slant = if AROUND[d].0 != 0 && AROUND[d].1 != 0 { std::f32::consts::FRAC_1_SQRT_2 } else { 1.0 };
                    e.cap[i][d] = 50.0 * slant * (-beta * dist2(px[i], px[j])).exp();
                }
            }
        }
        e
    }

    fn next(&self, i: usize, d: usize) -> Option<usize> {
        let (x, y) = ((i % self.w) as isize + AROUND[d].0, (i / self.w) as isize + AROUND[d].1);
        (x >= 0 && y >= 0 && x < self.w as isize && y < self.h as isize).then(|| y as usize * self.w + x as usize)
    }

    /// The cheapest cut: `cost(i)` is the price of leaving `i` out and of
    /// selecting it. True: selected.
    fn cut(&self, cost: impl Fn(usize) -> (f32, f32)) -> Vec<bool> {
        Flow::new(self, cost).run()
    }
}

const FREE: u8 = 0;
const FROM: u8 = 1;
const TO: u8 = 2;
const ROOT: u8 = 8;
const NONE: u8 = 9;

/// Maximum flow after Boykov and Kolmogorov: two trees grow from both ends
/// and are mended, not built again, after every path.
struct Flow<'a> {
    e: &'a Edges,
    cap: Vec<[f32; 8]>,
    /// What is left to (below 0: from) the ends.
    end: Vec<f32>,
    tree: Vec<u8>,
    /// The neighbor a cell hangs on, ROOT for an end, or NONE.
    parent: Vec<u8>,
    active: VecDeque<usize>,
    waits: Vec<bool>,
    orphans: Vec<usize>,
    /// The round of mending in which a cell was last seen to reach its end.
    sure: Vec<u32>,
    round: u32,
    path: Vec<usize>,
}

impl<'a> Flow<'a> {
    fn new(e: &'a Edges, cost: impl Fn(usize) -> (f32, f32)) -> Flow<'a> {
        let n = e.w * e.h;
        let mut f = Flow {
            e,
            cap: e.cap.clone(),
            end: (0..n).map(|i| { let (out, sel) = cost(i); out - sel }).collect(),
            tree: vec![FREE; n],
            parent: vec![NONE; n],
            active: VecDeque::with_capacity(n),
            waits: vec![false; n],
            orphans: Vec::new(),
            sure: vec![0; n],
            round: 0,
            path: Vec::new(),
        };
        for i in 0..n {
            if f.end[i] != 0.0 {
                f.tree[i] = if f.end[i] > 0.0 { FROM } else { TO };
                f.parent[i] = ROOT;
                f.wake(i);
            }
        }
        f
    }

    fn wake(&mut self, i: usize) {
        if !self.waits[i] {
            self.waits[i] = true;
            self.active.push_back(i);
        }
    }

    /// What can still flow between `i` and its neighbor `d`, in the
    /// direction of `i`'s tree (from the start outward, or to the end).
    fn room(&self, i: usize, d: usize, j: usize, tree: u8) -> f32 {
        if tree == FROM { self.cap[i][d] } else { self.cap[j][7 - d] }
    }

    fn run(mut self) -> Vec<bool> {
        const LEAST: f32 = 1e-4;
        while let Some(i) = self.active.front().copied() {
            let mine = self.tree[i];
            let mut met = None;
            if mine != FREE {
                for d in 0..8 {
                    let Some(j) = self.e.next(i, d) else { continue };
                    if self.room(i, d, j, mine) <= LEAST {
                        continue;
                    }
                    if self.tree[j] == FREE {
                        self.tree[j] = mine;
                        self.parent[j] = (7 - d) as u8;
                        self.wake(j);
                    } else if self.tree[j] != mine {
                        met = Some(if mine == FROM { (i, d, j) } else { (j, 7 - d, i) });
                        break;
                    }
                }
            }
            match met {
                // (the same cell again: there may be more to find)
                Some((a, d, b)) => {
                    self.push(a, d, b, LEAST);
                    self.adopt(LEAST);
                }
                None => {
                    self.active.pop_front();
                    self.waits[i] = false;
                }
            }
        }
        self.tree.iter().map(|t| *t == FROM).collect()
    }

    /// Sends all that fits along the path through `a` -> `b`.
    fn push(&mut self, a: usize, d: usize, b: usize, least: f32) {
        let mut most = self.cap[a][d];
        for (start, from) in [(a, true), (b, false)] {
            let mut i = start;
            while self.parent[i] != ROOT {
                let p = self.parent[i] as usize;
                let Some(j) = self.e.next(i, p) else { return };
                most = most.min(if from { self.cap[j][7 - p] } else { self.cap[i][p] });
                i = j;
            }
            most = most.min(self.end[i].abs());
        }
        self.cap[a][d] -= most;
        self.cap[b][7 - d] += most;
        for (start, from) in [(a, true), (b, false)] {
            let mut i = start;
            while self.parent[i] != ROOT {
                let p = self.parent[i] as usize;
                let Some(j) = self.e.next(i, p) else { return };
                let left = if from {
                    self.cap[j][7 - p] -= most;
                    self.cap[i][p] += most;
                    self.cap[j][7 - p]
                } else {
                    self.cap[i][p] -= most;
                    self.cap[j][7 - p] += most;
                    self.cap[i][p]
                };
                if left <= least {
                    self.parent[i] = NONE;
                    self.orphans.push(i);
                }
                i = j;
            }
            self.end[i] += if from { -most } else { most };
            if self.end[i].abs() <= least {
                self.end[i] = 0.0;
                self.parent[i] = NONE;
                self.orphans.push(i);
            }
        }
    }

    /// Whether `i` still reaches its end. What was seen to once stays so for
    /// the round: only cells that hang on an orphan can lose their way.
    fn rooted(&mut self, mut i: usize) -> bool {
        self.path.clear();
        let yes = loop {
            if self.sure[i] == self.round {
                break true;
            }
            self.path.push(i);
            match self.parent[i] {
                ROOT => break true,
                NONE => break false,
                p => match self.e.next(i, p as usize) {
                    Some(j) => i = j,
                    None => break false,
                },
            }
        };
        if yes {
            for i in &self.path {
                self.sure[*i] = self.round;
            }
        }
        yes
    }

    fn adopt(&mut self, least: f32) {
        self.round += 1;
        while let Some(i) = self.orphans.pop() {
            let mine = self.tree[i];
            let mut found = NONE;
            for d in 0..8 {
                let Some(j) = self.e.next(i, d) else { continue };
                if self.tree[j] == mine && self.room(j, 7 - d, i, mine) > least && self.rooted(j) {
                    found = d as u8;
                    break;
                }
            }
            self.parent[i] = found;
            if found != NONE {
                continue;
            }
            for d in 0..8 {
                let Some(j) = self.e.next(i, d) else { continue };
                if self.tree[j] != mine {
                    continue;
                }
                if self.room(j, 7 - d, i, mine) > least {
                    self.wake(j);
                }
                if self.parent[j] == (7 - d) as u8 {
                    self.parent[j] = NONE;
                    self.orphans.push(j);
                }
            }
            self.tree[i] = FREE;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn picture(w: usize, h: usize, f: impl Fn(usize, usize) -> [f32; 3]) -> Rgb32f {
        let mut p = Rgb32f::new(w, h);
        for y in 0..h {
            for x in 0..w {
                p.data[y * w + x] = f(x, y);
            }
        }
        p
    }

    #[test]
    fn a_disc_in_a_box() {
        let disc = |x: usize, y: usize| (x as f32 - 200.0).powi(2) + (y as f32 - 120.0).powi(2) < 3600.0;
        let noise = |x: usize, y: usize| ((x * 7919 + y * 104_729) % 97) as f32 / 97.0 * 0.05;
        let p = picture(400, 260, |x, y| if disc(x, y) { [0.5 + noise(x, y), 0.1, 0.08] } else { [0.1, 0.25 + noise(y, x), 0.12] });
        let g = select(&p, What::Inside([0.3, 0.15, 0.72, 0.8]), 256).unwrap();
        let wrong = (0..256 * 256).filter(|i| (g[*i] > 0.0) != disc((i % 256) * 400 / 256, (i / 256) * 260 / 256)).count();
        assert!(wrong < 256 * 256 / 100, "{wrong} wrong");
    }

    #[test]
    fn a_sky_above_hills_and_none_in_a_room() {
        let hill = |x: usize| 130.0 + 40.0 * (x as f32 / 50.0).sin();
        let p = picture(400, 260, |x, y| {
            if (y as f32) < hill(x) { [0.3 + y as f32 / 800.0, 0.45 + y as f32 / 900.0, 0.8] } else { [0.06, 0.1, 0.03] }
        });
        let g = select(&p, What::Sky, 256).unwrap();
        let wrong = (0..256 * 256).filter(|i| (g[*i] > 0.0) != (((i / 256) as f32 * 260.0 / 256.0) < hill((i % 256) * 400 / 256))).count();
        assert!(wrong < 256 * 256 / 60, "{wrong} wrong");
        assert!(select(&picture(200, 200, |_, y| [0.05, 0.03 + y as f32 / 9000.0, 0.02]), What::Sky, 256).is_none());
    }

    #[test]
    fn grass_and_snow_below_a_sky_and_none_on_a_road() {
        let below = |ground: [f32; 3]| {
            picture(400, 260, move |x, y| {
                let k = 1.0 + ((x * 7919 + y * 104_729) % 97) as f32 / 970.0;
                match y {
                    0..100 => [0.3 + y as f32 / 800.0, 0.45 + y as f32 / 900.0, 0.8],
                    100..160 => [0.09, 0.08, 0.075],
                    _ => ground.map(|v| v * k),
                }
            })
        };
        let green = below([0.10, 0.22, 0.04]);
        let white = below([0.78, 0.80, 0.84]);
        for (p, what, other) in [(&green, What::Grass, What::Snow), (&white, What::Snow, What::Grass)] {
            let g = select(p, what, 256).unwrap();
            let wrong = (0..256 * 256).filter(|i| (g[*i] > 0.0) != ((i / 256) * 260 / 256 >= 160)).count();
            assert!(wrong < 256 * 256 / 60, "{wrong} wrong");
            assert!(select(p, other, 256).is_none());
        }
        let road = below([0.12, 0.12, 0.12]);
        assert!(select(&road, What::Grass, 256).is_none() && select(&road, What::Snow, 256).is_none());
    }
}
