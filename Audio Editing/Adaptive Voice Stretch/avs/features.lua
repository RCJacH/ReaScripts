-- @noindex
-- Pure DSP with an optional native spectrum backend. No REAPER globals.
local M = {}
local Config=require('avs.config')
local Residual=require('avs.residual')
local Frication=require('avs.frication')
local pi, abs, sqrt, log = math.pi, math.abs, math.sqrt, math.log
local function clamp(x) return math.max(0, math.min(1, x)) end
local function pow2(n) local v=1; while v<n do v=v*2 end; return v end

-- Portable radix-2 FFT for unit tests. Production uses reaper.array:fft(n, true).
function M.lua_spectrum(n)
  local re, im = {}, {}
  return function(samples)
    for i=1,n do re[i],im[i]=samples[i] or 0,0 end
    local j=0
    for i=0,n-1 do
      if i<j then re[i+1],re[j+1]=re[j+1],re[i+1]; im[i+1],im[j+1]=im[j+1],im[i+1] end
      local bit=n//2
      while bit>0 and j>=bit do j=j-bit; bit=bit//2 end
      j=j+bit
    end
    local len=2
    while len<=n do
      local angle=-2*pi/len
      local wr0,wi0=math.cos(angle),math.sin(angle)
      for base=1,n,len do
        local wr,wi=1,0
        for k=0,len//2-1 do
          local a,b=base+k,base+k+len//2
          local tr,ti=wr*re[b]-wi*im[b],wr*im[b]+wi*re[b]
          re[b],im[b]=re[a]-tr,im[a]-ti; re[a],im[a]=re[a]+tr,im[a]+ti
          wr,wi=wr*wr0-wi*wi0,wr*wi0+wi*wr0
        end
      end
      len=len*2
    end
    local out={}
    for k=1,n//2 do out[k]=re[k]^2+im[k]^2 end
    return out
  end
end

function M.native_spectrum(r, n)
  local buffer=r.new_array(n*2)
  return function(samples)
    buffer.clear()
    for i=1,#samples do buffer[(i-1)*2+1]=samples[i] end
    -- Complex FFT avoids depending on undocumented real-FFT DC/Nyquist packing.
    buffer.fft(n,true)
    local out={}
    for k=1,n//2 do out[k]=buffer[(k-1)*2+1]^2+buffer[(k-1)*2+2]^2 end
    return out
  end
end

-- Lightweight drawing data for reopening a saved analysis: no FFT, periodicity
-- estimation or classification. RMS uses the same centered spectral-window span.
function M.waveform(settings)
  local sr=settings.sample_rate
  local hop=math.floor(sr*settings.hop+.5)
  local window=math.floor(sr*settings.window+.5)
  local envelope=0
  return function(read,center)
    local lo,hi,peak=0,0,0
    for i=center,center+hop-1 do
      local v=read(i); lo=math.min(lo,v); hi=math.max(hi,v); peak=math.max(peak,math.abs(v))
    end
    local sum,squares=0,0
    for i=center-window//2,center-window//2+window-1 do
      local v=read(i); sum=sum+v; squares=squares+v*v
    end
    local rms=math.sqrt(math.max(0,squares/window-(sum/window)^2))
    envelope=.65*envelope+.35*rms
    return {time=(center-1)/sr,peak_min=lo,peak_max=hi,peak=peak,rms=rms,envelope=envelope}
  end
end

