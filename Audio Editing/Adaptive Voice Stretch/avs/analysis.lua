-- @noindex
local Config, Timing = require('avs.config'), require('avs.timing')
local Evidence=require('avs.acoustic_evidence')
local M = {}
local function runs(labels, frames, duration, hop)
  local out={}
  for i,label in ipairs(labels) do
    local s=out[#out]
    if not s or s.class~=label.class then
      s={start=(i-1)*hop,finish=math.min(i*hop,duration),class=label.class,
        confidence=0,first=i,last=i}; out[#out+1]=s
    end
    s.finish=math.min(i*hop,duration); s.last=i; s.confidence=s.confidence+label.confidence
  end
  for _,s in ipairs(out) do s.confidence=s.confidence/(s.last-s.first+1) end
  return out
end

function M.inspect(frames,duration,settings)
  assert(#frames>0 and duration>0,'No analysis frames')
  return Evidence.inspect(frames,duration,settings or Config.analysis)
end
function M.segment(frames,duration,settings)
  settings=settings or Config.analysis
  local labels,floor=M.inspect(frames,duration,settings)
  -- Precision-first burst candidates: a brief attack after a real closure or
  -- a clearly aperiodic short burst, with spectral evidence and a decay.
  local events,last_burst={},-1
  local hop=settings.hop
  for i=2,#frames-1 do
    local f=frames[i]
    local before=frames[math.max(1,i-2)]
    local after=frames[math.min(#frames,i+3)]
    local closure=before.short_rms<math.max(f.short_rms*.20,floor)
    local decays=after.short_rms<f.short_rms*.55
    local noisy=f.periodicity<.5 and f.band_flatness>.2
    local spectral=math.max(f.flux,frames[i-1].flux,frames[i+1].flux)>settings.burst_flux/settings.sensitivity
    if f.short_rms>floor*3 and f.rise>settings.burst_rise/settings.sensitivity
      and spectral and decays and (closure or noisy) and f.time-last_burst>.030 then
      local a=math.max(0,f.attack_time)
      local b=math.min(duration,a+settings.max_burst)
      -- Refine the end to the first 5 ms cell returning to low energy.
      for j=i+1,math.min(#frames,i+3) do
        if frames[j].short_rms<f.short_rms*.25 then b=math.min(b,frames[j].time); break end
      end
      b=math.max(a+.001,b)
      if b<=duration and b>a then
        events[#events+1]={start=a,finish=b,class='burst',confidence=closure and .93 or .82}
        last_burst=a
        if closure then
          local c=a
          for j=i-1,math.max(1,i-12),-1 do
            if frames[j].short_rms>floor*2 or a-frames[j].time>.060 then break end
            c=frames[j].time
          end
          -- Require preceding speech within 60 ms. Leading silence remains a pause.
          local ci=math.max(1,math.floor(c/hop))
          if a-c>=.010 and c>0 and frames[ci].short_rms>floor*2 then
            events[#events+1]={start=c,finish=a,class='closure',confidence=.82}
          end
        end
      end
    end
  end
  table.sort(events,function(a,b) return a.start<b.start end)
  -- Protect the exact release/closure events before any continuity decisions.
  local event_index=1
  for _,f in ipairs(frames) do
    while events[event_index] and events[event_index].finish<=f.time do event_index=event_index+1 end
    local event=events[event_index]
    f.protected_transient=event~=nil and event.start<f.time+hop and event.finish>f.time
  end
  -- Resolve supported gaps first, before short voiced runs can be discarded.
  -- Unlike a majority filter, this cannot overwrite silence or positive noise.
  Evidence.bridge(frames,labels,settings)
  local coarse=runs(labels,frames,duration,hop)
  for _,s in ipairs(coarse) do
    local minimum=s.class=='fricative' and settings.min_fricative or settings.min_segment
    if s.finish-s.start<minimum-1e-9 and s.class~='silence' then
      for i=s.first,s.last do
        local f=frames[i]
        labels[i]=s.class=='fricative' and {class=f.local_class,confidence=f.local_confidence}
          or {class='ambiguous',confidence=.1}
        if s.class=='fricative' then f.temporal_reason='below_minimum_fricative_duration' end
      end
    end
  end
  Evidence.refine(frames,labels,settings)
  Evidence.bridge(frames,labels,settings)
  Evidence.edges(frames,labels,settings)
  local base=runs(labels,frames,duration,hop)
  -- Overlay exact transient boundaries on the coarser coherent regions.
  local boundaries={0,duration}
  for _,s in ipairs(base) do boundaries[#boundaries+1]=s.start; boundaries[#boundaries+1]=s.finish end
  for _,s in ipairs(events) do boundaries[#boundaries+1]=s.start; boundaries[#boundaries+1]=s.finish end
  table.sort(boundaries)
  local unique={}
  for _,b in ipairs(boundaries) do if #unique==0 or b-unique[#unique]>1e-9 then unique[#unique+1]=b end end
  local segments,bi,ei={},1,1
  for i=1,#unique-1 do
    local a,b=unique[i],unique[i+1]
    local mid=(a+b)*.5
    while bi<#base and base[bi].finish<=mid do bi=bi+1 end
    local source=base[bi]
    while ei<=#events and events[ei].finish<=mid do ei=ei+1 end
    local event=events[ei]
    if event and mid>=event.start and mid<event.finish then source=event end
    local last=segments[#segments]
    if last and last.class==source.class and source.class~='burst' then
      local d=last.finish-last.start
      last.confidence=(last.confidence*d+source.confidence*(b-a))/(d+b-a); last.finish=b
    else segments[#segments+1]={start=a,finish=b,class=source.class,confidence=source.confidence} end
  end
  -- Unvoiced noise immediately after a burst may be aspiration. Sustained high
  -- frequency frication remains a separate fricative (including affricates).
  for i=2,#segments do
    local s,prev=segments[i],segments[i-1]
    if prev.class=='burst' and s.class=='fricative' and s.finish-s.start<.045 then
      local idx=math.min(#frames,math.floor(s.start/hop)+1)
      if frames[idx].hf_ratio<.20 then s.class,s.confidence='aspiration',.65 end
    end
  end
  Timing.validate(segments)
  local index=1
  for _,f in ipairs(frames) do
    local time=math.min(duration-1e-12,f.time+hop*.5)
    while index<#segments and segments[index].finish<=time do index=index+1 end
    f.final_class=segments[index].class
  end
  return segments,Timing.anchors(segments,settings)
end
return M
