-- @noindex
-- Independent measured evidence, reliability and bounded temporal continuity.
local C=require('avs.config')
local M={}
local names={'low','low_mid','high_mid','high'}
local function clamp(x,a,b) return math.max(a,math.min(b,x)) end
function M.noise(f,settings)
  local p=C.frication
  local raw,noise,upper=0,0,0
  for _,name in ipairs(names) do
    local energy,flat=f['band_'..name..'_energy'] or 0,f['band_'..name..'_flatness'] or 0
    if energy>=p.band_energy_floor and flat>=settings.noise_flatness/settings.sensitivity*C.continuity.flatness_exit_ratio then
      raw=raw+energy
      local amount
      if f.residual_reliable then
        -- Count estimated residual power, not the entire band that contains it.
        local ratio=f['residual_'..name..'_ratio'] or 0
        amount=energy*clamp(ratio/(1+(f.pitch_gain or 1)^2),0,1)
      else amount=energy*flat end
      noise=noise+amount
      if name~='low' then upper=upper+amount end
    end
  end
  local voiced=f.periodicity>=p.voiced_periodicity
  if raw<p.band_energy_floor then return 0,true,raw,0,'no_supported_noise_band' end
  if voiced and not f.residual_reliable then
    if f.flatness>=C.continuity.spectral_flatness and upper>=C.continuity.spectral_noise then
      return upper/p.unvoiced_noise_share,true,raw,upper,'broadband_noise_without_pitch'
    end
    return nil,false,raw,nil,'noise_measurement_unknown'
  end
  if f.residual_reliable and f.residual_ratio<p.residual_ratio then return 0,true,raw,0,'periodic_prediction' end
  if not voiced and f.flatness<settings.noise_flatness*p.unvoiced_flatness_ratio then
    return 0,true,raw,0,'weak_broadband_noise'
  end
  local amount=voiced and upper or noise
  local threshold=voiced and p.voiced_noise_share or p.unvoiced_noise_share
  return amount/threshold,true,raw,amount,'measured_noise_power'
