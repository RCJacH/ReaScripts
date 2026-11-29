-- @noindex
-- Independent voicing/noise evidence. Indices are heuristic strengths, not probabilities.
local C=require('avs.config')
local M={}
local band_names={'low','low_mid','high_mid','high'}
function M.evidence(f,settings)
  local p=C.frication
  local cutoff=settings.noise_flatness/settings.sensitivity
  local share,upper,raw=0,0,0
  for _,name in ipairs(band_names) do
    local energy,flat=f['band_'..name..'_energy'] or 0,f['band_'..name..'_flatness'] or 0
    if energy>=p.band_energy_floor and flat>=cutoff then
      raw=raw+energy
      local supported=not f.residual_reliable or (f['residual_'..name..'_ratio'] or 0)>=p.residual_band_ratio
      if supported then
        share=share+energy
        if name~='low' then upper=upper+energy end
      end
    end
  end
  local voiced=f.periodicity>=p.voiced_periodicity
  local threshold=voiced and p.voiced_noise_share or p.unvoiced_noise_share
  local amount=voiced and upper or share
  local reason='noise_candidate'
  if f.residual_computed~=nil then
    if f.residual_reliable and f.residual_ratio<p.residual_ratio then amount=0; reason='periodic_prediction' end
    if voiced and not f.residual_reliable then amount=0; reason='unreliable_pitch_or_coverage' end
    if not voiced and f.flatness<settings.noise_flatness*p.unvoiced_flatness_ratio then amount=0; reason='weak_broadband_noise' end
  end
  if raw<p.band_energy_floor then reason='insufficient_noise_band_energy'
  elseif amount/threshold<1 and reason=='noise_candidate' then reason='insufficient_aperiodic_band_energy' end
  return amount/threshold,share,upper,raw,reason
end
function M.track(frames,labels,settings)
  local p=C.frication
  local enter=math.max(2,math.ceil(p.enter_duration/settings.hop))
  local exit=math.max(1,math.ceil(p.exit_duration/settings.hop))
  local active,weak
  local function commit(first,last)
    for i=first,last do
      labels[i]={class='fricative',confidence=math.min(.95,.72+.1*math.min(2,frames[i].frication_evidence))}
    end
  end
  for i,f in ipairs(frames) do
    if active then
      if f.silent or f.frication_evidence<p.exit_ratio then weak=(weak or 0)+1 else weak=0 end
      if weak>=exit then commit(active,i-weak); active,weak=nil,nil end
    elseif i>=enter then
      local total,valid,strong=0,true,0
      for j=i-enter+1,i do
        local frame=frames[j]; local evidence=frame.frication_evidence
        total=total+math.min(2,evidence)
        if frame.silent or evidence<p.exit_ratio then valid=false end
        if evidence>=1 then strong=strong+1 end
      end
      if valid and total>=enter and strong>=math.ceil(enter/2) then active=i-enter+1; weak=0 end
    end
  end
  if active then commit(active,#frames-(weak or 0)) end
end
return M
