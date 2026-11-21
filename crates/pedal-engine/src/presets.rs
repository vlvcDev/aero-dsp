use crate::EngineState;
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::Path;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PresetRig {
    /// Patch Lab structure the board can't express (see `EngineState`).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub custom_patch: Option<crate::CustomPatch>,
    #[serde(default)]
    pub pedal_normalize_enabled: bool,
    #[serde(default)]
    pub amp_normalize_enabled: bool,
    pub pedal_align_enabled: bool,
    pub pedal_eq: crate::nam_eq::NamEqSettings,
    pub amp_eq: crate::nam_eq::NamEqSettings,
    pub rig_level_db: f32,
    pub pre_bypassed: bool,
    pub pre_model: Option<String>,
    pub amp_bypassed: bool,
    pub model: Option<String>,
    pub pedal_drive_db: f32,
    pub pedal_mix: f32,
    pub pedal_level_db: f32,
    pub amp_bass_db: f32,
    pub amp_mid_db: f32,
    pub amp_treble_db: f32,
    pub amp_tight_hz: f32,
    pub amp_volume_db: f32,
    pub cabinet_enabled: bool,
    pub cabinet_ir: Option<String>,
    pub cabinet_folder: Option<String>,
    pub cabinet_gain_db: f32,
    pub cabinet_low_cut_hz: f32,
    pub cabinet_high_cut_hz: f32,
    pub gate_enabled: bool,
    pub demud_enabled: bool,
    pub demud_visible: bool,
    pub demud_threshold_db: f32,
    pub demud_frequency_hz: f32,
    pub demud_range_db: f32,
    pub dehiss_enabled: bool,
    pub dehiss_threshold_db: f32,
    pub dehiss_frequency_hz: f32,
    pub dehiss_range_db: f32,
    pub gate_threshold_db: f32,
    pub gate_hysteresis_db: f32,
    pub gate_hold_ms: f32,
    pub gate_release_ms: f32,
    pub gate_range_db: f32,
    pub compressor_enabled: bool,
    pub compressor_threshold_db: f32,
    pub compressor_ratio: f32,
    pub compressor_attack_ms: f32,
    pub compressor_release_ms: f32,
    pub compressor_level_db: f32,
    pub compressor_auto_makeup: bool,
    pub compressor_mix: f32,
    pub eq_enabled: bool,
    pub eq_visible: bool,
    pub eq_low_db: f32,
    pub eq_mid_db: f32,
    pub eq_high_db: f32,
    pub chorus_enabled: bool,
    pub chorus_visible: bool,
    pub chorus_rate_hz: f32,
    pub chorus_depth: f32,
    pub chorus_mix: f32,
    pub flanger_enabled: bool,
    pub flanger_visible: bool,
    pub flanger_rate_hz: f32,
    pub flanger_depth: f32,
    pub flanger_feedback: f32,
    pub flanger_mix: f32,
    pub tremolo_enabled: bool,
    pub tremolo_visible: bool,
    pub tremolo_rate_hz: f32,
    pub tremolo_depth: f32,
    pub octaver_enabled: bool,
    pub octaver_visible: bool,
    pub dehiss_visible: bool,
    pub gate_visible: bool,
    pub compressor_visible: bool,
    pub octaver_mix: f32,
    pub octaver_clean: bool,
    pub delay_enabled: bool,
    pub delay_visible: bool,
    pub delay_time_ms: f32,
    pub delay_feedback: f32,
    pub delay_mix: f32,
    pub reverb_enabled: bool,
    pub reverb_visible: bool,
    pub looper_visible: bool,
    pub reverb_decay_seconds: f32,
    pub reverb_mix: f32,
    pub delay_duck: f32,
    pub reverb_duck: f32,
    pub harmonizer_enabled: bool,
    pub harmonizer_visible: bool,
    pub harmonizer_key: f32,
    pub harmonizer_scale: f32,
    pub harmonizer_interval: f32,
    pub harmonizer_mix: f32,
}

impl Default for PresetRig {
    fn default() -> Self {
        Self::from_state(&EngineState::default())
    }
}

