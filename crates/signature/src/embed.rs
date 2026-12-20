//! The images a signature holds itself (docs/adr/0025): a logo file, a link icon, an image in the
//! person's own HTML. Each one is a `data:` URL in the signature, so no server keeps it, and a
//! part of the mail (`cid:`) when Hyperbox sends it: many mail programs do not show a `data:`
//! image.
//!
//! An image is many kilobytes of base64. Where the text of a signature is stored, edited or given
//! to AI, a short reference (`hb-embedded:` and the start of the image's SHA-256) stands in its
//! place, with the images beside it ([`pack`], [`unpack`]).

use std::collections::{BTreeMap, BTreeSet};

use base64::Engine;
use base64::engine::general_purpose::{STANDARD, STANDARD_NO_PAD};
use sha2::{Digest, Sha256};

use crate::html::{self, Node};
use crate::site::raster_size;

/// The largest image a signature takes.
pub const MAX_IMAGE_BYTES: usize = 1 << 20;
/// The longest side of an image, in pixels.
pub const MAX_IMAGE_PX: u32 = 2048;
/// All the images of one signature together, as base64: every mail carries them.
pub const MAX_IMAGES_BYTES: usize = 3 << 20;

const REF: &str = "hb-embedded:";
const ID_LEN: usize = 32;
/// The domain of the Content-IDs. Only a name: nothing is loaded from it.
const CID_DOMAIN: &str = "@hyperbox.email";

/// Embedded images by their id: the `data:` URL of each.
pub type Images = BTreeMap<String, String>;

/// An image file, checked by its bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Image {
    pub bytes: Vec<u8>,
    pub mime: &'static str,
    pub ext: &'static str,
    pub width: u32,
    pub height: u32,
}

/// Why a file cannot be an image of a signature.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImageError {
    /// Over [`MAX_IMAGE_BYTES`].
    TooLarge,
    /// Over [`MAX_IMAGE_PX`] on a side.
    TooWide,
    /// Not a PNG, JPEG or GIF.
    Format,
    /// One of these formats, but with no size to read.
    Broken,
}

impl Image {
    /// Reads a PNG, JPEG or GIF. The bytes decide the format, never a name or a type that
    /// somebody gave.
    pub fn read(bytes: Vec<u8>) -> Result<Image, ImageError> {
        if bytes.len() > MAX_IMAGE_BYTES {
            return Err(ImageError::TooLarge);
        }
        let (ext, mime) = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            ("png", "image/png")
        } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
            ("gif", "image/gif")
        } else if bytes.starts_with(&[0xff, 0xd8]) {
            ("jpg", "image/jpeg")
        } else {
            return Err(ImageError::Format);
        };
        let (width, height) = raster_size(&bytes)
            .filter(|(w, h)| *w > 0 && *h > 0)
            .ok_or(ImageError::Broken)?;
        if width.max(height) > MAX_IMAGE_PX {
            return Err(ImageError::TooWide);
        }
        Ok(Image {
            bytes,
            mime,
            ext,
            width,
            height,
        })
    }

    /// The image of a base64 `data:` URL. White space in the base64 (a pasted, folded one) is
    /// allowed; anything that is not a PNG, JPEG or GIF within the limits is none.
    pub fn from_data_url(url: &str) -> Option<Image> {
        let (scheme, rest) = url.trim().split_at_checked(5)?;
        if !scheme.eq_ignore_ascii_case("data:") {
            return None;
        }
        let (head, body) = rest.split_once(',')?;
        let head = head.to_ascii_lowercase();
        let mut parts = head.split(';').map(str::trim);
        let named = matches!(
            parts.next()?,
            "image/png" | "image/jpeg" | "image/jpg" | "image/gif"
        );
        if !named || parts.next_back() != Some("base64") || body.len() > MAX_IMAGE_BYTES * 2 {
            return None;
        }
        let body: String = body.chars().filter(|c| !c.is_ascii_whitespace()).collect();
        let bytes = STANDARD_NO_PAD.decode(body.trim_end_matches('=')).ok()?;
        Image::read(bytes).ok()
    }

    /// The `data:` URL, always written the same way for the same bytes.
    pub fn data_url(&self) -> String {
        data_url(&self.bytes, self.mime)
    }
}

