//! The app's own pictures, drawn rather than loaded: Liked Music's cover and the tiles on
//! Home, the record shown where a song has no cover, and the ring of a running download.

use egui::epaint::Vertex;
use egui::{Color32, Mesh, Pos2, Rect, Shape, Stroke, Ui, vec2};

use super::{vector, widgets};
use crate::model::Thumb;
use crate::theme::{self, icon};

pub const LIKED: [Color32; 2] = [Color32::from_rgb(255, 61, 85), Color32::from_rgb(255, 138, 61)];
pub const DOWNLOADS: [Color32; 2] = [Color32::from_rgb(88, 86, 214), Color32::from_rgb(64, 156, 255)];
pub const SURPRISE: [Color32; 2] = [Color32::from_rgb(191, 64, 191), Color32::from_rgb(255, 105, 140)];

/// The gradient and icon that stand for a picture of YouTube Music's own: the ones it
/// gives the lists it makes itself (Liked Music, saved episodes), not a song's cover.
pub fn stand_in(thumbs: &[Thumb]) -> Option<([Color32; 2], char)> {
    let name = thumbs.first()?.url.split_once("gstatic.com/youtube/media/ytm/images/pbg/")?.1;
    Some(if name.starts_with("liked-music") { (LIKED, icon::HEART) } else { (DOWNLOADS, icon::HEADPHONES) })
}

/// A rounded rectangle filled corner to corner with a gradient, its edge fading over a
/// pixel (a mesh isn't antialiased).
fn gradient_mesh(rect: Rect, radius: f32, colors: [Color32; 2], ppp: f32) -> Mesh {
    const STEPS: u32 = 10;
    let r = radius.clamp(0.0, rect.width().min(rect.height()) / 2.0);
    let half = 0.5 / ppp;
    let color = |p: Pos2| {
        let t = ((p.x - rect.left()) / rect.width() + (p.y - rect.top()) / rect.height()) / 2.0;
        theme::lerp_color(colors[0], colors[1], t.clamp(0.0, 1.0))
    };
    let mut mesh = Mesh::default();
    let mut point = |pos: Pos2, color: Color32| mesh.vertices.push(Vertex { pos, uv: egui::epaint::WHITE_UV, color });
    point(rect.center(), color(rect.center()));
    let inner = rect.shrink(r);
    // Clockwise from the right of the bottom right corner.
    for (i, corner) in [inner.right_bottom(), inner.left_bottom(), inner.left_top(), inner.right_top()].into_iter().enumerate() {
        for s in 0..=STEPS {
            let (sin, cos) = ((i as f32 + s as f32 / STEPS as f32) * std::f32::consts::FRAC_PI_2).sin_cos();
            let out = vec2(cos, sin);
            point(corner + out * (r - half), color(corner + out * r));
            point(corner + out * (r + half), Color32::TRANSPARENT);
        }
    }
    let n = 4 * (STEPS + 1);
    for i in 0..n {
        let (a, b) = (1 + 2 * i, 1 + 2 * ((i + 1) % n));
        mesh.add_triangle(0, a, b);
        mesh.add_triangle(a, a + 1, b);
        mesh.add_triangle(a + 1, b + 1, b);
    }
    mesh
}

pub fn gradient(ui: &Ui, rect: Rect, radius: f32, colors: [Color32; 2]) {
    if rect.is_positive() {
        ui.painter().add(Shape::mesh(gradient_mesh(rect, radius, colors, ui.ctx().pixels_per_point())));
    }
}

/// A cover of our own: `glyph` on a gradient, its shape echoing outward.
pub fn cover(ui: &Ui, rect: Rect, radius: f32, colors: [Color32; 2], glyph: char) {
    gradient(ui, rect, radius, colors);
    let (c, w) = (rect.center(), rect.width());
    for (size, alpha) in [(0.88, 0.10), (0.66, 0.16)] {
        let echo = theme::with_alpha(Color32::WHITE, alpha);
        if glyph == icon::HEART {
            vector::heart(ui, c, w * size, true, echo);
        } else {
            ui.painter().circle_filled(c, w * size / 2.0, echo);
        }
    }
    if glyph == icon::HEART {
        vector::heart(ui, c, w * 0.42, true, Color32::WHITE);
    } else {
        widgets::icon_at(ui, c, glyph, w * 0.38, Color32::WHITE);
    }
}

fn accent(ui: &Ui) -> Color32 {
    ui.ctx().data(|d| d.get_temp::<Color32>(egui::Id::unique("accent"))).unwrap_or(theme::RED)
}

