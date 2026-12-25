use std::collections::HashSet;
use std::fs::File;
use std::io::Read;
use std::path::Path;

use crate::images::{Geometry, IMAGE_CODECS, ImageExport, by_type, codec};
use plims_media::WebpImage;
use serde::{Deserialize, Serialize};
use tempfile::NamedTempFile;
use thiserror::Error;

const MAX_CATALOG: u64 = 1024 * 1024;
const MAX_STEPS: usize = 64;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Format {
    Png,
    Jpeg,
    Webp,
    Mp4,
    Mov,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Action {
    // Empty struct variants reject unexpected fields in internally tagged JSON.
    Inspect {},
    Optimize {},
    Export {
        options: ImageExport,
    },
    Video {
        options: crate::video::VideoExport,
    },
    ResizeToFit {
        max_width: u32,
        max_height: u32,
        allow_upscale: bool,
        preserve_alpha: bool,
    },
    Convert {
        format: Format,
    },
    Include {
        preset: String,
    },
}

/// Schema 1 also accepts the original single-format spelling.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(untagged)]
pub enum Inputs {
    One(Format),
    AnyOf(Vec<Format>),
}

impl Inputs {
    fn formats(&self) -> &[Format] {
        match self {
            Self::One(format) => std::slice::from_ref(format),
            Self::AnyOf(formats) => formats,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Preset {
    pub id: String,
    pub name: String,
    pub revision: u64,
    pub input: Inputs,
    pub steps: Vec<Action>,
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Trigger {
    Drop,
    Shortcut,
    Automatic,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Binding {
    pub trigger: Trigger,
    pub preset: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Catalog {
    pub schema: u32,
    pub revision: u64,
    pub presets: Vec<Preset>,
    pub bindings: Vec<Binding>,
}

#[derive(Clone, Copy)]
pub enum Selection<'a> {
    Id(&'a str),
    Name(&'a str),
    Trigger(Trigger),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Plan {
    pub catalog_revision: u64,
    pub preset: String,
    pub revision: u64,
    pub inputs: Vec<Format>,
    pub(crate) operation: Operation,
    pub steps: Vec<Action>,
}

impl Plan {
    /// Predict the verified extension and oriented dimensions without encoding.
    pub fn image_output(&self, source: crate::ImageInfo) -> Option<(Format, u32, u32)> {
        let input = by_type(source.media_type)?.format;
        if !self.inputs.contains(&input) {
            return None;
        }
        let (format, width, height) = match self.operation {
            Operation::Export(options) => {
                let format = options.target.unwrap_or(input);
                if let Geometry::Crop { width, height } = options.geometry {
                    return (width <= source.width && height <= source.height)
                        .then_some((format, width, height));
                }
                let (width, height) = options.geometry.bounds(source);
                (format, width, height)
            }
            Operation::Webp {
                max_width,
                max_height,
            } => (Format::Webp, max_width, max_height),
            Operation::OptimizePng | Operation::ConvertPng => {
                (Format::Png, source.width, source.height)
            }
            Operation::Inspect | Operation::Video(_) => return None,
        };
        let (width, height) = source.fitted_size(width, height);
        Some((format, width, height))
    }
}

/// The worker receives only a validated combination of operations.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Operation {
    Inspect,
    OptimizePng,
    Export(ImageExport),
    Video(crate::video::VideoExport),
    ConvertPng,
    Webp { max_width: u32, max_height: u32 },
}

impl Operation {
    fn compile(inputs: &[Format], mut steps: &[Action]) -> Result<Self, RecipeError> {
        // Every source decode inspects the file and applies orientation once.
        while let [Action::Inspect {}, rest @ ..] = steps {
            steps = rest;
        }
        if let [Action::Video { options }] = steps {
            if inputs != [Format::Mp4, Format::Mov] {
                return Err(RecipeError::Incompatible);
            }
            options.validate()?;
            return Ok(Self::Video(*options));
        }
        if inputs.iter().any(|f| !codec(*f).is_some_and(|c| c.read)) {
            return Err(RecipeError::Unavailable);
        }
        match steps {
            [] => Ok(Self::Inspect),
            [Action::Export { options }] => {
                options.validate(inputs, IMAGE_CODECS)?;
                Ok(Self::Export(*options))
            }
            [
                Action::Convert {
                    format: Format::Jpeg,
                },
            ] => Err(RecipeError::InvalidExport),
            [Action::Optimize {}] if inputs == [Format::Png] => Ok(Self::OptimizePng),
            [Action::Optimize {}] => Err(RecipeError::Unavailable),
            [
                Action::Convert {
                    format: Format::Png,
                },
            ] => Ok(Self::ConvertPng),
            [
                ..,
                Action::Convert {
                    format: Format::Mp4 | Format::Mov,
                },
            ] => Err(RecipeError::Incompatible),
            [.., Action::Convert { format }] if !codec(*format).is_some_and(|c| c.write) => {
                Err(RecipeError::Unavailable)
            }
            [
                Action::ResizeToFit {
                    max_width,
                    max_height,
                    allow_upscale: false,
                    preserve_alpha: true,
                },
                Action::Convert {
                    format: Format::Webp,
                },
            ] if (1..=WebpImage::MAX_SIDE).contains(max_width)
                && (1..=WebpImage::MAX_SIDE).contains(max_height) =>
            {
                Ok(Self::Webp {
                    max_width: *max_width,
                    max_height: *max_height,
                })
            }
            [
                Action::ResizeToFit { .. },
                Action::Convert {
                    format: Format::Webp,
                },
            ] => Err(RecipeError::InvalidFit),
            _ => Err(RecipeError::Conflict),
        }
    }
}

#[derive(Clone, Copy, Debug, Error, Eq, PartialEq)]
pub enum RecipeError {
    #[error("use a complete version 1 catalog with unique preset names and IDs")]
    InvalidCatalog,
    #[error("unknown action, parameter or malformed catalog")]
    InvalidAction,
    #[error("choose an existing preset")]
    UnknownPreset,
    #[error("a preset includes itself")]
    Cycle,
    #[error("choose actions compatible with the input media type")]
    Incompatible,
    #[error("fit must preserve alpha, disable upscaling and use bounds from 1 to 1920")]
    InvalidFit,
    #[error("choose a single final output, with one resize-to-fit before WebP conversion")]
    Conflict,
    #[error("check image format, geometry, background and quality")]
    InvalidExport,
    #[error("select PNG, JPEG or WebP with an available reader and encoder")]
    Unavailable,
    #[error("the pipeline or catalog is too large")]
    TooLarge,
    #[error("unable to read or save the catalog")]
    Storage,
}

impl Catalog {
    /// A one-off action uses the same validation, revision and snapshot path
    /// as a saved preset without changing the persistent catalog.
    pub fn image_export(options: ImageExport) -> Self {
        Self {
            schema: 1,
            revision: 1,
            presets: vec![Preset {
                id: "image-export".into(),
                name: "Image export".into(),
                revision: 1,
                input: Inputs::AnyOf(
                    IMAGE_CODECS
                        .iter()
                        .filter(|c| c.read)
                        .map(|c| c.format)
                        .collect(),
                ),
                steps: vec![Action::Inspect {}, Action::Export { options }],
            }],
            bindings: vec![],
        }
    }

    pub fn video_export(options: crate::video::VideoExport) -> Self {
        Self {
            schema: 1,
            revision: 1,
            presets: vec![Preset {
                id: "video-export".into(),
                name: "Video export".into(),
                revision: 1,
                input: Inputs::AnyOf(vec![Format::Mp4, Format::Mov]),
                steps: vec![Action::Inspect {}, Action::Video { options }],
            }],
            bindings: vec![],
        }
    }

    pub fn builtin() -> Self {
        Self {
            schema: 1,
            revision: 1,
            presets: vec![Preset {
                id: "web-ready".into(),
                name: "Web ready".into(),
                revision: 1,
                input: Inputs::AnyOf(vec![Format::Png, Format::Jpeg]),
                steps: vec![
                    Action::Inspect {},
                    Action::ResizeToFit {
                        max_width: 1920,
                        max_height: 1920,
                        allow_upscale: false,
                        preserve_alpha: true,
                    },
                    Action::Convert {
                        format: Format::Webp,
                    },
                ],
            }],
            bindings: vec![Binding {
                trigger: Trigger::Drop,
                preset: "web-ready".into(),
            }],
        }
    }

    pub fn load(path: &Path) -> Result<Self, RecipeError> {
        let file = File::open(path).map_err(|_| RecipeError::Storage)?;
        let mut bytes = Vec::new();
        file.take(MAX_CATALOG + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| RecipeError::Storage)?;
        if bytes.len() as u64 > MAX_CATALOG {
            return Err(RecipeError::TooLarge);
        }
        let catalog: Self =
            serde_json::from_slice(&bytes).map_err(|_| RecipeError::InvalidAction)?;
        catalog.validate()?;
        Ok(catalog)
    }

    pub fn save(&self, path: &Path) -> Result<(), RecipeError> {
        self.validate()?;
        let parent = path.parent().ok_or(RecipeError::Storage)?;
        let mut pending = NamedTempFile::new_in(parent).map_err(|_| RecipeError::Storage)?;
        serde_json::to_writer(&mut pending, self).map_err(|_| RecipeError::Storage)?;
        let file = pending.as_file();
        if file.metadata().map_err(|_| RecipeError::Storage)?.len() > MAX_CATALOG {
            return Err(RecipeError::TooLarge);
        }
        file.sync_all().map_err(|_| RecipeError::Storage)?;
        pending.persist(path).map_err(|_| RecipeError::Storage)?;
        Ok(())
    }

    fn validate(&self) -> Result<(), RecipeError> {
        let mut ids = HashSet::new();
        let mut names = HashSet::new();
        let mut triggers = HashSet::new();
        if self.schema != 1 || self.revision == 0 {
            return Err(RecipeError::InvalidCatalog);
        }
        for p in &self.presets {
            if p.id.is_empty()
                || p.name.is_empty()
                || p.revision == 0
                || p.input.formats().is_empty()
                || !ids.insert(&p.id)
                || !names.insert(&p.name)
            {
                return Err(RecipeError::InvalidCatalog);
            }
        }
        for binding in &self.bindings {
            if !triggers.insert(binding.trigger) || !ids.contains(&binding.preset) {
                return Err(RecipeError::InvalidCatalog);
            }
        }
        Ok(())
    }

    pub fn resolve(&self, selection: Selection<'_>) -> Result<Plan, RecipeError> {
        self.validate()?;
        let preset = match selection {
            Selection::Id(id) => self.by_id(id)?,
            Selection::Name(name) => self
                .presets
                .iter()
                .find(|p| p.name == name)
                .ok_or(RecipeError::UnknownPreset)?,
            Selection::Trigger(trigger) => {
                let binding = self
                    .bindings
                    .iter()
                    .find(|b| b.trigger == trigger)
                    .ok_or(RecipeError::UnknownPreset)?;
                self.by_id(&binding.preset)?
            }
        };
        let mut steps = Vec::new();
        let mut budget = MAX_STEPS;
        self.expand(preset, &mut Vec::new(), &mut steps, &mut budget)?;
        if steps.is_empty() {
            return Err(RecipeError::InvalidAction);
        }
        let inputs = preset.input.formats().to_vec();
        let operation = Operation::compile(&inputs, &steps)?;
        Ok(Plan {
            catalog_revision: self.revision,
            preset: preset.id.clone(),
            revision: preset.revision,
            inputs,
            operation,
            steps,
        })
    }

    fn by_id(&self, id: &str) -> Result<&Preset, RecipeError> {
        self.presets
            .iter()
            .find(|p| p.id == id)
            .ok_or(RecipeError::UnknownPreset)
    }

    fn expand<'a>(
        &'a self,
        preset: &'a Preset,
        stack: &mut Vec<&'a str>,
        steps: &mut Vec<Action>,
        budget: &mut usize,
    ) -> Result<(), RecipeError> {
        if stack.contains(&preset.id.as_str()) {
            return Err(RecipeError::Cycle);
        }
        if preset.steps.is_empty() {
            return Err(RecipeError::InvalidAction);
        }
        stack.push(&preset.id);
        for action in &preset.steps {
            *budget = budget.checked_sub(1).ok_or(RecipeError::TooLarge)?;
            if let Action::Include { preset: id } = action {
                let child = self.by_id(id)?;
                if !preset
                    .input
                    .formats()
                    .iter()
                    .all(|f| child.input.formats().contains(f))
                {
                    return Err(RecipeError::Incompatible);
                }
                self.expand(child, stack, steps, budget)?;
            } else {
                steps.push(action.clone());
            }
        }
        stack.pop();
        Ok(())
    }
}
