use std::collections::HashSet;
use std::path::{Path, PathBuf};

use thiserror::Error;

/// Maximum number of downloadable files one generation may publish.
pub const MAX_DOWNLOAD_OUTPUTS: usize = 16;
/// Supabase Storage bucket limit for one assignment download (50 MiB).
pub const MAX_DOWNLOAD_SIZE_BYTES: u64 = 50 * 1024 * 1024;
/// Maximum combined size of one generation's downloadable files (200 MiB).
pub const MAX_TOTAL_DOWNLOAD_SIZE_BYTES: u64 = 200 * 1024 * 1024;

#[derive(Debug, Error, Eq, PartialEq)]
pub enum DownloadOutputError {
    #[error("invalid download output key '{0}'")]
    InvalidOutputKey(String),
    #[error("invalid download filename '{0}'")]
    InvalidDownloadName(String),
    #[error("invalid download media type '{0}'")]
    InvalidMediaType(String),
    #[error("invalid digest for download '{0}'")]
    InvalidDigest(String),
    #[error("download '{output_key}' exceeds the {limit} byte file limit")]
    FileTooLarge { output_key: String, limit: u64 },
    #[error("a generation may publish at most {MAX_DOWNLOAD_OUTPUTS} downloads")]
    TooManyDownloads,
    #[error("duplicate download output key '{0}'")]
    DuplicateOutputKey(String),
    #[error("generation downloads exceed the {MAX_TOTAL_DOWNLOAD_SIZE_BYTES} byte total limit")]
    TotalSizeExceeded,
}

/// One immutable file emitted by an assignment build.
///
/// Construction validates every value that becomes storage or HTTP metadata.
/// The database repeats these checks at its trust boundary.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DownloadOutput {
    output_key: String,
    download_name: String,
    media_type: String,
    path: PathBuf,
    digest: String,
    size_bytes: u64,
}

impl DownloadOutput {
    pub fn new(
        output_key: impl Into<String>,
        download_name: impl Into<String>,
        media_type: impl Into<String>,
        path: PathBuf,
        digest: impl Into<String>,
        size_bytes: u64,
    ) -> Result<Self, DownloadOutputError> {
        let output = Self {
            output_key: output_key.into(),
            download_name: download_name.into(),
            media_type: media_type.into(),
            path,
            digest: digest.into(),
            size_bytes,
        };
        output.validate()?;
        Ok(output)
    }

    pub fn output_key(&self) -> &str {
        &self.output_key
    }

    pub fn download_name(&self) -> &str {
        &self.download_name
    }

