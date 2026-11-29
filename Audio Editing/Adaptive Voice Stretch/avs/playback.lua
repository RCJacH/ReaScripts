-- @noindex
-- Audition through the project transport, using the take's actual native mapping.
local Host,Map,State=require('avs.host'),require('avs.time_map'),require('avs.state')
local M={}
local function live(s) return s.r.ValidatePtr(s.target.project,'ReaProject*') end
local pending={}
local function restore_repeat(s)
  if s.repeat_restore==1 and s.r.GetSetRepeatEx(s.target.project,-1)==0 then
    s.r.GetSetRepeatEx(s.target.project,1)
  end
end
function M.has_pending_cleanup() return next(pending)~=nil end
-- Cleanup owns only the temporary Repeat override, never the transport. It can
-- outlive the audition/window and must keep referring to the original project.
function M.cleanup()
  for s in pairs(pending) do
    if not live(s) then pending[s]=nil
    elseif s.r.GetPlayStateEx(s.target.project)&4==0 then
      restore_repeat(s); pending[s]=nil
    elseif s.r.GetSetRepeatEx(s.target.project,-1)~=0 then
      pending[s]=nil -- The user has already restored Repeat.
    end
  end
  return not M.has_pending_cleanup()
end
function M.stop(s,stop_transport)
  if not s or s.closed then return end
  if live(s) then
    local r,project=s.r,s.target.project
    local state=r.GetPlayStateEx(project)
    if state&4~=0 then
      if s.repeat_restore==1 and r.GetSetRepeatEx(project,-1)==0 then pending[s]=true end
    else
      local stop=stop_transport~=false and (s.finish or stop_transport=='all') and state&3~=0
      if stop and stop_transport~='all' then
        -- A seek may happen immediately before window close, without an update.
        stop=math.abs(r.GetCursorPositionEx(project)-s.start)<=1e-7
        if stop and s.last_position then stop=r.GetPlayPositionEx(project)>=s.last_position-.05 end
      end
      if stop then r.OnStopButtonEx(project) end
      restore_repeat(s)
    end
  end
  s.closed=true
end
function M.start(r,target,cache,source_start,source_finish)
  local project=target.project
  assert(r.EnumProjects(-1)==project,'Switch back to the loaded project before playback')
  assert(r.GetPlayStateEx(project)&4==0,'Stop recording before auditioning')
  M.cleanup() -- Retire an older override before this audition captures Repeat.
  assert(source_start>=0 and source_start<cache.baseline.source_duration,'Invalid playback source position')
  assert(not source_finish or (source_finish>source_start and source_finish<=cache.baseline.source_duration),'Invalid playback source range')
  local native=Host.snapshot(r,target.item,target.take)
  assert(Host.same_snapshot(native,cache.last_applied.take_state),'Item timing changed; load or adopt it before auditioning')
  local map=State.linear_snapshot(native)
  local position=r.GetMediaItemInfo_Value(target.item,'D_POSITION')
  local s={r=r,target=target,native=native,item_position=position,
    start=position+Map.forward(map,source_start),
    finish=source_finish and position+Map.forward(map,source_finish),
    project_state=r.GetProjectStateChangeCount(project)}
  local ok,err=xpcall(function()
    if r.GetPlayStateEx(project)~=0 then r.OnStopButtonEx(project) end
    -- One-shot segment playback must not wrap around an existing loop selection.
    if s.finish then
      s.repeat_restore=r.GetSetRepeatEx(project,-1)
      if s.repeat_restore==1 then r.GetSetRepeatEx(project,0) end
    end
    r.SetEditCurPos2(project,s.start,true,false)
    assert(math.abs(r.GetCursorPositionEx(project)-s.start)<1e-7,'REAPER could not move to the playback position')
    r.OnPlayButtonEx(project)
  end,debug.traceback)
  if not ok then M.stop(s); error(err,0) end
  return s
end
function M.update(s)
  if s.closed or not live(s) then s.closed=true; return false end
  local r,t=s.r,s.target
  local state=r.GetPlayStateEx(t.project)
  -- Recording takes ownership immediately; restoration has its own lifetime.
  if state&4~=0 then M.stop(s,false); return false end
  if state&3==0 then M.stop(s,false); return false end
  if r.EnumProjects(-1)~=t.project or not r.ValidatePtr2(t.project,t.item,'MediaItem*')
    or not r.ValidatePtr2(t.project,t.take,'MediaItem_Take*') or r.GetActiveTake(t.item)~=t.take then
    M.stop(s); return false
  end
  -- Moving the edit cursor relinquishes ownership to the user's transport action.
  if math.abs(r.GetCursorPositionEx(t.project)-s.start)>1e-7 then M.stop(s,false); return false end
  local version=r.GetProjectStateChangeCount(t.project)
  if version~=s.project_state then
    local ok,native=pcall(Host.snapshot,r,t.item,t.take)
    if not ok or not Host.same_snapshot(native,s.native)
      or math.abs(r.GetMediaItemInfo_Value(t.item,'D_POSITION')-s.item_position)>1e-7 then
      M.stop(s); return false
    end
    s.project_state=version
  end
  if state&2~=0 then return true end -- Resume the same bounded audition after pause.
  local position=r.GetPlayPositionEx(t.project)
  if s.last_position and position<s.last_position-.05 then M.stop(s,false); return false end
  if position>=s.start then s.last_position=position end
  if s.finish and position>=s.finish then M.stop(s); return false end
  return true
end
return M
