-- @noindex
-- Original-source reader on an isolated, muted, hidden proxy track. The selected
-- take is never normalized or analyzed after stretching. Cleanup is idempotent.
local Features, Analysis, Config = require('avs.features'), require('avs.analysis'), require('avs.config')
local M = {}

function M.new(r, target, baseline, settings,options)
  options=options or {}
  local mode=options.mode or 'analysis'
  assert(mode=='analysis' or mode=='waveform' or mode=='diagnostics','Invalid source reader mode')
  local job={progress=0,frames={},closed=false,channel=1,mode=mode}
  local proxy_track,accessor,unowned_source
  local advance
  function job.close()
    if job.closed then return end
    job.closed=true
    if accessor then r.DestroyAudioAccessor(accessor); accessor=nil end
    if proxy_track and r.ValidatePtr2(target.project,proxy_track,'MediaTrack*') then
      r.DeleteTrack(proxy_track); proxy_track=nil
      r.TrackList_AdjustWindows(false)
    end
    if unowned_source then r.PCM_Source_Destroy(unowned_source); unowned_source=nil end
  end
  local ok,err=xpcall(function()
    assert(r.EnumProjects(-1)==target.project,'Switch back to the analyzed project')
    unowned_source=assert(r.PCM_Source_CreateFromFile(target.identity.path),'Cannot open source for analysis')
    local index=r.CountTracks(target.project)
    r.InsertTrackAtIndex(index,false)
    proxy_track=assert(r.GetTrack(target.project,index),'Cannot create analysis proxy')
    r.GetSetMediaTrackInfo_String(proxy_track,'P_NAME','RC AVS analysis (temporary)',true)
    r.SetMediaTrackInfo_Value(proxy_track,'B_MAINSEND',0)
    r.SetMediaTrackInfo_Value(proxy_track,'B_MUTE',1)
    r.SetMediaTrackInfo_Value(proxy_track,'B_SHOWINTCP',0)
    r.SetMediaTrackInfo_Value(proxy_track,'B_SHOWINMIXER',0)
    local item=assert(r.AddMediaItemToTrack(proxy_track))
    local take=assert(r.AddTakeToMediaItem(item))
    r.SetMediaItemTake_Source(take,unowned_source); unowned_source=nil -- owned by proxy
    local span=baseline.source_duration or baseline.length*baseline.rate
    r.SetMediaItemInfo_Value(item,'D_POSITION',0)
    r.SetMediaItemInfo_Value(item,'D_LENGTH',span)
    r.SetMediaItemInfo_Value(item,'B_LOOPSRC',0)
    r.SetMediaItemTakeInfo_Value(take,'D_PLAYRATE',1)
    r.SetMediaItemTakeInfo_Value(take,'D_STARTOFFS',baseline.offset)
    accessor=assert(r.CreateTakeAudioAccessor(take),'Cannot create take audio accessor')
    assert(math.abs(r.GetAudioAccessorStartTime(accessor))<1e-7,'Unexpected accessor start time')
    assert(r.GetAudioAccessorEndTime(accessor)>=span-1/settings.sample_rate,'Accessor does not cover source range')
    local sr,ch=settings.sample_rate,target.identity.channels
    local function read_samples(time,count,buffer)
      local status=r.GetAudioAccessorSamples(accessor,sr,ch,time,count,buffer)
      assert(type(status)=='number',
        'GetAudioAccessorSamples returned '..type(status)..' instead of a numeric status. Audio read stopped.')
      assert(status>=0,'Audio accessor read failed')
      return status
    end
    if options.channel then
      assert(options.channel%1==0 and options.channel>=1 and options.channel<=ch,'Invalid saved analysis channel')
      job.channel=options.channel
    else
      local probe_count=math.max(1,math.min(math.floor(sr*.12),math.floor(span*sr)))
      local probe=r.new_array(probe_count*ch)
      local energy={}; for c=1,ch do energy[c]=0 end
      for k=0,2 do
        local time=math.max(0,span-probe_count/sr)*k/2
        probe.clear()
        read_samples(time,probe_count,probe)
        for i=0,probe_count-1 do for c=1,ch do local v=probe[i*ch+c]; energy[c]=energy[c]+v*v end end
      end
      for c=2,ch do if energy[c]>energy[job.channel] then job.channel=c end end
    end
    local hop=math.floor(sr*settings.hop+.5)
    local total=math.ceil(span/settings.hop)
    local extract=mode=='waveform' and Features.waveform(settings)
      or Features.new(settings,function(n) return Features.native_spectrum(r,n) end,{source_duration=span})
    -- The predictor also reads one period before the spectral window.
    local half=math.ceil(math.max(settings.periodic_window*sr/2,
      settings.window*sr/2+sr/Config.frication.pitch_min+4))+hop+2
    local chunk_frames=math.max(1,math.floor((mode=='waveform' and 1 or .25)/settings.hop))
    local buffer=r.new_array((chunk_frames*hop+2*half+hop)*ch)
    local project_state=r.GetProjectStateChangeCount(target.project)
    local first=1
    -- Advance one block per deferred callback. Keep native accessor/array/FFT
    -- calls in the callback's Lua context instead of resuming a Lua coroutine.
    advance=function()
      assert(r.GetProjectStateChangeCount(target.project)==project_state,
        'Project changed during analysis. Analysis canceled; restart after editing.')
      assert(r.ValidatePtr2(target.project,target.take,'MediaItem_Take*'),'Selected take was deleted')
      assert(r.ValidatePtr2(target.project,proxy_track,'MediaTrack*'),'Analysis proxy was deleted; restart analysis')
      if first<=total then
        local last=math.min(total,first+chunk_frames-1)
        local center=1+(first-1)*hop
        local read_start=math.max(1,center-half)
        local read_end=math.min(math.ceil(span*sr),1+(last-1)*hop+half)
        local n=read_end-read_start+1
        buffer.clear()
        read_samples((read_start-1)/sr,n,buffer)
        -- One scalar table per block; retain neither full audio nor interleaved copies.
        local mono={}
        for i=1,n do mono[i]=buffer[(i-1)*ch+job.channel] end
        local function read(i) return mono[i-read_start+1] or 0 end
        for i=first,last do job.frames[i]=extract(read,1+(i-1)*hop) end
        job.progress=last/total
        first=last+1
        return false
      end
      job.result={analysis_settings=Config.copy(settings),channel=job.channel}
      if mode=='analysis' then
        job.result.segments,job.result.anchors=Analysis.segment(job.frames,span,settings)
      elseif mode=='diagnostics' then
        Analysis.inspect(job.frames,span,settings) -- Read-only frame decisions; no segmentation replacement.
      end
      return true,job.result
    end
  end,debug.traceback)
  if not ok then job.close(); return nil,err end
  function job.step()
    if job.closed then return nil,'Analysis job is already closed.' end
    if r.EnumProjects(-1)~=target.project then job.close(); return nil,'Analysis canceled because the active project changed.' end
    if r.GetPlayStateEx(target.project)~=0 then job.close(); return nil,'Analysis canceled because transport started.' end
    local success,done,result=xpcall(advance,debug.traceback)
    if not success then job.close(); return nil,done end
    if done then job.close() end
    return done,result
  end
  return job
end
return M
