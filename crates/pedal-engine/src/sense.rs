//! Sentence vectors for the command bar (docs/command-bar-plan.md, layer 3).
//!
//! The app matches a request its tone vocabulary can't place to the
//! nearest known phrase by meaning. The phrases' vectors ship with the app;
//! this embeds the request. The model is all-MiniLM-L6-v2 (Apache-2.0) as
//! int8 ONNX, about 23 MB, run with tract (pure Rust, no system libraries).
//! It loads on first use, never on the audio thread, and an embedding takes
//! a few milliseconds.
//!
//! The model's files live in a directory with `tokenizer.json` and one
//! `.onnx` file: `PEDAL_SENSE_DIR`, else `/usr/share/pedal/sense`, else
//! `data/sense` beside the source tree (development; see
//! tools/fetch_sense_model.sh).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use tract_onnx::prelude::*;

/// Longest input, in tokens, with [CLS] and [SEP].
const MAX_TOKENS: usize = 128;
/// Longest word WordPiece will split; longer is [UNK], as in BERT.
const MAX_WORD_CHARS: usize = 100;

type Model = std::sync::Arc<TypedRunnableModel>;

pub struct Sense {
    model: Model,
    tokens: WordPiece,
}

impl Sense {
    pub fn load(dir: &Path) -> Result<Self, String> {
        let tokens = WordPiece::load(&dir.join("tokenizer.json"))?;
        let onnx = std::fs::read_dir(dir)
            .map_err(|e| format!("{}: {e}", dir.display()))?
            .filter_map(|entry| entry.ok().map(|e| e.path()))
            .find(|p| p.extension().is_some_and(|x| x == "onnx"))
            .ok_or_else(|| format!("no .onnx model in {}", dir.display()))?;
        let model = tract_onnx::onnx()
            .model_for_path(&onnx)
            .and_then(|m| m.into_optimized())
            .and_then(|m| m.into_runnable())
            .map_err(|e| format!("{}: {e}", onnx.display()))?;
        Ok(Self { model, tokens })
    }

    /// The text's vector: mean of the model's token states, unit length.
    pub fn embed(&self, text: &str) -> Result<Vec<f32>, String> {
        let ids = self.tokens.encode(text);
        let n = ids.len();
        let array = |values: Vec<i64>| {
            tract_ndarray::Array2::from_shape_vec((1, n), values)
                .map(|a| a.into_tensor().into())
                .map_err(|e| e.to_string())
        };
        let out = self
            .model
            .run(tvec!(array(ids)?, array(vec![1; n])?, array(vec![0; n])?))
            .map_err(|e| e.to_string())?;
        let hidden: Tensor = out[0].clone().into_tensor();
        let hidden = hidden
            .to_plain_array_view::<f32>()
            .map_err(|e| e.to_string())?;
        let dims = hidden.shape()[2];
        let mut v = vec![0f32; dims];
        for i in 0..n {
            for (d, x) in v.iter_mut().enumerate() {
                *x += hidden[[0, i, d]];
            }
        }
        let norm = v.iter().map(|x| x * x).sum::<f32>().sqrt();
        if norm > 0.0 {
            v.iter_mut().for_each(|x| *x /= norm);
        }
        Ok(v)
    }
}