/// `bytes` as a base64 `data:` URL.
pub fn data_url(bytes: &[u8], mime: &str) -> String {
    format!("data:{mime};base64,{}", STANDARD.encode(bytes))
}

fn id(bytes: &[u8]) -> String {
    let mut hex: String = Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    hex.truncate(ID_LEN);
    hex
}

/// An image address as it is stored: a `data:` URL goes to `images` and its reference comes
/// back, any other address stays.
pub fn pack_url(url: &str, images: &mut Images) -> String {
    match Image::from_data_url(url) {
        Some(image) => hold(&image, images),
        None => url.to_owned(),
    }
}

fn hold(image: &Image, images: &mut Images) -> String {
    let id = id(&image.bytes);
    let reference = format!("{REF}{id}");
    images.entry(id).or_insert_with(|| image.data_url());
    reference
}

/// `text` (HTML, as somebody wrote it) with each embedded image in a `src` replaced by its
/// reference; the images go to `images`. The rest stays as it is, byte for byte. An image that
/// Hyperbox cannot embed stays too, for the sanitizer to drop.
pub fn pack(text: &str, images: &mut Images) -> String {
    let lower = text.to_ascii_lowercase();
    let mut out = String::with_capacity(text.len().min(64 << 10));
    let mut done = 0;
    while let Some(i) = lower[done..].find("data:image/") {
        let at = done + i;
        let before = lower[..at].trim_end();
        let quote = before
            .chars()
            .next_back()
            .filter(|c| matches!(c, '"' | '\''));
        let is_src = before
            .strip_suffix(['"', '\''])
            .unwrap_or(before)
            .trim_end()
            .strip_suffix('=')
            .is_some_and(|b| b.trim_end().ends_with("src"));
        let tail = &text[at..];
        let end = at
            + match quote {
                Some(q) => tail.find(q),
                None => tail.find(|c: char| c.is_ascii_whitespace() || c == '>'),
            }
            .unwrap_or(tail.len());
        out.push_str(&text[done..at]);
        let found = is_src
            .then(|| Image::from_data_url(&html::decode(&text[at..end])))
            .flatten();
        match found {
            Some(image) => {
                out.push_str(&hold(&image, images));
                done = end;
            }
            None => {
                out.push_str(&text[at..at + 5]);
                done = at + 5;
            }
        }
    }
    out.push_str(&text[done..]);
    out
}

/// `text` with each reference to one of `images` replaced by the image. A reference to another
/// image stays, and so do the ones that would make the text larger than any signature can be.
pub fn unpack(text: &str, images: &Images) -> String {
    let mut room = MAX_IMAGES_BYTES * 2;
    replace_refs(text, |id| {
        let url = images.get(id)?;
        room = room.checked_sub(url.len())?;
        Some(url.clone())
    })
}

fn replace_refs(text: &str, mut f: impl FnMut(&str) -> Option<String>) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(i) = rest.find(REF) {
        let (head, tail) = rest.split_at(i + REF.len());
        let new = tail
            .get(..ID_LEN)
            .filter(|id| id.bytes().all(|b| b.is_ascii_hexdigit()))
            .and_then(&mut f);
        match new {
            Some(new) => {
                out.push_str(&rest[..i]);
                out.push_str(&new);
                rest = &tail[ID_LEN..];
            }
            None => {
                out.push_str(head);
                rest = tail;
            }
        }
    }
    out.push_str(rest);
    out
}

/// The ids `text` refers to, each once for every time it shows the image.
pub(crate) fn refs(text: &str) -> Vec<String> {
    let mut ids = Vec::new();
    replace_refs(text, |id| {
        ids.push(id.to_owned());
        None
    });
    ids
}

/// The id in `src`, when it is a reference.
pub(crate) fn ref_id(src: &str) -> Option<&str> {
    src.strip_prefix(REF)
        .filter(|id| id.len() == ID_LEN && id.bytes().all(|b| b.is_ascii_hexdigit()))
}

/// An embedded image as a part of a mail.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub name: String,
    pub mime: &'static str,
    /// Without angle brackets.
    pub content_id: String,
    pub bytes: Vec<u8>,
}

