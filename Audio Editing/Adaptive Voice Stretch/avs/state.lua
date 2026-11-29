-- @noindex
-- Canonical, pure take-state schema and safe serialization. No REAPER calls.
local C,Codec,Map,Timing=require('avs.config'),require('avs.codec'),require('avs.time_map'),require('avs.timing')
local M={schema_version=C.schema_version,analysis_version=C.analysis_version}
local function positive(v) return type(v)=='number' and v==v and v>0 and v<math.huge end
local function close(a,b) return type(a)=='number' and type(b)=='number' and math.abs(a-b)<1e-7 end
function M.snapshot_valid(s)
  assert(type(s)=='table' and positive(s.length) and positive(s.rate),'Invalid native take snapshot')
  assert(type(s.offset)=='number' and s.offset>=0 and s.offset<math.huge,'Invalid native source offset')
  assert(s.preserve_pitch==0 or s.preserve_pitch==1,'Invalid pitch-preserve state')
  assert(type(s.markers)=='table','Missing native markers')
  Codec.array(s.markers)
  for _,key in ipairs{'pitch_mode','stretch_flags','pitch','channel_mode'} do
    local v=s[key]
    assert(v==nil or (type(v)=='number' and v==v and math.abs(v)<math.huge),'Invalid native configuration')
  end
  local prev
  for _,p in ipairs(s.markers) do
    assert(type(p.pos)=='number' and p.pos==p.pos and math.abs(p.pos)<math.huge
      and type(p.source)=='number' and p.source==p.source and math.abs(p.source)<math.huge,'Invalid native marker')
    assert(type(p.slope)=='number' and p.slope==p.slope and math.abs(p.slope)<math.huge,'Invalid marker slope')
    if prev then assert(p.pos>prev.pos and p.source>prev.source,'Reversed native marker order') end
    prev=p
  end
  return s