    pub fn media_type(&self) -> &str {
        &self.media_type
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn digest(&self) -> &str {
        &self.digest
    }

    pub fn size_bytes(&self) -> u64 {
        self.size_bytes
    }

    fn validate(&self) -> Result<(), DownloadOutputError> {
        if !valid_output_key(&self.output_key) {
            return Err(DownloadOutputError::InvalidOutputKey(
                self.output_key.clone(),
            ));
        }
        if !valid_download_name(&self.download_name) {
            return Err(DownloadOutputError::InvalidDownloadName(
                self.download_name.clone(),
            ));
        }
        if !valid_media_type(&self.media_type) {
            return Err(DownloadOutputError::InvalidMediaType(
                self.media_type.clone(),
            ));
        }
        if self.digest.len() != 64
            || !self
                .digest
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
        {
            return Err(DownloadOutputError::InvalidDigest(self.output_key.clone()));
        }
        if self.size_bytes > MAX_DOWNLOAD_SIZE_BYTES {
            return Err(DownloadOutputError::FileTooLarge {
                output_key: self.output_key.clone(),
                limit: MAX_DOWNLOAD_SIZE_BYTES,
            });
        }
        Ok(())
    }
}

pub(crate) fn validate_download_outputs(
    downloads: &[DownloadOutput],
) -> Result<(), DownloadOutputError> {
    if downloads.len() > MAX_DOWNLOAD_OUTPUTS {
        return Err(DownloadOutputError::TooManyDownloads);
    }

    let mut keys = HashSet::with_capacity(downloads.len());
    let mut total_size = 0_u64;
    for download in downloads {
        download.validate()?;
        if !keys.insert(download.output_key()) {
            return Err(DownloadOutputError::DuplicateOutputKey(
                download.output_key.clone(),
            ));
        }
        total_size = total_size
            .checked_add(download.size_bytes())
            .ok_or(DownloadOutputError::TotalSizeExceeded)?;
        if total_size > MAX_TOTAL_DOWNLOAD_SIZE_BYTES {
            return Err(DownloadOutputError::TotalSizeExceeded);
        }
    }
    Ok(())
}

pub(crate) fn valid_output_key(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value.as_bytes()[0].is_ascii_lowercase()
        && value.bytes().enumerate().all(|(index, byte)| {
            byte.is_ascii_lowercase()
                || byte.is_ascii_digit()
                || (index > 0 && matches!(byte, b'_' | b'-'))
        })
}

pub(crate) fn valid_download_name(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 255
        && value.trim() == value
        && !matches!(value, "." | "..")
        && !value.contains('/')
        && !value.contains('\\')
        && !value.chars().any(char::is_control)
}

pub(crate) fn valid_media_type(value: &str) -> bool {
    if value.len() < 3 || value.len() > 255 || value.trim() != value {
        return false;
    }
    let Some((kind, subtype)) = value.split_once('/') else {
        return false;
    };
    !subtype.contains('/') && valid_media_token(kind) && valid_media_token(subtype)
}

fn valid_media_token(value: &str) -> bool {
    !value.is_empty()
        && value.as_bytes()[0].is_ascii_alphanumeric()
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric()
                || matches!(
                    byte,
                    b'!' | b'#'
                        | b'$'
                        | b'%'
                        | b'&'
                        | b'\''
                        | b'*'
                        | b'+'
                        | b'-'
                        | b'.'
                        | b'^'
                        | b'_'
                        | b'`'
                        | b'|'
                        | b'~'
                )
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn output(key: &str, size_bytes: u64) -> DownloadOutput {
        DownloadOutput::new(
            key,
            format!("{key}.zip"),
            "application/zip",
            PathBuf::from(format!("/{key}")),
            "a".repeat(64),
            size_bytes,
        )
        .unwrap()
    }

    #[test]
    fn validates_download_metadata_at_construction() {
        assert!(matches!(
            DownloadOutput::new(
                "archive",
                "../archive.zip",
                "application/zip",
                PathBuf::new(),
                "a".repeat(64),
                1,
            ),
            Err(DownloadOutputError::InvalidDownloadName(_))
        ));
        assert!(matches!(
            DownloadOutput::new(
                "archive",
                "archive.zip",
                "application/zip; charset=utf-8",
                PathBuf::new(),
                "a".repeat(64),
                1,
            ),
            Err(DownloadOutputError::InvalidMediaType(_))
        ));
    }

    #[test]
    fn validates_generation_cardinality_and_total_size() {
        let too_many = (0..=MAX_DOWNLOAD_OUTPUTS)
            .map(|index| output(&format!("file-{index}"), 0))
            .collect::<Vec<_>>();
        assert_eq!(
            validate_download_outputs(&too_many),
            Err(DownloadOutputError::TooManyDownloads)
        );

        let too_large = vec![
            output("one", MAX_DOWNLOAD_SIZE_BYTES),
            output("two", MAX_DOWNLOAD_SIZE_BYTES),
            output("three", MAX_DOWNLOAD_SIZE_BYTES),
            output("four", MAX_DOWNLOAD_SIZE_BYTES),
            output("five", 1),
        ];
        assert_eq!(
            validate_download_outputs(&too_large),
            Err(DownloadOutputError::TotalSizeExceeded)
        );
    }
}
