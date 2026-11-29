-- @noindex
-- Pure external-edit comparison. Marker indices are never correspondence keys.
local C,Codec,Map,State=require('avs.config'),require('avs.codec'),require('avs.time_map'),require('avs.state')
local M={}
local TakeConfig=require('avs.take_config')
function M.tolerances(sample_rate)
  local c=C.edit_tolerances
  return {numeric=c.numeric,slope=c.slope,
    source=math.max(c.numeric,math.min(c.maximum_source,c.source_sample_fraction/sample_rate))}
end
local function native_points(snapshot,offset)
  local out={}
  for _,p in ipairs(snapshot.markers) do
    out[#out+1]={source=p.source-offset,destination=p.pos/snapshot.rate,slope=p.slope}
  end
  return out
end
-- Exact source matches first; only isolated, one-to-one remaining tolerance
-- matches are allowed. This avoids confusing nearby inserted knots with old ones.
function M.correspond(previous,current,tolerance)
  local matches,used_old,used_new={}, {}, {}
  local exact={}
  for i,p in ipairs(previous) do exact[p.source]=i end
  for j,p in ipairs(current) do
    local i=exact[p.source]
    if i then matches[#matches+1]={previous=previous[i],current=p}; used_old[i]=true; used_new[j]=true end
  end
  local old,new={},{}
  for i,p in ipairs(previous) do if not used_old[i] then old[#old+1]=p end end
  for j,p in ipairs(current) do if not used_new[j] then new[#new+1]=p end end
  local candidates,hits={},{}
  local lo,hi=1,0
  local ambiguous=false
  for j,p in ipairs(new) do
    while lo<=#old and old[lo].source<p.source-tolerance do lo=lo+1 end
    hi=math.max(hi,lo-1)
    while hi<#old and old[hi+1].source<=p.source+tolerance do hi=hi+1 end
    if hi==lo then candidates[j]=lo; hits[lo]=(hits[lo] or 0)+1
    elseif hi>lo then ambiguous=true end
  end
  local matched_old,matched_new={},{}
  for j,i in pairs(candidates) do
    if hits[i]==1 then
      matches[#matches+1]={previous=old[i],current=new[j]}; matched_old[i]=true; matched_new[j]=true
    else ambiguous=true end
  end
  local inserted,deleted={},{}
  for i,p in ipairs(old) do if not matched_old[i] then deleted[#deleted+1]=p end end
  for j,p in ipairs(new) do if not matched_new[j] then inserted[#inserted+1]=p end end
  table.sort(matches,function(a,b) return a.previous.source<b.previous.source end)
  return matches,inserted,deleted,ambiguous
end
function M.required_boundaries(data)
  local out={{source=0,anchor=true}}
  local anchors={}
  for _,i in ipairs(data.anchors) do anchors[i]=true end
  for i,s in ipairs(data.segments) do out[#out+1]={source=s.finish,anchor=anchors[i+1] or false} end
  return out
end
local function required(points,source,tolerance)
  local lo,hi=1,#points
  while lo<hi do local mid=(lo+hi)//2; if points[mid].source<source then lo=mid+1 else hi=mid end end
  for _,i in ipairs{lo-1,lo} do
    if points[i] and math.abs(points[i].source-source)<=tolerance then return points[i] end
  end
end
-- Normalize a fully bounded native map, preserving every internal control point.
-- Only the fixed analyzed endpoints are snapped within native numeric tolerance.
function M.normalize(snapshot,data)
  local map=State.linear_snapshot(snapshot)
  local p=map.points
  local e=C.edit_tolerances.numeric
  assert(math.abs(snapshot.offset-data.baseline.offset)<=e,'Source offset changed')
  assert(math.abs(p[1].source)<=e and math.abs(p[#p].source-data.baseline.source_duration)<=e,
    'Effective analyzed source range changed')
  assert(math.abs(p[#p].destination-snapshot.length)<=e,'Item endpoint coverage is unknown')
  p[1].source,p[1].destination=0,0
  p[#p].source,p[#p].destination=data.baseline.source_duration,snapshot.length
  return Map.validate(map)
end
function M.compare(data,current,identity)
  local tol=M.tolerances(data.identity.sample_rate)
  local result={status='unchanged',moved={},inserted={},deleted={},matches={},
    missing_required_boundaries={},configuration_changes={},reasons={},can_rebase=false,mapping_equivalent=false,
    playrate_changed=false,duration_changed=false,source_range_changed=false,
    unsupported_slopes=false,source_identity_changed=false,render_settings_changed=false,
    changed=false,tolerances=tol,current_state=C.copy(current)}
  local function reason(message) result.reasons[#result.reasons+1]=message end
  if Codec.encode(identity or data.identity)~=Codec.encode(data.identity) then
    result.source_identity_changed=true; result.status='incompatible_source'; result.changed=true
    reason('The audio source identity changed; saved analysis cannot be reused.'); return result
  end
  local previous=data.last_applied and data.last_applied.take_state or data.baseline
  local valid,message=pcall(function() State.snapshot_valid(previous); State.snapshot_valid(current) end)
  if not valid then result.status='invalid_mapping'; result.changed=true; reason(tostring(message)); return result end
  local time_tolerance=math.max(tol.numeric,tol.source/math.max(previous.rate,current.rate))
  result.playrate_changed=math.abs(previous.rate-current.rate)>tol.numeric
  result.duration_changed=math.abs(previous.length-current.length)>time_tolerance
  result.source_range_changed=math.abs(current.offset-data.baseline.offset)>tol.numeric
  for _,p in ipairs(current.markers) do if math.abs(p.slope)>=tol.slope then result.unsupported_slopes=true end end
  local old_points,new_points=native_points(previous,data.baseline.offset),native_points(current,data.baseline.offset)
  local ambiguous
  result.matches,result.inserted,result.deleted,ambiguous=M.correspond(old_points,new_points,tol.source)
  for _,pair in ipairs(result.matches) do
    if math.abs(pair.previous.destination-pair.current.destination)>time_tolerance then result.moved[#result.moved+1]=pair end
  end
  result.topology_changed=#result.inserted>0 or #result.deleted>0
  result.ambiguous_sources=ambiguous or (#result.inserted>0 and #result.deleted>0)
  local boundaries=M.required_boundaries(data)
  for _,p in ipairs(result.deleted) do
    local boundary=required(boundaries,p.source,tol.source)
    if boundary then result.missing_required_boundaries[#result.missing_required_boundaries+1]=C.copy(boundary) end
  end
  local config_changed=false
  local config_keys={preserve_pitch='B_PPITCH',pitch_mode='I_PITCHMODE',stretch_flags='I_STRETCHFLAGS',
    pitch='D_PITCH',channel_mode='I_CHANMODE'}
  for _,key in ipairs{'preserve_pitch','pitch_mode','stretch_flags','pitch','channel_mode'} do
    local equal=TakeConfig.equal(current,previous,key,tol.numeric)
    if not equal then
      config_changed=true
      result.configuration_changes[#result.configuration_changes+1]={field=key,api_key=config_keys[key],
        expected=previous[key],actual=current[key]}
    elseif previous[key]~=nil and previous[key]~=current[key] and (key=='pitch_mode' or key=='stretch_flags') then
      result.render_settings_changed=true
    end
  end
  if result.playrate_changed and current.preserve_pitch~=1 then config_changed=true end
  local ok,map=pcall(M.normalize,current,data)
  if ok then
    result.mapping=map
    result.effective_speed=data.baseline.length/current.length
    local old_ok,old_map=pcall(M.normalize,previous,data)
    result.mapping_equivalent=old_ok and Map.equal(old_map,map,time_tolerance) or false
  elseif not result.unsupported_slopes then
    result.source_range_changed=true
    reason(tostring(map))
  end
  if result.unsupported_slopes then reason('Nonlinear stretch marker slopes are unsupported.') end
  if result.source_range_changed then reason('Source offset, item endpoint coverage or analyzed source range changed.') end
  if #result.missing_required_boundaries>0 then
    reason(string.format('%d required acoustic boundary/anchor marker(s) deleted. Adaptive regeneration would recreate them.',#result.missing_required_boundaries))
  end
  if result.ambiguous_sources then reason('Marker source movement or simultaneous insertion/deletion is ambiguous; no marker identity was inferred.') end
  if config_changed then
    for _,change in ipairs(result.configuration_changes) do
      local function value(v) return v==nil and 'missing' or string.format('%.17g',v) end
      reason(string.format('Take setting %s changed: saved %s, current %s.',
        change.api_key,value(change.expected),value(change.actual)))
    end
    if result.playrate_changed and current.preserve_pitch~=1 then
      reason('A take-rate change requires Preserve pitch enabled (B_PPITCH=1).')
    end
  end
  if result.effective_speed and (result.effective_speed<.5-1e-12 or result.effective_speed>2+1e-12) then
    reason('Edited duration is outside the supported overall speed range of 0.5x to 2x.')
  end
  if #result.reasons>0 then
    if result.unsupported_slopes then result.status='unsupported_slopes'
    elseif #result.missing_required_boundaries>0 then result.status='required_boundary_deleted'
    elseif result.ambiguous_sources then result.status='ambiguous_edit'
    elseif result.source_range_changed then result.status='incompatible_range'
    elseif config_changed then result.status='unsupported_configuration'
    else result.status='unsupported_duration' end
  elseif result.topology_changed or #result.moved>0 or result.playrate_changed or result.duration_changed then
    result.status='supported_edit'; result.can_rebase=true
  end
  result.changed=result.status~='unchanged'
  return result
end
function M.summary(changes)
  if changes.status=='unchanged' then
    return 'No external timing changes detected.'..(changes.render_settings_changed
      and ' Current take stretch-quality settings will be retained.' or '')
  end
  local counts=string.format('Moved: %d | inserted: %d | deleted: %d.',#changes.moved,#changes.inserted,#changes.deleted)
  if changes.can_rebase then return 'Manual timing changes detected. '..counts..' Adopt Current Timing before adaptive adjustment.' end
  return 'Adaptive recalculation blocked. '..counts..' '..table.concat(changes.reasons,' ')
end
return M