/// Packed HTML as a mail sends it: each reference is a `cid:` address, and the parts are the
/// images it shows, each once. The same image always gets the same Content-ID.
pub fn mail_parts(packed: &str, images: &Images) -> (String, Vec<Part>) {
    let mut seen = BTreeSet::new();
    let mut parts = Vec::new();
    let html = replace_refs(packed, |id| {
        let content_id = format!("{id}{CID_DOMAIN}");
        if !seen.contains(id) {
            let image = Image::from_data_url(images.get(id)?)?;
            seen.insert(id.to_owned());
            parts.push(Part {
                name: format!("signature-{}.{}", parts.len() + 1, image.ext),
                mime: image.mime,
                content_id: content_id.clone(),
                bytes: image.bytes,
            });
        }
        Some(format!("cid:{content_id}"))
    });
    (html, parts)
}

/// The image addresses of `html`, each once.
pub fn sources(html: &str) -> Vec<String> {
    let mut found: Vec<String> = Vec::new();
    html::walk(&html::parse(html), &mut |e| {
        if e.name == "img"
            && let Some(src) = e.attr("src").map(str::trim)
            && !found.iter().any(|f| f == src)
        {
            found.push(src.to_owned());
        }
    });
    found
}

/// `html` with the address of each image that `f` gives another one for. With none to change,
/// it comes back as it was written.
pub fn map_sources(html: &str, mut f: impl FnMut(&str) -> Option<String>) -> String {
    fn walk(nodes: &mut [Node], f: &mut dyn FnMut(&str) -> Option<String>) -> bool {
        let mut changed = false;
        for node in nodes {
            let Node::Element(e) = node else { continue };
            if e.name == "img"
                && let Some(new) = e.attr("src").and_then(|s| f(s.trim()))
            {
                e.set_attr("src", &new);
                changed = true;
            }
            changed |= walk(&mut e.children, f);
        }
        changed
    }
    let mut nodes = html::parse(html);
    if walk(&mut nodes, &mut f) {
        html::write(&nodes)
    } else {
        html.to_owned()
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// A PNG of one colour, small and whole.
    pub(crate) fn png(n: u8) -> Vec<u8> {
        let svg = format!(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 4 4\"><rect width=\"4\" height=\"4\" fill=\"#0000{n:02x}\"/></svg>"
        );
        crate::site::draw_svg(&svg, 4).unwrap()
    }

    pub(crate) fn data(n: u8) -> String {
        data_url(&png(n), "image/png")
    }

    /// A PNG header that says `w` × `h`.
    fn header(w: u32, h: u32) -> Vec<u8> {
        let mut b = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        b.extend(w.to_be_bytes());
        b.extend(h.to_be_bytes());
        b.extend([8, 6, 0, 0, 0]);
        b
    }

    #[test]
    fn reads_the_three_formats_within_the_limits() {
        let image = Image::read(header(256, 128)).unwrap();
        assert_eq!((image.ext, image.width, image.height), ("png", 256, 128));
        let mut gif = b"GIF89a".to_vec();
        gif.extend([64, 0, 32, 0]);
        assert_eq!(Image::read(gif).unwrap().mime, "image/gif");
        let jpeg = vec![
            0xff, 0xd8, 0xff, 0xe0, 0, 4, 0, 0, 0xff, 0xc0, 0, 11, 8, 0, 48, 0, 96, 3,
        ];
        let image = Image::read(jpeg).unwrap();
        assert_eq!(
            (image.mime, image.width, image.height),
            ("image/jpeg", 96, 48)
        );
        let refused = |b: Vec<u8>| Image::read(b).unwrap_err();
        assert_eq!(refused(b"<svg></svg>".to_vec()), ImageError::Format);
        assert_eq!(refused(header(4096, 10)), ImageError::TooWide);
        assert_eq!(refused(header(0, 10)), ImageError::Broken);
        assert_eq!(refused(vec![0xff, 0xd8, 0xff]), ImageError::Broken);
        assert_eq!(
            refused(vec![0x89; MAX_IMAGE_BYTES + 1]),
            ImageError::TooLarge
        );
    }

    #[test]
    fn data_urls_are_checked_by_their_bytes() {
        let url = data(1);
        assert_eq!(Image::from_data_url(&url).unwrap().bytes, png(1));
        let body = url.split_once(',').unwrap().1;
        let good = [
            format!("DATA:Image/PNG;charset=x;BASE64,{body}"),
            // The bytes say PNG, whatever the type says.
            format!("data:image/jpg;base64,{body}"),
            format!("data:image/png;base64,{}", body.trim_end_matches('=')),
            format!("data:image/png;base64,\n {}\r\n {}", &body[..9], &body[9..]),
        ];
        for url in good {
            let image = Image::from_data_url(&url).unwrap_or_else(|| panic!("{url}"));
            assert_eq!(image.data_url(), data(1), "one way to write it");
        }
        let svg = STANDARD.encode("<svg xmlns='http://www.w3.org/2000/svg' onload='x()'/>");
        for bad in [
            format!("data:image/svg+xml;base64,{svg}"),
            format!("data:image/png;base64,{svg}"),
            format!("data:text/html;base64,{body}"),
            format!("data:image/png,{body}"),
            "data:image/png;base64,AAAA".into(),
            "data:image/png;base64,\"><script>".into(),
            "data:".into(),
            "é".into(),
            String::new(),
        ] {
            assert_eq!(Image::from_data_url(&bad), None, "{bad}");
        }
    }

    #[test]
    fn packs_and_unpacks_without_touching_the_rest() {
        let (a, b) = (data(1), data(2));
        let html = format!(
            "<!-- hi --><IMG SRC = \"{a}\" alt=x><img src='{b}'><img src={a}><p title=\"{b}\">data:image/png;base64,AAAA</p>"
        );
        let mut images = Images::new();
        let packed = pack(&html, &mut images);
        assert_eq!(images.len(), 2);
        assert!(packed.starts_with("<!-- hi --><IMG SRC = \"hb-embedded:"));
        assert_eq!(packed.matches("hb-embedded:").count(), 3, "{packed}");
        assert!(packed.contains(&format!("title=\"{b}\"")), "only a src");
        assert_eq!(unpack(&packed, &images), html);
        // Packed text stays as it is, and an unknown reference is nothing.
        assert_eq!(pack(&packed, &mut images), packed);
        assert_eq!(unpack(&packed, &Images::new()), packed);
    }

    #[test]
    fn many_references_never_grow_without_end() {
        let id = "a".repeat(32);
        let images: Images = [(id.clone(), "x".repeat(MAX_IMAGES_BYTES))].into();
        let text = format!("{REF}{id}").repeat(1000);
        assert!(unpack(&text, &images).len() < MAX_IMAGES_BYTES * 3);
    }

    #[test]
    fn a_mail_gets_each_image_once_as_a_part() {
        let mut images = Images::new();
        let html = format!(
            "<img src=\"{0}\"><img src=\"{0}\"><img src=\"{1}\"><img src=\"https://example.com/a.png\">",
            data(1),
            data(2)
        );
        let packed = pack(&html, &mut images);
        let (mail, parts) = mail_parts(&packed, &images);
        assert!(!mail.contains("data:") && !mail.contains(REF), "{mail}");
        assert!(mail.contains("https://example.com/a.png"));
        assert_eq!(parts.len(), 2);
        assert_eq!(parts[0].bytes, png(1));
        assert_eq!(
            mail.matches(&format!("cid:{}", parts[0].content_id))
                .count(),
            2
        );
        assert_ne!(parts[0].content_id, parts[1].content_id);
        assert_eq!(parts[1].name, "signature-2.png");
        assert_eq!(mail_parts(&packed, &images).1, parts, "always the same ids");
    }

    #[test]
    fn sources_and_their_change() {
        let html = "<img src=\"https://example.com/a?x=1&amp;y=2\"><a href=\"https://example.com/b\"><img src=\"https://example.com/b\"></a>";
        assert_eq!(
            sources(html),
            ["https://example.com/a?x=1&y=2", "https://example.com/b"]
        );
        let out = map_sources(html, |s| s.ends_with("/b").then(|| "cid:b".to_owned()));
        assert!(out.contains("href=\"https://example.com/b\"") && out.contains("src=\"cid:b\""));
        assert_eq!(map_sources("<p>a<br/>", |_| None), "<p>a<br/>");
    }
}
