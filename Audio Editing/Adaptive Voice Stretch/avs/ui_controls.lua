-- @noindex
local C,Codec=require('avs.config'),require('avs.codec')
local Seg,Validation,Theme=require('avs.segments'),require('avs.segmentation'),require('avs.theme')
local M={}
function M.select(app,index,position,center)
  app.selected=index; app.edit_position=position
  if not index or not center then return end
  local s=app.cache.segments[index]; local duration=app.cache.baseline.source_duration
  local span=duration/app.zoom
  if span<duration then app.pan=math.max(0,math.min(1,((s.start+s.finish)/2-span/2)/(duration-span))) end
end
local function selected(app)
  local segments=app.cache and app.cache.segments
  local index=app.selected
  return segments and index and segments[index],segments,index
end
local function can_split(app,s,time)
  if not s or not Validation.finite(time) then return false end
  local minimum=Seg.minimum_duration(app.cache.identity.sample_rate)-Validation.epsilon
  return time>s.start and time<s.finish and time-s.start>=minimum and s.finish-time>=minimum
end
local function disabled(app) return app.job~=nil or app.blocked~=nil or app.segment_drag~=nil end
function M.can_play(app)
  return app.cache~=nil and not disabled(app) and app:valid()
    and app.r.GetPlayStateEx(app.target.project)&4==0
end
function M.can_stop(app)
  return app.playback~=nil and app:valid() and app.r.GetPlayStateEx(app.target.project)&4==0