end
function M.linear_snapshot(s)
  M.snapshot_valid(s)
  for _,p in ipairs(s.markers) do assert(math.abs(p.slope)<1e-12,'Nonlinear stretch marker slopes are unsupported') end
  if #s.markers==0 then return Map.linear(s.length*s.rate,s.length) end
  local points={}
  for _,p in ipairs(s.markers) do points[#points+1]={source=p.source-s.offset,destination=p.pos/s.rate} end
  assert(close(points[1].source,0) and close(points[1].destination,0)
    and close(points[#points].destination,s.length),
    'Existing stretch markers must include both item boundaries; partial mappings are unsupported')
  points[1].source,points[1].destination=0,0
  return Map.new(points)
end
function M.settings(options)
  local o=C.copy(options or {})
  assert(o.protect_plosives==nil or type(o.protect_plosives)=='boolean','Invalid plosive protection setting')
  local policies=o.policies or C.copy(C.policies)
  for _,class in ipairs(C.classes) do
    local p=policies[class]
    assert(type(p)=='table','Missing duration policy: '..class)
    for _,key in ipairs{'compression','expansion'} do
      assert(type(p[key])=='number' and p[key]==p[key] and math.abs(p[key])<math.huge,'Invalid duration exponent')
    end
    assert(positive(p.compliance),'Invalid allocation compliance')
    assert(p.min==nil or (positive(p.min) and p.min<=1),'Invalid minimum duration ratio')
    assert(p.max==nil or (positive(p.max) and p.max>=1),'Invalid maximum duration ratio')
  end
  return {speed=o.speed or 1,adaptivity=o.adaptivity==nil and 1 or o.adaptivity,
    protect_plosives=o.protect_plosives~=false,policies=policies}
end
function M.new(identity,baseline,result,options)
  local b=C.copy(baseline)
  b.mapping=b.mapping or M.linear_snapshot(b)
  b.source_duration=b.mapping.points[#b.mapping.points].source
  local state={schema_version=M.schema_version,analysis_version=M.analysis_version,classifier_settings=C.classifier_settings(),
    identity=C.copy(identity),source_range={start=b.offset,finish=b.offset+b.source_duration},baseline=b,
    reference={mapping=C.copy(b.mapping),duration=Map.duration(b.mapping)},
    segments=C.copy(result.segments),anchors=C.copy(result.anchors),analysis_settings=C.copy(result.analysis_settings),
    channel=result.channel or 1,options=M.settings(options),
    last_applied={requested_speed=1,achieved_duration=b.length,mapping=C.copy(b.mapping),
      take_state=C.copy(b),source_range={start=b.offset,finish=b.offset+b.source_duration}}}
  state.last_applied.take_state.mapping=nil
  state.last_applied.take_state.source_duration=nil
  return M.validate(state)
end
function M.validate(d)
  assert(type(d)=='table' and d.schema_version==M.schema_version,'Unsupported take-state schema version')
  assert(d.analysis_version==2 or d.analysis_version==3 or d.analysis_version==4,'Incompatible acoustic analysis version; reanalysis required')
  if d.classifier_settings then
    assert(type(d.classifier_settings)=='table','Invalid classifier settings')
    for key,value in pairs(d.classifier_settings) do
      assert(type(key)=='string' and type(value)=='number' and value==value and math.abs(value)<math.huge,'Invalid classifier setting')
    end
  end
  local b=M.snapshot_valid(d.baseline)
  assert(positive(b.source_duration),'Missing initial source duration')
  Map.validate(b.mapping); assert(close(Map.duration(b.mapping),b.length),'Initial mapping duration mismatch')
  assert(close(b.mapping.points[1].source,0) and close(b.mapping.points[1].destination,0)
    and close(b.mapping.points[#b.mapping.points].source,b.source_duration),'Initial mapping/source range mismatch')
  assert(Map.equal(b.mapping,M.linear_snapshot(b),1e-7,true),'Initial mapping/native snapshot mismatch')
  assert(type(d.identity)=='table' and type(d.identity.path)=='string' and d.identity.path~=''
    and positive(d.identity.length) and positive(d.identity.sample_rate) and positive(d.identity.channels),'Invalid source identity')
  assert(d.source_range and close(d.source_range.start,b.offset)
    and close(d.source_range.finish,b.offset+b.source_duration),'Invalid analyzed source range')
  Timing.validate(d.segments,b.source_duration)
  Map.validate(d.reference.mapping)
  assert(close(d.reference.mapping.points[1].source,0) and close(d.reference.mapping.points[1].destination,0)
    and close(d.reference.mapping.points[#d.reference.mapping.points].source,b.source_duration),'Reference/source range mismatch')
  assert(close(d.reference.duration,Map.duration(d.reference.mapping)),'Reference actual duration mismatch')
  assert(d.reference.adopted==nil or type(d.reference.adopted)=='boolean','Invalid reference adoption flag')
  for key,value in pairs(C.analysis) do
    assert(type(d.analysis_settings)=='table' and type(d.analysis_settings[key])==type(value)
      and d.analysis_settings[key]==d.analysis_settings[key] and math.abs(d.analysis_settings[key])<math.huge,'Invalid analysis settings')
  end
  assert(positive(d.analysis_settings.hop) and positive(d.analysis_settings.sample_rate),'Invalid analysis sampling settings')
  -- Stored anchors are derived caches, never an independently authoritative edit.
  d.anchors=Timing.anchors(d.segments,d.analysis_settings)
  if d.detected_segments then
    Timing.validate(d.detected_segments,b.source_duration)
    if Codec.encode(d.detected_segments)==Codec.encode(d.segments) then
      d.detected_segments=nil; d.detected_anchors=nil; d.segmentation_edited=nil
    else
      d.detected_anchors=Timing.anchors(d.detected_segments,d.analysis_settings)
      d.segmentation_edited=true
    end
  else d.detected_anchors=nil; d.segmentation_edited=nil end
  d.options=M.settings(d.options)
  d.channel=d.channel or 1
  assert(positive(d.channel) and d.channel%1==0 and d.channel<=d.identity.channels,'Invalid analysis channel')
  -- Validate current policies even if the requested target is infeasible.
  local map,err=Timing.from_reference(d.segments,d.reference.mapping,b.length,d.options.speed,
    {anchors=d.anchors,source_rate=b.rate,policies=d.options.policies,adaptivity=d.options.adaptivity,
      protect_plosives=d.options.protect_plosives,accepted_reference=d.reference.adopted==true})
  assert(map or (err and err.message),'Invalid allocation settings')
  if d.last_applied then
    local last=d.last_applied
    M.snapshot_valid(last.take_state); Map.validate(last.mapping)
    assert(positive(last.requested_speed) and positive(last.achieved_duration)
      and close(last.achieved_duration,last.take_state.length)
      and close(Map.duration(last.mapping),last.achieved_duration),'Invalid last-applied duration')
    assert(Map.equal(last.mapping,M.linear_snapshot(last.take_state),1e-7,true),'Last-applied map/snapshot mismatch')
    assert(close(last.mapping.points[#last.mapping.points].source,b.source_duration),'Last-applied source range mismatch')
    assert(close(last.take_state.offset,b.offset),'Last-applied native source offset changed')
    if last.source_range then
      assert(close(last.source_range.start,d.source_range.start) and close(last.source_range.finish,d.source_range.finish),'Last-applied analyzed range mismatch')
    end
  end
  return d
end
function M.encode(d)
  M.validate(d)
  local text=Codec.encode(d)
  assert(#text<=8*1024*1024,'Take analysis exceeds the 8 MiB cache limit; use a shorter source range')
  return text
end
function M.decode(text)
  if text==nil or text=='' then return nil,'No saved take analysis.' end
  local d,err=Codec.decode(text)
  if not d then return nil,'Malformed saved take analysis: '..tostring(err) end
  local ok,message=pcall(M.validate,d)
  if not ok then return nil,tostring(message) end
  return d
end
-- The previous cache used baseline timeline seconds for acoustic coordinates.
-- Migrate on read; do not write or adopt current external edits during migration.
function M.migrate(old)
  assert(old.version==1 and old.analysis_version==1,'Unsupported legacy cache version')
  local b=C.copy(old.baseline); b.mapping=M.linear_snapshot(b)
  -- Legacy references were always linear, even if the saved original markers were not.
  assert(#b.markers==0,'Legacy caches with pre-existing markers require explicit reanalysis')
  b.source_duration=b.length*b.rate
  local function source_segments(segments)
    local out=C.copy(segments)
    for _,s in ipairs(out) do s.start=s.start*b.rate; s.finish=s.finish*b.rate end
    return out
  end
  local d=M.new(old.identity,b,{segments=source_segments(old.segments),anchors=old.anchors,
    analysis_settings=old.analysis_settings,channel=old.channel},old.options)
  d.analysis_version=2; d.classifier_settings=nil -- Coordinate migration does not rerun the detector.
  if old.generated then
    local snapshot=assert(Codec.decode(old.generated),'Invalid legacy take signature')
    d.last_applied={requested_speed=old.options and old.options.speed or 1,achieved_duration=snapshot.length,
      mapping=M.linear_snapshot(snapshot),take_state=snapshot,source_range=C.copy(d.source_range)}
  end
  if old.detected_segments then
    d.detected_segments=source_segments(old.detected_segments); d.detected_anchors=C.copy(old.detected_anchors or old.anchors)
    d.segmentation_edited=old.segmentation_edited
  end
  return M.validate(d)
end
return M
