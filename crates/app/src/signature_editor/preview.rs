//! The signature as the window shows it and as mail sends it (no Qt; the window runs this on its
//! worker thread): the preview HTML for the white and the dark paper, the mail HTML, and the HTML
//! mode's code, one block per line.

use std::collections::{BTreeMap, HashMap};

use hyperbox_signature::embed::{self, Images};
use hyperbox_signature::{
    Design, Icons, LinkKind, LinkStyle, Paper, Policy, Rgb, SanitizeError, Signature, icon_png,
    kind_of, remote_image, render, sanitize,
};

/// The link icons drawn so far, by kind and tone (PNG bytes).
#[derive(Default)]
pub struct IconCache {
    drawn: BTreeMap<(LinkKind, [u8; 3]), Option<Vec<u8>>>,
}

impl IconCache {
    pub fn png(&mut self, kind: LinkKind, tone: Rgb) -> Option<Vec<u8>> {
        self.drawn
            .entry((kind, [tone.r, tone.g, tone.b]))
            .or_insert_with(|| icon_png(kind, tone))
            .clone()
    }
}

/// The link kinds the signature shows an icon for.
fn icon_kinds(sig: &Signature) -> Vec<LinkKind> {
    if sig.link_style == LinkStyle::Words {
        return Vec::new();
    }
    let mut kinds: Vec<LinkKind> = sig
        .fields
        .links
        .iter()
        .filter(|l| !l.url.trim().is_empty())
        .map(|l| kind_of(&l.url))
        .collect();
    kinds.sort();
    kinds.dedup();
    kinds
}

/// The icons of the signature, as `data:` URLs.
pub fn icons(sig: &Signature, cache: &mut IconCache) -> Icons {
    let tone = sig.accent.tones().icon;
    icon_kinds(sig)
        .into_iter()
        .filter_map(|kind| Some((kind, embed::data_url(&cache.png(kind, tone)?, "image/png"))))
        .collect()
}

/// What the window shows for one signature.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Rendered {
    pub light: String,
    pub dark: String,
    /// The HTML mode's code, with a short reference in the place of each embedded image.
    pub source: String,
    /// The images those references name.
    pub embedded: Images,
    /// The `https:` images the signature shows.
    pub remote: Vec<String>,
}

fn page(body: &str) -> String {
    format!("<html><body style=\"margin:0\">{body}</body></html>")
}

/// The mail HTML through the sanitizer: the logo file, the link icons and the images of the
/// design are in it, as `data:` URLs (the send makes them parts of the mail).
pub fn mail_html(sig: &Signature, cache: &mut IconCache) -> Result<String, SanitizeError> {
    let html = render(sig, &icons(sig, cache), Paper::Light);
    sanitize(&html, &Policy::default()).map(|c| c.html)
}

/// Draws the signature. `fetched` holds the `https:` images Hyperbox has, as `data:` URLs by their
/// address; another one keeps its address.
pub fn render_all(
    sig: &Signature,
    cache: &mut IconCache,
    fetched: &HashMap<String, String>,
) -> Rendered {
    let icons = icons(sig, cache);
    let mut shown = sig.clone();
    if shown.design == Design::Custom
        && let Ok(clean) = sanitize(&shown.html, &Policy::default())
    {
        shown.html = clean.html;
    }
    let light = render(&shown, &icons, Paper::Light);
    let dark = render(&shown, &icons, Paper::Dark);
    let mut embedded = Images::new();
    let source = if sig.design == Design::Custom {
        embed::pack(&sig.html, &mut embedded)
    } else {
        pretty(&embed::pack(&light, &mut embedded))
    };
    let swap = |html: &str| embed::map_sources(html, |src| fetched.get(src).cloned());
    Rendered {
        remote: embed::sources(&light)
            .iter()
            .filter_map(|src| remote_image(src))
            .collect(),
        light: page(&swap(&light)),
        dark: page(&swap(&dark)),
        source,
        embedded,
    }
}