end
function M.fricatives(frames,labels,settings)
  local p=C.frication
  local enter=math.max(2,math.ceil(p.enter_duration/settings.hop))
  local exit=math.max(1,math.ceil(p.exit_duration/settings.hop))
  local unknown_limit=math.max(1,math.ceil(C.continuity.unknown_noise_gap/settings.hop))
  local active,weak,unknown,pending
  local function commit(a,b)
    for j=a,b do labels[j]={class='fricative',confidence=.82} end
  end
  for i,f in ipairs(frames) do
    if active then
      if f.silent or (f.noise_known and f.frication_evidence<p.exit_ratio)
        or (not f.noise_known and f.noise_band_share<p.band_energy_floor) then
        pending=pending or i; weak=weak+1; unknown=0
      elseif f.noise_known then
        weak,unknown,pending=0,0,nil
      else
        pending=pending or i; unknown=unknown+1
        if weak>0 then weak=weak+1 end
      end
      if weak>=exit or unknown>unknown_limit then
        commit(active,pending-1); active,weak,unknown,pending=nil,nil,nil,nil
      end
    elseif i>=enter then
      local valid,total,strong,known=true,0,0,0
      for j=i-enter+1,i do
        local row=frames[j]
        if row.silent then valid=false end
        if row.noise_known then
          known=known+1; total=total+math.min(2,row.frication_evidence)
          if row.frication_evidence<p.exit_ratio then valid=false end
          if row.frication_evidence>=1 then strong=strong+1 end
        elseif row.noise_band_share<p.band_energy_floor then valid=false end
      end
      if valid and known>=math.ceil(enter*.75) and total>=known and strong>=math.ceil(enter/2) then
        active=i-enter+1; weak=0; unknown=0; pending=nil
      end
    end
  end
  if active then commit(active,pending and pending-1 or #frames) end
end
local function runs(labels)
  local out={}
  for i,label in ipairs(labels) do
    local last=out[#out]
    if not last or last.class~=label.class then last={class=label.class,first=i,last=i}; out[#out+1]=last end
    last.last=i
  end
  return out
end
local function median(frames,first,last)
  local values={}
  for i=first,last do
    if frames[i].short_hf_ratio~=nil then values[#values+1]=frames[i].short_hf_ratio end
  end
  if #values==0 then return nil end
  table.sort(values); return values[(#values+1)//2]
end
-- Locate an already detected noise event's edges with hop-local evidence. This
-- measure refines a supported event; it never establishes frication by itself.
function M.refine(frames,labels,settings)
  local groups=runs(labels); local p=C.continuity
  local radius=math.max(2,math.ceil(settings.window/settings.hop))
  for index,event in ipairs(groups) do
    if event.class=='fricative' then
      local trim=math.min(2,(event.last-event.first)//3)
      local level=median(frames,event.first+trim,event.last-trim)
      local first,last=event.first,event.last
      local left,right=groups[index-1],groups[index+1]
      local function contrast(neighbor,side)
        if not level or not neighbor or neighbor.class~='voiced'
          or (neighbor.last-neighbor.first+1)*settings.hop<p.voice_support-1e-9 then return nil end
        local a,b=neighbor.first,neighbor.last
        if side=='left' then a=math.max(a,b-radius) else b=math.min(b,a+radius) end
        local voice=median(frames,a,b)
        if not voice or level-voice<p.boundary_contrast or level<voice*p.boundary_ratio then return nil end
        return voice+(level-voice)*p.boundary_fraction
      end
      local threshold=contrast(left,'left')
      if threshold then
        local a=math.max(event.first-radius,(left.first+left.last)//2+1)
        local b=math.min(event.last-1,event.first+radius)
        for j=a,b do
          if (frames[j].short_hf_ratio or 0)>=threshold and (frames[j+1].short_hf_ratio or 0)>=threshold
            and not frames[j].silent then first=j; break end
        end
      end
      threshold=contrast(right,'right')
      if threshold then
        local a=math.max(event.first+1,event.last-radius)
        local b=math.min(event.last+radius,(right.first+right.last)//2-1)
        for j=b,a,-1 do
          if (frames[j].short_hf_ratio or 0)>=threshold and (frames[j-1].short_hf_ratio or 0)>=threshold
            and not frames[j].silent then last=j; break end
        end
      end
      if (last-first+1)*settings.hop>=settings.min_fricative-1e-9 then
        for j=event.first,event.last do
          if j<first or j>last then
            local f=frames[j]
            local neighbor=j<first and left or right
            if neighbor and neighbor.class=='voiced' and f.periodicity>=p.voice_keep and not f.silent then
              labels[j]={class='voiced',confidence=.55}; f.continuity_recovered=true
              f.temporal_reason='voiced_side_of_refined_noise_edge'
            else labels[j]={class=f.local_class,confidence=f.local_confidence} end
            f.boundary_refined=true
          end
        end
        for j=first,last do
          if labels[j].class~='fricative' then frames[j].boundary_refined=true; frames[j].temporal_reason='supported_noise_edge' end
          labels[j]={class='fricative',confidence=.82}
        end
      end
    end
  end
end
function M.bridge(frames,labels,settings)
  local p=C.continuity
  local groups=runs(labels)
  for i=2,#groups-1 do
    local gap,left,right=groups[i],groups[i-1],groups[i+1]
    -- A single-cell dip needs two voiced cells on each side; longer gaps need
    -- the full support duration. This preserves short islands before pruning.
    local support=gap.first==gap.last and math.min(p.voice_support,2*settings.hop) or p.voice_support
    if gap.class=='ambiguous' and left.class=='voiced' and right.class=='voiced'
      and (gap.last-gap.first+1)*settings.hop<=p.voice_gap+1e-9
      and (left.last-left.first+1)*settings.hop>=support-1e-9
      and (right.last-right.first+1)*settings.hop>=support-1e-9 then
      local supported,total=true,0
      for j=gap.first,gap.last do
        local f=frames[j]; total=total+f.periodicity
        if f.silent or f.protected_transient or f.envelope_flux>p.envelope_keep
          or (f.noise_known and f.frication_evidence>=C.frication.exit_ratio) then supported=false end
      end
      if supported and total/(gap.last-gap.first+1)>=p.voice_keep then
        for j=gap.first,gap.last do
          labels[j]={class='voiced',confidence=.55}; frames[j].continuity_recovered=true
          frames[j].temporal_reason='supported_voiced_continuity'
        end
      end
    end
  end
end
-- A one-sided extension needs stronger voicing than an internal gap. Assess the
-- complete ambiguous run once; never grow into a long run by repeated short steps.
function M.edges(frames,labels,settings)
  local p=C.continuity
  local groups=runs(labels)
  for index,edge in ipairs(groups) do
    local left,right=groups[index-1],groups[index+1]
    local left_voice=left~=nil and left.class=='voiced'
    local right_voice=right~=nil and right.class=='voiced'
    if edge.class=='ambiguous' and left_voice~=right_voice
      and (edge.last-edge.first+1)*settings.hop<=p.voice_edge+1e-9 then
      local neighbor=left_voice and left or right
      local supported=neighbor and (neighbor.last-neighbor.first+1)*settings.hop>=p.voice_support-1e-9
      for j=edge.first,edge.last do
        local f=frames[j]
        if f.silent or f.protected_transient or f.periodicity<p.edge_periodicity
          or (f.envelope_flux>p.edge_envelope and f.periodicity<settings.voiced_threshold)
          or (f.noise_known and f.frication_evidence>=C.frication.exit_ratio) then supported=false end
      end
      if supported then
        for j=edge.first,edge.last do
          labels[j]={class='voiced',confidence=.55}; frames[j].continuity_recovered=true
          frames[j].temporal_reason='supported_voiced_edge'
        end
      end
    end
  end
end
function M.inspect(frames,duration,settings)
  local peak=0
  for _,f in ipairs(frames) do peak=math.max(peak,f.rms) end
  local floor=math.max(10^(settings.silence_db/20),peak*settings.silence_relative)
  local labels={}; local silent=false
  for i,f in ipairs(frames) do
    local energy=f.short_rms or f.rms
    silent=energy<floor*(silent and 1.7 or 1)
    local index,known,raw,share,reason=M.noise(f,settings)
    f.frication_evidence=index; f.noise_known=known; f.noise_band_share=raw; f.aperiodic_band_share=share
    f.decision_reason=reason; f.detector_version=4; f.voicing_evidence=f.periodicity
    f.relative_amplitude=energy/math.max(peak,1e-20); f.silence_floor=floor; f.silent=silent
    f.continuity_recovered=false
    f.boundary_refined=false
    f.protected_transient=false
    local class,confidence='ambiguous',.15
    if silent then class,confidence='silence',.95
    elseif f.periodicity>=settings.voiced_threshold and f.envelope_flux<settings.envelope_threshold then
      class,confidence='voiced',clamp(.6+.35*f.periodicity-f.envelope_flux,.5,.95)
      if not known then confidence=math.min(confidence,.55) end
    end
    f.mixed_candidate=not silent and f.periodicity>=C.frication.voiced_periodicity and known
      and index>=C.continuity.mixed_noise and index<1 and f.envelope_flux>=settings.envelope_threshold
    labels[i]={class=class,confidence=confidence}
    f.raw_class=not silent and known and index>=1 and 'fricative' or class
  end
  local mixed_start
  for i=1,#frames+1 do
    if frames[i] and frames[i].mixed_candidate then mixed_start=mixed_start or i
    elseif mixed_start then
      if (i-mixed_start)*settings.hop>=C.continuity.mixed_duration-1e-9 then
        for j=mixed_start,i-1 do labels[j]={class='mixed',confidence=C.continuity.mixed_confidence} end
      end
      mixed_start=nil
    end
  end
  for i,f in ipairs(frames) do f.local_class=labels[i].class; f.local_confidence=labels[i].confidence end
  M.fricatives(frames,labels,settings)
  for i,f in ipairs(frames) do
    f.context_class=labels[i].class
    f.temporal_reason=labels[i].class=='fricative' and 'sustained_measured_frication'
      or (labels[i].class=='mixed' and 'sustained_mixed_evidence' or 'local_evidence')
    f.previous_raw_class=frames[i-1] and frames[i-1].raw_class
    f.next_raw_class=frames[i+1] and frames[i+1].raw_class
  end
  return labels,floor
end
return M
