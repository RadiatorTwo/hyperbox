//! An image file the person picks, for the logo or for their own HTML: why one cannot be used, in
//! the words the window shows (no Qt; the window reads it on its worker thread).

use std::path::Path;

use hyperbox_signature::embed::{Image, ImageError, MAX_IMAGE_BYTES};

/// Reads a picked file.
pub fn read(path: &Path) -> Result<Image, String> {
    const UNREADABLE: &str = "Hyperbox could not read this file.";
    // Its size first: any file can be picked.
    let size = std::fs::metadata(path).map_err(|_| UNREADABLE)?.len();
    let image = if size > MAX_IMAGE_BYTES as u64 {
        Err(ImageError::TooLarge)
    } else {
        Image::read(std::fs::read(path).map_err(|_| UNREADABLE)?)
    };
    image.map_err(|e| refused(e).to_owned())
}

fn refused(error: ImageError) -> &'static str {
    match error {
        ImageError::TooLarge => "The image is too large. Use an image of at most 1 MB.",
        ImageError::TooWide => {
            "The image is too large. Use an image of at most 2048 px on each side."
        }
        ImageError::Format => "Use a PNG, JPEG or GIF image.",
        ImageError::Broken => "Hyperbox could not read this image.",
    }
}

/// "256 × 128 · 64 KB", as the logo pane shows an image.
pub fn meta(image: &Image) -> String {
    let size = match image.bytes.len() {
        n if n < 1024 => format!("{n} B"),
        n => format!("{} KB", n.div_ceil(1024)),
    };
    format!("{} × {} · {size}", image.width, image.height)
}

/// The code of an image the person adds to their own HTML: at most 320 px wide, named as its
/// file.
pub fn code(image: &Image, file: &str) -> String {
    let width = image.width.min(320);
    let height = (image.height * width).div_ceil(image.width);
    let alt = Path::new(file)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    format!(
        "<img src=\"{}\" width=\"{width}\" height=\"{height}\" alt=\"{}\" style=\"display:block;border:0\">",
        image.data_url(),
        hyperbox_signature::escape(&alt)
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gif(width: [u8; 2], height: u8) -> Vec<u8> {
        let mut b = b"GIF89a".to_vec();
        b.extend([width[0], width[1], height, 0]);
        b
    }

    #[test]
    fn a_picked_file_is_an_image_or_says_why_not() {
        let file = std::env::temp_dir().join(format!("hb-logo-{}", std::process::id()));
        let pick = |bytes: &[u8]| {
            std::fs::write(&file, bytes).unwrap();
            read(&file)
        };
        assert_eq!(meta(&pick(&gif([64, 0], 32)).unwrap()), "64 × 32 · 10 B");
        let mut large = gif([64, 0], 32);
        large.resize(65_000, 0);
        assert_eq!(meta(&pick(&large).unwrap()), "64 × 32 · 64 KB");
        large.resize(MAX_IMAGE_BYTES + 1, 0);
        assert!(pick(&large).unwrap_err().contains("1 MB"));
        assert!(pick(&gif([0, 16], 32)).unwrap_err().contains("2048 px"));
        assert!(pick(b"<svg></svg>").unwrap_err().contains("PNG"));
        assert!(pick(&[0xff, 0xd8]).unwrap_err().contains("could not read"));
        std::fs::remove_file(&file).unwrap();
        assert!(read(&file).unwrap_err().contains("this file"));
    }

    #[test]
    fn the_code_of_a_picked_image_holds_the_image() {
        let image = Image::read(gif([128, 2], 200)).unwrap();
        let code = code(&image, "Acme \"new\".final.gif");
        assert!(
            code.starts_with(&format!("<img src=\"{}\"", image.data_url())),
            "{code}"
        );
        assert!(
            code.contains("width=\"320\" height=\"100\" alt=\"Acme &quot;new&quot;.final\""),
            "{code}"
        );
        let clean = hyperbox_signature::sanitize(&code, &Default::default()).unwrap();
        assert_eq!((clean.html, clean.removed), (code, 0));
    }
}
