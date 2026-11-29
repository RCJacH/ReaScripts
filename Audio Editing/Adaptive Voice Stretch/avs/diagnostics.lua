-- @noindex
-- Local developer CSV, built from existing segmentation/features only. No audio IO.
local C,Validation=require('avs.config'),require('avs.segmentation')
local M={}
local features={'rms','envelope','periodicity','flux','envelope_flux','hf_ratio','flatness','band_flatness'}
for _,name in ipairs{'f0','pitch_period','pitch_reliable','pitch_change','pitch_stability','pitch_prediction','pitch_gain',
  'relative_amplitude','silence_floor','voicing_evidence','frication_evidence','noise_band_share','aperiodic_band_share',
  'upper_noise_share','residual_computed','residual_reliable','residual_ratio','raw_class','context_class','final_class',
  'previous_raw_class','next_raw_class','decision_reason','temporal_reason','detector_version',
  'noise_known','local_class','local_confidence','pitch_confidence','short_hf_ratio',
  'continuity_recovered','boundary_refined','protected_transient'} do features[#features+1]=name end
for _,name in ipairs{'low','low_mid','high_mid','high'} do
  for _,suffix in ipairs{'energy','flatness'} do features[#features+1]='band_'..name..'_'..suffix end
  features[#features+1]='residual_'..name..'_ratio'
end
local function cell(value)
  if value==nil then return '' end
  local text=type(value)=='number' and string.format('%.17g',value) or tostring(value)
  return '"'..text:gsub('"','""')..'"'
end
function M.csv(cache,frames,mode)
  Validation.validate(cache.segments,cache.baseline.source_duration)
  local automatic=cache.detected_segments or cache.segments
  Validation.validate(automatic,cache.baseline.source_duration)
  local header={'kind','source_start','source_end','automatic_start','automatic_end','automatic_class',
    'automatic_confidence','effective_start','effective_end','effective_class','effective_confidence',
    'manual_classification','manual_boundary','previous_class','next_class','frame_time'}
  for _,name in ipairs(features) do header[#header+1]=name end
  header[#header+1]='visualization_mode'; header[#header+1]='source_path'
  header[#header+1]='stored_detector_version'
  local settings={}
  for name in pairs(C.analysis) do settings[#settings+1]=name end
  table.sort(settings)
  for _,name in ipairs(settings) do header[#header+1]='setting_'..name end
  local detector={}
  local current=C.classifier_settings()
  for name in pairs(current) do detector[#detector+1]=name end
  table.sort(detector)
  for _,name in ipairs(detector) do
    header[#header+1]='detector_'..name; header[#header+1]='stored_detector_'..name
  end
  local lines={table.concat(header,',')}
  local ai,fi,count=1,1,0
  local function emit(s,a,index,lo,hi,frame)
    local values={kind=frame and 'frame' or 'interval',source_start=lo,source_end=hi,
      automatic_start=a.start,automatic_end=a.finish,automatic_class=a.class,automatic_confidence=a.confidence,
      effective_start=s.start,effective_end=s.finish,effective_class=s.class,effective_confidence=s.confidence,
      manual_classification=s.manual_classification==true,manual_boundary=s.manual_boundary==true,
      previous_class=cache.segments[index-1] and cache.segments[index-1].class,
      next_class=cache.segments[index+1] and cache.segments[index+1].class,
      frame_time=frame and frame.time,visualization_mode=mode or 'not_loaded',source_path=cache.identity.path,
      stored_detector_version=cache.analysis_version}
    for _,name in ipairs(features) do values[name]=frame and frame[name] end
    for _,name in ipairs(settings) do values['setting_'..name]=cache.analysis_settings[name] end
    for _,name in ipairs(detector) do
      if frame and frame.detector_version==C.analysis_version then values['detector_'..name]=current[name]
      elseif frame and frame.detector_version==3 then values['detector_'..name]=C.frication[name] end
      values['stored_detector_'..name]=cache.classifier_settings and cache.classifier_settings[name]
    end
    local row={}
    for _,name in ipairs(header) do row[#row+1]=cell(values[name]) end
    lines[#lines+1]=table.concat(row,','); count=count+1
  end
  -- Interval overlap, not segment indices, associates old and corrected labels.
  for index,s in ipairs(cache.segments) do
    while ai<=#automatic and automatic[ai].finish<=s.start do ai=ai+1 end
    local j=ai
    while s.manual and j<=#automatic and automatic[j].start<s.finish do
      local a=automatic[j]; local lo,hi=math.max(s.start,a.start),math.min(s.finish,a.finish)
      if hi>lo then
        emit(s,a,index,lo,hi)
        while frames and fi<=#frames and frames[fi].time<lo do fi=fi+1 end
        while frames and fi<=#frames and frames[fi].time<hi do
          emit(s,a,index,lo,hi,frames[fi]); fi=fi+1
        end
      end
      j=j+1
    end
  end
  return table.concat(lines,'\r\n')..'\r\n',count
end
return M