impl PresetRig {
    pub fn from_state(state: &EngineState) -> Self {
        Self {
            pedal_normalize_enabled: state.pedal_normalize_enabled,
            amp_normalize_enabled: state.amp_normalize_enabled,
            pedal_align_enabled: state.pedal_align_enabled,
            pedal_eq: state.pedal_eq,
            amp_eq: state.amp_eq,
            rig_level_db: state.rig_level_db,
            pre_bypassed: state.pre_bypassed,
            pre_model: state.pre_model.clone(),
            amp_bypassed: state.amp_bypassed,
            model: state.model.clone(),
            pedal_drive_db: state.pedal_drive_db,
            pedal_mix: state.pedal_mix,
            pedal_level_db: state.pedal_level_db,
            amp_bass_db: state.amp_bass_db,
            amp_mid_db: state.amp_mid_db,
            amp_treble_db: state.amp_treble_db,
            amp_tight_hz: state.amp_tight_hz,
            amp_volume_db: state.amp_volume_db,
            cabinet_enabled: state.cabinet_enabled,
            cabinet_ir: state.cabinet_ir.clone(),
            cabinet_folder: state.cabinet_folder.clone(),
            cabinet_gain_db: state.cabinet_gain_db,
            cabinet_low_cut_hz: state.cabinet_low_cut_hz,
            cabinet_high_cut_hz: state.cabinet_high_cut_hz,
            gate_enabled: state.gate_enabled,
            demud_enabled: state.demud_enabled,
            demud_visible: state.demud_visible,
            demud_threshold_db: state.demud_threshold_db,
            demud_frequency_hz: state.demud_frequency_hz,
            demud_range_db: state.demud_range_db,
            dehiss_enabled: state.dehiss_enabled,
            dehiss_threshold_db: state.dehiss_threshold_db,
            dehiss_frequency_hz: state.dehiss_frequency_hz,
            dehiss_range_db: state.dehiss_range_db,
            gate_threshold_db: state.gate_threshold_db,
            gate_hysteresis_db: state.gate_hysteresis_db,
            gate_hold_ms: state.gate_hold_ms,
            gate_release_ms: state.gate_release_ms,
            gate_range_db: state.gate_range_db,
            compressor_enabled: state.compressor_enabled,
            compressor_threshold_db: state.compressor_threshold_db,
            compressor_ratio: state.compressor_ratio,
            compressor_attack_ms: state.compressor_attack_ms,
            compressor_release_ms: state.compressor_release_ms,
            compressor_level_db: state.compressor_level_db,
            compressor_auto_makeup: state.compressor_auto_makeup,
            compressor_mix: state.compressor_mix,
            eq_enabled: state.eq_enabled,
            eq_visible: state.eq_visible,
            eq_low_db: state.eq_low_db,
            eq_mid_db: state.eq_mid_db,
            eq_high_db: state.eq_high_db,
            chorus_enabled: state.chorus_enabled,
            chorus_visible: state.chorus_visible,
            chorus_rate_hz: state.chorus_rate_hz,
            chorus_depth: state.chorus_depth,
            chorus_mix: state.chorus_mix,
            flanger_enabled: state.flanger_enabled,
            flanger_visible: state.flanger_visible,
            flanger_rate_hz: state.flanger_rate_hz,
            flanger_depth: state.flanger_depth,
            flanger_feedback: state.flanger_feedback,
            flanger_mix: state.flanger_mix,
            tremolo_enabled: state.tremolo_enabled,
            tremolo_visible: state.tremolo_visible,
            tremolo_rate_hz: state.tremolo_rate_hz,
            tremolo_depth: state.tremolo_depth,
            octaver_enabled: state.octaver_enabled,
            octaver_visible: state.octaver_visible,
            dehiss_visible: state.dehiss_visible,
            gate_visible: state.gate_visible,
            compressor_visible: state.compressor_visible,
            octaver_mix: state.octaver_mix,
            octaver_clean: state.octaver_clean,
            delay_enabled: state.delay_enabled,
            delay_visible: state.delay_visible,
            delay_time_ms: state.delay_time_ms,
            delay_feedback: state.delay_feedback,
            delay_mix: state.delay_mix,
            reverb_enabled: state.reverb_enabled,
            reverb_visible: state.reverb_visible,
            looper_visible: state.looper_visible,
            reverb_decay_seconds: state.reverb_decay_seconds,
            reverb_mix: state.reverb_mix,
            delay_duck: state.delay_duck,
            reverb_duck: state.reverb_duck,
            harmonizer_enabled: state.harmonizer_enabled,
            harmonizer_visible: state.harmonizer_visible,
            harmonizer_key: state.harmonizer_key,
            harmonizer_scale: state.harmonizer_scale,
            harmonizer_interval: state.harmonizer_interval,
            harmonizer_mix: state.harmonizer_mix,
            custom_patch: state.custom_patch.clone(),
        }
    }