/// One block per line: each table, row, cell, `div` and image starts a line.
pub fn pretty(html: &str) -> String {
    const STARTS: &[&str] = &[
        "<table", "</table>", "<tr", "</tr>", "<td", "</td>", "<div", "<img",
    ];
    let mut out = String::with_capacity(html.len() + 64);
    let mut rest = html;
    while let Some(at) = rest.find('<') {
        let (head, tail) = rest.split_at(at);
        out.push_str(head);
        let starts = STARTS.iter().any(|s| {
            tail.starts_with(s)
                && tail[s.len()..]
                    .chars()
                    .next()
                    .is_none_or(|c| !c.is_ascii_alphanumeric())
        });
        if starts && !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        out.push('<');
        rest = &tail[1..];
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use hyperbox_signature::{Builtin, Fields, Link, Logo, LogoSize};

    const REMOTE: &str = "https://example.com/banner.png?a=1&b=2";

    fn sig(logo: &str) -> Signature {
        Signature::builtin(
            Builtin::Side,
            Fields {
                name: "Lina Haddad".into(),
                company: "Acme".into(),
                links: vec![Link {
                    url: "linkedin.com/in/lina".into(),
                    label: None,
                }],
                logo: Some(Logo {
                    url: logo.into(),
                    width: 256,
                    height: 256,
                    size: LogoSize::M,
                }),
                ..Fields::default()
            },
        )
    }

    fn png() -> String {
        let icon = icon_png(LinkKind::Website, Rgb::new(1, 2, 3)).unwrap();
        embed::data_url(&icon, "image/png")
    }

    #[test]
    fn an_embedded_logo_shows_everywhere_and_fetches_nothing() {
        let (logo, mut cache) = (png(), IconCache::default());
        let s = sig(&logo);
        let r = render_all(&s, &mut cache, &HashMap::new());
        for html in [&r.light, &r.dark, &mail_html(&s, &mut cache).unwrap()] {
            assert!(html.contains(&logo) && !html.contains("hb-embedded:"));
            assert!(html.contains("data-hb=\"name\""));
            assert_eq!(html.matches("src=\"data:image/png;base64,").count(), 2);
        }
        assert!(r.remote.is_empty(), "nothing to fetch: {:?}", r.remote);
        // The code stays short, and its references give the same HTML back.
        assert!(!r.source.contains("base64"), "{}", r.source);
        assert_eq!(r.embedded.len(), 2);
        assert!(embed::unpack(&r.source, &r.embedded).contains(&logo));
    }

    #[test]
    fn a_remote_image_shows_once_it_is_fetched_and_the_mail_keeps_its_address() {
        let mut cache = IconCache::default();
        let mut s = sig(REMOTE);
        s.design = Design::Custom;
        s.html = format!(
            "<p>Lina</p><img src=\"{0}\"><img src=\"http://example.com/a.png\"><a href=\"{0}\">x</a>",
            REMOTE.replace('&', "&amp;")
        );
        let r = render_all(&s, &mut cache, &HashMap::new());
        assert_eq!(r.remote, [REMOTE]);
        assert!(r.light.contains("src=\"https://example.com/banner.png"));
        let fetched = [(REMOTE.to_owned(), png())].into();
        let r = render_all(&s, &mut cache, &fetched);
        assert_eq!(r.remote, [REMOTE]);
        for html in [&r.light, &r.dark] {
            assert!(html.contains(&png()), "{html}");
            assert!(!html.contains("src=\"https:"), "{html}");
            assert!(html.contains("href=\"https://example.com"), "only images");
        }
        let mail = mail_html(&s, &mut cache).unwrap();
        assert!(mail.contains("src=\"https://example.com/banner.png") && !mail.contains("data:"));
    }

    #[test]
    fn pretty_breaks_at_blocks_only() {
        assert_eq!(
            pretty("<table><tr><td><div>A <span>b</span></div><img src=\"x\"></td></tr></table>"),
            "<table>\n<tr>\n<td>\n<div>A <span>b</span></div>\n<img src=\"x\">\n</td>\n</tr>\n</table>"
        );
    }
}