/// The shared model, loaded on first use from [`model_dir`]. An error (no
/// model installed) is remembered, so it is only looked for once.
pub fn shared() -> Result<&'static Sense, String> {
    static SENSE: OnceLock<Result<Sense, String>> = OnceLock::new();
    SENSE
        .get_or_init(|| {
            model_dir()
                .ok_or_else(|| "the command bar's sentence model is not installed".to_owned())
                .and_then(|dir| Sense::load(&dir))
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub fn model_dir() -> Option<PathBuf> {
    let candidates = [
        std::env::var_os("PEDAL_SENSE_DIR").map(PathBuf::from),
        Some(PathBuf::from("/usr/share/pedal/sense")),
        Some(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data/sense")),
    ];
    candidates
        .into_iter()
        .flatten()
        .find(|dir| dir.join("tokenizer.json").is_file())
}

/// BERT's uncased WordPiece tokenizer, as all-MiniLM-L6-v2's
/// `tokenizer.json` describes it: clean, lowercase, strip accents, split
/// on whitespace and punctuation, then greedy longest-match pieces.
struct WordPiece {
    vocab: HashMap<String, i64>,
    cls: i64,
    sep: i64,
    unk: i64,
}

impl WordPiece {
    fn load(path: &Path) -> Result<Self, String> {
        let text = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
        let json: serde_json::Value =
            serde_json::from_str(&text).map_err(|e| format!("{}: {e}", path.display()))?;
        let vocab: HashMap<String, i64> = json["model"]["vocab"]
            .as_object()
            .ok_or("tokenizer.json has no WordPiece vocab")?
            .iter()
            .filter_map(|(k, v)| v.as_i64().map(|id| (k.clone(), id)))
            .collect();
        Self::from_vocab(vocab)
    }

    fn from_vocab(vocab: HashMap<String, i64>) -> Result<Self, String> {
        let id = |t: &str| vocab.get(t).copied().ok_or(format!("vocab has no {t}"));
        Ok(Self {
            cls: id("[CLS]")?,
            sep: id("[SEP]")?,
            unk: id("[UNK]")?,
            vocab,
        })
    }

    fn encode(&self, text: &str) -> Vec<i64> {
        let mut ids = vec![self.cls];
        'words: for word in basic_tokens(text) {
            let chars: Vec<char> = word.chars().collect();
            if chars.len() > MAX_WORD_CHARS {
                ids.push(self.unk);
                continue;
            }
            let mut pieces = Vec::new();
            let mut start = 0;
            while start < chars.len() {
                let mut end = chars.len();
                let mut found = None;
                while start < end {
                    let piece: String = chars[start..end].iter().collect();
                    let piece = if start > 0 {
                        format!("##{piece}")
                    } else {
                        piece
                    };
                    if let Some(&id) = self.vocab.get(&piece) {
                        found = Some(id);
                        break;
                    }
                    end -= 1;
                }
                match found {
                    Some(id) => pieces.push(id),
                    None => {
                        ids.push(self.unk);
                        continue 'words;
                    }
                }
                start = end;
            }
            ids.extend(pieces);
        }
        ids.truncate(MAX_TOKENS - 1);
        ids.push(self.sep);
        ids
    }
}

/// Clean, lowercase, strip accents, and split on whitespace and
/// punctuation (each punctuation mark its own token; CJK characters too).
fn basic_tokens(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut word = String::new();
    let flush = |word: &mut String, out: &mut Vec<String>| {
        if !word.is_empty() {
            out.push(std::mem::take(word));
        }
    };
    for c in text.chars() {
        if c == '\0' || c == '\u{fffd}' || (c.is_control() && !c.is_whitespace()) {
            continue;
        }
        if c.is_whitespace() {
            flush(&mut word, &mut out);
            continue;
        }
        for c in c.to_lowercase().flat_map(strip_accent) {
            if is_punctuation(c) || is_cjk(c) {
                flush(&mut word, &mut out);
                out.push(c.to_string());
            } else {
                word.push(c);
            }
        }
    }
    flush(&mut word, &mut out);
    out
}

/// The base letter of a common accented Latin letter (BERT strips accents
/// after Unicode NFD; without a normalization table this covers Latin-1
/// and Latin Extended-A, which is what guitarists' requests use). Combining
/// marks are dropped.
fn strip_accent(c: char) -> Option<char> {
    if ('\u{300}'..='\u{36f}').contains(&c) {
        return None;
    }
    const FROM: &str =
        "àáâãäåāăąçćĉċčďđèéêëēĕėęěĝğġģĥħìíîïĩīĭįıĵķĺļľŀłñńņňòóôõöøōŏőŕŗřśŝşšţťŧùúûüũūŭůűųŵýÿŷźżž";
    const TO: &str =
        "aaaaaaaaacccccddeeeeeeeeegggghhiiiiiiiiijklllllnnnnoooooooooorrrsssstttuuuuuuuuuuwyyyzzz";
    Some(
        FROM.chars()
            .position(|f| f == c)
            .and_then(|i| TO.chars().nth(i))
            .unwrap_or(c),
    )
}

fn is_punctuation(c: char) -> bool {
    c.is_ascii_punctuation()
        || matches!(c, '\u{2000}'..='\u{206f}' | '\u{3000}'..='\u{303f}' | '¡' | '¿' | '«' | '»' | '·')
}

fn is_cjk(c: char) -> bool {
    matches!(c,
        '\u{4e00}'..='\u{9fff}' | '\u{3400}'..='\u{4dbf}' | '\u{20000}'..='\u{2a6df}'
        | '\u{f900}'..='\u{faff}' | '\u{2f800}'..='\u{2fa1f}')
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tiny() -> WordPiece {
        let words = [
            "[PAD]", "[UNK]", "[CLS]", "[SEP]", "the", "delay", "is", "drown", "##ing", "!",
            "cafe", "too",
        ];
        WordPiece::from_vocab(
            words
                .iter()
                .enumerate()
                .map(|(i, w)| (w.to_string(), i as i64))
                .collect(),
        )
        .unwrap()
    }

    #[test]
    fn wordpiece_splits_like_bert() {
        let t = tiny();
        assert_eq!(
            t.encode("The delay is DROWNING!"),
            vec![2, 4, 5, 6, 7, 8, 9, 3]
        );
        assert_eq!(basic_tokens("Café, too…"), vec!["cafe", ",", "too", "…"]);
        assert_eq!(t.encode("zzz"), vec![2, 1, 3], "an unknown word is [UNK]");
        assert_eq!(t.encode(&"the ".repeat(500)).len(), MAX_TOKENS);
    }

    /// With the model installed (tools/fetch_sense_model.sh), its vectors
    /// match the ones the app's asset was built from (onnxruntime, via
    /// tools/command_bar_embeddings.py).
    #[test]
    fn embeds_like_the_assets() {
        let Some(dir) = model_dir() else {
            eprintln!("no sentence model installed; skipped");
            return;
        };
        let sense = Sense::load(&dir).unwrap();
        let asset = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../apps/pedal_ui/assets/command_bar/examples.json");
        let packed: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(asset).unwrap()).unwrap();
        for phrase in ["darker", "too much bass", "more space", "slapback"] {
            let b64 = packed["vectors"][phrase].as_str().unwrap();
            let bytes = decode_base64(b64);
            let want: Vec<f32> = bytes.iter().map(|&b| b as i8 as f32 / 127.0).collect();
            let norm = want.iter().map(|x| x * x).sum::<f32>().sqrt();
            let got = sense.embed(phrase).unwrap();
            let cos: f32 = got.iter().zip(&want).map(|(a, b)| a * b / norm).sum();
            assert!(cos > 0.995, "{phrase}: cosine {cos}");
        }
    }

    fn decode_base64(s: &str) -> Vec<u8> {
        let table = |c: u8| match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            _ => 63,
        };
        let clean: Vec<u8> = s.bytes().filter(|&c| c != b'=').collect();
        let mut out = Vec::new();
        for chunk in clean.chunks(4) {
            let mut n = 0u32;
            for (i, &c) in chunk.iter().enumerate() {
                n |= (table(c) as u32) << (18 - 6 * i);
            }
            for i in 0..chunk.len().saturating_sub(1) {
                out.push((n >> (16 - 8 * i)) as u8);
            }
        }
        out
    }
}