    pub fn apply_to(&self, state: &mut EngineState) {
        state.pedal_normalize_enabled = self.pedal_normalize_enabled;
        state.amp_normalize_enabled = self.amp_normalize_enabled;
        state.pedal_align_enabled = self.pedal_align_enabled;
        state.pedal_eq = self.pedal_eq;
        state.amp_eq = self.amp_eq;
        state.rig_level_db = self.rig_level_db;
        state.pre_bypassed = self.pre_bypassed;
        state.pre_model.clone_from(&self.pre_model);
        state.amp_bypassed = self.amp_bypassed;
        state.model.clone_from(&self.model);
        state.pedal_drive_db = self.pedal_drive_db;
        state.pedal_mix = self.pedal_mix;
        state.pedal_level_db = self.pedal_level_db;
        state.amp_bass_db = self.amp_bass_db;
        state.amp_mid_db = self.amp_mid_db;
        state.amp_treble_db = self.amp_treble_db;
        state.amp_tight_hz = self.amp_tight_hz;
        state.amp_volume_db = self.amp_volume_db;
        state.cabinet_enabled = self.cabinet_enabled;
        state.cabinet_ir.clone_from(&self.cabinet_ir);
        state.cabinet_folder.clone_from(&self.cabinet_folder);
        state.cabinet_gain_db = self.cabinet_gain_db;
        state.cabinet_low_cut_hz = self.cabinet_low_cut_hz;
        state.cabinet_high_cut_hz = self.cabinet_high_cut_hz;
        state.gate_enabled = self.gate_enabled;
        state.demud_enabled = self.demud_enabled;
        state.demud_visible = self.demud_visible;
        state.demud_threshold_db = self.demud_threshold_db;
        state.demud_frequency_hz = self.demud_frequency_hz;
        state.demud_range_db = self.demud_range_db;
        state.dehiss_enabled = self.dehiss_enabled;
        state.dehiss_threshold_db = self.dehiss_threshold_db;
        state.dehiss_frequency_hz = self.dehiss_frequency_hz;
        state.dehiss_range_db = self.dehiss_range_db;
        state.gate_threshold_db = self.gate_threshold_db;
        state.gate_hysteresis_db = self.gate_hysteresis_db;
        state.gate_hold_ms = self.gate_hold_ms;
        state.gate_release_ms = self.gate_release_ms;
        state.gate_range_db = self.gate_range_db;
        state.compressor_enabled = self.compressor_enabled;
        state.compressor_threshold_db = self.compressor_threshold_db;
        state.compressor_ratio = self.compressor_ratio;
        state.compressor_attack_ms = self.compressor_attack_ms;
        state.compressor_release_ms = self.compressor_release_ms;
        state.compressor_level_db = self.compressor_level_db;
        state.compressor_auto_makeup = self.compressor_auto_makeup;
        state.compressor_mix = self.compressor_mix;
        state.eq_enabled = self.eq_enabled;
        state.eq_visible = self.eq_visible;
        state.eq_low_db = self.eq_low_db;
        state.eq_mid_db = self.eq_mid_db;
        state.eq_high_db = self.eq_high_db;
        state.chorus_enabled = self.chorus_enabled;
        state.chorus_visible = self.chorus_visible;
        state.chorus_rate_hz = self.chorus_rate_hz;
        state.chorus_depth = self.chorus_depth;
        state.chorus_mix = self.chorus_mix;
        state.flanger_enabled = self.flanger_enabled;
        state.flanger_visible = self.flanger_visible;
        state.flanger_rate_hz = self.flanger_rate_hz;
        state.flanger_depth = self.flanger_depth;
        state.flanger_feedback = self.flanger_feedback;
        state.flanger_mix = self.flanger_mix;
        state.tremolo_enabled = self.tremolo_enabled;
        state.tremolo_visible = self.tremolo_visible;
        state.tremolo_rate_hz = self.tremolo_rate_hz;
        state.tremolo_depth = self.tremolo_depth;
        state.octaver_enabled = self.octaver_enabled;
        state.octaver_visible = self.octaver_visible;
        state.dehiss_visible = self.dehiss_visible;
        state.gate_visible = self.gate_visible;
        state.compressor_visible = self.compressor_visible;
        state.octaver_mix = self.octaver_mix;
        state.octaver_clean = self.octaver_clean;
        state.delay_enabled = self.delay_enabled;
        state.delay_visible = self.delay_visible;
        state.delay_time_ms = self.delay_time_ms;
        state.delay_feedback = self.delay_feedback;
        state.delay_mix = self.delay_mix;
        state.reverb_enabled = self.reverb_enabled;
        state.reverb_visible = self.reverb_visible;
        state.looper_visible = self.looper_visible;
        state.reverb_decay_seconds = self.reverb_decay_seconds;
        state.reverb_mix = self.reverb_mix;
        state.delay_duck = self.delay_duck;
        state.reverb_duck = self.reverb_duck;
        state.harmonizer_enabled = self.harmonizer_enabled;
        state.harmonizer_visible = self.harmonizer_visible;
        state.harmonizer_key = self.harmonizer_key;
        state.harmonizer_scale = self.harmonizer_scale;
        state.harmonizer_interval = self.harmonizer_interval;
        state.harmonizer_mix = self.harmonizer_mix;
        state.custom_patch = self.custom_patch.clone();
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Preset {
    pub id: String,
    pub name: String,
    pub rig: PresetRig,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PresetStore {
    pub version: u8,
    pub next_id: u64,
    pub presets: Vec<Preset>,
}

impl Default for PresetStore {
    fn default() -> Self {
        Self {
            version: 1,
            next_id: 1,
            presets: Vec::new(),
        }
    }
}

impl PresetStore {
    pub fn save_current(&mut self, name: String, state: &EngineState) -> &Preset {
        let id = format!("preset-{}", self.next_id);
        self.next_id += 1;
        self.presets.push(Preset {
            id,
            name,
            rig: PresetRig::from_state(state),
        });
        self.presets.last().expect("just inserted preset")
    }

    /// Replaces a saved preset's rig with the current one, keeping its name.
    pub fn update(&mut self, id: &str, state: &EngineState) -> Option<&Preset> {
        let preset = self.presets.iter_mut().find(|preset| preset.id == id)?;
        preset.rig = PresetRig::from_state(state);
        Some(preset)
    }

    pub fn find(&self, id: &str) -> Option<&Preset> {
        self.presets.iter().find(|preset| preset.id == id)
    }

    pub fn rename(&mut self, id: &str, name: String) -> Option<&Preset> {
        let preset = self.presets.iter_mut().find(|preset| preset.id == id)?;
        preset.name = name;
        Some(preset)
    }

    pub fn delete(&mut self, id: &str) -> bool {
        let before = self.presets.len();
        self.presets.retain(|preset| preset.id != id);
        self.presets.len() != before
    }
}

pub fn load_or_default(path: &Path) -> PresetStore {
    match fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_else(|error| {
            eprintln!(
                "could not restore presets from {}: {error}; using an empty library",
                path.display()
            );
            PresetStore::default()
        }),
        Err(error) if error.kind() == io::ErrorKind::NotFound => PresetStore::default(),
        Err(error) => {
            eprintln!(
                "could not read presets from {}: {error}; using an empty library",
                path.display()
            );
            PresetStore::default()
        }
    }
}

pub fn save_atomic(path: &Path, store: &PresetStore) -> io::Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "preset path has no parent"))?;
    fs::create_dir_all(parent)?;
    let temporary = path.with_extension("json.new");
    let bytes = serde_json::to_vec_pretty(store).map_err(io::Error::other)?;
    let mut file = OpenOptions::new()
        .create(true)
        .truncate(true)
        .write(true)
        .open(&temporary)?;
    file.write_all(&bytes)?;
    file.write_all(b"\n")?;
    file.sync_all()?;
    fs::rename(&temporary, path)?;
    File::open(parent)?.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn cabinet_cut_defaults_and_saved_values_round_trip() {
        let mut state = crate::EngineState::default();
        assert_eq!(
            (
                state.cabinet_gain_db,
                state.cabinet_low_cut_hz,
                state.cabinet_high_cut_hz
            ),
            (0.0, 0.0, 0.0)
        );
        let legacy: super::PresetRig =
            serde_json::from_str(r#"{"cabinet_low_cut_hz":80.0,"cabinet_high_cut_hz":8000.0}"#)
                .unwrap();
        let legacy_json = serde_json::to_string(&legacy).unwrap();
        let legacy_restored: super::PresetRig = serde_json::from_str(&legacy_json).unwrap();
        assert_eq!(
            (
                legacy_restored.cabinet_low_cut_hz,
                legacy_restored.cabinet_high_cut_hz
            ),
            (80.0, 8000.0)
        );
        for (low, high) in [(0.0, 0.0), (80.0, 8000.0)] {
            state.cabinet_low_cut_hz = low;
            state.cabinet_high_cut_hz = high;
            let serialized = serde_json::to_string(&super::PresetRig::from_state(&state)).unwrap();
            let restored: super::PresetRig = serde_json::from_str(&serialized).unwrap();
            assert_eq!(
                (restored.cabinet_low_cut_hz, restored.cabinet_high_cut_hz),
                (low, high)
            );
        }
    }

    #[test]
    fn gate_controls_round_trip_and_legacy_presets_get_defaults() {
        assert_eq!(crate::EngineState::default().gate_threshold_db, -80.0);
        let empty: super::PresetRig = serde_json::from_str("{}").unwrap();
        assert_eq!(empty.gate_threshold_db, -80.0);
        let empty_state: crate::EngineState = serde_json::from_str("{}").unwrap();
        assert_eq!(empty_state.gate_threshold_db, -80.0);
        let state = crate::EngineState {
            gate_hysteresis_db: 20.0,
            gate_hold_ms: 75.0,
            gate_release_ms: 225.0,
            gate_range_db: 35.0,
            ..Default::default()
        };
        let rig = super::PresetRig::from_state(&state);
        let encoded = serde_json::to_string(&rig).unwrap();
        let restored: super::PresetRig = serde_json::from_str(&encoded).unwrap();
        let mut applied = crate::EngineState::default();
        restored.apply_to(&mut applied);
        assert_eq!(applied.gate_hysteresis_db, 20.0);
        assert_eq!(applied.gate_hold_ms, 75.0);
        assert_eq!(applied.gate_release_ms, 225.0);
        assert_eq!(applied.gate_range_db, 35.0);
        let legacy: super::PresetRig =
            serde_json::from_str(r#"{"gate_threshold_db":-42}"#).unwrap();
        assert_eq!(legacy.gate_threshold_db, -42.0);
        assert_eq!(legacy.gate_hysteresis_db, 12.0);
        assert_eq!(legacy.gate_hold_ms, 20.0);
        assert_eq!(legacy.gate_release_ms, 50.0);
        assert_eq!(legacy.gate_range_db, 80.0);
    }

    #[test]
    fn clean_octaver_round_trips_and_old_presets_default_to_analog() {
        let legacy: super::PresetRig = serde_json::from_str("{}").unwrap();
        assert!(!legacy.octaver_clean);
        let state = crate::EngineState {
            octaver_clean: true,
            ..Default::default()
        };
        let serialized = serde_json::to_string(&super::PresetRig::from_state(&state)).unwrap();
        let rig: super::PresetRig = serde_json::from_str(&serialized).unwrap();
        let mut restored = crate::EngineState::default();
        rig.apply_to(&mut restored);
        assert!(restored.octaver_clean);
    }
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn store_round_trip_preserves_complete_rig_and_stable_id() {
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("clock")
            .as_nanos();
        let path = std::env::temp_dir().join(format!("pedal-presets-{unique}.json"));
        let mut store = PresetStore::default();
        let state = EngineState {
            pre_model: Some("/models/drive.nam".to_owned()),
            model: Some("/models/amp.nam".to_owned()),
            pedal_mix: 0.4,
            amp_bass_db: 3.0,
            ..EngineState::default()
        };
        let id = store.save_current("Crunch".to_owned(), &state).id.clone();

        save_atomic(&path, &store).expect("save presets");
        let restored = load_or_default(&path);

        assert_eq!(restored, store);
        assert_eq!(restored.find(&id).expect("preset").rig.pedal_mix, 0.4);
        fs::remove_file(path).expect("remove preset fixture");
    }
}