/// A record, for a song or a list without a cover.
pub fn record(ui: &Ui, center: Pos2, r: f32) {
    let p = ui.painter();
    p.circle_filled(center, r, theme::glass(0.10));
    for groove in [0.84, 0.68, 0.52] {
        p.circle_stroke(center, r * groove, Stroke::new((r * 0.03).clamp(0.5, 1.5), theme::glass(0.12)));
    }
    p.circle_filled(center, r * 0.34, theme::with_alpha(accent(ui), 0.85));
    p.circle_filled(center, r * 0.09, theme::shade(0.7));
}

/// The badge of something downloaded, 13 across: an arrow landing in its tray.
pub fn download_badge(ui: &Ui, center: Pos2, alpha: f32) {
    let accent = accent(ui);
    let fade = |c: Color32| theme::with_alpha(c, alpha);
    let light = theme::lerp_color(accent, Color32::WHITE, 0.22);
    gradient(ui, Rect::from_center_size(center, vec2(13.0, 13.0)), 4.2, [fade(light), fade(accent)]);
    // Dark or white, whichever reads better on the accent.
    let ink = Stroke::new(1.4, fade(theme::on_fill(accent)));
    let p = ui.painter();
    p.line_segment([center + vec2(0.0, -3.9), center + vec2(0.0, 1.2)], ink);
    p.line(vec![center + vec2(-2.4, -1.0), center + vec2(0.0, 1.4), center + vec2(2.4, -1.0)], ink);
    p.line_segment([center + vec2(-3.1, 3.8), center + vec2(3.1, 3.8)], ink);
}

/// How far a download is, `p` from 0 to 1: a ring filling clockwise over the dimmed cover
/// `img`, and the percentage in it where it fits.
pub fn progress_ring(ui: &Ui, img: Rect, p: f32, alpha: f32) {
    let r = (img.width() * 0.27).min(34.0);
    let width = (r * 0.2).clamp(2.0, 5.0);
    let c = img.center();
    let white = |a: f32| theme::with_alpha(Color32::WHITE, a * alpha);
    let painter = ui.painter();
    painter.circle_stroke(c, r, Stroke::new(width, white(0.25)));
    if p > 0.0 {
        let at = |turn: f32| {
            let (s, k) = (turn * std::f32::consts::TAU - std::f32::consts::FRAC_PI_2).sin_cos();
            c + vec2(k, s) * r
        };
        let steps = (64.0 * p).ceil().max(1.0) as usize;
        painter.line((0..=steps).map(|i| at(p * i as f32 / steps as f32)).collect(), Stroke::new(width, white(1.0)));
        for end in [at(0.0), at(p)] {
            painter.circle_filled(end, width / 2.0, white(1.0));
        }
    }
    if r >= 22.0 {
        let text = format!("{}%", (p * 100.0).floor() as u32);
        painter.text(c, egui::Align2::CENTER_CENTER, text, theme::semibold(r * 0.46), white(1.0));
    }
}

/// The colors of `stand_in` as a backdrop, faded by `tint`'s alpha.
pub fn backdrop(ui: &Ui, rect: Rect, colors: [Color32; 2], tint: Color32) {
    let alpha = f32::from(tint.a()) / 255.0;
    ui.painter().add(Shape::mesh(gradient_mesh(rect, 0.0, colors.map(|c| theme::with_alpha(c, alpha)), ui.ctx().pixels_per_point())));
}

#[cfg(test)]
mod tests {
    use egui::pos2;

    use super::*;

    fn thumb(url: &str) -> Vec<Thumb> {
        vec![Thumb { url: url.into(), width: 576, height: 576 }]
    }

    #[test]
    fn only_youtube_musics_own_pictures_are_replaced() {
        let liked = stand_in(&thumb("https://www.gstatic.com/youtube/media/ytm/images/pbg/liked-music-@576.png"));
        assert_eq!(liked, Some((LIKED, icon::HEART)));
        let episodes = stand_in(&thumb("https://www.gstatic.com/youtube/media/ytm/images/pbg/saved-episodes-@576.png"));
        assert_eq!(episodes, Some((DOWNLOADS, icon::HEADPHONES)));
        assert_eq!(stand_in(&thumb("https://lh3.googleusercontent.com/liked-music=w544")), None);
        assert_eq!(stand_in(&[]), None);
    }

    #[test]
    fn a_gradient_covers_its_rect_and_no_more() {
        let rect = Rect::from_min_size(pos2(10.0, 20.0), vec2(48.0, 48.0));
        for radius in [0.0, 11.0, 500.0] {
            let mesh = gradient_mesh(rect, radius, LIKED, 1.0);
            assert!(mesh.is_valid());
            assert!(rect.expand(0.51).contains_rect(mesh.calc_bounds()), "{:?}", mesh.calc_bounds());
            assert!(mesh.calc_bounds().contains_rect(rect), "{:?}", mesh.calc_bounds());
        }
    }
}
