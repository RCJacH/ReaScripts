-- @noindex
local Theme,Controls=require('avs.theme'),require('avs.ui_controls')
local M={}
local colors,names=Theme.colors,Theme.names
local function slider(I,ctx,label,value,lo,hi,format)
  local changed,v=I.SliderDouble(ctx,label,value,lo,hi,format or '%.2f')
  return v,changed
end
local function clamp(value,lo,hi) return math.max(lo,math.min(hi,value)) end
local function set_view(app,duration,first,span)
  span=clamp(span,duration/40,duration)
  first=clamp(first,0,duration-span)
  app.zoom=duration/span
  app.pan=span<duration and first/(duration-span) or 0
end
local function update_view_drag(I,ctx,app,duration,mx,width)
  local drag=app.view_drag
  if not drag then return end
  if I.IsKeyPressed(ctx,I.Key_Escape) then
    set_view(app,duration,drag.first,drag.span); app.view_drag=nil; return
  end
  local delta=(mx-drag.x)/width*(drag.mode=='graph' and -drag.span or duration)
  if drag.mode=='left' then
    local first=clamp(drag.first+delta,0,drag.first+drag.span-duration/40)
    set_view(app,duration,first,drag.first+drag.span-first)
  elseif drag.mode=='right' then
    local finish=clamp(drag.first+drag.span+delta,drag.first+duration/40,duration)
    set_view(app,duration,drag.first,finish-drag.first)
  else set_view(app,duration,drag.first+delta,drag.span) end
  if not I.IsMouseDown(ctx,drag.mode=='graph' and 2 or 0) then app.view_drag=nil end
end
local function view_scrollbar(I,ctx,app,duration,x,y,width,dl)
  local height=18
  I.SetCursorScreenPos(ctx,x,y)
  I.BeginDisabled(ctx,app.segment_drag~=nil)
  I.InvisibleButton(ctx,'source_view_scrollbar',width,height)
  local mx,my=I.GetMousePos(ctx)
  local hovered=I.IsItemHovered(ctx) and mx>=x and mx<=x+width and my>=y and my<=y+height
  local span=duration/app.zoom
  local first=app.pan*(duration-span)
  local a,b=x+first/duration*width,x+(first+span)/duration*width
  if hovered and not app.segment_drag and not app.view_drag then
    if I.IsMouseDoubleClicked(ctx,0) then set_view(app,duration,0,duration)
    elseif I.IsMouseClicked(ctx,0) then
      local mode='pan'
      if math.abs(mx-a)<=math.min(6,(b-a)/3) then mode='left'
      elseif math.abs(mx-b)<=math.min(6,(b-a)/3) then mode='right'
      elseif mx<a or mx>b then
        set_view(app,duration,(mx-x)/width*duration-span/2,span)
        first=app.pan*(duration-span)
      end
      app.view_drag={mode=mode,x=mx,first=first,span=span}
    end
  end
  if app.view_drag and app.view_drag.mode~='graph' then update_view_drag(I,ctx,app,duration,mx,width) end
  span=duration/app.zoom; first=app.pan*(duration-span)
  a,b=x+first/duration*width,x+(first+span)/duration*width
  I.DrawList_AddRectFilled(dl,x,y,x+width,y+height,0x202833FF,3)
  I.DrawList_AddRectFilled(dl,a,y+1,b,y+height-1,hovered and 0x7289A8FF or 0x506580FF,3)
  local grip=math.min(4,(b-a)/4)
  for _,xx in ipairs{a+grip,b-grip} do
    I.DrawList_AddLine(dl,xx,y+5,xx,y+height-5,0xD2DDEAFF,1)
  end
  I.EndDisabled(ctx)
  return hovered
