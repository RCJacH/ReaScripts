-- @noindex
local Config, Timing, Host, Codec = require('avs.config'),require('avs.timing'),require('avs.host'),require('avs.codec')
local Extraction=require('avs.extraction')
local Segments=require('avs.segments')
local Segmentation=require('avs.segmentation')
local State,Map=require('avs.state'),require('avs.time_map')
local Playback=require('avs.playback')
local M={}; M.__index=M
function M.new(r,options)
  options=options or {}
  return setmetatable({r=r,speed=1,adaptivity=1,protect_plosives=true,
    policies=Config.copy(Config.policies),settings=Config.copy(Config.analysis),
    preview=false,dirty=false,status='Select one audio item, then Analyze.',zoom=1,pan=0,
    join_matching=true,ambiguous_gap=.030,segment_history={},
    extractor=options.extractor or Extraction.new,autoload_waveform=options.autoload_waveform~=false},M)
end
function M:valid()
  local t,r=self.target,self.r
  return t and r.EnumProjects(-1)==t.project
    and r.ValidatePtr2(t.project,t.item,'MediaItem*')
    and r.ValidatePtr2(t.project,t.take,'MediaItem_Take*')
    and r.GetActiveTake(t.item)==t.take
end
function M:options()
  return {speed=self.speed,adaptivity=self.adaptivity,policies=Config.copy(self.policies),
    protect_plosives=self.protect_plosives,anchors=self.cache and self.cache.anchors}
