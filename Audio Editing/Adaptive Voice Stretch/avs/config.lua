-- @noindex
-- Experimental policies. Exponents describe preference; compliance absorbs residuals.
local M = { schema_version = 2, analysis_version = 4 }
M.classes = { 'voiced', 'mixed', 'fricative', 'burst', 'closure', 'aspiration',
  'transition', 'silence', 'ambiguous' }
M.policies = {
  voiced     = { compression = 1, expansion = 1, min = .30, max = 3, compliance = 8 },
  mixed      = { compression = .65, expansion = .50, min = .50, max = 2, compliance = 2 },
  fricative  = { compression = .50, expansion = .30, min = .60, max = 1.50, compliance = 1 },
  burst      = { compression = 0, expansion = 0, min = 1, max = 1, compliance = .02 },
  closure    = { compression = .15, expansion = .10, min = .75, max = 1.25, compliance = .2 },
  aspiration = { compression = .40, expansion = .30, min = .60, max = 1.60, compliance = 1 },
  transition = { compression = .25, expansion = .20, min = .75, max = 1.35, compliance = .5 },
  -- Pauses have no hard duration bounds: initially follow the global multiplier.
  silence    = { compression = 1, expansion = 1, compliance = 1 },
  ambiguous  = { compression = 1, expansion = 1, min = .30, max = 3, compliance = 3 },
}
M.analysis = { sample_rate = 24000, hop = .005, window = .024,
  periodic_window = .036, silence_db = -48, silence_relative = .025,
  voiced_threshold = .72, noise_flatness = .30, envelope_threshold = .18,
  burst_rise = 3.5, burst_flux = .22, sensitivity = 1,
  min_segment = .020, min_fricative = .030, max_burst = .020,
  anchor_confidence = .72, anchor_spacing = .060 }
M.edit_tolerances = { numeric = 1e-7, slope = 1e-12,
  source_sample_fraction = .125, maximum_source = 5e-6 }
M.editing = { minimum_duration = .0005 } -- Source seconds; separate from detector debounce.
-- Acoustic evidence parameters; detector 3 is retained only as a research control.
M.frication = { band_energy_floor=.015, voiced_noise_share=.025, unvoiced_noise_share=.10,
  voiced_periodicity=.6, unvoiced_flatness_ratio=.2, minimum_band_width=250,
  pitch_min=70, pitch_max=450, pitch_cycles=2.3,
  cancellation_cycles=1.6,
  pitch_confidence=.75, pitch_change=.12, pitch_peak_tolerance=.02, residual_ratio=.045, residual_band_ratio=.20,
  pitch_history=.035, pitch_stability=.025,
  enter_duration=.020, exit_duration=.010, exit_ratio=.65, level_percentile=.95,
  minimum_level_frames=20, minimum_band_bins=8 }
M.continuity = { voice_gap=.035, voice_support=.020, voice_keep=.4, envelope_keep=.25,
  voice_edge=.020, edge_periodicity=.6, edge_envelope=.30,
  mixed_duration=.030, mixed_noise=.4, mixed_confidence=.5, unknown_noise_gap=.015,
  spectral_flatness=.08, spectral_noise=.05, flatness_exit_ratio=.5,
  boundary_contrast=.05, boundary_ratio=2, boundary_fraction=.4 }
function M.copy(value)
  if type(value) ~= 'table' then return value end
  local result = {}
  for k, v in pairs(value) do result[k] = M.copy(v) end
  return result
end
function M.classifier_settings()
  local result=M.copy(M.frication)
  for key,value in pairs(M.continuity) do result['continuity_'..key]=value end
  return result
end
return M
