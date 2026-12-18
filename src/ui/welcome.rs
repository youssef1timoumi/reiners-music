//! The top of Home: a greeting, and a tile for each thing played most from the library:
//! Liked Music, Downloads and the first playlists, pinned ones first.

use egui::{Color32, Rect, Sense, Ui, pos2, vec2};

use super::lists::LIKED_MUSIC;
use super::widgets::{self, icon_at, named, text_at};
use super::{Action, App, LibTab, Page};
use crate::model::{Card, Target};
use crate::theme::{self, icon};

const TILE_H: f32 = 64.0;
const GAP: f32 = 12.0;
/// Narrower than this, a tile's name has no room: fewer columns then.
const TILE_MIN: f32 = 230.0;
const PLAYLISTS: usize = 4;

/// The hour here, 0 to 23, where the system tells.
fn hour() -> Option<u32> {
    #[cfg(windows)]
    return Some(u32::from(unsafe { windows::Win32::System::SystemInformation::GetLocalTime() }.wHour));
    #[cfg(unix)]
    {
        let now = libc::time_t::try_from(crate::unix_secs()).ok()?;
        let mut local: libc::tm = unsafe { std::mem::zeroed() };
        // Both are ours, and live through the call.
        let done = unsafe { libc::localtime_r(&now, &mut local) };
        (!done.is_null()).then(|| u32::try_from(local.tm_hour).ok()).flatten()
    }
}

fn greeting(hour: Option<u32>) -> &'static str {
    match hour {
        Some(5..=11) => tr!("home-good-morning"),
        Some(12..=17) => tr!("home-good-afternoon"),
        Some(_) => tr!("home-good-evening"),
        None => tr!("home-welcome"),
    }
}

/// How many tiles go side by side in `width`.
fn columns(width: f32) -> usize {
    (((width + GAP) / (TILE_MIN + GAP)) as usize).clamp(1, 3)
}