end
function M:recalculate(user_change)
  self.mapping=nil; self.timing_pending=nil
  if not self.cache then return end
  if self.blocked then self.preview=false; self.dirty=false; self.status=self.blocked; return end
  local options=self:options(); options.source_rate=self.cache.baseline.rate
  options.accepted_reference=self.cache.reference.adopted==true
  local ok,map,err=pcall(Timing.from_reference,self.cache.segments,self.cache.reference.mapping,
    self.cache.baseline.length,self.speed,options)
  if not ok then self.status=tostring(map)
  elseif not map then
    self.status=string.format('%s Feasible speed range: %.3fx to %.3fx.',err.message,err.minimum_speed,err.maximum_speed)
  else
    self.mapping=map
    local last=self.cache.last_applied
    self.timing_pending=not last or not Map.equal(map.map,last.mapping,1e-7,true)
    self.status=string.format('%d segments; %d relaxed timing anchors; target %.3f s.',
      #self.cache.segments,#map.relaxed_anchors,map.duration)
  end
  self.dirty=true; self.changed_at=self.r.time_precise()
  if user_change~=false then self.settings_dirty=true end
end
function M:bind()
  self:stop_playback()
  self.view_drag=nil; self.graph_hovered=false
  self.segment_drag=nil; self.edit_position=nil; self.timing_pending=nil
  if self.job then self:cancel() end
  self.pending_visualization=nil
  if self.settings_dirty then self:commit_settings() end
  local ok,target=pcall(Host.inspect,self.r)
  if not ok then self.status=tostring(target); return false end
  self.target=target
  local notice,blocked
  self.cache,notice,blocked,self.changes=Host.load(self.r,target); self.frames=nil
  self.blocked=blocked and notice or nil; self.settings_dirty=false
  self.mapping=nil; self.preview=false; self.dirty=false; self.selected=nil
  self.segment_history={}; self.cache_state=self.r.GetProjectStateChangeCount(target.project)
  if self.cache then
    self.settings=Config.copy(self.cache.analysis_settings)
    local o=self.cache.options
    if o then
      self.speed,self.adaptivity=o.speed,o.adaptivity
      self.policies=Config.copy(o.policies); self.protect_plosives=o.protect_plosives
    else self.speed=1 end
    self:recalculate(false); self.dirty=false
    self.status=tostring(notice)..(blocked and ' Saved segments are preserved.' or ' Saved segments and timing are ready.')
    if self.autoload_waveform then self:reload_visualization('waveform',true) end
  else self.status=tostring(notice)..' Analyze the original source before applying.' end
  return true
end
function M:set_visualization(frames,mode)
  self.frames=frames; self.visualization_mode=mode
  self.waveform_peak=0
  for _,frame in ipairs(frames) do self.waveform_peak=math.max(self.waveform_peak,frame.peak) end
end
function M:reload_visualization(mode,automatic)
  mode=mode or 'diagnostics'
  assert(mode=='waveform' or mode=='diagnostics','Invalid visualization mode')
  if self.job or self.segment_drag or not self.cache or not self:valid() then return false end
  local r,t=self.r,self.target
  if r.GetPlayStateEx(t.project)~=0 then
    if automatic then self.pending_visualization=mode end
    self.status='Saved segments are loaded. Stop transport to load the source waveform.'
    return false
  end
  local ok,identity=pcall(Host.source_identity,r,r.GetMediaItemTake_Source(t.take))
  if not ok or Codec.encode(identity)~=Codec.encode(self.cache.identity) then
    self.status='Source file changed; saved segments were kept. Load and reanalyze the source explicitly.'
    return false
  end
  self.pending_visualization=nil
  self.analysis_signature=Host.signature(r,t.item,t.take)
  local job,message=self.extractor(r,t,self.cache.baseline,Config.copy(self.cache.analysis_settings),
    {mode=mode,channel=self.cache.channel})
  if not job then self.status='Saved segments were kept. Could not reload waveform: '..tostring(message); return false end
  self.job=job; self.job_mode=mode; self.preview=false
  self.status=mode=='waveform' and 'Loading source waveform; saved segments and markers are unchanged.'
    or 'Loading diagnostic features; saved segments and markers are unchanged.'
  return true
end
function M:analyze()
  self:cancel_boundary_drag()
  if self.job then return end
  if not self:valid() then if not self:bind() then return end end
  if self.job then self:cancel() end -- A bind may have started waveform-only loading.
  local r,t=self.r,self.target
  if r.GetPlayStateEx(t.project)~=0 then self.status='Stop playback/recording before analysis.'; return end
  if self.cache and self.cache.segmentation_edited then
    if r.MB('Reanalysis replaces saved segment categories, joins and boundaries with new detection results.\n\n'
      ..'Use Reload waveform / features to refresh the display while keeping corrections.\n\n'
      ..'Replace the corrected segments?', 'Adaptive Voice Stretch',4)~=6 then return end
  end
  -- Refresh source identity and detect external changes before reusing the baseline.
  local ok,fresh=pcall(Host.inspect,r)
  if not ok then self.status=tostring(fresh); return end
  if fresh.take~=t.take then self.status='Use Load selected item to change the analysis target.'; return end
  self.target=fresh; t=fresh
  local current_cache=Host.load(r,t)
  local baseline,message,previous=Host.reanalysis_baseline(r,t)
  if not baseline then self.status=message; return end
  if not Host.range_valid(baseline,t.identity) then
    self.status='The source range crosses a loop boundary or extends beyond the file. Split/trim to one continuous source range.'; return
  end
  if #baseline.markers>0 and not current_cache then
    local answer=r.MB('This take already has a bounded linear stretch-marker mapping. It will become the initial, stable timing reference. Its control points will be preserved when speed changes.\n\nAnalyze this mapping?', 'Adaptive Voice Stretch',4)
    if answer~=6 then return end
  end
  self.preview=false
  self.analysis_baseline=baseline
  self.analysis_previous=previous
  self.analysis_signature=Host.signature(r,t.item,t.take)
  local job,message=self.extractor(r,t,baseline,Config.copy(self.settings))
  if not job then self.status=message; return end
  self.pending_visualization=nil; self.job=job; self.job_mode='analysis'; self.status='Analyzing original source...'
end
function M:cancel()
  self.pending_visualization=nil
  if self.job then self.job.close(); self.job=nil; self.job_mode=nil; self.status='Source loading canceled; saved segments were kept.' end
end
function M:step()
  Playback.cleanup()
  if self.playback and not Playback.update(self.playback) then
    self.status=self.playback.whole_clip and 'Clip audition ended.'
      or (self.playback.finish and 'Segment audition ended.' or 'Playback control returned to REAPER.')
    self.playback=nil
  end
  if self.segment_drag and not self:valid() then self:cancel_boundary_drag() end
  if not self.job and self.pending_visualization and self:valid()
    and self.r.GetPlayStateEx(self.target.project)==0 then
    self:reload_visualization(self.pending_visualization,true)
  end
  if not self.job then self:sync_segments() end
  if self.job then
    if not self:valid() then self:cancel(); return end
    local job=self.job
    local mode=self.job_mode or 'analysis'
    local done,result=job.step()
    if done==nil then self.job=nil; self.job_mode=nil; self.status=tostring(result)
    elseif done then
      self.job=nil; self.job_mode=nil
      if Host.signature(self.r,self.target.item,self.target.take)~=self.analysis_signature then
        self.status='Item timing changed during analysis. Analysis discarded; load the item again.'; return
      end
      if mode~='analysis' then
        self:set_visualization(job.frames,mode)
        self.cache_state=self.r.GetProjectStateChangeCount(self.target.project)
        self.status=mode=='waveform' and 'Source waveform loaded. Saved segments and timing were kept. Reload waveform / features adds diagnostic curves.'
          or 'Source waveform and diagnostic features loaded. Saved segments and timing were kept.'
        return
      end
      local next_cache=State.new(self.target.identity,self.analysis_baseline,result,self:options())
      if self.analysis_previous then
        next_cache.reference=Config.copy(self.analysis_previous.reference)
        next_cache.last_applied=Config.copy(self.analysis_previous.last_applied)
      end
      self:set_visualization(job.frames,'diagnostics')
      self.segment_history={}; self.selected=nil
      -- Persist segmentation only. Diagnostics remain in memory.
      local ok,message=Host.transaction(self.r,self.target.project,self.target.item,'Analyze Adaptive Voice Stretch',function()
        Host.store(self.r,self.target.take,next_cache)
      end)
      if not ok then self.status=message; return end
      self.cache=next_cache; self.blocked=nil; self.settings_dirty=false
      self.cache_state=self.r.GetProjectStateChangeCount(self.target.project)
      self:recalculate(false); self.dirty=false
    end
  elseif not self.playback and not Playback.has_pending_cleanup() and not self.segment_drag and self.preview and self.dirty and not self.interacting and self:valid() and self.mapping
    and self.r.time_precise()-(self.changed_at or 0)>.35 then
    -- Settled-value preview: one transaction after dragging stops, never each frame.
    self:apply(true)
  elseif not self.segment_drag and self.settings_dirty and not self.interacting
    and self.r.time_precise()-(self.changed_at or 0)>.35 then
    self:commit_settings()
  end
end
function M:stop_playback(force)
  if self.playback then Playback.stop(self.playback,force and 'all' or nil); self.playback=nil end
  if force then self.status='Playback stopped.' end
end
function M:play_source(source_start,source_finish)
  if not self.cache or self.job or self.segment_drag then return false end
  if not self:valid() then self.status='Load the audio item again before playback.'; return false end
  if self.target and self.r.GetPlayStateEx(self.target.project)&4~=0 then
    self.status='Stop recording before auditioning.'; return false
  end
  if not self:check_target(true) then return false end
  self:stop_playback()
  local ok,session=pcall(Playback.start,self.r,self.target,self.cache,source_start,source_finish)
  if not ok then self.status='Could not start playback: '..tostring(session); return false end
  self.playback=session
  self.status=source_finish and 'Playing segment through REAPER; playback stops at its end.'
    or 'Playing from the clicked position through REAPER.'
  if self.timing_pending then self.status=self.status..' Using current take timing; calculated changes are pending.' end
  return true
end
function M:play_segment()
  local s=self.cache and self.selected and self.cache.segments[self.selected]
  if not s then return false end
  return self:play_source(s.start,s.finish)
end
function M:play_clip()
  if not self.cache then return false end
  if not self:play_source(0,self.cache.baseline.source_duration) then return false end
  self.playback.whole_clip=true
  self.status=self.status:gsub('Playing segment','Playing clip',1)
  return true
end
function M:check_target(ignore_detection_settings,allow_external)
  if not self:valid() then self.status='The loaded item is unavailable or its project/take changed. Load the item again.'; return false end
  if self.r.GetMediaItemInfo_Value(self.target.item,'C_LOCK')~=0 then self.status='Unlock the item first.'; return false end
  if self.r.GetMediaItemTakeInfo_Value(self.target.take,'I_CHANMODE')~=0
    or self.r.GetMediaItemInfo_Value(self.target.item,'C_AUTOSTRETCH')~=0 then
    self.status='The item configuration changed. Use normal channel mode and no automatic tempo stretching.'; return false
  end
  if self.r.GetPlayStateEx(self.target.project)&4~=0 then self.status='Stop recording before editing the item.'; return false end
  local current,notice,blocked,changes=Host.load(self.r,self.target)
  self.changes=changes
  self.blocked=blocked and notice or nil
  if blocked then self.preview=false; self.mapping=nil; self.dirty=false end
  if not current then self.status=tostring(notice); return false end
  if blocked and not allow_external then self.status=notice; return false end
  if Codec.encode(current.baseline)~=Codec.encode(self.cache.baseline) then
    self.status='The cached baseline changed. Load the item again.'; return false
  end
  if Codec.encode(current.segments)~=Codec.encode(self.cache.segments) then
    self.status='The saved segmentation changed. Load the item again before editing or applying.'; return false
  end
  if not Map.equal(current.reference.mapping,self.cache.reference.mapping,1e-9,true) then
    self.status='The saved reference changed. Load the take again.'; return false
  end
  if not ignore_detection_settings and Codec.encode(self.settings)~=Codec.encode(self.cache.analysis_settings) then
    self.status='Detection settings changed. Reanalyze before applying.'; return false
  end
  -- Re-read metadata/probes immediately before a destructive marker operation.
  local ok,identity=pcall(Host.source_identity,self.r,self.r.GetMediaItemTake_Source(self.target.take))
  if not ok or Codec.encode(identity)~=Codec.encode(self.cache.identity) then
    self.status='Source file changed; load and reanalyze it first.'; return false
  end
  return true
end
-- REAPER Undo/Redo can restore a previous P_EXT segmentation. Refresh the editor
-- when project state changes, without analyzing audio or overwriting that undo.
function M:sync_segments()
  if not self.cache or not self:valid() then return end
  local state=self.r.GetProjectStateChangeCount(self.target.project)
  if state==self.cache_state then return end
  self.cache_state=state
  local was_blocked=self.blocked
  local current,notice,blocked,changes=Host.load(self.r,self.target)
  self.changes=changes
  self.blocked=blocked and notice or nil
  if blocked then self.preview=false; self.mapping=nil; self.dirty=false; self.status=notice end
  if blocked or not current then self.segment_drag=nil end
  if not current then self.preview=false; self.mapping=nil; self.status=tostring(notice); return end
  if Codec.encode(current)==Codec.encode(self.cache) then
    if was_blocked and not blocked then self:recalculate(false); self.dirty=false end
    return
  end
  local selected=self.selected and self.cache.segments[self.selected]
  local time=selected and (selected.start+selected.finish)/2 or 0
  self.cache=current; self.segment_history={}; self.preview=false; self.segment_drag=nil; self.edit_position=nil
  self.speed=current.options.speed; self.adaptivity=current.options.adaptivity
  self.policies=Config.copy(current.options.policies); self.protect_plosives=current.options.protect_plosives
  self.settings=Config.copy(current.analysis_settings); self.settings_dirty=false
  self.selected=Segments.at(current.segments,time)
  self:recalculate(false); self.dirty=false
  self.status=blocked and notice or (self.mapping and 'Saved analysis and timing restored from project state.'
    or ('Saved state restored. '..self.status))
end
function M:save_segments(segments,selected,label,remember)
  if not self.cache or self.job or self.segment_drag or not self:check_target(true) then return false end
  local valid,message=pcall(Segments.validate,segments,self.cache.baseline.source_duration)
  if not valid then self.status=tostring(message); return false end
  if Codec.encode(segments)==Codec.encode(self.cache.segments) then return false end
  local next_cache=Config.copy(self.cache)
  local automatic=next_cache.detected_segments or Config.copy(self.cache.segments)
  next_cache.segments=Config.copy(segments)
  next_cache.segmentation_edited=Codec.encode(segments)~=Codec.encode(automatic)
  if next_cache.segmentation_edited then
    next_cache.detected_segments=automatic
    next_cache.detected_anchors=Timing.anchors(automatic,next_cache.analysis_settings)
  else next_cache.detected_segments=nil; next_cache.detected_anchors=nil end
  next_cache.anchors=Timing.anchors(segments,next_cache.analysis_settings)
  -- Allocation settings are independent of the measured last-applied state.
  next_cache.options=State.settings(self:options())
  local t=self.target
  local ok,message=Host.transaction(self.r,t.project,t.item,label,function()
    Host.store(self.r,t.take,next_cache)
  end)
  if not ok then self.status=tostring(message); return false end
  if remember~=false then
    self.segment_history[#self.segment_history+1]={segments=Config.copy(self.cache.segments),selected=self.selected}
  end
  self.cache=next_cache; self.selected=selected; self.edit_position=nil; self.preview=false
  self.cache_state=self.r.GetProjectStateChangeCount(t.project)
  self.settings_dirty=false; self:recalculate(false)
  self.status=self.mapping and 'Segment corrections saved; audible timing is unchanged. Apply to recalculate timing.'
    or ('Segment corrections saved. '..self.status)
  return true
end
function M:edit_segment(operation,value)
  if not self.cache or self.job or self.segment_drag then return end
  local ok,segments,selected
  if operation=='classify' then
    ok,segments,selected=pcall(Segments.reclassify,self.cache.segments,self.selected,value,self.join_matching)
  elseif operation=='join' then
    ok,segments,selected=pcall(Segments.join,self.cache.segments,self.selected,value,self.join_matching)
  elseif operation=='split' then
    ok,segments,selected=pcall(Segments.split,self.cache.segments,self.selected,value,self.cache.identity.sample_rate)
  else return end
  if not ok then self.status=tostring(segments); return end
  return self:save_segments(segments,selected,'Edit Adaptive Voice Stretch segment')
end
function M:begin_boundary_drag(index)
  if not self.cache or self.job or self.segment_drag or not self:check_target(true) then return false end
  local ok,lo,hi=pcall(Segments.boundary_limits,self.cache.segments,index,self.cache.identity.sample_rate)
  if not ok then self.status=tostring(lo); return false end
  self.segment_drag={index=index,original=Config.copy(self.cache.segments),segments=self.cache.segments,
    anchors=self.cache.anchors,lo=lo,hi=hi,selected=self.selected}
  self.preview=false; self.mapping=nil; self.dirty=false
  return true
end
function M:update_boundary_drag(time)
  local drag=self.segment_drag
  if not drag or not Segmentation.finite(time) then return false end
  time=math.max(drag.lo,math.min(drag.hi,time))
  drag.segments=Segments.move_boundary(drag.original,drag.index,time,self.cache.identity.sample_rate)
  drag.anchors=Timing.anchors(drag.segments,self.cache.analysis_settings)
  return true
end
function M:finish_boundary_drag()
  local drag=self.segment_drag
  if not drag then return false end
  self.segment_drag=nil
  local changed=Codec.encode(drag.segments)~=Codec.encode(self.cache.segments)
  local saved=self:save_segments(drag.segments,drag.selected,'Move Adaptive Voice Stretch acoustic boundary')
  if not saved and not self.blocked then
    local message=self.status
    self:recalculate(false); self.dirty=false
    if changed then self.status=message end
  end
  return saved
end
function M:cancel_boundary_drag()
  if not self.segment_drag then return end
  self.segment_drag=nil; self:recalculate(false); self.dirty=false
end
function M:bridge_ambiguous()
  if not self.cache or self.job or self.segment_drag then return end
  local segments,count=Segments.bridge(self.cache.segments,self.ambiguous_gap)
  if count==0 then self.status='No short ambiguous gaps between matching unprotected categories.'; return end
  local s=self.selected and self.cache.segments[self.selected]
  local selected=Segments.at(segments,s and (s.start+s.finish)/2 or 0)
  if self:save_segments(segments,selected,'Join Adaptive Voice Stretch ambiguous gaps') and self.mapping then
    self.status=string.format('Joined %d ambiguous gaps; audible timing is unchanged. Apply to recalculate.',count)
  end
end
function M:undo_segment_edit()
  local previous=self.segment_history[#self.segment_history]
  if previous and self:save_segments(previous.segments,previous.selected,'Undo Adaptive Voice Stretch segment edit',false) then
    table.remove(self.segment_history)
  end
end
function M:restore_detected_segments()
  if self.cache and self.cache.detected_segments and not self.job and not self.segment_drag then
    if self.r.MB('Reset identification will discard saved manual classifications, splits, joins and boundary edits.\n\n'
      ..'Restore automatic identification? Reference timing and current stretch markers will be kept.',
      'Adaptive Voice Stretch',4)~=6 then return false end
    return self:save_segments(self.cache.detected_segments,nil,'Reset Adaptive Voice Stretch identification')
  end
end
function M:approve_replace(preview)
  local ok,message,changes=Host.can_apply(self.r,self.target.item,self.target.take,self.cache)
  self.changes=changes
  if not ok then self.preview=false; self.mapping=nil; self.dirty=false; self.blocked=message; self.status=message end
  return ok
end
function M:adopt_timing()
  if not self.cache or self.job or self.segment_drag or not self:check_target(true,true) then return false end
  local t=self.target
  local next_cache=Config.copy(self.cache)
  local ok,message,changes=Host.adopt_timing(self.r,t.project,t.item,t.take,next_cache,self:options())
  self.changes=changes
  if not ok then self.status=tostring(message); return false end
  self.cache=next_cache; self.speed=next_cache.options.speed
  self.blocked=nil; self.preview=false; self.settings_dirty=false
  self.changes=Host.external_changes(self.r,t.item,t.take,self.cache)
  self.cache_state=self.r.GetProjectStateChangeCount(t.project)
  self:recalculate(false); self.dirty=false
  self.status='Current timing adopted as the reference. Speed display synchronized; audio timing is unchanged.'
  return true
end
function M:apply(preview)
  if not self.cache or not self.mapping or self.job or self.segment_drag then return end
  if not self:check_target() then self.preview=false; return end
  if not self:approve_replace(preview) then return end
  self:stop_playback()
  local t=self.target
  local next_cache=Config.copy(self.cache)
  local ok,message=Host.apply(self.r,t.project,t.item,t.take,next_cache,self.mapping,self:options())
  if ok then
    self.cache=next_cache; self.dirty=false; self.settings_dirty=false; self.blocked=nil; self.timing_pending=false
    self.changes=Host.external_changes(self.r,t.item,t.take,self.cache)
    self.cache_state=self.r.GetProjectStateChangeCount(t.project)
    self.status='Applied native stretch markers. The reference remains unchanged.'
  else self.preview=false; self.status=tostring(message) end
end
function M:reset()
  if not self.cache or self.job or self.segment_drag or not self:check_target(true,true) then return end
  if self.cache.reference.adopted or not Host.can_apply(self.r,self.target.item,self.target.take,self.cache) then
    if self.r.MB('Reset will discard manual timing, including any adopted reference, and restore the initial saved mapping.\n\nRestore the initial mapping?',
      'Adaptive Voice Stretch',4)~=6 then return end
  end
  self:stop_playback()
  local t=self.target
  local next_cache=Config.copy(self.cache)
  local ok,message=Host.reset(self.r,t.project,t.item,t.take,next_cache)
  if ok then
    self.cache=next_cache; self.preview=false; self.speed=1; self.blocked=nil; self.settings_dirty=false
    self.changes=Host.external_changes(self.r,t.item,t.take,self.cache)
    self.cache_state=self.r.GetProjectStateChangeCount(t.project)
    self:recalculate(false); self.dirty=false
    self.status='Original length, take rate, pitch-preserve setting and markers restored.'
  else self.status=tostring(message) end
end
function M:commit_settings()
  if not self.settings_dirty or not self.cache or self.job or self.segment_drag then return false end
  local t,r=self.target,self.r
  if not t or r.EnumProjects(-1)~=t.project or not r.ValidatePtr2(t.project,t.take,'MediaItem_Take*') then return false end
  local current,notice=Host.load(r,t)
  if not current then self.status=tostring(notice); self.settings_dirty=false; return false end
  if Codec.encode(current.segments)~=Codec.encode(self.cache.segments)
    or not Map.equal(current.reference.mapping,self.cache.reference.mapping,1e-9,true) then
    self.status='Saved state changed; pending settings were not committed.'; self.settings_dirty=false; return false
  end
  local settings=State.settings(self:options())
  if Codec.encode(settings)==Codec.encode(current.options) then self.settings_dirty=false; return true end
  local next_cache=Config.copy(current); next_cache.options=settings
  local ok,message=Host.transaction(r,t.project,t.item,'Set Adaptive Voice Stretch parameters',function() Host.store(r,t.take,next_cache) end)
  if ok then self.cache=next_cache; self.settings_dirty=false; self.cache_state=r.GetProjectStateChangeCount(t.project)
  else self.status=tostring(message); self.settings_dirty=false end
  return ok
end
function M:export_diagnostics()
  if not self.cache or self.job or self.segment_drag or not self.cache.segmentation_edited then return false end
  local ok,csv,count=pcall(require('avs.diagnostics').csv,self.cache,self.frames,self.visualization_mode)
  if not ok then self.status='Diagnostic export failed: '..tostring(csv); return false end
  local chosen,path=self.r.GetUserInputs('Export identification diagnostics',1,'CSV file path:,extrawidth=300',
    self.cache.identity.path..'.avs-corrections.csv')
  if not chosen or path=='' then return false end
  if not path:lower():match('%.csv$') then self.status='Use a .csv filename for diagnostic export.'; return false end
  if path:gsub('\\','/'):lower()==self.cache.identity.path:gsub('\\','/'):lower() then
    self.status='Choose a diagnostic filename separate from the source audio.'; return false
  end
  local existing=io.open(path,'rb')
  if existing then
    existing:close()
    if self.r.MB('Replace the existing diagnostic CSV file?\n\n'..path,'Adaptive Voice Stretch',4)~=6 then return false end
  end
  local file,message=io.open(path,'wb')
  if not file then self.status='Cannot write diagnostics: '..tostring(message); return false end
  local written,write_error=file:write(csv)
  local closed,close_error=file:close()
  if not written or not closed then self.status='Diagnostic export failed: '..tostring(write_error or close_error); return false end
  self.status=string.format('Exported %d diagnostic rows to %s. No audio was exported.',count,path)
  return true
end
function M:close()
  if not self.closing then
    self.closing=true
    self:stop_playback()
    self:cancel_boundary_drag()
    self:cancel()
    self:commit_settings()
  end
  return Playback.cleanup()
end
return M
