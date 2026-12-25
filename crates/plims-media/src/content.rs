//! Estimates only. The encoder policy belongs to the caller.
use super::Image;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ImageContent {
    Photo,
    Illustration,
    TransparentGraphic,
    Text,
    Screenshot,
}

fn contrast(a: [u8; 3], b: [u8; 3]) -> u8 {
    a[0].abs_diff(b[0])
        .max(a[1].abs_diff(b[1]))
        .max(a[2].abs_diff(b[2]))
}

impl Image {
    /// Sample the oriented pixels directly. A fixed grid bounds work even for
    /// very wide inputs. Measure edges at the source resolution.
    pub fn content(&self) -> ImageContent {
        // The decoder checks every alpha sample, including isolated cutouts.
        if self.info.transparent {
            return ImageContent::TransparentGraphic;
        }
        let stride = self.color.samples() * (self.depth as usize / 8);
        let (w, h) = (self.info.width as usize, self.info.height as usize);
        if w == 0 || h == 0 || w.saturating_mul(h) != self.pixel_bytes() / stride {
            return ImageContent::Illustration;
        }
        let rgb = |x, y| {
            let [r, g, b, _] = self.rgba16((y * w + x) * stride);
            [r, g, b].map(|v| (v >> 8) as u8)
        };
        // Count distinct coarse RGB colors without allocating a histogram
        // proportional to the source depth or retaining any sampled pixels.
        let mut palette = [false; 4096];
        let (mut flat, mut neutral, mut edges, mut strokes) = (0, 0, 0, 0);
        let (cols, rows) = (w.min(127), h.min(127));
        let count = rows * cols;
        for row in 0..rows {
            for col in 0..cols {
                // Stagger the sampling position within each cell so regular
                // text baselines or app rows cannot fall between every sample.
                let x = ((col * rows + row) * 2 + 1) * w / (2 * count);
                let y = ((row * cols + col) * 2 + 1) * h / (2 * count);
                let pixel @ [r, g, b] = rgb(x, y);
                let index = pixel
                    .iter()
                    .fold(0, |key, c| key * 16 + usize::from(c >> 4));
                palette[index] = true;
                neutral += usize::from(r.max(g).max(b) - r.min(g).min(b) <= 16);
                let right = contrast(pixel, rgb((x + 1).min(w - 1), y));
                let below = contrast(pixel, rgb(x, (y + 1).min(h - 1)));
                flat += usize::from(right.max(below) <= 4);
                if right.max(below) >= 80 {
                    edges += 1;
                    // A narrow stroke returns to its surrounding color within
                    // a few pixels. A solid shape usually has just one edge.
                    if (right >= 80 && x + 4 < w && contrast(pixel, rgb(x + 4, y)) <= 16)
                        || (below >= 80 && y + 4 < h && contrast(pixel, rgb(x, y + 4)) <= 16)
                    {
                        strokes += 1;
                    }
                }
            }
        }
        let colors = palette.into_iter().filter(|present| *present).count();
        let monochrome = neutral * 100 >= count * 98;
        if flat * 100 >= count * 55 && strokes * 1000 >= count {
            if monochrome {
                return ImageContent::Text;
            }
            if neutral * 2 >= count {
                return ImageContent::Screenshot;
            }
        }
        if flat * 100 >= count * 70 && !monochrome && neutral * 2 >= count && edges * 100 >= count {
            ImageContent::Screenshot
        } else if flat * 100 < count * 70 && (colors > 64 || (monochrome && colors >= 12)) {
            ImageContent::Photo
        } else {
            ImageContent::Illustration
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ImageInfo;
    use png::{BitDepth, ColorType};

    #[test]
    fn staggered_samples_find_thin_repeated_strokes_in_native_grayscale() {
        // The middle of every sampling cell is white.
        let width = 127 * 8;
        let height = 127;
        let pixels = (0..width * height)
            .flat_map(|i| if i % 8 == 1 { [0, 0] } else { [255, 255] })
            .collect();
        let image = Image {
            info: ImageInfo {
                media_type: "image/png",
                width,
                height,
                bytes: 0,
                transparent: false,
            },
            color: ColorType::Grayscale,
            depth: BitDepth::Sixteen,
            pixels,
            icc: None,
            lossy: false,
        };
        assert_eq!(image.content(), ImageContent::Text);
    }
}
