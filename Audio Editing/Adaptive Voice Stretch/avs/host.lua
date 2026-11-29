-- @noindex
local Codec, Config = require('avs.codec'), require('avs.config')
local Map,State=require('avs.time_map'),require('avs.state')
local Edits=require('avs.external_edits')
local TakeConfig=require('avs.take_config')
local M = {}
M.key = 'P_EXT:RC_ADAPTIVE_VOICE_STRETCH_V2'
M.legacy_key = 'P_EXT:RC_ADAPTIVE_VOICE_STRETCH_V1'
local function near(a, b) return math.abs(a - b) < 1e-7 end

function M.markers(r, take)
  local out = {}
  for i = 0, r.GetTakeNumStretchMarkers(take) - 1 do
    local idx, pos, src = r.GetTakeStretchMarker(take, i)
    assert(idx >= 0, 'Cannot read stretch marker')
    out[#out + 1] = { pos = pos, source = src, slope = r.GetTakeStretchMarkerSlope(take, i) }
  end
  return out
end

-- Destination marker units are take seconds (item-relative seconds * take rate).
-- Source marker units are absolute PCM source seconds, including D_STARTOFFS.
function M.coordinates(mapping, baseline)
  local map=Map.validate(mapping.map or (mapping.points and mapping) or {points=mapping.markers})
  local out = {}
  for i, p in ipairs(map.points) do
    out[i] = { pos = p.destination * baseline.rate,
      source = baseline.offset + p.source, slope = 0 }
  end
  return out
end

function M.snapshot(r, item, take)
  local snapshot={ length = r.GetMediaItemInfo_Value(item, 'D_LENGTH'),
    rate = r.GetMediaItemTakeInfo_Value(take, 'D_PLAYRATE'),
    offset = r.GetMediaItemTakeInfo_Value(take, 'D_STARTOFFS'),
    preserve_pitch = r.GetMediaItemTakeInfo_Value(take, 'B_PPITCH'),
    markers = M.markers(r, take) }
  for name,key in pairs{pitch_mode='I_PITCHMODE',stretch_flags='I_STRETCHFLAGS',pitch='D_PITCH',channel_mode='I_CHANMODE'} do
    snapshot[name]=r.GetMediaItemTakeInfo_Value(take,key)
  end
  return snapshot
end

function M.initial(r,item,take)
  local b=M.snapshot(r,item,take)
  b.mapping=State.linear_snapshot(b)
  b.source_duration=b.mapping.points[#b.mapping.points].source
  return b
end

function M.same_snapshot(a,b,tolerance)
  tolerance=tolerance or 1e-7
  if not pcall(State.snapshot_valid,a) or not pcall(State.snapshot_valid,b) then return false end
  -- Compare timing and source interpretation; render quality modes may change.
  for _,field in ipairs{'length','rate','offset','preserve_pitch','pitch_mode','stretch_flags','pitch','channel_mode'} do
    -- Legacy snapshots did not record the optional stretch configuration.
    -- Unknown expected fields are skipped until the first complete readback.
    if b[field]~=nil then
      if not TakeConfig.equal(a,b,field,tolerance) then return false end
    end
  end
  if #a.markers~=#b.markers then return false end
  for i,p in ipairs(a.markers) do
    local q=b.markers[i]
    if math.abs(p.pos-q.pos)>tolerance or math.abs(p.source-q.source)>tolerance
      or math.abs(p.slope-q.slope)>tolerance then return false end
  end
  return true
end

function M.external_changes(r,item,take,data,identity)
  local actual=M.snapshot(r,item,take)
  if not identity and r.GetMediaItemTake_Source then
    local ok,source=pcall(function()
      local source=r.GetMediaItemTake_Source(take)
      assert(not r.GetMediaSourceParent(source),'Reversed/section sources are unsupported')
      return M.source_identity(r,source)
    end)
    identity=ok and source or {}
  end
  return Edits.compare(data,actual,identity)
end
function M.can_apply(r,item,take,data)
  local changes=M.external_changes(r,item,take,data)
  return changes.status=='unchanged',changes.changed and Edits.summary(changes) or nil,changes
end

function M.store(r,take,data)
  local text=State.encode(data)
  assert(r.GetSetMediaItemTakeInfo_String(take,M.key,text,true),'Cannot save take analysis')
  local ok,readback=r.GetSetMediaItemTakeInfo_String(take,M.key,'',false)
  assert(ok and readback==text,'Take analysis readback did not match the committed state')
end

function M.write_markers(r, take, markers)
  local count = r.GetTakeNumStretchMarkers(take)
  if count > 0 then assert(r.DeleteTakeStretchMarkers(take, 0, count) == count, 'Cannot clear markers') end
  for _, p in ipairs(markers) do
    local idx = r.SetTakeStretchMarker(take, -1, p.pos, p.source)
    assert(idx >= 0, 'REAPER rejected a stretch marker')
    assert(r.SetTakeStretchMarkerSlope(take, idx, p.slope or 0), 'Cannot set linear marker slope')
    local _, pos, src = r.GetTakeStretchMarker(take, idx)
    assert(near(pos, p.pos) and near(src, p.source), 'REAPER constrained a stretch marker unexpectedly')
  end
end

function M.signature(r, item, take)
  return Codec.encode(M.snapshot(r, item, take))
end

function M.transaction(r, project, item, label, fn)
  local ok, chunk = r.GetItemStateChunk(item, '', false)
  assert(ok, 'Cannot snapshot item for rollback')
  r.Undo_BeginBlock2(project); r.PreventUIRefresh(1)
  local success, result = xpcall(fn, debug.traceback)
  if not success then
    local restored = r.SetItemStateChunk(item, chunk, false)
    if not restored then result = result .. '\nRollback failed; use Undo to restore the item.' end
  end
  r.PreventUIRefresh(-1); r.UpdateArrange()
  r.Undo_EndBlock2(project, success and label or (label .. ' (rolled back)'), -1)
  return success, result
end

function M.apply(r, project, item, take, cache, mapping, options)
  local valid,message=pcall(function()
    State.validate(cache)
    Map.validate(mapping.map)
    assert(near(mapping.map.points[1].source,0) and near(mapping.map.points[1].destination,0)
      and near(mapping.map.points[#mapping.map.points].source,cache.baseline.source_duration),'Generated map/source range mismatch')
    assert(near(Map.duration(mapping.map),mapping.duration),'Generated map/duration mismatch')
  end)
  if not valid then return false,message end
  local allowed,reason=M.can_apply(r,item,take,cache)
  if not allowed then return false,reason end
  local intended=M.snapshot(r,item,take)
  local native_rate=intended.rate
  intended.length=mapping.duration
  intended.offset=cache.baseline.offset; intended.preserve_pitch=1
  intended.markers=M.coordinates(mapping,{rate=native_rate,offset=cache.baseline.offset})
  local next_cache=Config.copy(cache)
  local success,result=M.transaction(r, project, item, 'Adaptive Voice Stretch', function()
    local b = cache.baseline
    assert(r.SetMediaItemTakeInfo_Value(take, 'D_PLAYRATE', native_rate), 'Cannot set take rate')
    assert(r.SetMediaItemTakeInfo_Value(take, 'D_STARTOFFS', b.offset), 'Cannot set source offset')
    assert(r.SetMediaItemTakeInfo_Value(take, 'B_PPITCH', 1), 'Cannot preserve pitch')
    assert(r.SetMediaItemInfo_Value(item, 'D_LENGTH', mapping.duration), 'Cannot set item duration')
    M.write_markers(r, take, intended.markers)
    local actual=M.snapshot(r,item,take)
    local actual_map=State.linear_snapshot(actual)
    assert(M.same_snapshot(actual,intended) and Map.equal(actual_map,mapping.map,1e-7,true),
      'Applied take state does not match the intended mapping or stretch configuration')
    next_cache.last_applied={requested_speed=options.speed,achieved_duration=actual.length,
      mapping=actual_map,take_state=actual,source_range=Config.copy(cache.source_range)}
    next_cache.options=State.settings(options)
    M.store(r,take,next_cache)
  end)
  if success then cache.last_applied=next_cache.last_applied; cache.options=next_cache.options end
  return success,result
end

function M.adopt_timing(r,project,item,take,cache,options)
  local changes=M.external_changes(r,item,take,cache)
  if not changes.can_rebase then return false,Edits.summary(changes),changes end
  local next_cache=Config.copy(cache)
  local map=changes.mapping
  -- Validate every acoustic edge/anchor without adding physical control points.
  for _,segment in ipairs(cache.segments) do Map.interval(map,segment.start,segment.finish) end
  for _,index in ipairs(cache.anchors) do
    Map.forward(map,index>#cache.segments and cache.baseline.source_duration or cache.segments[index].start)
  end
  local speed=math.max(.5,math.min(2,changes.effective_speed))
  next_cache.reference={mapping=Config.copy(map),duration=Map.duration(map),adopted=true}
  next_cache.last_applied={requested_speed=speed,achieved_duration=changes.current_state.length,
    mapping=Config.copy(map),take_state=Config.copy(changes.current_state),source_range=Config.copy(cache.source_range)}
  next_cache.options=State.settings(options or cache.options); next_cache.options.speed=speed
  local success,message=M.transaction(r,project,item,'Adopt Adaptive Voice Stretch current timing',function()
    assert(M.same_snapshot(M.snapshot(r,item,take),changes.current_state),'Take changed before reference adoption')
    M.store(r,take,next_cache)
    assert(M.same_snapshot(M.snapshot(r,item,take),changes.current_state),'Reference adoption unexpectedly changed native timing')
  end)
  if success then
    cache.reference=next_cache.reference; cache.last_applied=next_cache.last_applied; cache.options=next_cache.options
  end
  return success,message,changes
end

function M.reset(r, project, item, take, cache)
  local next_cache=Config.copy(cache)
  local success,result=M.transaction(r, project, item, 'Reset Adaptive Voice Stretch', function()
    local b = cache.baseline
    assert(r.SetMediaItemTakeInfo_Value(take, 'D_PLAYRATE', b.rate))
    assert(r.SetMediaItemTakeInfo_Value(take, 'D_STARTOFFS', b.offset))
    assert(r.SetMediaItemTakeInfo_Value(take, 'B_PPITCH', b.preserve_pitch))
    assert(r.SetMediaItemInfo_Value(item, 'D_LENGTH', b.length))
    M.write_markers(r, take, b.markers)
    local actual=M.snapshot(r,item,take)
    assert(M.same_snapshot(actual,b),'Initial take restoration did not match')
    next_cache.last_applied={requested_speed=1,achieved_duration=actual.length,
      mapping=State.linear_snapshot(actual),take_state=actual,source_range=Config.copy(cache.source_range)}
    next_cache.options=State.settings(cache.options); next_cache.options.speed=1
    next_cache.reference={mapping=Config.copy(b.mapping),duration=Map.duration(b.mapping)}
    M.store(r,take,next_cache)
  end)
  if success then cache.last_applied=next_cache.last_applied; cache.options=next_cache.options; cache.reference=next_cache.reference end
  return success,result
end

-- Use metadata and distributed file probes without platform shell commands/dependencies.
-- This detects normal replacements; a deliberately in-place edit outside probes needs Reanalyze.
function M.source_identity(r, source)
  local path = r.GetMediaSourceFileName(source)
  assert(path ~= '', 'Only file-backed audio sources are supported')
  local f = assert(io.open(path, 'rb'), 'Cannot open source file: ' .. path)
  local size = assert(f:seek('end'))
  local hash = 2166136261
  for i = 0, 15 do
    f:seek('set', math.floor(math.max(0, size - 4096) * i / 15))
    local block = f:read(4096) or ''
    for j = 1, #block do hash = ((hash ~ block:byte(j)) * 16777619) & 0xffffffff end
  end
  f:close()
  local length, qn = r.GetMediaSourceLength(source)
  assert(not qn, 'Beat-based sources are unsupported')
  return { path = path, size = size, probe_hash = hash, length = length,
    sample_rate = r.GetMediaSourceSampleRate(source), channels = r.GetMediaSourceNumChannels(source),
    source_type = r.GetMediaSourceType(source) }
end

function M.inspect(r)
  local project = r.EnumProjects(-1)
  assert(r.CountSelectedMediaItems(project) == 1, 'Select exactly one audio item. Batch processing is not supported yet.')
  local item = r.GetSelectedMediaItem(project, 0)
  assert(r.GetMediaItemInfo_Value(item, 'C_LOCK') == 0, 'Unlock the item before processing')
  assert(r.GetMediaItemInfo_Value(item, 'C_AUTOSTRETCH') == 0, 'Disable automatic item tempo stretching before processing')
  local take = assert(r.GetActiveTake(item), 'No active take')
  assert(not r.TakeIsMIDI(take), 'Select an audio take, not MIDI')
  local source = assert(r.GetMediaItemTake_Source(take), 'Missing media source')
  assert(not r.GetMediaSourceParent(source), 'Reversed/section sources are unsupported')
  assert(r.GetMediaItemTakeInfo_Value(take, 'I_CHANMODE') == 0, 'Use normal take channel mode before analysis')
  local identity = M.source_identity(r, source)
  assert(identity.sample_rate > 0 and identity.channels > 0 and identity.channels <= 64, 'Invalid or unsupported audio source')
  assert(r.GetMediaItemTakeInfo_Value(take, 'D_PLAYRATE') > 0, 'Invalid take playback rate')
  assert(near(r.GetMediaItemTakeInfo_Value(take, 'D_PLAYRATE'), 1)
    or r.GetMediaItemTakeInfo_Value(take, 'B_PPITCH') ~= 0,
    'Non-unity baseline take rates require Preserve pitch enabled before analysis')
  return { project = project, item = item, take = take, identity = identity }
end

function M.range_valid(b, identity)
  return b.offset >= 0 and b.length > 0 and b.rate > 0
    and b.offset + (b.source_duration or b.length*b.rate) <= identity.length + 1 / identity.sample_rate
end

function M.baseline_matches(r, target, cache)
  local ok=pcall(function()
    local b=cache.baseline
    assert(M.range_valid(b,target.identity))
    local offset=r.GetMediaItemTakeInfo_Value(target.take,'D_STARTOFFS')
    assert(near(offset,b.offset),'Source offset changed')
  end)
  return ok
end

-- Source/settings invalidation must not turn a previously generated destination
-- span into the next analysis baseline. Preserve the independent original range.
function M.reanalysis_baseline(r,target)
  local old=M.read(r,target.take)
  if old and M.baseline_matches(r,target,old) then
    local unchanged=M.can_apply(r,target.item,target.take,old)
    if unchanged then return Config.copy(old.baseline),nil,old end
    return nil,'The take was modified externally. Adopt supported edits first, or explicitly reset before reanalysis.'
  end
  local ok,b=pcall(M.initial,r,target.item,target.take)
  if not ok then return nil,b end
  return b
end

function M.read(r,take)
  local _,text=r.GetSetMediaItemTakeInfo_String(take,M.key,'',false)
  if text and text~='' then return State.decode(text) end
  local _,legacy=r.GetSetMediaItemTakeInfo_String(take,M.legacy_key,'',false)
  if not legacy or legacy=='' then return nil,'No saved take analysis.' end
  local old,err=Codec.decode(legacy)
  if not old then return nil,'Malformed legacy analysis: '..tostring(err) end
  local ok,data=pcall(State.migrate,old)
  if not ok then return nil,'Legacy analysis requires reanalysis: '..tostring(data) end
  return data,'Legacy analysis loaded; next commit writes schema 2.'
end
function M.load(r,target)
  local cache,notice=M.read(r,target.take)
  if not cache then return nil,notice end
  if cache.analysis_version~=Config.analysis_version then
    notice=(notice and notice..' ' or '')..'Saved identification uses detector '..cache.analysis_version
      ..'. Explicit Reanalyze uses detector '..Config.analysis_version..'.'
  end
  local identity=not r.GetMediaItemTake_Source and target.identity or nil
  local changes=M.external_changes(r,target.item,target.take,cache,identity)
  if changes.source_identity_changed or not M.baseline_matches(r,target,cache) then
    return nil,'Saved analysis is incompatible; reanalysis/recovery required. '..Edits.summary(changes),true,changes
  end
  return cache,changes.changed and Edits.summary(changes) or (notice or Edits.summary(changes)),changes.changed,changes
end
return M