end
local function inspector(I,ctx,app,index)
  local s=(app.segment_drag and app.segment_drag.segments or app.cache.segments)[index]
  local a=app.mapping and app.mapping.segments[index]
  I.TextColored(ctx,colors[s.class],string.format('Segment %d: %s | confidence %.0f%%',index,names[s.class],s.confidence*100))
  if s.manual_classification then I.TextDisabled(ctx,'Manual classification (full confidence)')
  elseif s.manual_boundary then I.TextDisabled(ctx,'Edited boundary; inherited classification confidence')
  elseif s.manual then I.TextDisabled(ctx,'Saved correction') end
  I.Text(ctx,string.format('Source %.4f - %.4f s | source duration %.4f s',s.start,s.finish,s.finish-s.start))
  if a then
    I.Text(ctx,string.format('Reference %.4f s | preferred %.4f s | allocated %.4f s | adaptive rate %.3fx | bound active: %s',
      a.reference or a.original,a.preferred,a.allocated,a.rate,a.constrained and 'yes' or 'no'))
  end
  if app.debug_frames and app.frames and #app.frames>0 then
    local time=app.inspected_time
    if not time or time<s.start or time>=s.finish then time=(s.start+s.finish)/2 end
    local f=app.frames[math.max(1,math.min(#app.frames,math.floor(time/app.cache.analysis_settings.hop)+1))]
    if f.detector_version==2 then
      I.TextWrapped(ctx,string.format('Detector 2 frame %.3f s | raw %s | final %s',f.time,f.raw_class,f.final_class or 'not segmented'))
      I.Text(ctx,string.format('Periodicity %.3f | band flatness %.3f | HF share %.3f | whole flatness %.3f',
        f.periodicity,f.band_flatness,f.hf_ratio,f.flatness))
      I.TextWrapped(ctx,'Frame decision: '..f.decision_reason)
    elseif f.detector_version and f.detector_version>=3 then
      I.TextWrapped(ctx,string.format('Detector %d frame %.3f s | raw %s | context %s | final %s',
        f.detector_version,f.time,f.raw_class,f.context_class,f.final_class or 'not segmented'))
      I.Text(ctx,string.format('Voicing %.3f | frication evidence %s (heuristic index; enter 1.0) | estimated F0 %.1f Hz (%s)',
        f.voicing_evidence,f.frication_evidence and string.format('%.2f',f.frication_evidence) or 'unknown',
        f.f0,f.pitch_reliable and 'stable pitch' or 'uncertain pitch'))
      I.Text(ctx,string.format('RMS %.5f | relative level %.3f | envelope flux %.3f | spectral flux %.3f',
        f.rms,f.relative_amplitude,f.envelope_flux,f.flux))
      I.Text(ctx,string.format('Noise-band share %.3f | supported aperiodic share %s | residual %s',
        f.noise_band_share,f.aperiodic_band_share and string.format('%.3f',f.aperiodic_band_share) or 'unknown',
        f.residual_reliable and string.format('%.3f',f.residual_ratio) or 'unreliable / not computed'))
      if f.continuity_recovered then I.TextDisabled(ctx,'Voiced continuity recovered from neighboring support.') end
      I.TextWrapped(ctx,'Frame decision: '..f.decision_reason..'; '..f.temporal_reason..'. Saved identification remains independent of these current-detector diagnostics.')
    else I.TextDisabled(ctx,'Reload waveform / features to inspect acoustic decisions.') end
  end
end

local function chart(I,ctx,app)
  local cache=app.cache
  if not cache then return end
  local duration=cache.baseline.source_duration
  local span=duration/app.zoom
  local from=app.pan*(duration-span)
  local available,available_h=I.GetContentRegionAvail(ctx)
  local width=math.max(240,available)
  local x,y=I.GetCursorScreenPos(ctx)
  local label_w=106
  local left,right=x+label_w,x+width
  local plot_w=right-left
  local body=math.max(200,(available_h or 450)-52)
  local data=body-24-(app.show_features and 36 or 12)
  local waveform=math.floor(data*(app.show_features and .35 or .64))
  local feature=app.show_features and math.floor(data*.065) or 0
  local confidence=app.show_features and math.floor(data*.075) or 0
  local segment_height=app.show_features and math.max(20,math.floor(data*.10)) or 30
  local rate=data-waveform-segment_height-feature*5-confidence
  local rows={
    {'Waveform',waveform},{'Segments',segment_height},{'RMS',feature},
    {'Periodicity',feature},{'Spectral flux',feature},{'Envelope flux',feature},
    {'HF share',feature},{'Confidence',confidence},{'Rate',rate},
  }
  local height=24
  for _,row in ipairs(rows) do if row[2]>0 then height=height+row[2]+4 end end
  app.graph_layout={left=left,right=right,top=y,height=height,scrollbar_y=y+height+4}
  I.InvisibleButton(ctx,'analysis_canvas',width,height)
  local hovered=I.IsItemHovered(ctx)
  local mx,my=I.GetMousePos(ctx)
  local plot_hovered=hovered and mx>=left and mx<=right
  if plot_hovered and not app.segment_drag and not app.view_drag then
    local vertical,horizontal=I.GetMouseWheel(ctx)
    vertical,horizontal=vertical or 0,horizontal or 0
    local shift=I.IsKeyDown(ctx,I.Mod_Shift)
    if not shift and vertical~=0 then
      local fraction=clamp((mx-left)/plot_w,0,1)
      local anchor=from+fraction*span
      local next_span=clamp(span/1.25^clamp(vertical,-20,20),duration/40,duration)
      set_view(app,duration,anchor-fraction*next_span,next_span)
    end
    span=duration/app.zoom; from=app.pan*(duration-span)
    if horizontal~=0 or (shift and vertical~=0) then
      set_view(app,duration,from-(horizontal+(shift and vertical or 0))*span*.15,span)
    end
    if I.IsMouseClicked(ctx,2) then
      app.view_drag={mode='graph',x=mx,first=app.pan*(duration-span),span=span}
    end
  end
  if app.view_drag and app.view_drag.mode=='graph' then update_view_drag(I,ctx,app,duration,mx,plot_w) end
  span=duration/app.zoom; from=app.pan*(duration-span)
  local hover_time=from+(mx-left)/plot_w*span
  if plot_hovered then app.inspected_time=hover_time end
  local dl=I.GetWindowDrawList(ctx)
  local function px(t) return left+(t-from)/span*plot_w end
  local yy=y+24
  for _,row in ipairs(rows) do
    row.top=yy
    if row[2]>0 then
      I.DrawList_AddText(dl,x,yy+4,Theme.palette.muted,row[1])
      I.DrawList_AddRectFilled(dl,left,yy,right,yy+row[2],Theme.palette.graph,3)
      yy=yy+row[2]+4
    end
  end
  local segments=app.segment_drag and app.segment_drag.segments or cache.segments
  local near_boundary,nearest=nil,6
  local editing_row=my and my>=rows[1].top and my<=rows[2].top+rows[2][2]
  if hovered and editing_row and mx>=left and mx<=right and not app.job and not app.blocked and not app.view_drag then
    for i=1,#segments-1 do
      local distance=math.abs(px(segments[i].finish)-mx)
      if distance<nearest then near_boundary,nearest=i,distance end
    end
  end
  if near_boundary and not app.segment_drag and I.IsMouseClicked(ctx,0) then
    if app:begin_boundary_drag(near_boundary) then
      app.segment_drag.pointer_offset=segments[near_boundary].finish-hover_time
    end
  end
  if app.segment_drag then
    if I.IsKeyPressed(ctx,I.Key_Escape) then app:cancel_boundary_drag()
    else
      app:update_boundary_drag(hover_time+(app.segment_drag.pointer_offset or 0))
      if not I.IsMouseDown(ctx,0) then app:finish_boundary_drag() end
    end
    cache=app.cache
    segments=app.segment_drag and app.segment_drag.segments or cache.segments
  end
  for k=0,5 do
    local t=from+span*k/5
    I.DrawList_AddText(dl,math.min(right-65,px(t)),y,0xADB7C5FF,string.format('%.3f s',t))
  end
  I.DrawList_PushClipRect(dl,left,y,right,y+height,true)
  local frames=app.frames
  if frames then
    local hop=cache.analysis_settings.hop
    local first=math.max(1,math.floor(from/hop)+1)
    local last=math.min(#frames,math.ceil((from+span)/hop)+1)
    -- Aggregate all source peaks into pixel columns so zoomed-out views retain attacks.
    local scale=math.max(app.waveform_peak or 1,.000001)
    local prev={}
    local step=math.max(1,math.floor((last-first)/plot_w))
    for i=first,last,step do
      local f=frames[i]
      local lo,hi=0,0
      for j=i,math.min(last,i+step-1) do lo=math.min(lo,frames[j].peak_min); hi=math.max(hi,frames[j].peak_max) end
      local xx=px(f.time)
      local row=rows[1]; local mid=row.top+row[2]/2
      I.DrawList_AddLine(dl,xx,mid-hi/scale*row[2]*.47,xx,mid-lo/scale*row[2]*.47,0xB2C2D9FF,1)
      local values={ [3]=math.min(1,f.envelope/scale*2),[4]=f.periodicity,
        [5]=f.flux,[6]=f.envelope_flux,[7]=f.hf_ratio }
      for ri,v in pairs(values) do
        local rr=rows[ri]
        if rr[2]>0 then
          local vy=rr.top+(1-v)*(rr[2]-4)+2
          if prev[ri] then I.DrawList_AddLine(dl,prev[ri][1],prev[ri][2],xx,vy,0x91BCE6FF,1) end
          prev[ri]={xx,vy}
        end
      end
    end
    if app.show_features and app.visualization_mode=='waveform' then
      I.DrawList_AddText(dl,left+8,rows[4].top+5,0x9AA5B5FF,'Reload waveform / features to show diagnostic curves without changing segments.')
    end
  else I.DrawList_AddText(dl,left+8,rows[1].top+20,0x9AA5B5FF,'Waveform loads from the original source. Saved segments do not need reanalysis.') end
  local hovered_index
  for i,s in ipairs(segments) do
    if s.finish>=from and s.start<=from+span then
      local a,b=px(s.start),px(s.finish)
      local row=rows[2]
      local tint=(colors[s.class] & 0xFFFFFF00) | (app.selected==i and 0xB0 or (s.class=='ambiguous' and 0x88 or 0x50))
      if s.class=='ambiguous' then
        I.DrawList_AddRectFilled(dl,a,rows[1].top,b,rows[1].top+rows[1][2],(colors.ambiguous & 0xFFFFFF00) | 0x18)
      end
      I.DrawList_AddRectFilled(dl,a,row.top,b,row.top+row[2],tint)
      I.DrawList_AddLine(dl,a,row.top+1,b,row.top+1,colors[s.class],2)
      if s.manual then I.DrawList_AddLine(dl,a,row.top+2,b,row.top+2,0xFFFFFFA0,2) end
      if i<#segments then
        local active=app.segment_drag and app.segment_drag.index==i or near_boundary==i
        I.DrawList_AddLine(dl,b,row.top,b,row.top+row[2],active and 0xFFFFFFFF or 0x00000060,active and 2 or 1)
      end
      if b-a>60 then I.DrawList_AddText(dl,a+3,row.top+4,0xE6EDF5FF,s.class) end
      row=rows[8]
      if row[2]>0 then I.DrawList_AddRectFilled(dl,a,row.top+(1-s.confidence)*row[2],b,row.top+row[2],colors[s.class]) end
      local allocation=app.mapping and app.mapping.segments[i]
      if allocation then
        row=rows[9]
        local vy=row.top+row[2]-(math.min(4,allocation.rate)/4)*(row[2]-3)
        I.DrawList_AddLine(dl,a,vy,b,vy,colors[s.class],2)
        if b-a>65 then I.DrawList_AddText(dl,a+2,row.top+2,0xDEE6F0FF,string.format('%.2fx',allocation.rate)) end
      end
      if plot_hovered and hover_time>=s.start and hover_time<s.finish then hovered_index=i end
      if app.selected==i then
        I.DrawList_AddRectFilled(dl,a,rows[1].top,b,rows[1].top+rows[1][2],0x78BEAE12)
        I.DrawList_AddRect(dl,a,rows[1].top,b,rows[9].top+rows[9][2],Theme.palette.accent,0,0,1.5)
      end
    end
  end
  local relaxed={}
  if app.mapping then for _,t in ipairs(app.mapping.relaxed_anchors) do relaxed[string.format('%.9f',t)]=true end end
  for _,index in ipairs(app.segment_drag and app.segment_drag.anchors or cache.anchors) do
    local time=index>#segments and duration or segments[index].start
    local xx=px(time)
    local color=relaxed[string.format('%.9f',time)] and 0xF0A05080 or 0xE8E8E870
    I.DrawList_AddLine(dl,xx,rows[1].top,xx,rows[9].top+rows[9][2],color,1)
  end
  local rr=rows[9]
  local unity=rr.top+rr[2]-(rr[2]-3)/4
  I.DrawList_AddLine(dl,left,unity,right,unity,0xFFFFFF30,1)
  I.DrawList_PopClipRect(dl)
  if hovered_index then
    local editable=not app.job and not app.blocked and not app.segment_drag and not app.view_drag
    if editable and I.IsMouseClicked(ctx,1) then
      Controls.select(app,hovered_index,clamp(hover_time,0,duration),false)
      app.segment_context={cache=app.cache,index=hovered_index,position=app.edit_position}
      I.OpenPopup(ctx,'segment_actions')
    elseif editable and not near_boundary and I.IsMouseClicked(ctx,0) then
      Controls.select(app,hovered_index,hover_time,false)
    end
    if not app.segment_drag and not app.view_drag and not I.IsPopupOpen(ctx,'segment_actions') then
      I.BeginTooltip(ctx); inspector(I,ctx,app,hovered_index); I.EndTooltip(ctx)
    end
  end
  Controls.context_menu(I,ctx,app)
  local bar_hovered=view_scrollbar(I,ctx,app,duration,left,y+height+4,plot_w,dl)
  app.graph_hovered=plot_hovered or bar_hovered
  I.DrawList_AddText(dl,x,y+height+5,Theme.palette.muted,string.format('View %.1fx',app.zoom))
  I.TextDisabled(ctx,'Wheel: zoom   Shift+wheel: pan   Right-click: edit')
  Theme.hint(I,ctx,'Middle drag pans. Drag the range bar ends to zoom; double-click it to fit. Source seconds are relative to the analyzed range. Pale lines mark anchors; orange lines mark relaxed anchors. Rate display clips at 4x.')
end

function M.init(I,ctx,app)
  app.ui_fonts=Theme.init(I,ctx)
end
local function short_name(path)
  local name=path and path:match('([^/\\\\]+)$') or 'No audio item loaded'
  if #name>44 then
    local finish=utf8.offset(name,0,math.min(#name,42))
    name=name:sub(1,(finish or 42)-1)..'...'
  end
  return name
end
function M.draw(I,ctx,app)
  local scope=Theme.push(I,ctx,app)
  I.SetNextWindowSize(ctx,1180,820,I.Cond_FirstUseEver)
  I.SetNextWindowSizeConstraints(ctx,900,700,16384,16384)
  local visible,open=I.Begin(ctx,'Adaptive Voice Stretch',true,
    I.WindowFlags_NoScrollbar | I.WindowFlags_NoScrollWithMouse)
  if visible then
    local width=I.GetContentRegionAvail(ctx)
    Theme.text(I,ctx,app,'Adaptive Voice Stretch','heading')
    I.SameLine(ctx,math.max(280,width-422))
    I.BeginDisabled(ctx,not Controls.can_play(app))
    if Theme.play_button(I,ctx,'Play clip',92) then app:play_clip() end
    Theme.hint(I,ctx,'Audition the whole loaded clip from its start, stopping at its end. Uses current take timing.')
    I.EndDisabled(ctx); I.SameLine(ctx)
    I.BeginDisabled(ctx,not Controls.can_stop(app))
    if I.Button(ctx,'Stop',62) then app:stop_playback(true) end
    I.EndDisabled(ctx); I.SameLine(ctx)
    if I.Button(ctx,'Settings',80) then app.settings_open=not app.settings_open end
    I.SameLine(ctx)
    I.BeginDisabled(ctx,app.job~=nil or app.segment_drag~=nil or app.blocked~=nil
      or not app.mapping or Controls.detection_changed(app))
    if Theme.primary(I,ctx,'Apply stretch',158) then app:apply(false) end
    I.EndDisabled(ctx)
    I.AlignTextToFramePadding(ctx)
    Theme.text(I,ctx,app,short_name(app.target and app.target.identity.path),'body',Theme.palette.muted)
    Theme.hint(I,ctx,app.target and app.target.identity.path or 'Select an audio item in REAPER, then load it here.')
    I.SameLine(ctx,math.max(250,width-475))
    I.BeginDisabled(ctx,app.job~=nil or app.segment_drag~=nil)
    if I.Button(ctx,'Load selected item',140) then app:bind() end
    I.SameLine(ctx)
    local analyze_clicked
    if app.cache then analyze_clicked=Theme.danger_button(I,ctx,'Reanalyze original source',210)
    else analyze_clicked=I.Button(ctx,'Analyze original source',210) end
    if analyze_clicked then app:analyze() end
    I.SameLine(ctx)
    I.BeginDisabled(ctx,not app.cache)
    if I.Button(ctx,'Reload view',105) then app:reload_visualization() end
    Theme.hint(I,ctx,'Reload waveform / features without replacing saved segments or moving markers.')
    I.EndDisabled(ctx); I.EndDisabled(ctx)
    I.Spacing(ctx)
    local dirty=false
    if I.BeginChild(ctx,'transport',0,83,I.ChildFlags_Border,
      I.WindowFlags_NoScrollbar | I.WindowFlags_NoScrollWithMouse) then
      local available=I.GetContentRegionAvail(ctx)
      local control_width=math.max(140,(available-220)*.5)
      I.BeginDisabled(ctx,app.blocked~=nil or app.job~=nil or app.segment_drag~=nil)
      I.BeginGroup(ctx)
      Theme.text(I,ctx,app,'PLAYBACK SPEED','small',Theme.palette.muted)
      I.SetNextItemWidth(ctx,control_width)
      local changed
      app.speed,changed=slider(I,ctx,'##Playback speed',app.speed,.5,2,'%.3fx'); dirty=dirty or changed
      I.EndGroup(ctx); I.SameLine(ctx)
      I.BeginGroup(ctx)
      Theme.text(I,ctx,app,'ADAPTIVITY','small',Theme.palette.muted)
      I.SetNextItemWidth(ctx,control_width)
      local percent
      percent,changed=slider(I,ctx,'##Adaptivity',app.adaptivity*100,0,100,'%.0f%%')
      app.adaptivity=percent/100; dirty=dirty or changed
      I.EndGroup(ctx); I.SameLine(ctx)
      I.BeginGroup(ctx)
      Theme.text(I,ctx,app,'AUDITION','small',Theme.palette.muted)
      changed,app.preview=I.Checkbox(ctx,'Auto-apply preview',app.preview)
      if changed and app.preview then app.dirty=true; app.changed_at=app.r.time_precise() end
      Theme.hint(I,ctx,'Apply after controls settle for 350 ms. Each settled change has one REAPER undo point.')
      I.EndGroup(ctx); I.EndDisabled(ctx)
      I.EndChild(ctx)
    end
    if dirty then app:recalculate() end
    if app.changes and app.changes.changed then
      I.TextColored(ctx,Theme.palette.warning,string.format('External timing: %s  /  %d moved, %d inserted, %d deleted',
        app.changes.status,#app.changes.moved,#app.changes.inserted,#app.changes.deleted))
      I.BeginDisabled(ctx,app.job~=nil or app.segment_drag~=nil or not app.changes.can_rebase)
      if I.Button(ctx,'Adopt Current Timing') then app:adopt_timing() end
      I.EndDisabled(ctx); I.SameLine(ctx)
      I.BeginDisabled(ctx,app.job~=nil or app.segment_drag~=nil)
      if Theme.danger_button(I,ctx,'Reset to original mapping') then app:reset() end
      I.EndDisabled(ctx)
    end
    if Controls.detection_changed(app) then I.TextColored(ctx,Theme.palette.warning,'Detection settings changed. Reanalyze before applying.') end
    if app.blocked then I.TextWrapped(ctx,app.blocked) end
    if app.job then
      local label=app.job_mode=='analysis' and 'Analyzing original source' or 'Loading source visualization'
      I.ProgressBar(ctx,app.job.progress,-100,0,label); I.SameLine(ctx)
      if I.Button(ctx,'Cancel') then app:cancel() end
    end
    local available,available_h=I.GetContentRegionAvail(ctx)
    -- REAPER's Lua binding keeps the two output argument slots in this API.
    local _,status_height=I.CalcTextSize(ctx,app.status or '',nil,nil,false,available)
    local footer_height=math.min(100,math.max(50,(status_height or 15)+30))
    local body_height=math.max(240,(available_h or 530)-footer_height)
    local sidebar=300; local gap=12
    if I.BeginChild(ctx,'source_editor',available-sidebar-gap,body_height,I.ChildFlags_Border,
      I.WindowFlags_NoScrollbar | I.WindowFlags_NoScrollWithMouse) then
      Theme.text(I,ctx,app,'SOURCE EDITOR','small',Theme.palette.muted)
      I.SameLine(ctx)
      local changed
      changed,app.show_features=I.Checkbox(ctx,'Feature lanes',app.show_features==true)
      if changed and app.show_features and app.cache and app.visualization_mode=='waveform' and not app.job then app:reload_visualization() end
      if app.cache then
        Theme.legend(I,ctx,app)
        if app.ui_fonts then I.PushFont(ctx,app.ui_fonts.small) end
        chart(I,ctx,app)
        if app.ui_fonts then I.PopFont(ctx) end
      else
        app.graph_hovered=false
        I.Spacing(ctx); Theme.text(I,ctx,app,'Start with an audio item','heading')
        I.TextWrapped(ctx,'Load a selected REAPER item and analyze its original source. The waveform and editable segments will appear here.')
      end
      I.EndChild(ctx)
    else
      app.graph_hovered=false
      if app.segment_drag then app:cancel_boundary_drag() end
    end
    I.SameLine(ctx,0,gap)
    I.PushStyleVar(ctx,I.StyleVar_ItemSpacing,8,5)
    if I.BeginChild(ctx,'selection_inspector',sidebar,body_height,I.ChildFlags_Border) then
      Controls.segment_editor(I,ctx,app)
      I.EndChild(ctx)
    end
    I.PopStyleVar(ctx)
    local status=app.blocked and 'Timing needs attention'
      or (app.timing_pending and 'Timing pending - Apply to update' or 'Timing up to date')
    if not app.cache then status='Ready to analyze'
    elseif not app.mapping then status='Timing unavailable' end
    Theme.text(I,ctx,app,status,'small',app.timing_pending and Theme.palette.accent or Theme.palette.muted)
    Theme.hint(I,ctx,app.status or '')
    if app.cache then
      local summary=string.format('Initial %.3f s  /  reference %.3f s  /  target %.3f s',
        app.cache.baseline.length,app.cache.reference.duration,app.cache.baseline.length/app.speed)
      I.SameLine(ctx,math.max(250,available-390))
      Theme.text(I,ctx,app,summary,'small',Theme.palette.muted)
    end
    Theme.text(I,ctx,app,app.status or '','small',Theme.palette.muted,true)
    I.End(ctx)
  else
    if app.segment_drag then app:cancel_boundary_drag() end
    app.view_drag=nil; app.graph_hovered=false
  end
  Controls.settings(I,ctx,app)
  app.interacting=I.IsAnyItemActive(ctx)
  Theme.pop(I,ctx,scope)
  return open
end
return M
