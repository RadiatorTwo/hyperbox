//! Hyperbox signatures (docs/adr/0025): designed HTML signatures, with AI. No Qt.
//!
//! - [`Signature`]: the model and its stored form, with the migration from the first form
//!   ([`Signature::from_stored`]).
//! - [`render`]: the three built-in designs as mail-safe HTML, and the AI and own designs with
//!   the fields bound in ([`bind`], the `data-hb` contract). [`text_part`] gives the text/plain
//!   form.
//! - [`sanitize`]: the allow-list every stored and sent signature goes through.
//! - [`darken`]: the dark-mail preview.
//! - [`kind_of`] and [`icon_png`]: link kinds and their icons as PNG bytes.
//! - [`embed`]: the images a signature holds itself, and the parts they become in a mail.
//! - [`sent::find`]: the signature a person already uses, found in their sent mail.
//! - [`site::look`]: the company name and logo of a work address's website.
//! - [`ai`]: the "suggest" and "change" tasks for `hyperbox-ai`, and the check of an answer.

pub mod ai;
mod bind;
mod brands;
pub mod color;
mod css;
mod dark;
pub mod embed;
mod html;
mod icons;
mod links;
mod model;
mod render;
mod sanitize;
pub mod sent;
pub mod site;
mod text;

pub use bind::bind;
pub use color::{Preset, Rgb, Tones};
pub use dark::darken;
pub use html::escape;
pub use icons::{ICON_PX, icon_png, icon_svg};
pub use links::{LinkKind, default_words, href, kind_of};
pub use model::{
    Accent, Builtin, Design, Fields, Link, LinkStyle, Logo, LogoSize, Signature, StoredError,
    VERSION, stored_mail,
};
pub use render::{Icons, Paper, render};
pub use sanitize::{
    Clean, MARKS, MAX_BYTES, Policy, SanitizeError, is_hosted_image, remote_image, sanitize,
};
pub use text::text_part;