function M.new(settings, spectrum_factory,options)
  options=options or {}
  local sr=settings.sample_rate
  local wn=math.floor(settings.window*sr+.5)
  local pn=math.floor(settings.periodic_window*sr+.5)
  local n=pow2(wn)
  local hann,window,periodic={}, {}, {}
  for i=1,wn do hann[i]=.5-.5*math.cos(2*pi*(i-1)/(wn-1)) end
  local spectrum=(spectrum_factory or M.lua_spectrum)(n)
  local cancellation=Residual.new(wn,hann,spectrum)
  local residual_options={source_samples=options.source_duration and math.floor(options.source_duration*sr)}
  local residual_parts={0,0,0,0}
  local previous_period
  local pitch_history={}; local pitch_slot=0
  local pitch_count=math.max(2,math.ceil(Config.frication.pitch_history/settings.hop))
  local lag_values={}
  local previous,previous_bands,previous_short,previous_hf=nil,nil,0,0
  local previous_envelope=0
  local band_edges={0,250,500,1000,2000,4000,8000,sr/2+1}
  local wide_energy,wide_logs,wide_counts={},{},{}
  local wide_edges={0,1000,2500,4500,sr/2}
  local wide_names={'low','low_mid','high_mid','high'}

  -- read(index) accesses zero-padded mono source samples, using integer indices.
  return function(read, center)
    local start=center-wn//2
    local energy,mean=0,0
    for i=1,wn do mean=mean+read(start+i-1) end
    mean=mean/wn
    for i=1,wn do
      local v=read(start+i-1)-mean
      energy=energy+v*v; window[i]=v*hann[i]
    end
    local rms=sqrt(energy/wn)
    local power=spectrum(window)
    local total,hf,sumlog,flux,mag_total=0,0,0,0,0
    local bands,counts,logs={}, {}, {}
    for i=1,#band_edges-1 do bands[i],counts[i],logs[i]=0,0,0 end
    for i=1,4 do wide_energy[i],wide_logs[i],wide_counts[i]=0,0,0 end
    local band=1
    local wide=1
    for k=2,#power do
      local freq=(k-1)*sr/n
      while band<#bands and freq>=band_edges[band+1] do band=band+1 end
      local p=power[k]+1e-20
      local lp=log(p)
      total=total+p; if freq>=3500 then hf=hf+p end
      sumlog=sumlog+lp
      bands[band]=bands[band]+p; counts[band]=counts[band]+1; logs[band]=logs[band]+lp
      while wide<4 and freq>=wide_edges[wide+1] do wide=wide+1 end
      wide_energy[wide]=wide_energy[wide]+p; wide_counts[wide]=wide_counts[wide]+1; wide_logs[wide]=wide_logs[wide]+lp
      local mag=sqrt(p); mag_total=mag_total+mag
      if previous then flux=flux+math.max(0,mag-sqrt(previous[k]+1e-20)) end
    end
    local flatness=total>1e-15 and math.exp(sumlog/(#power-1))/(total/(#power-1)) or 0
    local noise=0
    for i=1,#bands do
      if counts[i]>1 and bands[i]/math.max(total,1e-20)>.025 then
        noise=math.max(noise,math.exp(logs[i]/counts[i])/(bands[i]/counts[i]))
      end
      bands[i]=bands[i]/math.max(total,1e-20)
    end
    local envelope_flux=0
    if previous_bands then for i=1,#bands do envelope_flux=envelope_flux+abs(bands[i]-previous_bands[i]) end end
    envelope_flux=envelope_flux*.5

    -- Anti-alias box average to ~4 kHz, then coarse-to-fine normalized autocorrelation.
    local stride=math.max(1,math.floor(sr/4000+.5))
    local pr=sr/stride
    local np=math.floor(pn/stride)
    local pstart=center-pn//2
    local pmean=0
    for i=1,np do
      local v=0
      for j=0,stride-1 do v=v+read(pstart+(i-1)*stride+j) end
      periodic[i]=v/stride; pmean=pmean+periodic[i]
    end
    pmean=pmean/np
    for i=1,np do periodic[i]=periodic[i]-pmean end
    local lag_min,lag_max=math.max(1,math.floor(pr/Config.frication.pitch_max)),math.min(np//2,math.ceil(pr/Config.frication.pitch_min))
    local function corr(lag)
      local cross,a,b=0,0,0
      for i=1,np-lag do
        local x,y=periodic[i],periodic[i+lag]
        cross=cross+x*y; a=a+x*x; b=b+y*y
      end
      return cross/math.max(1e-20,sqrt(a*b))
    end
    local periodicity,best=0,lag_min
    for lag=lag_min,lag_max,2 do
      local c=corr(lag)
      lag_values[lag]=c
      if c>periodicity then periodicity,best=c,lag end
    end
    local voice_periodicity=periodicity
    local voice_best=best
    for lag=math.max(lag_min,voice_best-1),math.min(lag_max,voice_best+1) do
      voice_periodicity=math.max(voice_periodicity,corr(lag))
    end
    -- Prefer the earliest nearly equal local peak over random octave jumps.
    for lag=lag_min+2,lag_max-2,2 do
      if lag_values[lag]>=periodicity-Config.frication.pitch_peak_tolerance
        and lag_values[lag]>=lag_values[lag-2] and lag_values[lag]>=lag_values[lag+2] then best=lag; break end
    end
    local coarse=best
    periodicity=corr(best)
    for lag=math.max(lag_min,coarse-1),math.min(lag_max,coarse+1) do
      local value=corr(lag)
      if value>periodicity then periodicity,best=value,lag end
    end
    local ca,cb,cc=corr(math.max(1,best-1)),corr(best),corr(best+1)
    local denominator=ca-2*cb+cc
    local fraction=denominator< -1e-10 and math.max(-.5,math.min(.5,.5*(ca-cc)/denominator)) or 0
    local period=(best+fraction)*stride

    -- 1 ms blocks retain attack timing independently of 24/36 ms windows.
    local hop_n=math.floor(settings.hop*sr+.5)
    local block=math.max(1,math.floor(sr*.001))
    local peak,short,attack_time,attack_rise=0,0,(center-1)/sr,0
    local peak_min,peak_max=0,0
    local short_hf=0
    local hop_energy,hop_high=0,0
    for base=center,center+hop_n-1,block do
      local e,high=0,0
      for i=base,math.min(base+block-1,center+hop_n-1) do
        local v=read(i); local prev=read(i-1)
        e=e+v*v; high=high+(v-prev)^2; peak=math.max(peak,abs(v))
        peak_min=math.min(peak_min,v); peak_max=math.max(peak_max,v)
      end
      local level=sqrt(e/block)
      hop_energy=hop_energy+e; hop_high=hop_high+high
      local rise=level/math.max(previous_short,1e-7)
      if rise>attack_rise then attack_rise,attack_time=rise,(base-1)/sr end
      short=math.max(short,level); short_hf=math.max(short_hf,sqrt(high/block))
      previous_short=level
    end
    previous_envelope=.65*previous_envelope+.35*rms
    local frame={ rms=rms, envelope=previous_envelope, periodicity=clamp(voice_periodicity),
      flux=clamp(flux/math.max(mag_total,1e-15)), envelope_flux=clamp(envelope_flux),
      hf_ratio=total>1e-15 and hf/total or 0, flatness=clamp(flatness), band_flatness=total>1e-15 and clamp(noise) or 0,
      peak=peak, peak_min=peak_min, peak_max=peak_max,
      short_rms=short, rise=attack_rise, attack_time=attack_time,
      hf_change=short_hf-previous_hf, time=(center-1)/sr }
    frame.short_hf_ratio=hop_energy>1e-16 and clamp(hop_high/(4*hop_energy)) or 0
    for i,name in ipairs(wide_names) do
      local valid=wide_counts[i]>=Config.frication.minimum_band_bins
        and math.min(wide_edges[i+1],sr/2)-wide_edges[i]>=Config.frication.minimum_band_width
      frame['band_'..name..'_energy']=total>1e-15 and wide_energy[i]/total or 0
      frame['band_'..name..'_flatness']=valid and wide_energy[i]>1e-15
        and clamp(math.exp(wide_logs[i]/wide_counts[i])/(wide_energy[i]/wide_counts[i])) or 0
    end
    frame.pitch_period=energy>1e-16 and period or 0
    frame.pitch_confidence=clamp(periodicity)
    frame.f0=frame.pitch_period>0 and sr/frame.pitch_period or 0
    frame.pitch_change=previous_period and math.abs(period/previous_period-1) or 0
    pitch_slot=pitch_slot%pitch_count+1
    pitch_history[pitch_slot]=periodicity>=Config.frication.pitch_confidence and period or 0
    local minimum,maximum=period,period
    for _,value in ipairs(pitch_history) do
      if value>0 then minimum=math.min(minimum,value); maximum=math.max(maximum,value) end
    end
    frame.pitch_stability=maximum/minimum-1
    frame.pitch_reliable=periodicity>=Config.frication.pitch_confidence
      and pn/period>=Config.frication.pitch_cycles and frame.pitch_change<=Config.frication.pitch_change
      and frame.pitch_stability<=Config.frication.pitch_stability
    local evidence=Frication.evidence(frame,settings)
    frame.residual_computed=false; frame.residual_reliable=false
    if evidence>=Config.frication.exit_ratio and frame.pitch_reliable and options.residual~=false
      and rms>=10^(settings.silence_db/20) then
      frame.residual_computed=true
      local residual=cancellation(read,start,period,residual_options)
      if residual then
        frame.residual_reliable=true; frame.residual_ratio=residual.ratio
        frame.pitch_period=residual.period; frame.f0=sr/residual.period
        frame.pitch_prediction=residual.confidence; frame.pitch_gain=residual.gain
        local band,parts=1,residual_parts
        for i=1,4 do parts[i]=0 end
        for k=2,#residual.power do
          local freq=(k-1)*sr/n
          while band<4 and freq>=wide_edges[band+1] do band=band+1 end
          parts[band]=parts[band]+residual.power[k]
        end
        for i,name in ipairs(wide_names) do
          frame['residual_'..name..'_ratio']=wide_energy[i]>1e-15 and parts[i]/wide_energy[i] or 0
        end
      end
    end
    previous_period=periodicity>=Config.frication.pitch_confidence and period or nil
    previous,previous_bands,previous_hf=power,bands,short_hf
    return frame
  end
end
return M
