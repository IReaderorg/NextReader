//! Shape a fixed specimen into a small alpha mask. The Flutter renderer
//! never registers these partial faces, even after browsing many families.
use super::INVALID;
use ab_glyph_rasterizer::{Point, Rasterizer, point};
use image::{ExtendedColorType, ImageEncoder, codecs::png::PngEncoder};
use rustybuzz::ttf_parser::{GlyphId, OutlineBuilder};
use rustybuzz::{Face, UnicodeBuffer};

pub(super) fn sample(requested: &str, available: &[String]) -> &'static str {
    let choices = [
        ("latin", "A good book 123"),
        ("latin-ext", "Příběh léta"),
        ("armenian", "Գիրք կարդալ"),
        ("georgian", "წიგნის კითხვა"),
        ("gujarati", "એક સુંદર વાર્તા"),
        ("gurmukhi", "ਕਿਤਾਬ ਪੜ੍ਹੋ"),
        ("kannada", "ಒಂದು ಕಥೆ"),
        ("telugu", "ఒక మంచి కథ"),
        ("khmer", "អានសៀវភៅ"),
        ("myanmar", "စာဖတ်ချိန်"),
        ("lao", "ອ່ານປຶ້ມ"),
        ("arabic", "قراءة كتاب جميل"),
        ("bengali", "বই পড়ার সময়"),
        ("devanagari", "किताब की कहानी"),
        ("chinese-simplified", "阅读美好的故事"),
        ("chinese-traditional", "閱讀美好的故事"),
        ("chinese-hongkong", "閱讀美好的故事"),
        ("japanese", "物語を読む時間"),
        ("korean", "책을 읽는 시간"),
        ("hebrew", "זמן לקרוא ספר"),
        ("greek", "Μια ιστορία"),
        ("cyrillic", "Время читать"),
        ("thai", "เวลาอ่านหนังสือ"),
        ("tamil", "படிக்கும் நேரம்"),
        ("malayalam", "കഥ വായിക്കാം"),
        ("sinhala", "කියවීමේ කාලය"),
        ("vietnamese", "Thời gian đọc"),
    ];
    let supports = |script: &str| available.iter().any(|s| s == script);
    choices
        .iter()
        .find(|(s, _)| *s == requested && supports(s))
        .or_else(|| {
            choices.iter().find(|(s, _)| {
                supports(s)
                    && !matches!(
                        *s,
                        "vietnamese" | "cyrillic" | "greek" | "latin" | "latin-ext"
                    )
            })
        })
        .map_or("A good book 123", |(_, sample)| *sample)
}

const W: usize = 640;
const H: usize = 128;

struct Pen {
    raster: Rasterizer,
    scale: f32,
    origin: Point,
    start: Point,
    last: Point,
}
impl Pen {
    fn at(&self, x: f32, y: f32) -> Point {
        point(
            (self.origin.x + x * self.scale).clamp(0., W as f32 - 1.),
            (self.origin.y - y * self.scale).clamp(0., H as f32 - 1.),
        )
    }
}
impl OutlineBuilder for Pen {
    fn move_to(&mut self, x: f32, y: f32) {
        self.start = self.at(x, y);
        self.last = self.start;
    }
    fn line_to(&mut self, x: f32, y: f32) {
        let end = self.at(x, y);
        self.raster.draw_line(self.last, end);
        self.last = end;
    }
    fn quad_to(&mut self, x1: f32, y1: f32, x: f32, y: f32) {
        let end = self.at(x, y);
        let control = self.at(x1, y1);
        self.raster.draw_quad(self.last, control, end);
        self.last = end;
    }
    fn curve_to(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) {
        let end = self.at(x, y);
        let a = self.at(x1, y1);
        let b = self.at(x2, y2);
        self.raster.draw_cubic(self.last, a, b, end);
        self.last = end;
    }
    fn close(&mut self) {
        self.raster.draw_line(self.last, self.start);
        self.last = self.start;
    }
}

pub(super) fn render(data: &[u8], sample: &str) -> Result<Vec<u8>, String> {
    let face = Face::from_slice(data, 0).ok_or(INVALID)?;
    let mut buffer = UnicodeBuffer::new();
    buffer.push_str(sample);
    buffer.guess_segment_properties();
    let glyphs = rustybuzz::shape(&face, &[], buffer);
    if glyphs.is_empty()
        || glyphs.len() > 128
        || glyphs.glyph_infos().iter().any(|g| g.glyph_id == 0)
    {
        return Err(INVALID.into());
    }
    let width: f32 = glyphs
        .glyph_positions()
        .iter()
        .map(|pos| pos.x_advance as f32)
        .sum();
    let ascent = f32::from(face.ascender());
    let descent = f32::from(face.descender());
    if width <= 0. || ascent <= descent {
        return Err(INVALID.into());
    }
    let scale = ((W as f32 - 40.) / width).min((H as f32 - 8.) / (ascent - descent));
    let mut x = (W as f32 - width * scale) / 2.;
    let y = (H as f32 + (ascent + descent) * scale) / 2.;
    let mut pen = Pen {
        raster: Rasterizer::new(W, H),
        scale,
        origin: point(0., 0.),
        start: point(0., 0.),
        last: point(0., 0.),
    };
    for (glyph, pos) in glyphs.glyph_infos().iter().zip(glyphs.glyph_positions()) {
        pen.origin = point(
            x + pos.x_offset as f32 * scale,
            y - pos.y_offset as f32 * scale,
        );
        face.outline_glyph(GlyphId(glyph.glyph_id as u16), &mut pen);
        x += pos.x_advance as f32 * scale;
    }
    let mut pixels = vec![0; W * H * 2];
    pen.raster
        .for_each_pixel(|i, amount| pixels[i * 2 + 1] = (amount * 255.) as u8);
    if pixels.iter().all(|v| *v == 0) {
        return Err(INVALID.into());
    }
    let mut png = Vec::new();
    PngEncoder::new(&mut png)
        .write_image(&pixels, W as u32, H as u32, ExtendedColorType::La8)
        .map_err(|_| INVALID)?;
    Ok(png)
}