enum Tile<'a> {
    /// Its icon, the gradient under it and what it's called.
    Place(char, [Color32; 2], &'static str, Page),
    List(&'a Card),
}

pub fn show(app: &mut App, ui: &mut Ui) {
    ui.add_space(10.0);
    ui.label(egui::RichText::new(greeting(hour())).font(theme::bold(32.0)).color(theme::text()));
    let mut tiles = Vec::new();
    if app.logged_in {
        tiles.push(Tile::Place(icon::HEART, [Color32::from_rgb(255, 61, 85), Color32::from_rgb(255, 138, 61)], tr!("home-liked-music"), Page::Library(LibTab::Songs)));
    }
    tiles.push(Tile::Place(icon::DOWNLOAD, [Color32::from_rgb(88, 86, 214), Color32::from_rgb(64, 156, 255)], tr!("home-downloads"), Page::Library(LibTab::Downloads)));
    let cards = app.library.as_ref().map(|l| l.playlists.as_slice()).or(app.sidebar_cache.as_deref()).unwrap_or_default();
    let lists = super::collections::pinned_first(&app.pinned, cards, 0..cards.len());
    tiles.extend(lists.into_iter().map(|i| &cards[i]).filter(|c| !matches!(&c.target, Target::Playlist(id) if id == LIKED_MUSIC)).take(PLAYLISTS).map(Tile::List));
    // Downloads alone isn't much of a shelf.
    if tiles.len() < 2 {
        return;
    }
    ui.add_space(10.0);
    let width = (ui.available_width() - 28.0).clamp(TILE_MIN, 1100.0);
    let cols = columns(width);
    let w = (width - GAP * (cols - 1) as f32) / cols as f32;
    let rows = tiles.len().div_ceil(cols);
    let (area, _) = ui.allocate_exact_size(vec2(width, rows as f32 * (TILE_H + GAP) - GAP), Sense::hover());
    let accent = app.accent_color();
    let mut acts = Vec::new();
    for (i, t) in tiles.iter().enumerate() {
        let at = area.min + vec2((i % cols) as f32 * (w + GAP), (i / cols) as f32 * (TILE_H + GAP));
        tile(ui, Rect::from_min_size(at, vec2(w, TILE_H)), i, t, accent, &mut acts);
    }
    app.actions.extend(acts);
    ui.add_space(8.0);
}

fn tile(ui: &mut Ui, rect: Rect, i: usize, t: &Tile, accent: Color32, acts: &mut Vec<Action>) {
    let name = match t {
        Tile::Place(_, _, name, _) => name,
        Tile::List(c) => c.title.as_str(),
    };
    let resp = named(ui.interact(rect, ui.scope_id().with(("welcome", i)), Sense::click()), name).on_hover_cursor(egui::CursorIcon::PointingHand);
    let h = theme::anim_bool(ui.ctx(), resp.id.with("h"), resp.hovered(), 0.15);
    let r = 16.0;
    ui.painter().rect_filled(rect, r, theme::glass(0.06 + 0.06 * h));
    let art = Rect::from_min_size(rect.min + vec2(8.0, 8.0), vec2(TILE_H - 16.0, TILE_H - 16.0));
    match t {
        Tile::Place(glyph, [a, b], ..) => {
            ui.painter().rect_filled(art, 11.0, theme::lerp_color(*a, *b, 0.35 + 0.3 * h));
            icon_at(ui, art.center(), *glyph, 20.0, Color32::WHITE);
        }
        Tile::List(c) => widgets::paint_cover(ui, art, &c.thumbs, 11.0, 1.0),
    }
    let x = art.right() + 14.0;
    // Only a playlist plays from here; the button comes with the pointer.
    let play = match t {
        Tile::List(c) => Some((c, pos2(rect.right() - 30.0, rect.center().y))),
        Tile::Place(..) => None,
    };
    let room = rect.right() - x - if play.is_some() { 56.0 } else { 12.0 };
    match t {
        Tile::List(c) if !c.subtitle.is_empty() => {
            text_at(ui, pos2(x, rect.center().y - 19.0), name, theme::semibold(14.5), theme::text(), room);
            text_at(ui, pos2(x, rect.center().y + 2.0), &c.subtitle, theme::regular(12.5), theme::text_dim(), room);
        }
        _ => {
            text_at(ui, pos2(x, rect.center().y - 9.0), name, theme::semibold(14.5), theme::text(), room);
        }
    }
    if let Some((c, at)) = play {
        let button = Rect::from_center_size(at, vec2(36.0, 36.0));
        let label = format!("{} {}", tr!("ui-play"), c.title);
        let resp_play = named(ui.interact(button, ui.scope_id().with(("welcome-play", i)), Sense::click()), &label).on_hover_cursor(egui::CursorIcon::PointingHand);
        let on = theme::anim_bool(ui.ctx(), resp.id.with("play"), resp.hovered() || resp_play.hovered(), 0.15);
        if on > 0.0 {
            ui.painter().circle_filled(at, 18.0, theme::with_alpha(accent, on));
            widgets::play_triangle(ui, at, 7.0, theme::with_alpha(Color32::WHITE, on));
        }
        if resp_play.clicked() {
            acts.push(Action::PlayCollection(c.target.clone(), false));
            return;
        }
    }
    if resp.clicked() {
        acts.push(match t {
            Tile::Place(.., page) => Action::Go(page.clone()),
            Tile::List(c) => Action::Open(c.target.clone()),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_greeting_goes_by_the_hour() {
        assert_eq!(greeting(Some(8)), tr!("home-good-morning"));
        assert_eq!(greeting(Some(12)), tr!("home-good-afternoon"));
        for late in [18, 23, 0, 4] {
            assert_eq!(greeting(Some(late)), tr!("home-good-evening"));
        }
        assert!(hour().is_none_or(|h| h < 24));
    }

    #[test]
    fn tiles_fit_the_page() {
        assert_eq!((columns(200.0), columns(500.0), columns(2000.0)), (1, 2, 3));
    }
}