end
function M.segment_editor(I,ctx,app)
  if not app.cache then
    Theme.text(I,ctx,app,'SELECTION','small',Theme.palette.muted)
    I.TextWrapped(ctx,'Analyze an audio item to begin identifying segments.'); return
  end
  local count=0
  for _,s in ipairs(app.cache.segments) do if s.class=='ambiguous' then count=count+1 end end
  Theme.text(I,ctx,app,string.format('SELECTION  /  %d AMBIGUOUS',count),'small',
    count>0 and Theme.colors.ambiguous or Theme.palette.muted)
  I.BeginDisabled(ctx,disabled(app))
  if I.Button(ctx,'Previous##ambiguous',125) then M.select(app,Seg.next_ambiguous(app.cache.segments,app.selected,-1),nil,true) end
  Theme.hint(I,ctx,'Previous ambiguous segment')
  I.SameLine(ctx)
  if I.Button(ctx,'Next##ambiguous',125) then M.select(app,Seg.next_ambiguous(app.cache.segments,app.selected,1),nil,true) end
  Theme.hint(I,ctx,'Next ambiguous segment')
  local s,segments,index=selected(app)
  if s then
    local heading_width=I.GetContentRegionAvail(ctx)
    Theme.text(I,ctx,app,'Segment '..index,'heading')
    I.SameLine(ctx,math.max(0,heading_width-120))
    I.PushStyleVar(ctx,I.StyleVar_FramePadding,10,2)
    I.BeginDisabled(ctx,not M.can_play(app))
    if Theme.play_button(I,ctx,'Play segment',120) then app:play_segment() end
    Theme.hint(I,ctx,'Audition this segment using current take timing; stop at its end.')
    I.EndDisabled(ctx); I.PopStyleVar(ctx)
    Theme.text(I,ctx,app,string.format('%.3f - %.3f s  /  %.1f ms',s.start,s.finish,(s.finish-s.start)*1000),'small',Theme.palette.muted)
    I.Spacing(ctx)
    Theme.text(I,ctx,app,'CATEGORY','small',Theme.palette.muted)
    I.SetNextItemWidth(ctx,-1)
    I.PushStyleColor(ctx,I.Col_Text,Theme.colors[s.class])
    local category
    if I.BeginCombo(ctx,'##Assign category',Theme.names[s.class]) then
      for _,class in ipairs(C.classes) do
        I.PushStyleColor(ctx,I.Col_Text,Theme.colors[class])
        if I.Selectable(ctx,Theme.names[class],s.class==class) then category=class end
        I.PopStyleColor(ctx)
      end
      I.EndCombo(ctx)
    end
    I.PopStyleColor(ctx)
    if category then app:edit_segment('classify',category) end
    local changed
    changed,app.join_matching=I.Checkbox(ctx,'Join matching neighbors',app.join_matching)
    Theme.hint(I,ctx,'After assignment, join touching regions with the same category.')
    s,segments,index=selected(app)
    I.BeginDisabled(ctx,not Seg.can_join(s,segments[index-1]))
    if I.Button(ctx,'Join left') then app:edit_segment('join',-1) end
    I.EndDisabled(ctx); I.SameLine(ctx)
    s,segments,index=selected(app)
    I.BeginDisabled(ctx,not Seg.can_join(s,segments[index+1]))
    if I.Button(ctx,'Join right') then app:edit_segment('join',1) end
    I.EndDisabled(ctx)
    Theme.hint(I,ctx,'Joins adopt the neighbor category. Burst and closure boundaries are protected.')
    s,segments,index=selected(app)
    I.Spacing(ctx)
    Theme.text(I,ctx,app,'SPLIT AT SOURCE TIME (s)','small',Theme.palette.muted)
    app.edit_position=app.edit_position or (s.start+s.finish)/2
    local split_width=I.GetContentRegionAvail(ctx)
    I.SetNextItemWidth(ctx,math.max(100,split_width-78))
    local position
    changed,position=I.InputDouble(ctx,'##Split source position (s)',app.edit_position,0,0,'%.6f')
    if changed then app.edit_position=position end
    I.SameLine(ctx)
    I.BeginDisabled(ctx,not can_split(app,s,app.edit_position))
    if I.Button(ctx,'Split',70) then app:edit_segment('split',app.edit_position) end
    I.EndDisabled(ctx)
    s,segments,index=selected(app)
    I.Spacing(ctx); I.Separator(ctx)
    local a=app.mapping and app.mapping.segments[index]
    local provenance=s.manual_classification and 'Assigned manually' or (s.manual_boundary and 'Boundary edited' or 'Automatic detection')
    Theme.text(I,ctx,app,string.format('%s  /  %.0f%% confidence',provenance,s.confidence*100),'small',Theme.palette.muted)
    if a then
      I.Text(ctx,string.format('Adaptive rate     %.3fx',a.rate))
      Theme.text(I,ctx,app,string.format('Reference %.3f s  /  output %.3f s',a.reference or a.original,a.allocated),'small',Theme.palette.muted)
    end
  else
    I.Spacing(ctx); Theme.text(I,ctx,app,'Select a segment','heading')
    I.TextWrapped(ctx,'Click the waveform or segment row. Right-click a segment for quick assignment, joins and splitting.')
  end
  I.BeginDisabled(ctx,#app.segment_history==0)
  if I.Button(ctx,'Undo segment edit',-1) then app:undo_segment_edit() end
  I.EndDisabled(ctx)
  Theme.hint(I,ctx,'Undo the last identification edit from this session. REAPER Undo also restores saved corrections.')
  I.EndDisabled(ctx)
end
function M.context_menu(I,ctx,app)
  if not I.BeginPopup(ctx,'segment_actions') then return end
  local context=app.segment_context
  local s=selected(app)
  local stale=not context or not app.cache or context.cache~=app.cache or context.index~=app.selected
  I.BeginDisabled(ctx,disabled(app) or stale or not s)
  if s then
    Theme.text(I,ctx,app,string.format('SEGMENT %d  /  %.1f ms',app.selected,(s.finish-s.start)*1000),'small',Theme.palette.muted)
    I.Separator(ctx)
    local recording=app.target and app.r.GetPlayStateEx(app.target.project)&4~=0
    I.PushStyleColor(ctx,I.Col_Text,Theme.palette.playback_label)
    if I.MenuItem(ctx,'Play segment',nil,false,not recording) then app:play_segment() end
    if I.MenuItem(ctx,'Play from here',nil,false,not recording) then app:play_source(context.position) end
    I.PopStyleColor(ctx)
    if app.playback and I.MenuItem(ctx,'Stop playback',nil,false,not recording) then app:stop_playback(true) end
    I.Separator(ctx)
    for _,class in ipairs(C.classes) do
      I.PushStyleColor(ctx,I.Col_Text,Theme.colors[class])
      local clicked=I.MenuItem(ctx,Theme.names[class],nil,s.class==class)
      I.PopStyleColor(ctx)
      if clicked then app:edit_segment('classify',class); break end
    end
    I.Separator(ctx)
    local segments=app.cache.segments; local index=app.selected; s=segments[index]
    if I.MenuItem(ctx,'Join left',nil,false,Seg.can_join(s,segments[index-1])) then app:edit_segment('join',-1) end
    segments=app.cache.segments; index=app.selected; s=segments[index]
    if I.MenuItem(ctx,'Join right',nil,false,Seg.can_join(s,segments[index+1])) then app:edit_segment('join',1) end
    local position=context and context.position
    if I.MenuItem(ctx,'Split here',nil,false,can_split(app,s,position)) then app:edit_segment('split',position) end
  end
  I.EndDisabled(ctx); I.EndPopup(ctx)
end
local function slider(I,ctx,label,value,lo,hi,format)
  local changed,v=I.SliderDouble(ctx,label,value,lo,hi,format or '%.2f')
  return v,changed
end
function M.settings(I,ctx,app)
  if not app.settings_open then return end
  I.SetNextWindowSize(ctx,610,680,I.Cond_FirstUseEver)
  local visible,open=I.Begin(ctx,'Settings / Adaptive Voice Stretch',app.settings_open)
  app.settings_open=open
  if not visible then return end
  local dirty=false
  if I.BeginTabBar(ctx,'settings_tabs') then
    if I.BeginTabItem(ctx,'Timing') then
      I.TextWrapped(ctx,'Duration preferences redistribute time within the existing source segmentation.')
      I.BeginDisabled(ctx,disabled(app))
      local changed
      changed,app.protect_plosives=I.Checkbox(ctx,'Protect reliable plosive bursts',app.protect_plosives); dirty=dirty or changed
      for _,class in ipairs(C.classes) do
        if I.TreeNode(ctx,Theme.names[class]) then
          I.PushID(ctx,class); local p=app.policies[class]
          for _,field in ipairs{'compression','expansion'} do
            p[field],changed=slider(I,ctx,field..' exponent',p[field],0,2); dirty=dirty or changed
          end
          if p.min and class~='burst' then
            p.min,changed=slider(I,ctx,'Minimum duration ratio',p.min,.05,1); dirty=dirty or changed
            p.max,changed=slider(I,ctx,'Maximum duration ratio',p.max,1,4); dirty=dirty or changed
          elseif class=='burst' then I.TextWrapped(ctx,'Reliable protected bursts keep their reference duration.')
          else I.TextDisabled(ctx,'Pauses have no hard duration caps.') end
          I.PopID(ctx); I.TreePop(ctx)
        end
      end
      if Theme.danger_button(I,ctx,'Restore duration defaults') then app.policies=C.copy(C.policies); app.protect_plosives=true; dirty=true end
      I.EndDisabled(ctx); I.EndTabItem(ctx)
    end
    if I.BeginTabItem(ctx,'Detection') then
      I.TextWrapped(ctx,'Changes require Reanalyze original source. Reanalysis replaces identification corrections after confirmation.')
      I.BeginDisabled(ctx,app.job~=nil or app.segment_drag~=nil)
      local specs={{'sensitivity','Sensitivity',.5,2},{'silence_db','Silence threshold (dB)',-80,-25},
        {'voiced_threshold','Voiced threshold',.45,.95},{'noise_flatness','Noise flatness',.1,.7},
        {'envelope_threshold','Envelope change',.05,.5},{'burst_rise','Burst rise',2,8},{'burst_flux','Burst flux',.05,.6}}
      for _,s in ipairs(specs) do app.settings[s[1]]=select(1,slider(I,ctx,s[2],app.settings[s[1]],s[3],s[4])) end
      if Theme.danger_button(I,ctx,'Restore detection defaults') then app.settings=C.copy(C.analysis) end
      local analyze_clicked
      if app.cache then analyze_clicked=Theme.danger_button(I,ctx,'Reanalyze original source')
      else analyze_clicked=I.Button(ctx,'Analyze original source') end
      if analyze_clicked then app:analyze() end
      I.EndDisabled(ctx); I.EndTabItem(ctx)
    end
    if I.BeginTabItem(ctx,'Identification') then
      I.TextWrapped(ctx,'Batch corrections and restoration. Individual segment editing is available beside the waveform.')
      I.BeginDisabled(ctx,not app.cache or disabled(app))
      local gap=select(1,slider(I,ctx,'Maximum ambiguous gap (ms)',app.ambiguous_gap*1000,1,200,'%.0f ms'))
      app.ambiguous_gap=gap/1000
      if I.Button(ctx,'Join ambiguous gaps between matching categories') then app:bridge_ambiguous() end
      I.BeginDisabled(ctx,not app.cache or not app.cache.segmentation_edited)
      if Theme.danger_button(I,ctx,'Reset identification') then app:restore_detected_segments() end
      I.EndDisabled(ctx)
      I.Separator(ctx)
      I.EndDisabled(ctx)
      I.BeginDisabled(ctx,not app.cache or app.job~=nil or app.segment_drag~=nil)
      if Theme.danger_button(I,ctx,'Reset to original mapping') then app:reset() end
      I.TextWrapped(ctx,'Reset mapping restores the captured item timing and keeps segment corrections.')
      I.EndDisabled(ctx); I.EndTabItem(ctx)
    end
    if I.BeginTabItem(ctx,'Diagnostics') then
      local changed
      changed,app.debug_frames=I.Checkbox(ctx,'Inspect frame decisions in segment tooltips',app.debug_frames==true)
      I.BeginDisabled(ctx,not app.cache or disabled(app))
      if I.Button(ctx,'Reload waveform / features') then app:reload_visualization() end
      I.BeginDisabled(ctx,not app.cache or not app.cache.segmentation_edited)
      if I.Button(ctx,'Export identification diagnostics CSV') then app:export_diagnostics() end
      I.EndDisabled(ctx); I.EndDisabled(ctx)
      I.TextWrapped(ctx,'Exports corrected regions and loaded feature measurements as local CSV. Diagnostic datasets and audio are not stored in the take.')
      if app.cache and app.cache.analysis_version~=C.analysis_version then
        I.TextWrapped(ctx,string.format('Saved detector %d / current detector %d. Loading keeps saved identification.',app.cache.analysis_version,C.analysis_version))
      end
      I.EndTabItem(ctx)
    end
    if I.BeginTabItem(ctx,'Help') then
      I.Text(ctx,'Getting started')
      I.TextWrapped(ctx,'1. Stop transport, select one audio item, and click Load selected item. Click Analyze original source if it has no saved analysis.')
      I.TextWrapped(ctx,'2. Review red ambiguous segments. Click a segment to assign its category in the inspector, or right-click to assign, join or split. Join matching neighbors combines adjacent regions after assignment.')
      I.TextWrapped(ctx,'3. Set Playback speed: 1.25x is faster; 0.8x is slower. Adaptivity controls redistribution: 0% stretches uniformly; 100% protects speech details. Click Apply stretch.')
      I.TextWrapped(ctx,'4. Use Play clip or Play segment to hear current applied timing. Playback uses the project mix, including other audible tracks. Auto-apply preview applies changes after the controls settle.')
      I.Spacing(ctx); I.Separator(ctx); I.Spacing(ctx)
      I.Text(ctx,'Navigate the waveform')
      I.TextWrapped(ctx,'Wheel: zoom at pointer. Shift+wheel or middle-drag: scroll. Drag the range bar to scroll, or its ends to zoom. Double-click the range bar to fit the whole clip.')
      I.Spacing(ctx); I.Separator(ctx); I.Spacing(ctx)
      I.Text(ctx,'Keep and restore your work')
      I.TextWrapped(ctx,'Save the REAPER project to keep take analysis and corrections. Reload view refreshes the display and keeps corrections; Reanalyze replaces identification.')
      I.TextWrapped(ctx,'After editing REAPER stretch markers, use Adopt Current Timing for supported edits before changing speed again. Unsupported edits must be undone or reset.')
      I.TextWrapped(ctx,'Identification > Reset to original mapping restores initial timing and keeps segment corrections. Reset identification restores automatic categories and boundaries. REAPER Undo/Redo also works with saved edits.')
      I.EndTabItem(ctx)
    end
    I.EndTabBar(ctx)
  end
  if dirty then app:recalculate() end
  I.End(ctx)
end
function M.detection_changed(app)
  return app.cache and not app.segment_drag and Codec.encode(app.settings)~=Codec.encode(app.cache.analysis_settings)
end
return M
